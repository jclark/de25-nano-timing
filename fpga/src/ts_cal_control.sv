// Control for the two passes over the frozen histogram and the shared divider.
module ts_cal_control (
    input logic clk_s, rst_s_n, ready, idle,
    input logic [2:0] command,
    input logic [4:0] requested,
    input logic complete, counting, measured, enough, valid, dividing, last,
    output logic busy, done, accept, publish, restore, automatic_mode,
    output logic [4:0] channel,
    output logic [3:0] phase
);
    logic [3:0] next_phase;
    assign busy = phase != 0;
    assign accept = !busy && idle && ready && (command == 1 || command == 2 || command == 4);
    assign publish = ready && phase == 9 && last;
    assign restore = ready && phase == 10;
    always_comb begin
        case (phase)
            0: next_phase = !accept ? 0 : command == 1 ? 1 : command == 2 ? 10 : complete ? 3 : 0;
            1: next_phase = counting ? 1 : measured ? 2 : 0;
            2: next_phase = last ? 3 : 2; // sum
            3: next_phase = !automatic_mode ? 6 : enough ? 4 : 0; // load
            4: next_phase = 5; // start position
            5: next_phase = dividing ? 5 : 6;
            6: next_phase = valid ? 7 : 0; // check order and range
            7: next_phase = 8; // start fraction
            8: next_phase = dividing ? 8 : 9;
            9: next_phase = last ? 0 : 3; // store
            default: next_phase = 0;
        endcase
        if (!ready) next_phase = 0;
    end
    always_ff @(posedge clk_s) begin
        if (accept) begin
            automatic_mode <= command == 1;
            channel <= requested;
        end
        done <= publish || restore || (done && !busy && !accept);
        phase <= next_phase;
        if (!rst_s_n) begin
            done <= 0;
            channel <= 0;
            phase <= 0;
        end
    end
endmodule
