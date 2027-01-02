module msi_fv(input logic clk, reset, irq, arm, wr, ack);
    wire armed, busy, req;
    ts_msi dut (.*);

    // The endpoint must see reset before use. Prove the update even
    // from arbitrary power-up state, and start each cover from reset.
    logic [6:0] history = 0;
    always @(posedge clk) begin
        history <= {history[5:0],1'b1};
        if (history[0]) begin
            assert(req == $past(!reset && !wr && armed && irq && !busy));
            assert(busy == (req || $past(!reset && busy && !ack)));
            assert(armed == (!req && $past(!reset && (wr ? arm : armed))));
            if (req) assert(!armed && busy);
        end
        // ACK during masked service, then rearm a still pending level.
        if (&history)
            cover($past(reset,7) && $past(req && irq && wr && !arm && !ack && !reset,4) &&
                  $past(irq && ack && !wr && !reset,3) &&
                  $past(irq && wr && arm && !reset,2) && req);
        // Rearm before ACK or on the ACK edge, then send again.
        if (history[5])
            cover($past(reset,6) && $past(req && wr && arm && !ack,3) &&
                  $past(armed && busy && ack && !wr,2) && req);
        if (history[4] && $past(reset,5) && $past(req,2)) begin
            cover($past(busy && wr && arm && ack,2) && req);
            cover($past(busy && wr && !arm && irq && !reset,2) &&
                  $past(busy && !armed && !req && !reset && irq && !wr) && !armed && !req);
            cover($past(busy && reset,2) && $past(!armed && !busy && !req));
        end
    end
endmodule
