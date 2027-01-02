// One message per software arm. ACK releases only the physical port.
module ts_msi (
    input logic clk, reset, wr, arm, irq, ack,
    output logic armed, busy, req
);
    wire send = !wr && armed && !busy && irq;
    always_ff @(posedge clk) begin
        if (reset) begin
            armed <= 0;
            busy <= 0;
            req <= 0;
        end else begin
            armed <= wr ? arm : armed && !send;
            busy <= send || (busy && !ack);
            req <= send;
        end
    end
endmodule
