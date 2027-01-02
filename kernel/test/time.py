#!/usr/bin/env python3
"""Compare the production Q32 calculations with unbounded integers."""
from ctypes import CDLL, POINTER, c_int32, c_int64, c_uint32, c_uint64
from pathlib import Path
import random
import subprocess
import tempfile

S = 1 << 32
MAX_NS = (1 << 63) - 1
MAX_TICK = (1 << 64) - 1
PERIOD = 5 * S // 2
rng = random.Random(42)


def build(directory, frac, legacy):
    obj = Path(directory) / (str(legacy) + ("frac.so" if frac else "stock.so"))
    flags = ["-DPTP_TIMESTAMP_FRAC=32"] if frac else []
    if legacy:
        flags.append("-DMCTC_LONG_DIV")
    subprocess.run(["cc", "-O2", "-shared", "-fPIC", "-Wall", "-Wextra", "-Werror",
                    *flags, Path(__file__).with_suffix(".c"), "-o", obj], check=True)
    lib = CDLL(str(obj))
    lib.stamp.argtypes = [c_uint64, c_uint64, c_uint32, c_uint64, c_uint64, c_uint32, c_int64,
                          c_uint64, POINTER(c_uint64), POINTER(c_int32)]
    lib.target.argtypes = [c_uint64, c_uint64, c_uint32, c_uint64, c_uint64, POINTER(c_uint64)]
    lib.cycles.argtypes = [c_uint64, c_uint64]
    lib.cycles.restype = c_uint64
    lib.centers.argtypes = [POINTER(c_int64), POINTER(c_uint32), c_uint32, c_uint64]
    return lib


def check_time(a, ns, f, rate, tick, phase, base, wanted, skew=0):
    time = ns*S + f + (tick-a)*rate + phase*rate//65536 + (-skew)*rate//base
    rounded = (time + S//2)//S
    target = a + ((wanted-ns)*S - f + rate//2)//rate
    for index, lib in enumerate(libs):
        patched = index % 2
        out, residual = c_uint64(), c_int32()
        ok = lib.stamp(a, ns, f, rate, tick, phase, skew, base, out, residual)
        assert ok == (time >= 0 and rounded <= MAX_NS)
        if ok:
            assert out.value == rounded
            assert residual.value == (time - rounded*S if patched else 0)
        ok = lib.target(a, ns, f, rate, wanted, out)
        assert ok == (ns*S + f <= wanted*S and wanted <= MAX_NS and target <= MAX_TICK)
        if ok:
            assert out.value == target


def encode(center):
    return min(65535, (center*65536 + PERIOD//2)//PERIOD)


def check_cycles(base, tick):
    wanted = tick*base//S
    if wanted <= MAX_NS:
        for lib in libs:
            assert lib.cycles(base, tick) == wanted


def table(counts, period=PERIOD):
    n = len(counts)
    out = (c_int64*n)()
    total = sum(counts)
    for lib in libs:
        ret = lib.centers(out, (c_uint32*n)(*counts), n, period)
        assert (ret == 0) == (total >= 4096)
        if ret == 0:
            for i, count in enumerate(counts):
                center = ((2*sum(counts[:i]) + count)*period + total)//(2*total)
                assert out[i] == min(center, period-1)
    return out


with tempfile.TemporaryDirectory() as tmp:
    libs = [build(tmp, frac, old) for old in (False, True) for frac in (False, True)]
    four = table([1024, 1024, 512, 1536])
    eight = table([512]*8)
    for center in table([512]*12):
        check_time(100, 999999998, 0, PERIOD, 100, encode(center), PERIOD, 10**9)
    for n in [1, 3, 100, 128]:
        table([S-1-i for i in range(n)])
    table([0]*4)
    table([1, 2, 3])
    table([0, 4095, 0])
    table([1024, 0, 4096])
    sparse = table([0, 0, 1024, 0, 0, 3072, 0, 0])
    assert sparse[:] == [0, 0, PERIOD//8, PERIOD//4, PERIOD//4, 5*PERIOD//8, PERIOD-1, PERIOD-1]
    table([4096] + [0]*127)
    table([S-1, S-1, 1], S)  # A nonempty final bin can also round to the end.
    for center in sparse:
        check_time(100, 999999998, 0, PERIOD, 100, encode(center), PERIOD, 10**9)
    check_time(100, 999999998, 0, PERIOD, 100, encode(four[3]), PERIOD, 10**9)
    check_time(102, 1000000003, 0, PERIOD, 101, encode(eight[5]), PERIOD, 10**9)
    for skew in [1, -1, PERIOD, -PERIOD, 3*S, -3*S, MAX_NS, -MAX_NS-1]:
        for rate in [PERIOD-1, PERIOD, PERIOD+1]:
            for ns in [0, 10**9, MAX_NS]:
                check_time(1, ns, 0, rate, 1, 0, PERIOD, ns, skew)
                check_time(1, ns, S//2, rate, 1, 65535, PERIOD, ns, skew)
    for frac in [0, S//2-1, S//2, S//2+1, S-1]:
        for a in [0, 1, MAX_TICK]:
            for tick in [0, 1, MAX_TICK]:
                check_time(a, 999999999, frac, S, tick, 0, S, 10**9)
                check_time(a, MAX_NS, frac, PERIOD, tick, 0, PERIOD, MAX_NS)
    for _ in range(10000):
        hz = rng.choice([10**6, 123456789, 400000000, 10**9])
        base = (10**9*S + hz//2)//hz
        rate = base + rng.randint(-base//1000, base//1000)
        a = rng.randrange(10**18)
        ns = rng.randrange(MAX_NS)
        check_time(a, ns, rng.randrange(S), rate, a + rng.randint(-10**9, 10**9),
                   rng.randrange(65536), base, rng.randint(ns, MAX_NS),
                   rng.randint(-3*base, 3*base))
    for hz in [10**6, 123456789, 400000000, 10**9]:
        base = (10**9*S + hz//2)//hz
        for tick in [0, 1, 2, 3, MAX_NS*S//base, MAX_NS*S//base + 1, MAX_TICK]:
            check_cycles(base, tick)
        for _ in range(1000):
            check_cycles(base, rng.randrange(MAX_TICK))
    print("Q32 calibration, skew, event, target and cycle checks passed with both PTP layouts")
