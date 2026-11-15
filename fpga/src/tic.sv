// Time interval counter (TIC): timestamps rising edges on NCH inputs against a free-running
// 64-bit counter on a fast clock, and hands them to Linux through a FIFO behind Avalon-MM
// registers on the system clock.
//
// Fast side (clk_f, 400 MHz from its own PLL): the counter; per channel a three-stage
// synchroniser, rising-edge detect and a timestamp register. A captured timestamp is held until
// the system side has taken it (toggle handshake); an edge that arrives while its channel is
// still held is counted as missed.
// System side (clk_s): takes held timestamps into a FIFO, one per clock, lowest channel first;
// while the FIFO is full nothing is taken, so a full FIFO shows as missed edges, never as
// wrong data.
//
// Interrupt: irq is a level, high while IRQ_CTRL's enable is set and the FIFO holds an event
// (registered on clk_s). Reading EVT until it returns not valid lowers it.
//
// Registers (byte offsets, 32 bits, little endian):
//   0x00 ID       ro  0x54494331 ("TIC1")
//   0x04 INFO     ro  [7:0] NCH, [15:8] log2 FIFO depth, [23:16] version (2: the counter also
//                     goes to the SMTG hubs' fabric counter input; 3: and IRQ_CTRL, irq)
//   0x08 FREQ     ro  nominal counter frequency in Hz
//   0x0C CTRL     rw  [NCH-1:0] channel enables; write bit 31 = 1: empty the FIFO and zero the
//                     missed counts (bit 31 reads 0)
//   0x10 STATUS   ro  [0] counter PLL locked, [15:8] FIFO level
//   0x14 MISSED   ro  8-bit missed-edge count per channel, channel 0 in [7:0], saturating
//   0x18 NOW_LO   ro  reading it takes a snapshot of the counter (the read waits for it) and
//                     returns bits 31:0; NOW_HI then returns bits 63:32 of the same snapshot
//   0x1C NOW_HI   ro
//   0x20 EVT      ro  reading it takes the oldest event off the FIFO: [31] valid (0: FIFO was
//                     empty), [7:0] channel; EVT_LO and EVT_HI then hold its timestamp
//   0x24 EVT_LO   ro
//   0x28 EVT_HI   ro
//   0x2C IRQ_CTRL rw  [0] interrupt enable (0 after reset)
// A timestamp is the counter value two to three fast clocks after the edge reached the
// synchroniser: a constant delay, the same on every channel.
/* verilator lint_off UNUSEDSIGNAL */  // address[1:0], most write data bits, now_s[31:0]
module tic #(
    parameter int NCH = 4,
    parameter int FIFO_AW = 6,
    parameter int FREQ_HZ = 400_000_000
) (
    // System side
    input  logic            clk_s,
    input  logic            rst_s_n,
    input  logic [7:0]      avs_address,      // byte address
    input  logic            avs_read,
    input  logic            avs_write,
    input  logic [31:0]     avs_writedata,
    input  logic [3:0]      avs_byteenable,
    output logic [31:0]     avs_readdata,
    output logic            avs_readdatavalid,
    output logic            avs_waitrequest,
    // Fast side
    input  logic            clk_f,
    input  logic            pll_locked,
    input  logic [NCH-1:0]  tin,
    output logic [63:0]     cnt_out,          // the counter, on clk_f, for the SMTG hubs
    output logic            irq               // on clk_s: enabled and the FIFO not empty
);
    localparam int VERSION = 3;
    localparam int CW = (NCH > 1) ? $clog2(NCH) : 1;

    // ---------------------------------------------------------------- fast side
    logic [63:0] cnt_f = '0;
    always_ff @(posedge clk_f) cnt_f <= cnt_f + 64'd1;
    // A copy of the counter for the hubs (always equal to cnt_f), so that the path into the HPS
    // starts on registers of its own.
    logic [63:0] cnt_hub = '0;
    always_ff @(posedge clk_f) cnt_hub <= cnt_f + 64'd1;
    assign cnt_out = cnt_hub;

    // Signals from the system side, synchronised.
    logic [NCH-1:0] en_m1 = '0, en_f = '0;
    logic [NCH-1:0] ack_m1 = '0, ack_f = '0;
    logic           snap_m1 = 1'b0, snap_f = 1'b0, snap_seen_f = 1'b0;

    // Per channel: synchroniser, edge detect, held timestamp.
    logic [NCH-1:0] in_m1 = '0, in_m2 = '0, in_m3 = '0;
    logic [NCH-1:0] req_f = '0;           // toggles when a timestamp is captured
    logic [NCH-1:0] miss_f = '0;          // toggles when an edge is missed
    logic [63:0]    ts_f [NCH];
    logic [63:0]    now_f = '0;
    logic           snap_ack_f = 1'b0;

    always_ff @(posedge clk_f) begin
        en_m1  <= en_s;   en_f  <= en_m1;
        ack_m1 <= ack_s;  ack_f <= ack_m1;
        snap_m1 <= snap_req_s; snap_f <= snap_m1;

        in_m1 <= tin; in_m2 <= in_m1; in_m3 <= in_m2;
        for (int i = 0; i < NCH; i++) begin
            if (en_f[i] && in_m2[i] && !in_m3[i]) begin
                if (req_f[i] == ack_f[i]) begin
                    ts_f[i]  <= cnt_f;
                    req_f[i] <= ~req_f[i];
                end else begin
                    miss_f[i] <= ~miss_f[i];
                end
            end
        end

        snap_seen_f <= snap_f;
        if (snap_f != snap_seen_f) begin
            now_f      <= cnt_f;
            snap_ack_f <= ~snap_ack_f;
        end
    end

    // ---------------------------------------------------------------- system side
    logic [NCH-1:0] en_s = '0;
    logic [NCH-1:0] ack_s = '0;           // never reset: it must stay in step with req_f
    logic           snap_req_s = 1'b0;    // never reset: in step with snap_ack_f
    logic [NCH-1:0] req_m1 = '0, req_s = '0;
    logic [NCH-1:0] miss_m1 = '0, miss_m2 = '0, miss_s = '0;
    logic           snap_ack_m1 = 1'b0, snap_ack_s = 1'b0;
    logic [1:0]     lock_m;

    always_ff @(posedge clk_s) begin
        req_m1 <= req_f;  req_s <= req_m1;
        miss_m1 <= miss_f; miss_m2 <= miss_m1; miss_s <= miss_m2;
        snap_ack_m1 <= snap_ack_f; snap_ack_s <= snap_ack_m1;
        lock_m <= {lock_m[0], pll_locked};
    end

    // FIFO of {channel, timestamp}.
    localparam int DEPTH = 1 << FIFO_AW;
    logic [CW+63:0]    fifo_mem [DEPTH];
    logic [FIFO_AW:0]  wp, rp;
    wire  [FIFO_AW:0]  level = wp - rp;
    wire               full  = level[FIFO_AW];
    wire               empty = (level == '0);

    // Lowest channel with a timestamp waiting.
    logic          take;
    logic [CW-1:0] take_ch;
    always_comb begin
        take = 1'b0; take_ch = '0;
        for (int i = NCH - 1; i >= 0; i--)
            if (req_s[i] != ack_s[i]) begin take = 1'b1; take_ch = CW'(i); end
    end

    logic [7:0]  missed [NCH];
    logic [31:0] rdata;
    logic [63:0] evt_ts, now_s;
    logic        snap_busy;
    logic        clear;
    logic        irq_en;

    wire [5:0] reg_i = avs_address[7:2];
    wire rd_now = avs_read && reg_i == 6'h06;
    wire rd_evt = avs_read && reg_i == 6'h08;
    assign avs_waitrequest = rd_now && !(snap_busy && snap_ack_s == snap_req_s);
    assign clear = avs_write && reg_i == 6'h03 && avs_byteenable[3] && avs_writedata[31];

    always_ff @(posedge clk_s) begin
        // Take one waiting timestamp per clock (ts_f is stable: it is not changed again
        // until this side's ack reaches the fast side).
        if (take && !full) begin
            fifo_mem[wp[FIFO_AW-1:0]] <= {take_ch, ts_f[take_ch]};
            ack_s[take_ch] <= ~ack_s[take_ch];
        end

        // The counter snapshot for NOW_LO.
        if (rd_now && !snap_busy) begin
            snap_req_s <= ~snap_req_s;
            snap_busy  <= 1'b1;
        end else if (rd_now && snap_ack_s == snap_req_s) begin
            now_s     <= now_f;
            snap_busy <= 1'b0;
        end

        avs_readdatavalid <= avs_read && !avs_waitrequest;
        avs_readdata      <= rdata;

        if (!rst_s_n) begin
            wp <= '0; rp <= '0;
            en_s <= '0;
            snap_busy <= 1'b0;
            avs_readdatavalid <= 1'b0;
            evt_ts <= '0; now_s <= '0;
            irq_en <= 1'b0;
            irq <= 1'b0;
            for (int i = 0; i < NCH; i++) missed[i] <= '0;
        end else begin
            if (take && !full) wp <= wp + 1'b1;
            if (rd_evt && !empty) begin
                evt_ts <= fifo_mem[rp[FIFO_AW-1:0]][63:0];
                rp <= rp + 1'b1;
            end
            if (avs_write && reg_i == 6'h03 && avs_byteenable[0])
                en_s <= avs_writedata[NCH-1:0];
            if (avs_write && reg_i == 6'h0b && avs_byteenable[0])
                irq_en <= avs_writedata[0];
            irq <= irq_en && !empty;
            for (int i = 0; i < NCH; i++)
                if (miss_s[i] != miss_m2[i] && missed[i] != 8'hff) missed[i] <= missed[i] + 1'b1;
            if (clear) begin
                rp <= wp + {{FIFO_AW{1'b0}}, take && !full};
                for (int i = 0; i < NCH; i++) missed[i] <= '0;
            end
        end
    end

    // Read data, registered with avs_readdatavalid one clock after the read is accepted.
    logic [31:0] missed_w;
    always_comb begin
        missed_w = '0;
        for (int i = 0; i < NCH && i < 4; i++) missed_w[8*i +: 8] = missed[i];
    end
    always_comb begin
        unique case (reg_i)
            6'h00: rdata = 32'h5449_4331;
            6'h01: rdata = {8'd0, 8'(VERSION), 8'(FIFO_AW), 8'(NCH)};
            6'h02: rdata = 32'(FREQ_HZ);
            6'h03: rdata = 32'(en_s);
            6'h04: rdata = {16'd0, 8'(level), 7'd0, lock_m[1]};
            6'h05: rdata = missed_w;
            6'h06: rdata = now_f[31:0];      // valid when the read completes (see waitrequest)
            6'h07: rdata = now_s[63:32];
            6'h08: rdata = empty ? 32'd0 : {1'b1, 23'd0, 8'(fifo_mem[rp[FIFO_AW-1:0]][CW+63:64])};
            6'h09: rdata = evt_ts[31:0];
            6'h0a: rdata = evt_ts[63:32];
            6'h0b: rdata = {31'd0, irq_en};
            default: rdata = 32'd0;
        endcase
    end
endmodule
/* verilator lint_on UNUSEDSIGNAL */
