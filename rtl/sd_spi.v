// sd_spi.v -- SD card in SPI mode, fixed FSM. No CPU. CMD17 reads,
// CMD24 single-sector writes (byte source via wr_index/wr_byte).
// Init script: 80 idle clocks, CMD0 (idle), CMD8 (voltage), ACMD41 loop
// (CMD55+CMD41) until ready, CMD58 (OCR, CCS bit -> block addressing).
// Then CMD17 single-sector reads on request: req + sector -> 512 byte
// stream (byte_valid/byte_data), done pulse. CRCs: CMD0 0x95, CMD8 0x87,
// others 0xFF (SPI mode CRC off by default). Response/data tokens polled
// with timeouts; error flag sticks until reset.
`timescale 1ns/1ps
module sd_spi #(parameter CLK_DIV = 4) (
    input  wire        clk, rst_n,
    output reg         sclk, mosi, cs_n,
    input  wire        miso,
    input  wire        req,
    input  wire [31:0] sector,
    input  wire        wr_req,
    input  wire [31:0] wr_sector,
    input  wire [7:0]  wr_byte,
    output reg  [8:0]  wr_index,
    output reg         wr_done,
    output reg         busy, done, error, ready,
    output reg         byte_valid,
    output reg  [7:0]  byte_data,
    output reg  [8:0]  byte_index
);
    // SPI byte engine: shift 8 bits, MSB first, sample MISO on rising edge.
    reg [7:0]  tx_byte, rx_byte;
    reg        spi_start, spi_done;
    reg [3:0]  bit_cnt;
    reg [15:0] div_cnt;
    reg        phase;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sclk<=0; mosi<=1; spi_done<=0; bit_cnt<=0; div_cnt<=0; phase<=0; rx_byte<=0;
        end else begin
            spi_done <= 0;
            if (spi_start && bit_cnt==0 && !phase) begin
                bit_cnt<=8; div_cnt<=0; phase<=1; mosi<=tx_byte[7];
            end else if (phase) begin
                if (div_cnt == CLK_DIV-1) begin
                    div_cnt<=0; sclk<=~sclk;
                    if (!sclk) begin               // rising edge: sample
                        rx_byte <= {rx_byte[6:0], miso};
                    end else begin                 // falling edge: next bit
                        bit_cnt <= bit_cnt-1;
                        if (bit_cnt==1) begin phase<=0; spi_done<=1; mosi<=1; end
                        else mosi <= tx_byte[bit_cnt-2];
                    end
                end else div_cnt<=div_cnt+1;
            end
        end
    end

    localparam S_IDLE=0,S_PWR=1,S_CMD=2,S_R1=3,S_R7=4,S_OCR=5,S_ACMD=6,
               S_WAITTOK=7,S_DATA=8,S_CRC=9,S_DONE=10,S_ERR=11,S_WDATA=12,S_WRESP=13,S_WBUSY=14;
    reg [3:0]  state, after_cmd;
    reg [5:0]  cmd_idx;
    reg [31:0] cmd_arg;
    reg [7:0]  cmd_crc, r1;
    reg [2:0]  cmd_byte, extra_cnt;
    reg [15:0] timeout;
    reg [9:0]  data_cnt;
    reg        ccs;
    reg [31:0] cur_sector;
    reg [7:0]  idle_clocks;

    task send_cmd(input [5:0] c, input [31:0] a, input [7:0] crc, input [3:0] nxt);
        begin cmd_idx<=c; cmd_arg<=a; cmd_crc<=crc; cmd_byte<=0;
              after_cmd<=nxt; state<=S_CMD; cs_n<=0; end
    endtask

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state<=S_PWR; cs_n<=1; busy<=1; done<=0; error<=0; ready<=0;
            byte_valid<=0; byte_data<=0; byte_index<=0; idle_clocks<=0;
            wr_index<=0; wr_done<=0;
            spi_start<=0; tx_byte<=8'hFF; ccs<=0; timeout<=0;
        end else begin
            done<=0; wr_done<=0; byte_valid<=0; spi_start<=0;
            case (state)
            S_PWR: begin // 80+ clocks, CS high, MOSI high
                cs_n<=1; tx_byte<=8'hFF;
                if (!phase && !spi_start) begin
                    if (idle_clocks==10) send_cmd(0,0,8'h95,S_R1);
                    else begin spi_start<=1; idle_clocks<=idle_clocks+1; end
                end
            end
            S_CMD: if (!phase && !spi_start) begin
                case (cmd_byte)
                    0: tx_byte<={2'b01,cmd_idx};
                    1: tx_byte<=cmd_arg[31:24];
                    2: tx_byte<=cmd_arg[23:16];
                    3: tx_byte<=cmd_arg[15:8];
                    4: tx_byte<=cmd_arg[7:0];
                    5: tx_byte<=cmd_crc;
                    default: tx_byte<=8'hFF;
                endcase
                spi_start<=1;
                if (cmd_byte==5) begin cmd_byte<=0; timeout<=0; state<=after_cmd; end // 6-byte frame; response polled in after_cmd
                else cmd_byte<=cmd_byte+1;
            end
            S_R1: if (!phase && !spi_start) begin
                if (timeout>0 && rx_byte!=8'hFF) begin
                    r1<=rx_byte;
                    if (cmd_idx==0)      send_cmd(8,32'h000001AA,8'h87,S_R7);
                    else if (cmd_idx==55) send_cmd(41,32'h40000000,8'hFF,S_ACMD);
                    else if (cmd_idx==58) begin extra_cnt<=4; state<=S_OCR; end
                    else if (cmd_idx==17) begin timeout<=0; state<=S_WAITTOK; end
                    else if (cmd_idx==24) begin data_cnt<=0; state<=S_WDATA; end
                    else state<=S_ERR;
                end else if (timeout>200) state<=S_ERR;
                else begin tx_byte<=8'hFF; spi_start<=1; timeout<=timeout+1; end
            end
            S_R7: if (!phase && !spi_start) begin // CMD8: R1 then 4 bytes
                if (timeout==0) begin
                    if (rx_byte==8'hFF) begin tx_byte<=8'hFF; spi_start<=1; end
                    else begin r1<=rx_byte; extra_cnt<=4; timeout<=1; end
                end else if (extra_cnt>0) begin
                    tx_byte<=8'hFF; spi_start<=1; extra_cnt<=extra_cnt-1;
                end else send_cmd(55,0,8'hFF,S_R1);
            end
            S_ACMD: if (!phase && !spi_start) begin
                if (timeout>0 && rx_byte!=8'hFF) begin
                    if (rx_byte==8'h00) send_cmd(58,0,8'hFF,S_R1);
                    else send_cmd(55,0,8'hFF,S_R1);   // still initialising
                end else if (timeout>2000) state<=S_ERR;
                else begin tx_byte<=8'hFF; spi_start<=1; timeout<=timeout+1; end
            end
            S_OCR: if (!phase && !spi_start) begin
                if (extra_cnt==3) ccs<=rx_byte[6];    // OCR byte 0 just received (R1 was extra_cnt==4)
                if (extra_cnt==0) begin ready<=1; busy<=0; cs_n<=1; state<=S_IDLE; end
                else begin tx_byte<=8'hFF; spi_start<=1; extra_cnt<=extra_cnt-1; end
            end
            S_IDLE: begin
                busy<=0; cs_n<=1;
                if (wr_req) begin
                    busy<=1; cur_sector<=wr_sector;
                    send_cmd(24, ccs?wr_sector:(wr_sector<<9), 8'hFF, S_R1);
                end else if (req) begin
                    busy<=1; cur_sector<=sector;
                    send_cmd(17, ccs?sector:(sector<<9), 8'hFF, S_R1);
                end
            end
            S_WDATA: if (!phase && !spi_start) begin
                // byte 0 = FE token, 1..512 = data, 513..514 = CRC FF
                if (data_cnt==0) begin tx_byte<=8'hFE; wr_index<=0; end
                else if (data_cnt<=512) begin
                    tx_byte<=wr_byte;              // byte for wr_index presented last cycle
                    wr_index<=data_cnt[8:0];       // present next index
                end else tx_byte<=8'hFF;
                spi_start<=1;
                if (data_cnt==514) begin timeout<=0; state<=S_WRESP; end
                else data_cnt<=data_cnt+1;
            end
            S_WRESP: if (!phase && !spi_start) begin
                if (timeout>0 && (rx_byte&8'h1F)==8'h05) begin
                    timeout<=0; state<=S_WBUSY;
                end else if (timeout>200) state<=S_ERR;
                else begin tx_byte<=8'hFF; spi_start<=1; timeout<=timeout+1; end
            end
            S_WBUSY: if (!phase && !spi_start) begin
                if (timeout>0 && rx_byte==8'hFF) begin
                    cs_n<=1; busy<=0; wr_done<=1; state<=S_IDLE;
                end else if (timeout>2000) state<=S_ERR;
                else begin tx_byte<=8'hFF; spi_start<=1; timeout<=timeout+1; end
            end
            S_WAITTOK: if (!phase && !spi_start) begin
                if (timeout>0 && rx_byte==8'hFE) begin
                    data_cnt<=0; state<=S_DATA;
                end else if (timeout>2000) state<=S_ERR;
                else begin tx_byte<=8'hFF; spi_start<=1; timeout<=timeout+1; end
            end
            S_DATA: if (!phase && !spi_start) begin
                if (data_cnt>0) begin
                    byte_valid<=1; byte_data<=rx_byte; byte_index<=data_cnt[8:0]-1;
                end
                if (data_cnt==512) begin extra_cnt<=2; state<=S_CRC; end
                else begin tx_byte<=8'hFF; spi_start<=1; data_cnt<=data_cnt+1; end
            end
            S_CRC: if (!phase && !spi_start) begin
                tx_byte<=8'hFF; spi_start<=1;
                if (extra_cnt==1) state<=S_DONE;
                extra_cnt<=extra_cnt-1;
            end
            S_DONE: begin cs_n<=1; busy<=0; done<=1; state<=S_IDLE; end
            S_ERR:  begin cs_n<=1; busy<=0; error<=1; state<=S_IDLE; end
            default: state<=S_ERR;
            endcase
        end
    end
endmodule
