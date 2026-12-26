// tb_chat.v -- multi-turn chatbot session in simulation: SD model serves
// poc_sd.img.hex, PS/2 model types four prompts, tiny model on Piranha cluster/tile RTL replies,
// VGA frame period counted. Run: make_sd_image.py poc_sd.img, then
// iverilog -o tb_poc tb/tb_poc.v rtl/*.v && vvp tb_poc
`timescale 1ns/1ps
module tb_chat;
    reg clk=0, pix_clk=0, rst_n=0;
    always #5 clk=~clk; initial begin #2; forever #5 pix_clk=~pix_clk; end // pix=clk rate in sim: frame still 420000 pix clocks, wall time 4x less
    wire sd_sclk, sd_mosi, sd_cs_n; reg sd_miso=1;
    reg ps2_clk=1, ps2_data=1;
    wire hsync, vsync, pixel, boot_done, boot_error;
    wire [31:0] desc_count, weights_bytes, infer_cycles, tokens_generated;
    poc_top dut(.clk(clk),.rst_n(rst_n),.pix_clk(pix_clk),
        .sd_sclk(sd_sclk),.sd_mosi(sd_mosi),.sd_cs_n(sd_cs_n),.sd_miso(sd_miso),
        .ps2_clk(ps2_clk),.ps2_data(ps2_data),.hsync(hsync),.vsync(vsync),
        .pixel(pixel),.boot_done(boot_done),.boot_error(boot_error),
        .desc_count(desc_count),.weights_bytes(weights_bytes),
        .infer_cycles(infer_cycles),.tokens_generated(tokens_generated));

    // accelerated time in sim: tick = 2 ms, reminder at tick 4 (8 ms)
    defparam dut.timer.TICK_CYCLES = 200000;
    defparam dut.timer.REMIND_TICK = 4;
    // watchdog/reminder unit check: fast timer, busy held high
    wire wd_tick, wd_rem, wd_wd, wd_fb_we; wire [15:0] wd_sec;
    timer_sched #(.TICK_CYCLES(100),.REMIND_TICK(5),.WATCH_TICKS(3)) wd(
        .clk(clk),.rst_n(rst_n),.busy_in(1'b1),.tick_pulse(wd_tick),
        .seconds(wd_sec),.reminder_pulse(wd_rem),.watchdog_pulse(wd_wd),
        .fb_we(wd_fb_we),.fb_col(),.fb_row(),.fb_char());
    reg wd_rem_seen=0, wd_wd_seen=0;
    always @(posedge clk) begin
        if (wd_rem) wd_rem_seen<=1;
        if (wd_wd) wd_wd_seen<=1;
    end
    // ---- SD card SPI slave model -------------------------------------
    reg [7:0] img [0:32767];
    initial $readmemh("poc_sd.img.hex", img);
    reg [7:0] rx_shift; reg [3:0] rx_bits;
    reg [47:0] cmd_frame; reg [2:0] cmd_bytes;
    reg [7:0] resp [0:600]; integer resp_len, resp_idx;
    reg [7:0] tx_shift; reg [3:0] tx_bits;
    integer i; reg [31:0] arg; reg wr_mode=0; integer wr_cnt=0; reg [31:0] wr_arg=0;
    initial begin rx_bits=0; cmd_bytes=0; resp_len=0; resp_idx=0; tx_bits=0; end
    always @(posedge sd_sclk) if (!sd_cs_n) begin
        rx_shift<={rx_shift[6:0],sd_mosi};
        if (rx_bits==7) begin
            rx_bits<=0;
            if (resp_len==0 && wr_mode) begin
                // CMD24 data phase: FE token, 512 data, 2 CRC
                if (wr_cnt>=1 && wr_cnt<=512)
                    img[wr_arg*512+wr_cnt-1]={rx_shift[6:0],sd_mosi};
                if (wr_cnt==514) begin
                    wr_mode=0; wr_cnt=0;
                    resp[0]=8'hE5; resp[1]=8'h00; resp[2]=8'hFF; resp_len=3;
                    resp_idx=0; tx_bits=0;
                end else wr_cnt=wr_cnt+1;
            end else if (resp_len==0 && !(cmd_bytes==0 && {rx_shift[6:0],sd_mosi}==8'hFF)) begin // ignore FF poll/idle bytes between commands
                cmd_frame<={cmd_frame[39:0],rx_shift[6:0],sd_mosi};
                if (cmd_bytes==5) begin
                    cmd_bytes<=0;
                    arg={cmd_frame[31:0],rx_shift[6:0],sd_mosi} >> 8;
                    case ({cmd_frame[39:32]} & 8'h3F)
                    0: begin resp[0]=8'h01; resp_len=1; end
                    8: begin resp[0]=8'h01; resp[1]=0; resp[2]=0;
                             resp[3]=8'h01; resp[4]=8'hAA; resp_len=5; end
                    55: begin resp[0]=8'h01; resp_len=1; end
                    41: begin resp[0]=8'h00; resp_len=1; end
                    58: begin resp[0]=8'h00; resp[1]=8'h40; resp[2]=0;
                              resp[3]=0; resp[4]=0; resp_len=5; end
                    17: begin resp[0]=8'h00; resp[1]=8'hFE;
                              for (i=0;i<512;i=i+1)
                                  resp[2+i]=img[arg*512+i];
                              resp[514]=8'hFF; resp[515]=8'hFF; resp_len=516; end
                    24: begin resp[0]=8'h00; resp_len=1;
                              wr_mode=1; wr_cnt=-1; wr_arg=arg; end // wr_cnt=-1: R1 poll byte counted first
                    default: begin resp[0]=8'h05; resp_len=1; end
                    endcase
                    resp_idx=0; tx_bits=0;
                end else cmd_bytes<=cmd_bytes+1;
            end
        end else rx_bits<=rx_bits+1;
    end
    always @(negedge sd_sclk) begin
        if (sd_cs_n) sd_miso<=1;
        else if (resp_len>0) begin
            if (tx_bits==0) begin tx_shift=resp[resp_idx]; sd_miso<=tx_shift[7]; tx_bits<=1; end
            else begin
                sd_miso<=tx_shift[7-tx_bits];
                if (tx_bits==7) begin
                    tx_bits<=0; resp_idx=resp_idx+1;
                    if (resp_idx>=resp_len) begin resp_len=0; resp_idx=0; end
                end else tx_bits<=tx_bits+1;
            end
        end else sd_miso<=1;
    end

    // ---- PS/2 model ---------------------------------------------------
    task ps2_send(input [7:0] code);
        integer b; reg [10:0] f;
        begin
            f[0]=0; f[8:1]=code; f[9]=~(^code); f[10]=1;
            for (b=0;b<11;b=b+1) begin
                ps2_data=f[b]; #200 ps2_clk=0; #200 ps2_clk=1; #200;
            end
            #2000;
        end
    endtask
    task check_row(input integer row, input [8*32-1:0] expect, input integer len);
        integer c; reg [7:0] got;
        begin
            for (c=0;c<len;c=c+1) begin
                got=dut.term.fb[row*80+c];
                if (got!==expect[8*(len-1-c)+:8]) begin
                    $display("FAIL row %0d col %0d got %c expect %c",
                             row,c,got,expect[8*(len-1-c)+:8]);
                    $finish;
                end
            end
        end
    endtask

    function [7:0] scancode(input [7:0] c);
        case (c)
        "a":scancode=8'h1C; "b":scancode=8'h32; "c":scancode=8'h21;
        "d":scancode=8'h23; "e":scancode=8'h24; "f":scancode=8'h2B;
        "g":scancode=8'h34; "h":scancode=8'h33; "i":scancode=8'h43;
        "j":scancode=8'h3B; "k":scancode=8'h42; "l":scancode=8'h4B;
        "m":scancode=8'h3A; "n":scancode=8'h31; "o":scancode=8'h44;
        "p":scancode=8'h4D; "q":scancode=8'h15; "r":scancode=8'h2D;
        "s":scancode=8'h1B; "t":scancode=8'h2C; "u":scancode=8'h3C;
        "v":scancode=8'h2A; "w":scancode=8'h1D; "x":scancode=8'h22;
        "y":scancode=8'h35; "z":scancode=8'h1A; " ":scancode=8'h29;
        default:scancode=8'h29; endcase
    endfunction
    task type_key(input [7:0] code);
        begin ps2_send(code); ps2_send(8'hF0); ps2_send(code); end
    endtask
    task type_str(input [8*32-1:0] s, input integer len);
        integer k;
        begin
            for (k=0;k<len;k=k+1) type_key(scancode(s[8*(len-1-k)+:8]));
            type_key(8'h5A); // enter
            wait (dut.chat==3 && dut.line_len==0); #20000; // level wait: inf_done pulse can pass during enter break-code
        end
    endtask
    task dump_transcript;
        integer r, c, last, fd; reg [7:0] ch;
        begin
            fd=$fopen("transcript.txt","w");
            for (r=0;r<30;r=r+1) if (r<12 || r==29) begin
                last=-1;
                for (c=0;c<80;c=c+1)
                    if (dut.term.fb[r*80+c]!=8'h20) last=c;
                if (last>=0) begin
                    for (c=0;c<=last;c=c+1) begin
                        ch=dut.term.fb[r*80+c];
                        $write("%c",ch); $fwrite(fd,"%c",ch);
                    end
                    $write("\n"); $fwrite(fd,"\n");
                end
            end
            $fclose(fd);
        end
    endtask
    integer frame_cycles; reg counting;
    initial begin
        #100 rst_n=1;
        wait (boot_done || boot_error);
        if (boot_error) begin $display("FAIL boot_error"); $finish; end
        $display("boot done, weights_bytes=%0d", weights_bytes);
        if (weights_bytes!==4608) begin $display("FAIL weights"); $finish; end
        #5000;
        $dumpfile("tb_chat.vcd"); $dumpvars(1,tb_chat);
        type_str("hello",5);
        type_str("capital of wales",16);
        type_str("count to three",14);
        type_str("what are you",12);
        check_row(0,"BAREMETALMIND - NO CPU, NO OS",29);
        check_row(1,"> hello",7);
        check_row(2,"hello jeff.",11);
        check_row(3,"> capital of wales",18);
        check_row(4,"cardiff.",8);
        check_row(5,"> count to three",16);
        check_row(6,"one two three.",14);
        check_row(7,"> what are you",14);
        check_row(8,"i am baremetalmind a tiny model.",32);
        // timed tasks + .md memory: reminder at tick 4 triggers the
        // memory write (gen 2 to region B + append log), printed when done
        wait (dut.md_generation==3);
        wait (dut.term.fb[10*80]=="["); #20000;
        check_row(9,"[timer] reminder: stretch",25);
        check_row(10,"[memory] wrote gen 2",20);
        check_row(29,"T+0004s",7);
        // dump .md memory region B + log from the SD model image
        begin : dump_md
            integer fd, k, len, sum, calc;
            len = img[24*512+8] + (img[24*512+9]<<8);
            sum = img[24*512+12] + (img[24*512+13]<<8);
            calc = 0;
            fd = $fopen("memory.md","w");
            $display("--- memory.md (region B gen %0d, %0d bytes, sum %h) ---",
                     img[24*512+4], len, sum);
            for (k=0;k<len;k=k+1) begin
                $write("%c", img[25*512+k]);
                $fwrite(fd,"%c", img[25*512+k]);
                calc = calc + img[25*512+k];
            end
            $fclose(fd);
            $display("--- append log ---");
            for (k=0;k<35;k=k+1) $write("%c", img[32*512+k]);
            if (img[24*512+0]!="M" || img[24*512+4]!=2 || len!=192 ||
                (calc&16'hFFFF)!=sum) begin
                $display("FAIL memory header/len/sum calc=%h",calc);
                $finish;
            end
            $display("memory OK: gen2 header, len, checksum verified");
        end
        if (!wd_rem_seen || !wd_wd_seen) begin
            $display("FAIL timer unit rem=%b wd=%b",wd_rem_seen,wd_wd_seen);
            $finish;
        end
        $display("timer OK: reminder + status T+0004s + watchdog unit");
        $display("--- transcript (framebuffer) ---");
        dump_transcript;
        $display("--- transcript done ---");
        $display("framebuffer OK, descriptors=%0d", desc_count);
        $display("inference: tokens=%0d cycles=%0d cycles/token=%0d",
                 tokens_generated, infer_cycles,
                 infer_cycles/tokens_generated);
        if (tokens_generated!==69) begin
            $display("FAIL tokens"); $finish; end
        if (dut.inf.desc_error_sticky) begin
            $display("FAIL descriptor error"); $finish; end
        // VGA frame period: count pix clocks between vsync falls
        @(negedge vsync); frame_cycles=0; counting=1;
        fork
            begin while (counting) begin @(posedge pix_clk); frame_cycles=frame_cycles+1; end end
            begin @(negedge vsync); counting=0; end
        join
        $display("vga frame pix clocks=%0d (expect 420000)", frame_cycles);
        if (frame_cycles<419990 || frame_cycles>420010) begin
            $display("FAIL vga timing"); $finish;
        end
        $display("TB CHAT PASS"); $finish;
    end
    initial begin #200_000_000 $display("FAIL timeout"); $finish; end
endmodule
