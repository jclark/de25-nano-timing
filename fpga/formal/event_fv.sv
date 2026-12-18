// One system clock, arbitrary held-port inputs. Model a pending record
// as a difference between a request and its acknowledgement. It need
// only have valid data on the cycle that accepts it. Compare the ring
// buffer with a separate two-entry shift queue of complete bus records.
module event_fv (
    input logic clk, rst_n, clear, busy, sync, pop,
    input logic [1:0] req, falling,
    input logic [65:0] data [2],
    input logic [3:0] miss [2]
);
    logic [1:0] ack, level;
    logic [7:0] missed [2];
    logic empty;
    logic [31:0] header;
    logic [63:0] latch;
    ts_fifo #(.NCH(2), .FIFO_AW(1)) dut (
        .clk_s(clk), .rst_s_n(rst_n), .clear, .clk_busy(busy), .resync(sync),
        .rd_evt(pop), .req_s(req), .edg_f(falling), .miss, .ts_f(data),
        .ack_s(ack), .missed, .level, .empty, .evt(header), .evt_ts(latch));

    logic [95:0] q0, q1;
    logic [1:0] size, accepted = 0;
    logic [7:0] total [2];
    logic [63:0] saved;
    logic started = 0;
    wire [1:0] pending = req ^ accepted;
    wire ch = !pending[0];
    wire put = !busy && |pending && size < 2;
    wire get = pop && size != 0;
    wire [95:0] record_in = {1'b1, falling[ch], 13'd0, ch,
                             14'd0, data[ch][65:64], data[ch][63:0]};

    always_ff @(posedge clk) begin
        // At power-up req_s starts at zero. Later resets can interrupt any transfer.
        if (!started) assume (!rst_n && req == 0);
        // ts.sv resynchronises on the last cycle of a clock switch.
        assume (!sync || busy);
        assume (!clear || !pop); // one bus transaction
        started <= 1;
        if (sync) accepted <= req;
        else if (put) accepted[ch] <= req[ch];
        if (!rst_n || clear) size <= 0;
        else begin
            size <= size + 2'(put) - 2'(get);
            if (get) q0 <= q1;
            if (put) begin
                if (size == 0 || get) q0 <= record_in;
                else q1 <= record_in;
            end
        end
        if (!rst_n) saved <= 0;
        else if (get) saved <= q0[63:0];
        for (int i = 0; i < 2; i++) begin
            if (!rst_n || clear) total[i] <= 0;
            else total[i] <= total[i] + 8'(miss[i]) + 8'(sync && pending[i]);
        end

        if (started) begin
            Capacity: assert (size <= 2 && level == size && empty == (size == 0));
            Transfer: assert (ack == accepted);
            Head: assert (header == (size == 0 ? 0 : q0[95:64]));
            Latch: assert (latch == saved);
            Missed: assert (missed[0] == total[0] && missed[1] == total[1]);
            // Strengthen induction with the complete unread contents.
            if (size != 0) First: assert (dut.head ==
                {q0[80], q0[94], q0[65:64], q0[63:0]});
            if (size == 2) Second: assert (dut.fifo_mem[!dut.rp[0]] ==
                {q1[80], q1[94], q1[65:64], q1[63:0]});
            if (size == 2) Format: assert ((q1[95:64] & 32'hbffe_fffc) == 32'h8000_0000);
            C_empty: cover (rst_n && pop && !get && put);
            C_replace: cover (rst_n && get && put && saved != q0[63:0]);
            C_full: cover (rst_n && size == 2 && pop && |pending);
            C_clear: cover (rst_n && clear && put && saved != 0);
            C_reset: cover (!rst_n && size == 2 && saved != 0);
        end
    end
endmodule
