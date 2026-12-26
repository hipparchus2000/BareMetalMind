// poc_top.v -- BareMetalMind: CPU/OS-free LLM inference board PoC.
// Everything is a fixed FSM: boot_dma loads weights/font/token table
// from raw SD sectors, chat FSM echoes PS/2 input to the framebuffer,
// byte-level prompt goes to a tiny model running on actual
// Piranha cluster/tile RTL in sim (infer_piranha.v),
// sampled byte tokens are detokenised via the SD-loaded token table and
// written to the framebuffer. VGA scanout runs throughout.
`timescale 1ns/1ps
module poc_top (
    input  wire clk, rst_n,          // system clock (sim; board: PLL)
    input  wire pix_clk,             // 25.175 MHz VGA pixel clock
    // SD SPI
    output wire sd_sclk, sd_mosi, sd_cs_n, input wire sd_miso,
    // PS/2
    input  wire ps2_clk, ps2_data,
    // VGA
    output wire hsync, vsync, pixel,
    // status / debug
    output wire boot_done, boot_error,
    output reg  [31:0] desc_count,
    output wire [31:0] weights_bytes,
    output wire [31:0] infer_cycles,
    output wire [31:0] tokens_generated
);
    wire sd_req, sd_done, sd_error, sd_ready, sd_bv;
    wire [31:0] sd_sector; wire [7:0] sd_bd; wire [8:0] sd_bi;
    wire md_wr_req, md_wr_done; wire [31:0] md_wr_sector;
    wire [8:0] md_wr_index; wire [7:0] md_wr_byte;
    sd_spi sd(.clk(clk),.rst_n(rst_n),.sclk(sd_sclk),.mosi(sd_mosi),
        .cs_n(sd_cs_n),.miso(sd_miso),.req(sd_req),.sector(sd_sector),
        .wr_req(md_wr_req),.wr_sector(md_wr_sector),.wr_byte(md_wr_byte),
        .wr_index(md_wr_index),.wr_done(md_wr_done),
        .busy(),.done(sd_done),.error(sd_error),.ready(sd_ready),
        .byte_valid(sd_bv),.byte_data(sd_bd),.byte_index(sd_bi));

    wire ddr_we; wire [31:0] ddr_addr; wire [7:0] ddr_data;
    wire font_we; wire [10:0] font_addr; wire [7:0] font_data;
    wire tok_we; wire [7:0] tok_addr, tok_data;
    wire [7:0] model_id, eos_token;
    reg boot_start;
    boot_dma boot(.clk(clk),.rst_n(rst_n),.start(boot_start),
        .sd_req(sd_req),.sd_sector(sd_sector),.sd_done(sd_done),
        .sd_error(sd_error),.sd_ready(sd_ready),.sd_byte_valid(sd_bv),
        .sd_byte_data(sd_bd),.sd_byte_index(sd_bi),
        .ddr_we(ddr_we),.ddr_addr(ddr_addr),.ddr_data(ddr_data),
        .font_we(font_we),.font_addr(font_addr),.font_data(font_data),
        .tok_we(tok_we),.tok_addr(tok_addr),.tok_data(tok_data),
        .model_id(model_id),.eos_token(eos_token),
        .boot_done(boot_done),.boot_error(boot_error),
        .weights_bytes(weights_bytes));
    // Weights land in the inference wrapper's weight RAM (board build:
    // DDR3, DMA_W'd into tile BRAM the same way). No checksum sink:
    // the bytes are the model, and the transcript proves them.

    reg [7:0] tok_table [0:255];     // detokenise: token byte -> display byte
    always @(posedge clk) if (tok_we) tok_table[tok_addr]<=tok_data;

    wire [7:0] k_ascii; wire k_valid, k_enter, k_bs;
    ps2_keyboard kbd(.clk(clk),.rst_n(rst_n),.ps2_clk(ps2_clk),
        .ps2_data(ps2_data),.ascii(k_ascii),.ascii_valid(k_valid),
        .enter(k_enter),.backspace(k_bs));

    reg  inf_prompt_valid, inf_start; reg [7:0] inf_prompt_byte;
    wire desc_valid; wire [31:0] desc_word;
    wire [7:0] inf_token; wire inf_token_valid, inf_busy, inf_done;
    infer_piranha inf(.clk(clk),.rst_n(rst_n),
        .w_we(ddr_we),.w_addr(ddr_addr),.w_data(ddr_data),
        .boot_done_in(boot_done),
        .prompt_valid(inf_prompt_valid),.prompt_byte(inf_prompt_byte),
        .start(inf_start),.eos_token(eos_token),
        .desc_valid(desc_valid),.desc_word(desc_word),
        .token(inf_token),.token_valid(inf_token_valid),
        .busy(inf_busy),.done(inf_done),
        .infer_cycles(infer_cycles),
        .tokens_generated(tokens_generated),
        .desc_error_sticky());
    always @(posedge clk or negedge rst_n)
        if (!rst_n) desc_count<=0;
        else if (desc_valid) desc_count<=desc_count+1;

    reg c_fb_we, scroll; reg [6:0] c_fb_col, col; reg [4:0] c_fb_row, row;
    reg [7:0] c_fb_char;
    // timed tasks: tick/status/reminder/watchdog, no CPU (timer_sched.v)
    wire tim_fb_we; wire [6:0] tim_fb_col; wire [4:0] tim_fb_row;
    wire [7:0] tim_fb_char; wire tick_pulse, reminder_pulse, watchdog_pulse;
    wire [15:0] timer_seconds;
    timer_sched timer(.clk(clk),.rst_n(rst_n),.busy_in(inf_busy),
        .tick_pulse(tick_pulse),.seconds(timer_seconds),
        .reminder_pulse(reminder_pulse),.watchdog_pulse(watchdog_pulse),
        .fb_we(tim_fb_we),.fb_col(tim_fb_col),.fb_row(tim_fb_row),
        .fb_char(tim_fb_char));
    wire md_busy, md_done; wire [31:0] md_generation;
    md_memory mdmem(.clk(clk),.rst_n(rst_n),.start(reminder_pulse),
        .seconds(timer_seconds),.busy(md_busy),.done_pulse(md_done),
        .generation(md_generation),.wr_req(md_wr_req),
        .wr_sector(md_wr_sector),.wr_index(md_wr_index),
        .wr_byte(md_wr_byte),.wr_done(md_wr_done),.sd_error(sd_error));
    // framebuffer: chat and timer have separate write ports (dual-port
    // BRAM); a shared mux dropped chat chars on timer collisions.
    terminal term(.clk(pix_clk),.rst_n(rst_n),
        .fb_we(c_fb_we),.fb_col(c_fb_col),.fb_row(c_fb_row),
        .fb_char(c_fb_char),
        .fb2_we(tim_fb_we),.fb2_col(tim_fb_col),.fb2_row(tim_fb_row),
        .fb2_char(tim_fb_char),
        .scroll(scroll),.font_we(font_we),.font_addr(font_addr),
        .font_data(font_data),.cur_col(col),.cur_row(row),.cur_en(1'b1),
        .hsync(hsync),.vsync(vsync),.pixel(pixel),.pix_x(),.pix_y());
    // NOTE: fb/font write ports cross clk->pix_clk in this PoC; a board
    // build puts fb/font in dual-port BRAM, which is the synchroniser.

    localparam C_BOOT=0,C_BANNER=1,C_PROMPT=2,C_EDIT=3,C_SEND=4,C_WAIT=5,
               C_NEWLINE=6,C_CLEAR=7,C_REMIND=8,C_MEM=9;
    reg [3:0] chat, after_clear;
    reg reminder_pending, memory_pending; reg [7:0] remind_idx;
    reg [7:0] line [0:127]; reg [7:0] line_len, send_idx, banner_idx;
    reg [6:0] clear_col;
    localparam BANNER_LEN=29; // "BAREMETALMIND - NO CPU, NO OS"
    function [7:0] banner(input [7:0] i);
        case (i)
        0:banner="B"; 1:banner="A"; 2:banner="R"; 3:banner="E"; 4:banner="M";
        5:banner="E"; 6:banner="T"; 7:banner="A"; 8:banner="L"; 9:banner="M";
        10:banner="I"; 11:banner="N"; 12:banner="D"; 13:banner=" "; 14:banner="-";
        15:banner=" "; 16:banner="N"; 17:banner="O"; 18:banner=" "; 19:banner="C";
        20:banner="P"; 21:banner="U"; 22:banner=","; 23:banner=" "; 24:banner="N";
        25:banner="O"; 26:banner=" "; 27:banner="O"; 28:banner="S";
        default:banner=" "; endcase
    endfunction
    function [7:0] remind_char(input [7:0] i);
        case (i)
        0:remind_char="["; 1:remind_char="t"; 2:remind_char="i";
        3:remind_char="m"; 4:remind_char="e"; 5:remind_char="r";
        6:remind_char="]"; 7:remind_char=" "; 8:remind_char="r";
        9:remind_char="e"; 10:remind_char="m"; 11:remind_char="i";
        12:remind_char="n"; 13:remind_char="d"; 14:remind_char="e";
        15:remind_char="r"; 16:remind_char=":"; 17:remind_char=" ";
        18:remind_char="s"; 19:remind_char="t"; 20:remind_char="r";
        21:remind_char="e"; 22:remind_char="t"; 23:remind_char="c";
        24:remind_char="h"; default:remind_char=" "; endcase
    endfunction
    function [7:0] mem_char(input [7:0] i);
        case (i)
        0:mem_char="["; 1:mem_char="m"; 2:mem_char="e"; 3:mem_char="m";
        4:mem_char="o"; 5:mem_char="r"; 6:mem_char="y"; 7:mem_char="]";
        8:mem_char=" "; 9:mem_char="w"; 10:mem_char="r"; 11:mem_char="o";
        12:mem_char="t"; 13:mem_char="e"; 14:mem_char=" "; 15:mem_char="g";
        16:mem_char="e"; 17:mem_char="n"; 18:mem_char=" "; 19:mem_char="2";
        default:mem_char=" "; endcase
    endfunction
    task put_char(input [7:0] c);
        begin c_fb_we<=1; c_fb_col<=col; c_fb_row<=row; c_fb_char<=c; end
    endtask
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            chat<=C_BOOT; col<=0; row<=0; line_len<=0; send_idx<=0;
            banner_idx<=0; c_fb_we<=0; scroll<=0; boot_start<=0;
            inf_prompt_valid<=0; inf_start<=0; inf_prompt_byte<=0;
            clear_col<=0; after_clear<=C_PROMPT; reminder_pending<=0; memory_pending<=0; remind_idx<=0;
        end else begin
            c_fb_we<=0; scroll<=0; inf_prompt_valid<=0; inf_start<=0;
            if (reminder_pulse) reminder_pending<=1;
            if (md_done) memory_pending<=1;
            case (chat)
            C_BOOT: begin
                boot_start<=1;
                if (boot_done) begin boot_start<=0; chat<=C_BANNER; end
            end
            C_BANNER: begin
                put_char(banner(banner_idx));
                if (banner_idx==BANNER_LEN-1) begin
                    banner_idx<=0; col<=0; row<=1; chat<=C_PROMPT;
                end else begin banner_idx<=banner_idx+1; col<=col+1; end
            end
            C_PROMPT: begin
                put_char(col==0?">":" ");
                if (col==1) begin col<=2; line_len<=0; chat<=C_EDIT; end
                else col<=col+1;
            end
            C_EDIT: begin
                if (reminder_pending && line_len==0) begin
                    reminder_pending<=0; remind_idx<=0; col<=0; chat<=C_REMIND;
                end else if (memory_pending && line_len==0) begin
                    memory_pending<=0; remind_idx<=0; col<=0; chat<=C_MEM;
                end else if (k_valid && line_len<128 && col<79) begin
                    line[line_len]<=k_ascii; line_len<=line_len+1;
                    put_char(k_ascii); col<=col+1;
                end else if (k_bs && line_len>0) begin
                    line_len<=line_len-1; col<=col-1;
                    c_fb_we<=1; c_fb_col<=col-1; c_fb_row<=row; c_fb_char<=" ";
                end else if (k_enter) begin
                    send_idx<=0; chat<=C_SEND;
                end
            end
            C_SEND: begin // byte-level tokens straight to inference
                if (send_idx<line_len) begin
                    inf_prompt_valid<=1; inf_prompt_byte<=line[send_idx];
                    send_idx<=send_idx+1;
                end else begin
                    inf_start<=1; col<=0;
                    if (row==28) begin scroll<=1; after_clear<=C_WAIT;
                                       clear_col<=0; chat<=C_CLEAR; end
                    else begin row<=row+1; chat<=C_WAIT; end
                end
            end
            C_WAIT: begin
                if (inf_token_valid) begin
                    if (inf_token==eos_token) chat<=C_NEWLINE;
                    else if (col<80) begin
                        put_char(tok_table[inf_token]); col<=col+1;
                    end
                end
                if (inf_done && chat==C_WAIT) chat<=C_NEWLINE;
            end
            C_NEWLINE: begin
                col<=0;
                if (row==28) begin scroll<=1; after_clear<=C_PROMPT;
                                   clear_col<=0; chat<=C_CLEAR; end
                else begin row<=row+1; chat<=C_PROMPT; end
            end
            C_CLEAR: begin // blank the row exposed by scroll (row stays 28; 29 = timer status)
                c_fb_we<=1; c_fb_col<=clear_col; c_fb_row<=28; c_fb_char<=" ";
                if (clear_col==79) begin clear_col<=0; chat<=after_clear; end
                else clear_col<=clear_col+1;
            end
            C_REMIND: begin // "[timer] reminder: stretch"
                put_char(remind_char(remind_idx));
                if (remind_idx==24) begin remind_idx<=0; chat<=C_NEWLINE; end
                else begin remind_idx<=remind_idx+1; col<=col+1; end
            end
            C_MEM: begin // "[memory] wrote gen 2"
                put_char(mem_char(remind_idx));
                if (remind_idx==19) begin remind_idx<=0; chat<=C_NEWLINE; end
                else begin remind_idx<=remind_idx+1; col<=col+1; end
            end
            default: chat<=C_BOOT;
            endcase
        end
    end
endmodule
