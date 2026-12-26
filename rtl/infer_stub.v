// infer_stub.v -- formerly the echo stub; the stub is gone (26 Dec
// 2026). Inference now runs a real tiny model on actual Piranha
// cluster/tile RTL (infer_piranha.v). This file keeps only the
// sampler: argmax over a streamed logit vector, with an LFSR that,
// when temp_en, occasionally swaps in the runner-up (toy temperature;
// real top-k/softmax sampling is a sorter + exp LUT, see README).
`timescale 1ns/1ps
module sampler (
    input  wire clk, rst_n, temp_en,
    input  wire logit_valid, logit_last,
    input  wire [7:0] logit_token,
    input  wire signed [15:0] logit_val,
    output reg  [7:0] token, output reg token_valid
);
    reg signed [15:0] best, second;
    reg [7:0] best_tok, second_tok;
    reg [15:0] lfsr;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            best<=-32768; second<=-32768; best_tok<=0; second_tok<=0;
            lfsr<=16'hACE1; token<=0; token_valid<=0;
        end else begin
            token_valid<=0;
            lfsr<={lfsr[14:0], lfsr[15]^lfsr[13]^lfsr[12]^lfsr[10]};
            if (logit_valid) begin
                if (logit_val>best) begin
                    second<=best; second_tok<=best_tok;
                    best<=logit_val; best_tok<=logit_token;
                end else if (logit_val>second) begin
                    second<=logit_val; second_tok<=logit_token;
                end
                if (logit_last) begin
                    token <= (temp_en && lfsr[3:0]==4'h0) ? second_tok
                             : (logit_val>best ? logit_token : best_tok);
                    token_valid<=1;
                    best<=-32768; second<=-32768;
                end
            end
        end
    end
endmodule

