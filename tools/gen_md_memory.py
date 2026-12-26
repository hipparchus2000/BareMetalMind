#!/usr/bin/env python3
"""Generate rtl/md_memory.v ROM template (run once; output committed)."""
tpl = ("# BareMetalMind memory\n\n"
       "- T+0000s first session: hello / capital of wales / count to three / what are you\n"
       "- reminder: stretch\n"
       "- board: no CPU, no OS; tiny model on Piranha tiles in simulation\n")
L = len(tpl); tickpos = tpl.index("T+0000s") + 2
cases = "\n".join(f"        {i}: content_char=8'h{ord(c):02x};"
                  for i, c in enumerate(tpl)
                  if not (tickpos <= i < tickpos + 4))
logtpl = f"gen=2 tick=0000 bytes={L} sum=0000\n"
assert logtpl[11:15] == "0000" and logtpl[30:34] == "0000", logtpl
logcases = "\n".join(
    f"        {i}: log_char=8'h{ord(c):02x};"
    for i, c in enumerate(logtpl)
    if i not in range(11, 15) and i not in range(30, 34))
src = f'''// md_memory.v -- self-organised .md memory, no CPU. Fixed sector map
// (see README): memory region A sectors 16..23, region B 24..31,
// append log 32..39. Each region: header sector "MDM1" + generation
// + length + checksum, then .md bytes. A write goes to the inactive
// generation (here B, gen 2; A holds gen 1 from the card image), then
// one line is appended to the log sector. The .md text is a ROM
// template with the tick count stamped in; a real model would supply
// the bytes through the same byte port. Simulation writes the first
// entry on the reminder tick.
`timescale 1ns/1ps
module md_memory (
    input  wire        clk, rst_n,
    input  wire        start,
    input  wire [15:0] seconds,
    output reg         busy, done_pulse,
    output reg  [31:0] generation,
    output reg         wr_req,
    output reg  [31:0] wr_sector,
    input  wire [8:0]  wr_index,
    output reg  [7:0]  wr_byte,
    input  wire        wr_done,
    input  wire        sd_error
);
    localparam MEM_B_HDR=24, MEM_B_DATA=25, LOG_SECTOR=32;
    localparam CONTENT_LEN={L}, LOG_LEN={len(logtpl)};
    reg [15:0] stamp;
    reg [1:0]  phase;
    reg        issued;
    function [7:0] digit(input [15:0] v, input [15:0] place);
        digit = 8'h30 + ((v / place) % 10);
    endfunction
    function [7:0] hexdigit(input [15:0] v, input integer sh);
        reg [3:0] n;
        begin n = (v >> sh) & 4'hF;
              hexdigit = (n<10) ? (8'h30+n) : (8'h61+n-10); end
    endfunction
    function [7:0] content_char(input [8:0] i, input [15:0] s);
        begin
        if (i>={tickpos} && i<{tickpos+4})
            content_char = digit(s, (i=={tickpos})?1000:(i=={tickpos+1})?100:(i=={tickpos+2})?10:1);
        else case (i)
{cases}
        default: content_char=8'h00; endcase
        end
    endfunction
    reg [15:0] content_sum;
    integer k;
    always @* begin
        content_sum=0;
        for (k=0;k<CONTENT_LEN;k=k+1)
            content_sum=content_sum+{{8'b0,content_char(k[8:0],stamp)}};
    end
    function [7:0] log_char(input [8:0] i, input [15:0] s, input [15:0] sum);
        begin
        if (i>=11 && i<15)
            log_char = digit(s, (i==11)?1000:(i==12)?100:(i==13)?10:1);
        else if (i>=30 && i<34)
            log_char = hexdigit(sum, (33-i)*4);
        else case (i)
{logcases}
        default: log_char=8'h00; endcase
        end
    endfunction
    always @* begin
        case (phase)
        0: case (wr_index)
            0: wr_byte="M"; 1: wr_byte="D"; 2: wr_byte="M"; 3: wr_byte="1";
            4: wr_byte=generation[7:0]; 5: wr_byte=generation[15:8];
            6: wr_byte=0; 7: wr_byte=0;
            8: wr_byte=CONTENT_LEN[7:0]; 9: wr_byte=CONTENT_LEN[15:8];
            10: wr_byte=0; 11: wr_byte=0;
            12: wr_byte=content_sum[7:0]; 13: wr_byte=content_sum[15:8];
            default: wr_byte=0; endcase
        1: wr_byte = (wr_index<CONTENT_LEN) ? content_char(wr_index,stamp) : 8'h00;
        2: wr_byte = (wr_index<LOG_LEN) ? log_char(wr_index,stamp,content_sum) : 8'h00;
        default: wr_byte=0; endcase
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy<=0; done_pulse<=0; generation<=2; stamp<=0;
            phase<=0; issued<=0; wr_req<=0; wr_sector<=0;
        end else begin
            wr_req<=0; done_pulse<=0;
            if (start && !busy) begin
                busy<=1; stamp<=seconds; phase<=0; issued<=0;
            end else if (busy) begin
                if (sd_error) begin busy<=0; end
                else if (!issued) begin
                    wr_sector <= (phase==0) ? MEM_B_HDR :
                                 (phase==1) ? MEM_B_DATA : LOG_SECTOR;
                    wr_req<=1; issued<=1;
                end else if (wr_done) begin
                    issued<=0;
                    if (phase==2) begin
                        busy<=0; done_pulse<=1; generation<=generation+1;
                    end else phase<=phase+1;
                end
            end
        end
    end
endmodule
'''
open('rtl/md_memory.v', 'w').write(src)
print('md_memory.v', len(src.splitlines()), 'lines content', L)
