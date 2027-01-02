"""Group nearby transitions in slow square-wave bursts from read.c."""
from collections import Counter
import statistics
import struct
import sys


def bursts(path):
    with open(path, 'rb') as f:
        while buf := f.read(16384):
            if len(buf) != 16384:
                raise ValueError("short capture")
            groups = []
            last = buf[0] & 1
            for k, (word,) in enumerate(struct.iter_unpack('<Q', buf)):
                diff = ((word << 1 | last) ^ word) & 0xffffffffffffffff
                last = word >> 63
                while diff:
                    i = (diff & -diff).bit_length() - 1
                    diff &= diff - 1
                    pos = k * 64 + i
                    if not groups or pos - groups[-1][-1] > 32:
                        groups.append([])
                    groups[-1].append(pos)
            yield buf[0] & 1, groups


def report(path):
    counts, lengths, widths, bins = (Counter() for _ in range(4))
    intervals = []
    for first, groups in bursts(path):
        counts[len(groups)] += 1
        rise = []
        level = first
        for g in groups:
            lengths[len(g)] += 1
            widths[g[-1] - g[0]] += 1
            if len(g) % 2 == 0:
                continue
            # Replace an odd transition cluster by the edge that preserves
            # the number of high samples, including across a word boundary.
            n = sum(g[::2]) - sum(g[1::2])
            if not level:
                rise.append(n)
                bins[n % 64] += 1
            level ^= 1
        intervals.extend(b - a for a, b in zip(rise, rise[1:]))
    if not counts:
        raise ValueError("empty capture")
    print(path, 'groups per burst', counts, 'total', sum(lengths.values()))
    print('transitions per group', lengths, 'span in samples', widths)
    if intervals:
        print('rising intervals in nominal samples, mean and population SD',
              statistics.mean(intervals), statistics.pstdev(intervals))
        print('rising bins occupied', len(bins), 'min/max counts',
              min(bins.values()), max(bins.values()))


if __name__ == '__main__':
    for path in sys.argv[1:]:
        report(path)
