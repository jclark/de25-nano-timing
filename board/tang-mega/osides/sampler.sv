// At the sampling edge, a is the older registered word, b the newer.
// The first and last window bits are neighbours for the majority filter.
module osides_align(
    input wire clk_f, locked, input wire [63:0] q, cnt_f,
    output wire hit, ambiguous, falling, output wire [63:0] tick,
    output wire [5:0] bin
);
    reg [63:0] a,b,clean,tag;
    reg [6:0] fill = 0;
    wire [65:0] window = {b[51:0],a[63:50]};
    wire [63:0] x = window[63:0], y = window[64:1], z = window[65:2];
    always @(posedge clk_f) begin
        b <= q;
        a <= b;
        clean <= (x & y) | (y & z) | (x & z);
        tag <= cnt_f - 64'd3;
    end
    always @(posedge clk_f or negedge locked)
        if (!locked) fill <= 0;
        else fill <= {fill[5:0],1'b1};
    wire decoded, multiple;
    ts_serdes_decode #(.BINS(64)) decode (
        .clk(clk_f), .valid(fill[6]), .samples(clean), .tick(tag), .hit(decoded),
        .ambiguous(multiple), .falling, .bin, .event_tick(tick));
    assign hit = fill[6] && decoded;
    assign ambiguous = fill[6] && multiple;
endmodule

module fine_input (
    input wire fast, qp, n, qn, clk_f, locked, pin,
    input wire [63:0] cnt_f,
    output wire hit, falling, ambiguous, output wire [63:0] tick,
    output wire [5:0] bin
);
    wire [63:0] q;
    OSIDES64 #(.C_STATIC_DLY_0(0), .C_STATIC_DLY_1(12),
               .C_STATIC_DLY_2(25), .C_STATIC_DLY_3(37)) cell_in (
        .D(pin), .Q(q), .RESET(!locked), .PCLK(clk_f),
        .FCLKP(fast), .FCLKQP(qp), .FCLKN(n), .FCLKQN(qn),
        .SDTAP0(1'b0), .VALUE0(1'b0), .DLYSTEP0(8'd0), .DF0(),
        .SDTAP1(1'b0), .VALUE1(1'b0), .DLYSTEP1(8'd0), .DF1(),
        .SDTAP2(1'b0), .VALUE2(1'b0), .DLYSTEP2(8'd0), .DF2(),
        .SDTAP3(1'b0), .VALUE3(1'b0), .DLYSTEP3(8'd0), .DF3());
    osides_align align (.clk_f, .locked, .q, .cnt_f, .hit, .ambiguous, .falling, .tick, .bin);
endmodule

module standard_input (
    input wire fast, clk_f, locked, pin, input wire [63:0] cnt_f,
    output wire hit, falling, ambiguous, output wire [63:0] tick,
    output wire [5:0] bin
);
    wire [7:0] q;
    IDES8 cell_in (.D(pin), .FCLK(fast), .PCLK(clk_f), .RESET(!locked), .CALIB(1'b0),
        .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .Q4(q[4]), .Q5(q[5]),
        .Q6(q[6]), .Q7(q[7]));
    reg [7:0] a,b;
    reg [6:0] fill = 0;
    always @(posedge clk_f) begin b <= q; a <= b; end
    always @(posedge clk_f or negedge locked)
        if (!locked) fill <= 0;
        else fill <= {fill[5:0],1'b1};
    wire decoded, multiple;
    wire [2:0] coarse;
    ts_serdes_decode #(.BINS(8)) decode (
        .clk(clk_f), .valid(fill[6]), .samples(a),
        .tick(cnt_f-64'd4), .hit(decoded), .ambiguous(multiple), .falling,
        .bin(coarse), .event_tick(tick));
    assign hit = fill[6] && decoded;
    assign ambiguous = fill[6] && multiple;
    assign bin = {coarse,3'd4};
endmodule
