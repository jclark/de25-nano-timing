module serial_fv(input logic clk, valid,
                 input logic [63:0] tick, input logic [13:0] samples);
    logic [1:0] history = 0;
    always @(posedge clk) history <= {history[0],1'b1};
    for (genvar n=4; n<=14; n=n+10) begin: width_check
        wire hit, ambiguous, falling;
        wire [$clog2(n)-1:0] bin;
        wire [63:0] event_tick;
        ts_serdes_decode #(.BINS(n)) decoder (.samples(samples[n-1:0]), .*);
        logic [n-1:0] a;
        always @(posedge clk) begin
            a <= samples[n-1:0];
            if (history[0] && !history[1]) assert(!hit && !ambiguous);
            if (history[1]) begin
                assert(hit == ($past(valid,2) && $past(valid) &&
                    $countones($past(a ^ {samples[0],a[n-1:1]})) == 1));
                assert(ambiguous == ($past(valid,2) && $past(valid) &&
                    $countones($past(a ^ {samples[0],a[n-1:1]})) > 1));
                if (hit) begin
                    assert(bin < n && event_tick == $past(tick,2));
                    assert(falling == $past(a)[bin]);
                    assert(falling != $past({samples[0],a[n-1:1]})[bin]);
                end
                cover(ambiguous);
                cover(hit && bin == n-1 && falling);
            end
        end
    end
endmodule
