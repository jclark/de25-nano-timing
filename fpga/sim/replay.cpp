// Drive the production C reader through an MMIO adapter to ts_fifo.
// STATUS comes from the trace plus sticky RESET, as the FIFO has no PLL.
#include "Vreplay.h"
#include <iostream>
#include <stdexcept>
#include <cstring>

extern "C" int driver_pop(uint64_t *fields);
static Vreplay dut;
static uint64_t row[12];
static unsigned reads;
static bool fault, reset_seen;

static void cycle(unsigned action, unsigned i)
{
    dut.reset = action == 2;
    dut.put = action == 1;
    dut.channel = i % 2;
    dut.falling = i % 3 == 1;
    dut.bin = i % 4;
    dut.tick = i ? i * UINT64_C(0x100000005) : UINT64_MAX;
    dut.clk = 1;
    dut.eval();
    dut.clk = 0;
    dut.reset = dut.put = dut.pop = 0;
    dut.eval();
}

extern "C" uint32_t bus_read(unsigned offset)
{
    static constexpr unsigned order[] = {0x28, 0x2c, 0x30, 0x0c};
    if (reads >= 4 || offset != order[reads++])
        throw std::runtime_error("unexpected register read");
    uint32_t word;
    switch (offset) {
    case 0x28: word = dut.header; dut.pop = 1; break;
    case 0x2c: word = dut.latch; break;
    case 0x30: word = fault && dut.level ? dut.next_hi : dut.latch >> 32; break;
    default: return reset_seen ? 0x201 : row[4];
    }
    // Include insertion on the pop clock. Reset interrupts between reads.
    unsigned action = row[reads];
    cycle(action == 1, reads + 2);
    if (action == 2) {
        reset_seen = true;
        cycle(2, 0);
    }
    return word;
}

int main(int argc, char **argv)
{
    fault = argc == 2 && !std::strcmp(argv[1], "fault");
    unsigned cases = 0, mismatches = 0;
    while (std::cin >> row[0]) {
        for (int i = 1; i < 12; ++i)
            if (!(std::cin >> row[i])) return 1;
        cycle(2, 0);
        for (unsigned i = 0; i < row[0]; ++i) cycle(1, i);
        reads = 0;
        reset_seen = false;
        uint64_t fields[4] = {};
        unsigned result = driver_pop(fields);
        ++cases;
        if (result != row[5] || reads != (result ? 4u : 1u) ||
            dut.latch != row[10] || dut.level != row[11]) return 1;
        if (result == 1 && !std::equal(fields, fields + 4, row + 6)) {
            if (!fault || (fields[3] >> 32) == (row[9] >> 32)) return 1;
            ++mismatches;
        }
    }
    std::cout << cases << " transactions, " << mismatches << " wrong high words\n";
    return cases == 570 && fault == (mismatches != 0) ? 0 : 1;
}
