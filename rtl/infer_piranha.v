// infer_piranha.v -- BareMetalMind inference wrapper: a fixed FSM (no
// CPU) driving an actual Piranha cluster (piranha_cluster.v, vendored
// verbatim from the Piranha repo shared/rtl, NTILE=4 tiles of
// piranha_tile.v) through its real 256-bit descriptor port.
//
// Model (tools/tiny_model.py): tiny byte-level context MLP, 8016
// params. Context 16 tokens x embedding 8 = 128 FP8 activations ->
// hidden 48 ReLU -> 32 logits, argmax sampler. Weights FP4 E2M1
// (scale 0.25/layer), activations FP8 E4M3: the tile-native formats,
// so every matvec runs on the tiles, not in this wrapper. The wrapper
// only sequences descriptors, embeds tokens, adds biases, encodes
// hidden activations to FP8, and samples -- the vector-unit jobs.
//
// Weight blob (4256 B) arrives from SD via boot DMA into wram, then
// DMA_W descriptors load each tile's private weight BRAM (12 hidden
// rows + 8 logit rows per tile, weight-stationary). Per generated
// token: DMA_A broadcast activations, 12 RUN descriptors (4 hidden
// rows in parallel, one per tile), DMA_A hidden, 8 RUN descriptors
// (4 logits in parallel), argmax. 22 descriptors/token.
`timescale 1ns/1ps
module infer_piranha (
    input  wire clk, rst_n,
    // boot DMA weight write port + completion
    input  wire        w_we,
    input  wire [31:0] w_addr,
    input  wire [7:0]  w_data,
    input  wire        boot_done_in,
    // chat interface (same as the old stub)
    input  wire        prompt_valid,
    input  wire [7:0]  prompt_byte,
    input  wire        start,
    input  wire [7:0]  eos_token,
    output reg         desc_valid,
    output reg  [31:0] desc_word,
    output reg  [7:0]  token,
    output reg         token_valid,
    output reg         busy, done,
    // measurement
    output reg  [31:0] infer_cycles,
    output reg  [31:0] tokens_generated,
    output reg         desc_error_sticky
);
    localparam NTILE = 4, CTX = 16, EMB = 8, HID = 48, VOCAB = 32;
    localparam EMB_OFF = 3840, B1_OFF = 4096, B2_OFF = 4192;
    localparam ACT_BASE = 32'h8000, HID_BASE = 32'h8100;

    reg [7:0] wram [0:8191];
    always @(posedge clk) if (w_we) wram[w_addr[12:0]] <= w_data;
    reg [7:0] act [0:127];
    reg [7:0] hid [0:47];

    // ---- Piranha cluster (actual RTL, NTILE=4) ----
    reg         c_desc_valid;
    wire        c_desc_ready, c_desc_done, c_desc_error;
    reg  [255:0] c_desc;
    wire        mem_req_valid;
    wire [63:0] mem_req_addr;
    reg         mem_rsp_valid;
    reg  [63:0] mem_rsp_data;
    reg  [4:0]  acc_tile_sel;
    wire signed [31:0] acc_out;
    piranha_cluster #(.NTILE(NTILE), .LANES(16), .WDEPTH(512),
                      .ADEPTH(128)) cluster (
        .clk(clk), .rst(~rst_n),
        .desc_valid(c_desc_valid), .desc_ready(c_desc_ready),
        .desc(c_desc), .desc_done(c_desc_done), .desc_event(),
        .desc_error(c_desc_error), .desc_err_code(),
        .mem_req_valid(mem_req_valid), .mem_req_ready(1'b1),
        .mem_req_addr(mem_req_addr), .mem_rsp_valid(mem_rsp_valid),
        .mem_rsp_data(mem_rsp_data),
        .defect_mask_in({NTILE{1'b0}}), .tile_busy(),
        .barrier_epoch(), .barrier_done(), .reduce_result(),
        .acc_tile_sel(acc_tile_sel), .acc_batch_sel(3'd0),
        .acc_out(acc_out),
        .mesh_in_valid(1'b0), .mesh_in_ready(), .mesh_in_data(32'b0),
        .mesh_out_valid(), .mesh_out_ready(1'b1), .mesh_out_data(),
        .vec_stage(), .vec_count(), .vec_checksum(), .mode_prefill(),
        .mode_weight_stationary(), .kv_base(), .active_expert());

    // DMA source server: weight RAM below 0x8000, activation scratch
    // at 0x8000, hidden scratch at 0x8100. 64-bit little-endian beats.
    integer k;
    reg [63:0] pack;
    always @* begin
        pack = 64'b0;
        for (k = 0; k < 8; k = k + 1) begin
            if (mem_req_addr[31:0] >= HID_BASE)
                pack[k*8 +: 8] = hid[(mem_req_addr[5:0] + k) % 48];
            else if (mem_req_addr[31:0] >= ACT_BASE)
                pack[k*8 +: 8] = act[(mem_req_addr[6:0] + k) % 128];
            else
                pack[k*8 +: 8] = wram[(mem_req_addr[12:0] + k) % 8192];
        end
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_rsp_valid <= 0; mem_rsp_data <= 0;
        end else begin
            mem_rsp_valid <= 0;
            if (mem_req_valid && !mem_rsp_valid) begin
                mem_rsp_data <= pack;
                mem_rsp_valid <= 1;
            end
        end
    end

    // ---- sampler (argmax over streamed logits) ----
    reg        lg_valid, lg_last;
    reg [7:0]  lg_tok;
    reg signed [15:0] lg_val;
    wire [7:0] sampled;
    wire       sampled_valid;
    sampler smp(.clk(clk), .rst_n(rst_n), .temp_en(1'b0),
        .logit_valid(lg_valid), .logit_last(lg_last),
        .logit_token(lg_tok), .logit_val(lg_val),
        .token(sampled), .token_valid(sampled_valid));

    // ---- vocab mapping: 0 EOS, 1 \n, 2 space, 3..28 a-z, 29 . 30 ? 31 '
    function [7:0] ascii_to_vocab(input [7:0] c);
        begin
            if (c >= "a" && c <= "z") ascii_to_vocab = c - "a" + 3;
            else if (c >= "A" && c <= "Z") ascii_to_vocab = c - "A" + 3;
            else if (c == ".") ascii_to_vocab = 29;
            else if (c == "?") ascii_to_vocab = 30;
            else if (c == 8'h27) ascii_to_vocab = 31;
            else ascii_to_vocab = 2;
        end
    endfunction
    function [7:0] vocab_to_ascii(input [7:0] t);
        begin
            if (t >= 3 && t <= 28) vocab_to_ascii = t - 3 + "a";
            else if (t == 29) vocab_to_ascii = ".";
            else if (t == 30) vocab_to_ascii = "?";
            else if (t == 31) vocab_to_ascii = 8'h27;
            else vocab_to_ascii = " ";
        end
    endfunction
    // FP8 E4M3 truncating encode of relu(total)/256 (hidden values).
    function [7:0] enc_fp8(input signed [31:0] total);
        integer p, i;
        reg [31:0] mag;
        reg [7:0] code;
        begin
            if (total <= 0) enc_fp8 = 8'b0;
            else begin
                mag = total[31:0];
                p = 0;
                for (i = 1; i < 31; i = i + 1)
                    if ((mag >> i) != 0) p = i;
                if (p >= 16) code = 8'h7E;              // saturate 448
                else if (p <= 1) code = (mag << 1) & 8'h07; // subnormal
                else begin
                    code[7] = 1'b0;
                    code[6:3] = p - 1;                  // exponent field
                    if (p >= 3) code[2:0] = (mag >> (p - 3)) & 3'b111;
                    else code[2:0] = (mag << (3 - p)) & 3'b111;
                end
                enc_fp8 = code;
            end
        end
    endfunction

    function [255:0] mk_desc(input [7:0] op, input [7:0] mask,
                             input [15:0] len, input [31:0] dst,
                             input [63:0] src);
        mk_desc = {64'b0,          // aux
                   8'b00000001,    // flags: weight-stationary
                   8'd1,           // batch
                   8'b0,           // expert
                   8'b0,           // event
                   32'b0,          // reserved / wide mask
                   src, dst, len, mask, op};
    endfunction

    reg [7:0] seq [0:191];
    reg [7:0] seqlen;
    reg       weights_loaded, start_pending;
    reg [3:0] state;
    reg [7:0] grp;        // row group
    reg [7:0] sub;        // sub-counter (tile / byte)
    reg [7:0] gen_count;
    localparam S_IDLE=0, S_INIT_ISSUE=1, S_WAIT=2, S_EMBED=3,
               S_DMA_A=4, S_RUN1=5, S_READ1=6, S_DMA_H=7, S_RUN2=8,
               S_READ2=9, S_SAMPLE=10;
    reg [3:0] after_wait;
    wire signed [15:0] bias1 = {wram[B1_OFF + 2*(grp*4+sub) + 1],
                                wram[B1_OFF + 2*(grp*4+sub)]};
    wire signed [15:0] bias2 = {wram[B2_OFF + 2*(grp*4+sub) + 1],
                                wram[B2_OFF + 2*(grp*4+sub)]};
    wire [7:0] ctx_tok = (seqlen >= CTX) ?
        seq[seqlen - CTX + sub[7:3]] :
        ((sub[7:3] < CTX - seqlen) ? 8'd0 :
         seq[sub[7:3] - (CTX - seqlen)]);

    task issue(input [255:0] d, input [3:0] nxt);
        begin
            c_desc <= d;
            c_desc_valid <= 1;
            desc_valid <= 1;
            desc_word <= d[31:0];
            after_wait <= nxt;
            state <= S_WAIT;
        end
    endtask

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            seqlen <= 0; weights_loaded <= 0; start_pending <= 0;
            state <= S_IDLE; grp <= 0; sub <= 0; gen_count <= 0;
            busy <= 0; done <= 0; token <= 0; token_valid <= 0;
            desc_valid <= 0; desc_word <= 0; c_desc_valid <= 0;
            c_desc <= 0; acc_tile_sel <= 0;
            lg_valid <= 0; lg_last <= 0; lg_tok <= 0; lg_val <= 0;
            infer_cycles <= 0; tokens_generated <= 0;
            desc_error_sticky <= 0; after_wait <= S_IDLE;
        end else begin
            desc_valid <= 0; token_valid <= 0; done <= 0;
            lg_valid <= 0; lg_last <= 0;
            if (busy && weights_loaded) infer_cycles <= infer_cycles + 1;
            if (prompt_valid && !busy && seqlen < 128) begin
                seq[seqlen] <= ascii_to_vocab(prompt_byte);
                seqlen <= seqlen + 1;
            end
            if (start && !busy) start_pending <= 1;
            case (state)
            S_IDLE: begin
                busy <= 0;
                if (boot_done_in && !weights_loaded) begin
                    busy <= 1; sub <= 0; state <= S_INIT_ISSUE;
                end else if (start_pending && weights_loaded) begin
                    start_pending <= 0; busy <= 1; gen_count <= 0;
                    seq[seqlen] <= 8'd1;          // newline separator
                    seqlen <= seqlen + 1;
                    sub <= 0; state <= S_EMBED;
                end
            end
            S_INIT_ISSUE: begin   // DMA_W each tile's weights, 120 words
                issue(mk_desc(8'd1, 8'd1 << sub, 16'd120, 32'd0,
                              {32'b0, sub} * 64'd960), S_INIT_ISSUE);
                sub <= sub + 1;
            end
            S_WAIT: begin
                if (c_desc_valid && c_desc_ready) c_desc_valid <= 0;
                if (c_desc_done) begin
                    if (c_desc_error) desc_error_sticky <= 1;
                    if (after_wait == S_INIT_ISSUE && sub >= NTILE) begin
                        weights_loaded <= 1; busy <= 0; state <= S_IDLE;
                    end else if (after_wait == S_RUN1) begin
                        sub <= 0; acc_tile_sel <= 0; state <= S_READ1;
                    end else if (after_wait == S_RUN2) begin
                        sub <= 0; acc_tile_sel <= 0; state <= S_READ2;
                    end else if (after_wait == S_DMA_A) begin
                        grp <= 0; state <= S_RUN1;
                    end else if (after_wait == S_DMA_H) begin
                        grp <= 0; state <= S_RUN2;
                    end else state <= after_wait;
                end
            end
            S_EMBED: begin        // 128 activation bytes from embedding
                act[sub] <= wram[EMB_OFF + ctx_tok*EMB + sub[2:0]];
                if (sub == 127) begin
                    sub <= 0;
                    issue(mk_desc(8'd2, 8'h0F, 16'd16, 32'd0,
                                  {32'b0, ACT_BASE}), S_DMA_A);
                end else sub <= sub + 1;
            end
            S_RUN1: begin         // 12 groups x 4 tiles, k=128 (8 chunks)
                issue(mk_desc(8'd3, 8'h0F, 16'd8, {24'b0, grp} * 32'd8,
                              64'd0), S_RUN1);
            end
            S_READ1: begin        // bias + ReLU + FP8 encode per tile acc
                acc_tile_sel <= sub[4:0] + 1;
                hid[grp*4 + sub] <= enc_fp8(acc_out + bias1);
                if (sub == 3) begin
                    sub <= 0;
                    if (grp == 11) begin
                        issue(mk_desc(8'd2, 8'h0F, 16'd6, 32'd0,
                                      {32'b0, HID_BASE}), S_DMA_H);
                    end else begin
                        grp <= grp + 1; state <= S_RUN1;
                    end
                end else sub <= sub + 1;
            end
            S_RUN2: begin         // 8 groups x 4 tiles, k=48 (3 chunks)
                issue(mk_desc(8'd3, 8'h0F, 16'd3,
                              32'd96 + {24'b0, grp} * 32'd3, 64'd0),
                      S_RUN2);
            end
            S_READ2: begin        // stream logits to argmax sampler
                acc_tile_sel <= sub[4:0] + 1;
                lg_valid <= 1;
                lg_tok <= grp*4 + sub;
                lg_val <= acc_out[15:0] + bias2;
                lg_last <= (grp == 7 && sub == 3);
                if (sub == 3) begin
                    sub <= 0;
                    if (grp == 7) state <= S_SAMPLE;
                    else begin grp <= grp + 1; state <= S_RUN2; end
                end else sub <= sub + 1;
            end
            S_SAMPLE: begin
                if (sampled_valid) begin
                    tokens_generated <= tokens_generated + 1;
                    gen_count <= gen_count + 1;
                    if (sampled == 0 || gen_count >= 47) begin
                        token <= eos_token; token_valid <= 1;
                        busy <= 0; done <= 1; seqlen <= 0;
                        state <= S_IDLE;
                    end else begin
                        token <= vocab_to_ascii(sampled);
                        token_valid <= 1;
                        seq[seqlen] <= sampled;
                        seqlen <= seqlen + 1;
                        sub <= 0; state <= S_EMBED;
                    end
                end
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule
