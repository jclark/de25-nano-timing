"""The calibration file: writing it, reading it and applying it."""

from decimal import Decimal, ROUND_HALF_UP
import errno
import os
import socket
import sys
import time

from . import CalError, boards, ptp


def render(results, device, now):
    lines = [
        "# Skew of the MCTC's timestamp inputs, in nanoseconds, for rising edges.",
        "# Positive: the input reports an edge later than the reference does.",
        "# Apply on the same board with the same FPGA image: sudo ./mctc-skew load FILE",
        "# Measured %s on %s" % (time.strftime("%Y-%m-%d %H:%M:%S %z", now),
                                 socket.gethostname()),
    ]
    if results["repeat"]:
        lines.append("# The reference changed by %+.1f ps between the first and last "
                     "measurement." % results["repeat"]["change"])
    if device.dry_run:
        lines += ["# DRY RUN: these numbers are invented.", "dry-run yes"]
    lines += ["source " + device.source.name,
              "core-version " + device.build["version"],
              "fpga-sha256 " + device.build["fpga_sha256"],
              "reference channel%d" % results["reference"]]
    if "path_id" in device.build:
        lines.append("path-id " + device.build["path_id"])
    for row in results["channels"]:
        if "skew" in row:
            lines.append("channel%d %.4f  # %s" % (
                row["channel"], row["skew"] / 1000, device.board.input_name(row["channel"])))
    return "\n".join(lines) + "\n"


def parse(text):
    head, skew = {}, {}
    for n, line in enumerate(text.splitlines(), 1):
        words = line.split("#")[0].split()
        if not words:
            continue
        if len(words) != 2:
            raise CalError("line %d: expected a name and a value" % n)
        key, value = words
        if key.startswith("channel") and key[7:].isdecimal():
            whole, dot, frac = value.lstrip("+-").partition(".")
            if (len(value) - len(value.lstrip("+-")) > 1 or not dot or
                    not whole.isdecimal() or not frac.isdecimal() or len(frac) > 10):
                raise CalError("line %d: bad skew %s" % (n, value))
            skew[int(key[7:])] = value
        else:
            head[key] = value
    if not skew:
        raise CalError("no channels in the file")
    return head, skew


def skew_q32(text):
    return int((Decimal(text) * (1 << 32)).to_integral_value(rounding=ROUND_HALF_UP))


def load(args):
    with open(args.file) as f:
        head, skew = parse(f.read())
    if "dry-run" in head:
        raise CalError("this file is from a dry run and its numbers are invented")
    sysfs = ptp.sysfs(os.stat(ptp.MCTC_DEV))
    board = boards.identify(sysfs)
    verify = callable(board.build_info)
    if verify:
        build = ptp.read_build(board, sysfs)
        if (head.get("path-id") != build["path_id"] or
                head.get("fpga-sha256") != build["fpga_sha256"] or
                head.get("source") not in {s.name for s in board.sources} or
                not skew.keys() <= set(board.inputs)):
            raise CalError("wrong card, image, bin tables or signal path")
    elif "path-id" in head:
        raise CalError("the file is for another board")
    elif not args.force and head.get("fpga-sha256") != ptp.read_build(board)["fpga_sha256"]:
        raise CalError("the file is for another FPGA image (core %s). Calibrate again, or "
                       "use --force." % head.get("core-version", "unknown"))
    failed = False
    for ch, value in sorted(skew.items()):
        try:
            with open("%s/channel%d/skew" % (sysfs, ch), "w") as f:
                f.write(value + "\n")
            if verify:
                with open("%s/channel%d/skew" % (sysfs, ch)) as f:
                    actual = f.read().strip()
                if skew_q32(actual) != skew_q32(value):
                    raise CalError("channel%d: skew readback mismatch" % ch)
            print("channel%d %s" % (ch, value))
        except OSError as e:
            failed = True
            hint = " (a program is using the channel)" if e.errno == errno.EBUSY else ""
            print("channel%d: %s%s" % (ch, e.strerror, hint), file=sys.stderr)
    if failed:
        raise CalError("some channels were not set")
