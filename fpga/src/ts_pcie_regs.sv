// BAR0 pages. The core and transport have the same one-cycle read latency.
module ts_pcie_regs (
    input logic clk, reset, rd, wr, stall, armed, busy, reply,
    input logic [9:0] addr,
    input logic [3:0] bytes,
    input logic [31:0] data,
    output logic core_read, core_write, msi_write, valid,
    output logic [31:0] result
);
    wire core = addr[9:8] == 0 && addr[1:0] == 0;
    assign core_read = !reset && core && rd;
    assign core_write = !reset && core && wr && &bytes;
    assign msi_write = !reset && !stall && wr && addr == 10'h108 && &bytes;

    logic extra;
    logic [1:0] selector, status;
    always_ff @(posedge clk) begin
        extra <= !reset && rd && !core && !stall;
        case (addr)
            10'h100: selector <= 1;
            10'h104: selector <= 2;
            10'h108: selector <= 3;
            default: selector <= 0;
        endcase
        status <= {busy, armed};
    end
    assign valid = extra || reply;
    always_comb begin
        if (!extra) result = data;
        else case (selector)
            1: result = 32'h4d534931; // MSI1
            2: result = 1;
            3: result = {30'd0, status};
            default: result = 0;
        endcase
    end
endmodule
