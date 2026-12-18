// Two independent checks. At the fast port, drive arbitrary sampler
// events and acknowledgement sequences. At the system port, drive
// arbitrary held records. ts10m.sby checks the handshake between them.
// A pending record is a mismatch between request and ack. It need
// only have valid data on the cycle that accepts it. Compare the ring
// buffer with a separate two-entry shift queue of complete bus records.
module event_fv #(parameter int BIN_W = 2) (
    input logic clk, rst_n, clear, busy, sync, pop,
    input logic [1:0] req, falling,
    input logic hit, rise_en, fall_en, ack_in,
    input logic [64+BIN_W-1:0] data [2],
    input logic [3:0] miss [2]
);
    // One channel without a divider. Check the decision at the actual
    // fast-domain masks and ack, after their synchronisers.
    wire [63:0] tick [1];
    wire [BIN_W-1:0] bin [1];
    assign {bin[0], tick[0]} = data[0];
    wire [64+BIN_W-1:0] held [1];
    wire direction;
    ts_capture #(.NCH(1), .BIN_W(BIN_W)) cap (
        .clk_s(clk), .clk_f(clk), .rst_s_n(rst_n), .en_s(rise_en), .fall_s(fall_en),
        .ack_s(ack_in), .hit, .falling(falling[0]), .div_s('{default: '0}),
        .tick, .bin, .ts_f(held), .edg_f(direction), .req_s(), .idle(), .miss());

    wire selected = hit && (falling[0] ? cap.fall_f : cap.en_f);
    wire free_slot = cap.req_f == cap.ack_f;
    logic started = 0;
    always_ff @(posedge clk) begin
        if (started) begin
            New_request: assert ((cap.req_f != $past(cap.req_f)) == $past(selected && free_slot));
            if ($past(selected && free_slot))
                Payload: assert ({direction, held[0]} == $past({falling[0], data[0]}));
            else
                Stable: assert ($stable({direction, held[0]}));
            Count_miss: assert (cap.miss_f[0] == $past(cap.miss_f[0]) +
                                4'($past(selected && !free_slot)));
            C_busy: cover (selected && !free_slot && direction && held[0][64+BIN_W-1]);
        end
    end

    logic [1:0] ack, level;
    logic [7:0] missed [2];
    logic empty;
    logic [31:0] header;
    logic [63:0] latch;
    ts_fifo #(.NCH(2), .FIFO_AW(1), .BIN_W(BIN_W)) dut (
        .clk_s(clk), .rst_s_n(rst_n), .clear, .clk_busy(busy), .resync(sync),
        .rd_evt(pop), .req_s(req), .edg_f(falling), .miss, .ts_f(data),
        .ack_s(ack), .missed, .level, .empty, .evt(header), .evt_ts(latch));

    localparam logic [31:0] FORMAT_MASK = {16'hbffe, {(16-BIN_W){1'b1}}, {BIN_W{1'b0}}};
    logic [95:0] q0, q1;
    logic [1:0] size, accepted = 0;
    logic [7:0] total [2];
    logic [63:0] saved;
    wire [1:0] pending = req ^ accepted;
    // With two contenders a tie goes to the one that did not win last.
    logic prefer_one = 0;
    wire ch = pending[1] && (prefer_one || !pending[0]);
    wire put = !busy && |pending && size < 2;
    wire get = pop && size != 0;
    wire [95:0] record_in = {1'b1, falling[ch], 13'd0, ch,
                             {(16-BIN_W){1'b0}}, data[ch]};

    always_ff @(posedge clk) begin
        // At power-up req_s starts at zero. Later resets can interrupt any transfer.
        if (!started) assume (!rst_n && req == 0);
        // ts.sv resynchronises on the last cycle of a clock switch.
        assume (!sync || busy);
        assume (!clear || !pop); // one bus transaction
        started <= 1;
        if (!rst_n || clear || sync) prefer_one <= 0;
        else if (put) prefer_one <= !ch;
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
            Priority: assert (dut.first == prefer_one);
            Capacity: assert (size <= 2 && level == size && empty == (size == 0));
            Transfer: assert (ack == accepted);
            Head: assert (header == (size == 0 ? 0 : q0[95:64]));
            Latch: assert (latch == saved);
            Missed: assert (missed[0] == total[0] && missed[1] == total[1]);
            // Strengthen induction with the complete unread contents.
            if (size != 0) First: assert (dut.head ==
                {q0[80], q0[94], q0[64+BIN_W-1:0]});
            if (size == 2) Second: assert (dut.fifo_mem[!dut.rp[0]] ==
                {q1[80], q1[94], q1[64+BIN_W-1:0]});
            if (size == 2) Format: assert ((q1[95:64] & FORMAT_MASK) == 32'h8000_0000);
            C_high_bin: cover (rst_n && get && header[BIN_W-1]);
            C_rotate: cover (rst_n && !clear && put && &pending && ch);
            C_empty: cover (rst_n && pop && !get && put);
            C_replace: cover (rst_n && get && put && saved != q0[63:0]);
            C_full: cover (rst_n && size == 2 && pop && |pending);
            C_clear: cover (rst_n && clear && put && saved != 0);
            C_reset: cover (!rst_n && size == 2 && saved != 0);
        end
    end
endmodule
