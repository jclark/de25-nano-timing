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

// The write clock and the PHC clock have equal frequency but unknown
// relative phase. Cross a single flag once, never a running pointer.
// The eight registers hold each word for eight periods. Start reading
// three periods after observing word zero, then read one word per tick.
// A joint asynchronous reset discards the entire buffer on loss of lock.
module word_transfer(
    input wire word14, clk_f, locked, input wire [41:0] data,
    output reg [41:0] result, output wire valid
);
    reg [2:0] put = 0, get = 0;
    reg started = 0;
    reg [2:0] sync = 0;
    always @(posedge word14 or negedge locked)
        if (!locked) begin put <= 0; started <= 0; end
        else begin put <= put + 1'b1; started <= 1; end
    wire [41:0] slots [8];
    for (genvar j=0; j<8; j++) begin: slot
        reg [41:0] saved;
        always @(posedge word14) if (put == j) saved <= data;
        assign slots[j] = saved;
    end
    always @(posedge clk_f or negedge locked)
        if (!locked) begin get <= 0; sync <= 0; end
        else begin
            sync <= {sync[1:0],started};
            if (sync[2]) get <= get + 1'b1;
        end
    always @(posedge clk_f) result <= slots[get];
    assign valid = sync[2];
endmodule

module reference_input_lane (
    input wire fast14, word14, locked, pin, output wire [13:0] q,
    input wire [13:0] samples, input wire clk_f, valid14, input wire [63:0] cnt_f,
    output wire hit, falling, ambiguous, output wire [63:0] tick,
    output wire [5:0] bin
);
    IDES14 cell_in (.D(pin), .FCLK(fast14), .PCLK(word14), .RESET(!locked), .CALIB(1'b0),
        .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .Q4(q[4]), .Q5(q[5]),
        .Q6(q[6]), .Q7(q[7]), .Q8(q[8]), .Q9(q[9]), .Q10(q[10]), .Q11(q[11]),
        .Q12(q[12]), .Q13(q[13]));
    wire valid, decoded_hit, decoded_ambiguous;
    wire [13:0] aligned;
    wire [63:0] tag;
    wire [3:0] index;
    ts_ides_align align (.clk_f, .locked(valid14), .q(samples), .cnt_f(cnt_f - 64'd4),
        .decoded_hit, .decoded_ambiguous, .valid, .hit, .ambiguous, .samples(aligned), .tag);
    ts_serdes_decode #(.BINS(14)) decode (
        .clk(clk_f), .valid, .samples(aligned), .tick(tag), .hit(decoded_hit),
        .ambiguous(decoded_ambiguous), .falling, .bin(index), .event_tick(tick));
    wire [5:0] centers [16];
    for (genvar k=0; k<16; k++) begin: position
        assign centers[k] = k < 14 ? 6'((64*(2*k+1))/28) : 6'd0;
    end
    assign bin = centers[index];
endmodule
