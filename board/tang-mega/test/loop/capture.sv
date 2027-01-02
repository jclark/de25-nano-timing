// One level handshake per burst. Keep mode stable while requesting a capture.
module burst(input wire wordclk, input wire [1:0] mode, input wire req,
             input wire ref10, output wire send, pulse, full, store,
             output wire [10:0] index);
    reg [26:0] phase = 0;
    reg [11:0] used = 0;
    wire [26:0] period = mode == 3 ? 27'd100000000 : 27'd100000;
    wire start = !mode[1] || phase == period - 8;
    assign full = used[11];
    assign index = used[10:0];
    assign store = req && !full && (start || used != 0);
    reg level = 0;
    always @(posedge wordclk) begin
        phase <= phase >= period - 1 ? 0 : phase + 1'b1;
        level <= mode[1] && phase < 100;
        if (!req) used <= 0;
        else if (store) used <= used + 1'b1;
    end
    // Forward the asynchronous source without quantizing it to the local clock.
    assign pulse = mode[1] && level;
    assign send = mode == 1 ? ref10 : pulse;
endmodule

module loop_regs(input wire clk, rst, wordclk, locked,
    input wire [63:0] samples, input wire ref10, feedback,
    output wire send, pulse,
    input wire rd, wr, input wire [7:0] addr, input wire [31:0] value,
    output reg reply, output reg [31:0] data);
    reg [2:0] command = 0, meta = 0, control = 0;
    reg [63:0] observed;
    always @(posedge wordclk) begin
        meta <= command;
        control <= meta;
        observed <= samples;
    end
    wire full, store;
    wire [10:0] index;
    burst writer (.wordclk, .mode(control[1:0]), .req(control[2]),
        .ref10, .send, .pulse, .full, .store, .index);

    reg [63:0] memory [0:2047];
    reg [10:0] pointer = 0;
    reg [63:0] row;
    always @(posedge wordclk)
        if (store) memory[index] <= observed;
    always @(posedge clk) row <= memory[pointer];

    reg [2:0] ready = 0, done = 0, ext = 0, back = 0;
    reg [31:0] refs = 0, pulses = 0;
    always @(posedge clk) begin
        ready <= {ready[1:0],locked};
        done <= {done[1:0],full};
        ext <= {ext[1:0],ref10};
        back <= {back[1:0],feedback};
        if (ext[2:1] == 2'b01) refs <= refs + 1'b1;
        if (back[2:1] == 2'b01) pulses <= pulses + 1'b1;
        if (rst || !ready[2]) command <= 0;
        else if (wr && addr == 4) command <= value[2:0];
        if (wr && addr == 8) pointer <= value[10:0];
        else if (rd && addr == 16) pointer <= pointer + 1'b1;
        reply <= rd && !rst;
        case (addr)
            0: data <= 32'h4f534136; // OSA6, deliberately distinct from MCT1
            4: data <= {22'd0,done[2],ready[2],5'd0,command};
            8: data <= {21'd0,pointer};
            12: data <= row[31:0];
            16: data <= row[63:32];
            20: data <= refs;
            24: data <= pulses;
            default: data <= 0;
        endcase
    end
endmodule
