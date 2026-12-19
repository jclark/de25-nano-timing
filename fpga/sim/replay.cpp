// Drive the production C reader through AXI4-Lite to ts_fifo.
// STATUS combines trace clock and fault bits with the actual FIFO level.
#include "Vreplay.h"
#include "offsets.hpp"
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <stdexcept>

extern "C" int driver_pop(uint64_t *fields);
static Vreplay dut;
static uint64_t row[12];
static unsigned reads, length, offsets[4], words[4];
static bool fault, duplicate;
struct Mismatch { unsigned offset, expected, actual; };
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
    dut.araddr = offset;
    dut.arvalid = 1;
    dut.eval();
    if (!dut.arready || dut.read || dut.rvalid)
        throw std::runtime_error("unexpected AXI state before AR");
    cycle(0, 0);
    dut.arvalid = 0;
    dut.eval();
    if (!dut.read || dut.address != offsets[reads])
        throw std::runtime_error("accepted register access differs from Lean");
    switch (dut.address) {
    case REG_EVT: dut.value = dut.header; dut.pop = 1; break;
    case REG_EVT_LO: dut.value = dut.latch; break;
    case REG_EVT_HI: dut.value = dut.latch >> 32; break;
    case REG_STATUS: dut.value = status | (dut.level << 16); break;
    default: throw std::runtime_error("unknown register");
    }
    // A simultaneous insertion takes effect after the sampled word.
    const unsigned action = offset == REG_STATUS ? 0 : row[reads + 1];
    cycle(action == 1, reads + 3);
    if (dut.read || dut.rvalid) throw std::runtime_error("bad read latency");
    cycle(0, 0);
    const uint32_t word = dut.rdata;
    if (word != words[reads]) throw Mismatch{offset, words[reads], word};
    ++reads;
    // Hold every EVT response. The mutant pops again on the first
    // stalled edge. Subsequent words or the final state must expose it.
    unsigned stalls = offset == REG_EVT ? 2 : (row[0] + reads) % 5;
    for (;;) {
        if (!dut.rvalid || dut.rresp || dut.rdata != word || dut.read || dut.arready)
            throw std::runtime_error("bad AXI reply under backpressure");
        if (!stalls) break;
        dut.pop = duplicate && offset == REG_EVT && stalls == 2;
        cycle(0, 0);
        --stalls;
    }
    dut.rready = 1;
    cycle(0, 0);
    dut.rready = 0;
    if (dut.rvalid || dut.read) throw std::runtime_error("duplicate reply");
    // Resets and loss of lock occur between completed driver reads.
    const uint32_t delivered = fault && offset == REG_EVT_HI && dut.level ? dut.next_hi : word;
    if (action == 2) {
        status = 0x200;
        cycle(2, 0);
    } else if (action == 3) {
        status = (status & ~1u) | 8u;
    }
    return delivered;
}

int main(int argc, char **argv)
{
    fault = argc == 2 && !std::strcmp(argv[1], "fault");
    duplicate = argc == 2 && !std::strcmp(argv[1], "duplicate");
    unsigned cases = 0, mismatches = 0, detected = 0;
    while (std::cin >> row[0]) {
        for (int i = 1; i < 12; ++i)
            if (!(std::cin >> row[i])) return 1;
        length = row[5] ? 4u : 1u;
        for (unsigned i = 0; i < length; ++i)
            if (!(std::cin >> offsets[i] >> words[i])) return 1;
        dut.arvalid = dut.rready = 0;
        cycle(2, 0);
        for (unsigned i = 0; i < row[0]; ++i) cycle(1, i);
        reads = 0;
        status = row[4] & 0x3ffu;
        uint64_t fields[4] = {};
        ++cases;
        unsigned result;
        try {
            result = driver_pop(fields);
        } catch (const Mismatch &m) {
            if (!duplicate) {
                std::cerr << "transaction " << cases << " at 0x" << std::hex << m.offset
                          << " expected 0x" << m.expected << " got 0x" << m.actual << '\n';
                return 1;
            }
            ++detected;
            continue;
        }
        if (result != row[5] || reads != length ||
            dut.latch != row[10] || dut.level != row[11]) {
            if (!duplicate) return 1;
            ++detected;
            continue;
        }
        if (result == 1 && !std::equal(fields, fields + 4, row + 6)) {
            if (!fault || (fields[3] >> 32) == (row[9] >> 32)) return 1;
            ++mismatches;
        }
    }
    std::cout << cases << " transactions, " << mismatches << " wrong high words, "
              << detected << " duplicate pops detected\n";
    return cases == 4 + 3 * 4 * 4 * 4 * 7 && fault == (mismatches != 0) && duplicate == (detected != 0) ? 0 : 1;
}
