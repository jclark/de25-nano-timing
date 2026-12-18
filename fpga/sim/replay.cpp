// Drive the production C reader through an MMIO adapter to ts_fifo.
// STATUS combines trace clock and fault bits with the actual FIFO level.
#include "Vreplay.h"
#include "offsets.hpp"
#include <iostream>
#include <stdexcept>
#include <cstring>

extern "C" int driver_pop(uint64_t *fields);
static Vreplay dut;
static uint64_t row[12];
static unsigned reads, length, offsets[4], words[4];
static bool fault;
static uint32_t status;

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
    if (reads >= length || offset != offsets[reads])
        throw std::runtime_error("unexpected register read");
    uint32_t word;
    switch (offset) {
    case REG_EVT: word = dut.header; dut.pop = 1; break;
    case REG_EVT_LO: word = dut.latch; break;
    case REG_EVT_HI: word = dut.latch >> 32; break;
    case REG_STATUS:
        word = status | (dut.level << 16);
        break;
    default: throw std::runtime_error("unknown register");
    }
    if (word != words[reads++])
        throw std::runtime_error("MMIO word differs from Lean");
    if (offset == REG_STATUS) return word;
    if (fault && offset == REG_EVT_HI && dut.level) word = dut.next_hi;
    // Include insertion on the pop clock. Reset interrupts between reads.
    unsigned action = row[reads];
    cycle(action == 1, reads + 2);
    if (action == 2) {
        status = 0x200;
        cycle(2, 0);
    } else if (action == 3) {
        status = (status & ~1u) | 8u;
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
        length = row[5] ? 4u : 1u;
        for (unsigned i = 0; i < length; ++i)
            if (!(std::cin >> offsets[i] >> words[i])) return 1;
        cycle(2, 0);
        for (unsigned i = 0; i < row[0]; ++i) cycle(1, i);
        reads = 0;
        status = row[4] & 0x3ffu;
        uint64_t fields[4] = {};
        unsigned result = driver_pop(fields);
        ++cases;
        if (result != row[5] || reads != length ||
            dut.latch != row[10] || dut.level != row[11]) return 1;
        if (result == 1 && !std::equal(fields, fields + 4, row + 6)) {
            if (!fault || (fields[3] >> 32) == (row[9] >> 32)) return 1;
            ++mismatches;
        }
    }
    std::cout << cases << " transactions, " << mismatches << " wrong high words\n";
    return cases == 4 + 3 * 4 * 4 * 4 * 7 && fault == (mismatches != 0) ? 0 : 1;
}
