// timer_sched.v -- timed tasks with no CPU: a tick divider drives a
// small scheduler FSM. Periodic tasks, all fixed logic:
//   * status line: every tick, write "T+NNNNs" to framebuffer row 29
//   * reminder: one pulse when the tick count reaches REMIND_TICK
//   * watchdog: pulse if `busy_in` (inference) stays high for more
//     than WATCH_TICKS ticks; re-arms when busy drops
// Tick = 1 second on a board (TICK_CYCLES = clock Hz); simulation
// overrides TICK_CYCLES/REMIND_TICK via defparam to accelerate time.
`timescale 1ns/1ps
module timer_sched #(
    parameter TICK_CYCLES = 100_000_000,  // 1 s at 100 MHz
    parameter REMIND_TICK = 60,           // reminder at T+60s
    parameter WATCH_TICKS = 30            // watchdog after 30 s busy
) (
    input  wire        clk, rst_n,
    input  wire        busy_in,           // inference busy (watchdog)
    output reg         tick_pulse,
    output reg  [15:0] seconds,
    output reg         reminder_pulse,
    output reg         watchdog_pulse,
    // status-line framebuffer writer (row 29, cols 0..7)
    output reg         fb_we,
    output reg  [6:0]  fb_col,
    output wire [4:0]  fb_row,
    output reg  [7:0]  fb_char
);
    assign fb_row = 5'd29;
    reg [31:0] div_cnt;
    reg [15:0] busy_ticks;
    reg        watch_fired;
    reg [2:0]  wr_idx;        // status writer position, 8 = idle
    function [7:0] digit(input [15:0] v, input [15:0] place);
        digit = 8'h30 + ((v / place) % 10);
    endfunction
    function [7:0] status_char(input [2:0] i, input [15:0] s);
        case (i)
        0: status_char = "T";
        1: status_char = "+";
        2: status_char = digit(s, 1000);
        3: status_char = digit(s, 100);
        4: status_char = digit(s, 10);
        5: status_char = digit(s, 1);
        6: status_char = "s";
        default: status_char = " ";
        endcase
    endfunction
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_cnt<=0; seconds<=0; tick_pulse<=0; reminder_pulse<=0;
            watchdog_pulse<=0; busy_ticks<=0; watch_fired<=0;
            fb_we<=0; fb_col<=0; fb_char<=" "; wr_idx<=7;
        end else begin
            tick_pulse<=0; reminder_pulse<=0; watchdog_pulse<=0; fb_we<=0;
            // status writer: one char per clock after a tick
            if (wr_idx<7) begin
                fb_we<=1; fb_col<={4'b0,wr_idx};
                fb_char<=status_char(wr_idx, seconds);
                wr_idx<=wr_idx+1;
            end
            if (div_cnt>=TICK_CYCLES-1) begin
                div_cnt<=0; tick_pulse<=1; seconds<=seconds+1; wr_idx<=0;
                if (seconds+1==REMIND_TICK) reminder_pulse<=1;
                if (busy_in) begin
                    busy_ticks<=busy_ticks+1;
                    if (!watch_fired && busy_ticks+1>=WATCH_TICKS) begin
                        watchdog_pulse<=1; watch_fired<=1;
                    end
                end else begin
                    busy_ticks<=0; watch_fired<=0;
                end
            end else div_cnt<=div_cnt+1;
        end
    end
endmodule
