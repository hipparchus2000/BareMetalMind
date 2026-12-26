// md_memory.v -- self-organised .md memory, no CPU. Fixed sector map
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
    localparam CONTENT_LEN=192, LOG_LEN=35;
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
        if (i>=28 && i<32)
            content_char = digit(s, (i==28)?1000:(i==29)?100:(i==30)?10:1);
        else case (i)
        0: content_char=8'h23;
        1: content_char=8'h20;
        2: content_char=8'h42;
        3: content_char=8'h61;
        4: content_char=8'h72;
        5: content_char=8'h65;
        6: content_char=8'h4d;
        7: content_char=8'h65;
        8: content_char=8'h74;
        9: content_char=8'h61;
        10: content_char=8'h6c;
        11: content_char=8'h4d;
        12: content_char=8'h69;
        13: content_char=8'h6e;
        14: content_char=8'h64;
        15: content_char=8'h20;
        16: content_char=8'h6d;
        17: content_char=8'h65;
        18: content_char=8'h6d;
        19: content_char=8'h6f;
        20: content_char=8'h72;
        21: content_char=8'h79;
        22: content_char=8'h0a;
        23: content_char=8'h0a;
        24: content_char=8'h2d;
        25: content_char=8'h20;
        26: content_char=8'h54;
        27: content_char=8'h2b;
        32: content_char=8'h73;
        33: content_char=8'h20;
        34: content_char=8'h66;
        35: content_char=8'h69;
        36: content_char=8'h72;
        37: content_char=8'h73;
        38: content_char=8'h74;
        39: content_char=8'h20;
        40: content_char=8'h73;
        41: content_char=8'h65;
        42: content_char=8'h73;
        43: content_char=8'h73;
        44: content_char=8'h69;
        45: content_char=8'h6f;
        46: content_char=8'h6e;
        47: content_char=8'h3a;
        48: content_char=8'h20;
        49: content_char=8'h68;
        50: content_char=8'h65;
        51: content_char=8'h6c;
        52: content_char=8'h6c;
        53: content_char=8'h6f;
        54: content_char=8'h20;
        55: content_char=8'h2f;
        56: content_char=8'h20;
        57: content_char=8'h63;
        58: content_char=8'h61;
        59: content_char=8'h70;
        60: content_char=8'h69;
        61: content_char=8'h74;
        62: content_char=8'h61;
        63: content_char=8'h6c;
        64: content_char=8'h20;
        65: content_char=8'h6f;
        66: content_char=8'h66;
        67: content_char=8'h20;
        68: content_char=8'h77;
        69: content_char=8'h61;
        70: content_char=8'h6c;
        71: content_char=8'h65;
        72: content_char=8'h73;
        73: content_char=8'h20;
        74: content_char=8'h2f;
        75: content_char=8'h20;
        76: content_char=8'h63;
        77: content_char=8'h6f;
        78: content_char=8'h75;
        79: content_char=8'h6e;
        80: content_char=8'h74;
        81: content_char=8'h20;
        82: content_char=8'h74;
        83: content_char=8'h6f;
        84: content_char=8'h20;
        85: content_char=8'h74;
        86: content_char=8'h68;
        87: content_char=8'h72;
        88: content_char=8'h65;
        89: content_char=8'h65;
        90: content_char=8'h20;
        91: content_char=8'h2f;
        92: content_char=8'h20;
        93: content_char=8'h77;
        94: content_char=8'h68;
        95: content_char=8'h61;
        96: content_char=8'h74;
        97: content_char=8'h20;
        98: content_char=8'h61;
        99: content_char=8'h72;
        100: content_char=8'h65;
        101: content_char=8'h20;
        102: content_char=8'h79;
        103: content_char=8'h6f;
        104: content_char=8'h75;
        105: content_char=8'h0a;
        106: content_char=8'h2d;
        107: content_char=8'h20;
        108: content_char=8'h72;
        109: content_char=8'h65;
        110: content_char=8'h6d;
        111: content_char=8'h69;
        112: content_char=8'h6e;
        113: content_char=8'h64;
        114: content_char=8'h65;
        115: content_char=8'h72;
        116: content_char=8'h3a;
        117: content_char=8'h20;
        118: content_char=8'h73;
        119: content_char=8'h74;
        120: content_char=8'h72;
        121: content_char=8'h65;
        122: content_char=8'h74;
        123: content_char=8'h63;
        124: content_char=8'h68;
        125: content_char=8'h0a;
        126: content_char=8'h2d;
        127: content_char=8'h20;
        128: content_char=8'h62;
        129: content_char=8'h6f;
        130: content_char=8'h61;
        131: content_char=8'h72;
        132: content_char=8'h64;
        133: content_char=8'h3a;
        134: content_char=8'h20;
        135: content_char=8'h6e;
        136: content_char=8'h6f;
        137: content_char=8'h20;
        138: content_char=8'h43;
        139: content_char=8'h50;
        140: content_char=8'h55;
        141: content_char=8'h2c;
        142: content_char=8'h20;
        143: content_char=8'h6e;
        144: content_char=8'h6f;
        145: content_char=8'h20;
        146: content_char=8'h4f;
        147: content_char=8'h53;
        148: content_char=8'h3b;
        149: content_char=8'h20;
        150: content_char=8'h74;
        151: content_char=8'h69;
        152: content_char=8'h6e;
        153: content_char=8'h79;
        154: content_char=8'h20;
        155: content_char=8'h6d;
        156: content_char=8'h6f;
        157: content_char=8'h64;
        158: content_char=8'h65;
        159: content_char=8'h6c;
        160: content_char=8'h20;
        161: content_char=8'h6f;
        162: content_char=8'h6e;
        163: content_char=8'h20;
        164: content_char=8'h50;
        165: content_char=8'h69;
        166: content_char=8'h72;
        167: content_char=8'h61;
        168: content_char=8'h6e;
        169: content_char=8'h68;
        170: content_char=8'h61;
        171: content_char=8'h20;
        172: content_char=8'h74;
        173: content_char=8'h69;
        174: content_char=8'h6c;
        175: content_char=8'h65;
        176: content_char=8'h73;
        177: content_char=8'h20;
        178: content_char=8'h69;
        179: content_char=8'h6e;
        180: content_char=8'h20;
        181: content_char=8'h73;
        182: content_char=8'h69;
        183: content_char=8'h6d;
        184: content_char=8'h75;
        185: content_char=8'h6c;
        186: content_char=8'h61;
        187: content_char=8'h74;
        188: content_char=8'h69;
        189: content_char=8'h6f;
        190: content_char=8'h6e;
        191: content_char=8'h0a;
        default: content_char=8'h00; endcase
        end
    endfunction
    reg [15:0] content_sum;
    integer k;
    always @* begin
        content_sum=0;
        for (k=0;k<CONTENT_LEN;k=k+1)
            content_sum=content_sum+{8'b0,content_char(k[8:0],stamp)};
    end
    function [7:0] log_char(input [8:0] i, input [15:0] s, input [15:0] sum);
        begin
        if (i>=11 && i<15)
            log_char = digit(s, (i==11)?1000:(i==12)?100:(i==13)?10:1);
        else if (i>=30 && i<34)
            log_char = hexdigit(sum, (33-i)*4);
        else case (i)
        0: log_char=8'h67;
        1: log_char=8'h65;
        2: log_char=8'h6e;
        3: log_char=8'h3d;
        4: log_char=8'h32;
        5: log_char=8'h20;
        6: log_char=8'h74;
        7: log_char=8'h69;
        8: log_char=8'h63;
        9: log_char=8'h6b;
        10: log_char=8'h3d;
        15: log_char=8'h20;
        16: log_char=8'h62;
        17: log_char=8'h79;
        18: log_char=8'h74;
        19: log_char=8'h65;
        20: log_char=8'h73;
        21: log_char=8'h3d;
        22: log_char=8'h31;
        23: log_char=8'h39;
        24: log_char=8'h32;
        25: log_char=8'h20;
        26: log_char=8'h73;
        27: log_char=8'h75;
        28: log_char=8'h6d;
        29: log_char=8'h3d;
        34: log_char=8'h0a;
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
