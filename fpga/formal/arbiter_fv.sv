// Check the production FIFO's arbitration independently of sampler and
// payload. Requests may change arbitrarily, even immediately after a grant.
// A symbolic channel represents any one that stays pending. Count successful
// grants to others while it waits, even across full or busy cycles.
module arbiter_fv #(parameter int NCH = 21, FIFO_AW = 1,
                    localparam int CW = NCH > 1 ? $clog2(NCH) : 1) (
    input logic clk, rst_n, clear, busy, sync, pop,
    input logic [NCH-1:0] req,
    input logic [CW-1:0] watch
);
    wire [NCH-1:0] ack;
    wire [FIFO_AW:0] level;
    ts_fifo #(.NCH(NCH), .FIFO_AW(FIFO_AW)) dut (
        .clk_s(clk), .rst_s_n(rst_n), .clear, .clk_busy(busy), .resync(sync),
        .rd_evt(pop), .req_s(req), .edg_f('0), .miss('{default:'0}), .ts_f('{default:'0}),
        .ack_s(ack), .missed(), .level, .empty(), .evt(), .evt_ts());

    // The specification orders requests by forward distance from the
    // cursor. It does not use the mask or priority encoder in ts_fifo.
    function automatic int distance(input int cursor, input int ch);
        return ch >= cursor ? ch - cursor : NCH - cursor + ch;
    endfunction
    wire [NCH-1:0] pending = req ^ ack;
    wire waiting = pending[watch];
    wire grant = |pending && level < (1 << FIFO_AW) && !busy;
    wire won = grant && dut.take_ch == watch;
    wire restart = !rst_n || clear || sync;
    wire [31:0] ahead = distance(int'(dut.first), int'(watch));
    logic [CW-1:0] skipped = 0;
    logic past = 0;

    always_ff @(posedge clk) begin
        past <= 1;
        if (!past) assume (!rst_n);
        assume (int'(watch) < NCH);
        if (past) assume (watch == $past(watch));
        assume (!sync || busy);
        assume (!clear || !pop);

        if (restart || !waiting || won) skipped <= 0;
        else if (grant) skipped <= skipped + 1'b1;

        if (past) begin
            Cursor: assert (int'(dut.first) < NCH);
            if ($past(restart))
                Restart: assert (dut.first == 0);
            else if ($past(grant))
                Advance: assert (int'(dut.first) ==
                    (int'($past(dut.take_ch)) + 1) % NCH);
            else
                Stall: assert ($stable(dut.first));

            if ($past(sync))
                Resync: assert (ack == $past(req));
            else if ($past(grant)) begin
                One_ack: assert ((ack ^ $past(ack)) == (NCH'(1) << $past(dut.take_ch)));
                Stored: assert (dut.fifo_mem[$past(dut.wp[FIFO_AW-1:0])][dut.TW+1 +: CW] == $past(dut.take_ch));
            end else
                No_ack: assert ($stable(ack));

            Work: assert (dut.take_ok == grant);
            if (grant) begin
                Requested: assert (int'(dut.take_ch) < NCH && pending[dut.take_ch]);
                if (waiting)
                    Nearest: assert (distance(int'(dut.first), int'(dut.take_ch)) <= ahead);
            end
            // Every bypass consumes at least one place on the way to
            // watch. A newly arrived request cannot restore that place.
            Budget: assert (int'(skipped) + ahead < NCH);
            if (!restart && waiting && grant && int'(skipped) == NCH-1)
                Last_turn: assert (won);
            C_last: cover (!restart && waiting && won && int'(skipped) == NCH-1);
            C_stall: cover (!restart && won && $past(!restart && waiting && level == (1 << FIFO_AW)));
            if (NCH > 1)
                C_wrap: cover (!restart && won && dut.take_ch < dut.first);
        end
    end
endmodule
