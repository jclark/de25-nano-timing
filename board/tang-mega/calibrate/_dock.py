#!/usr/bin/env python3
"""Capture or restore a complete set of Dock corrections on an idle device."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import tempfile

# Socket order J8, J9, followed by the three J13 lanes.
OSIDES_SAMPLES = (64, 64, 8, 8, 8, 64, 64, 8, 14, 14, 14)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read(path):
    return path.read_text().strip()


def write(path, text):
    with path.open("w") as f:
        f.write(text + "\n")
    require(read(path) == text, f"readback failed for {path}")


def snapshot(dev):
    return {p.name: {k: read(p/k) for k in ("bin_centers", "skew", "prescaler")
                     if k != "prescaler" or (p/k).exists()}
            for p in sorted(dev.glob("channel[0-9]*"))}


def validate(rows, channels, bins):
    require(bins in (14, 64), "wrong table size")
    require(isinstance(rows, dict) and set(rows) == {f"channel{i}" for i in range(channels)},
            "wrong channel set")
    for name, row in rows.items():
        keys = {"bin_centers", "skew"}
        if name in ("channel8", "channel9"):
            keys.add("prescaler")
            require(isinstance(row, dict) and row.get("prescaler") in ("1", "10000", "10000000"),
                    "missing or invalid prescaler")
        require(isinstance(row, dict) and set(row) == keys, "incomplete row")
        values = row["bin_centers"].split(" ")
        require(len(values) == bins and all(re.fullmatch(r"-?[0-9]+\.[0-9]{1,10}", v)
                                          for v in [*values, row["skew"]]), "bad values")


def restore(dev, rows, bins):
    previous = snapshot(dev)
    validate(previous, 11, bins)
    validate(rows, 11, bins)
    changed = []
    try:
        for name, row in rows.items():
            for key in previous[name]:
                if row[key] != previous[name][key]:
                    changed.append((dev/name/key, previous[name][key]))
                    write(dev/name/key, row[key])
        require(snapshot(dev) == rows, "corrections changed")
    except BaseException:
        for path, old in reversed(changed):
            if read(path) != old:
                write(path, old)
        raise


def save(path, state):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
        json.dump(state, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)


def identify(bdf, manifest):
    params = Path("/sys/module/ptp_jclark_mctc_pci/parameters")
    require(re.fullmatch(r"[0-9a-f]{4}:[0-9a-f]{2}:[01][0-9a-f]\.[0-7]", bdf), "bad BDF")
    dev = Path("/sys/bus/pci/devices") / bdf
    require((dev/"driver").resolve().name == "ptp-jclark-mctc" and
            read(params/"pci_bdf") == bdf and read(params/"image_id") == manifest["image_id"],
            "wrong device or build")
    require(manifest["pci_id"] == "22c2:4d43" and read(dev/"vendor") == "0x22c2" and
            read(dev/"device") == "0x4d43", "wrong PCI identity")
    layout(manifest)
    return dev


def layout(manifest):
    if manifest["bins"] == 64:
        require(manifest["inputs"] == "AA19 AA20 AB21 Y21 R18 P16 T21 P19 C13 A13".split() and
                manifest["skew"] == "C14" and manifest["perout"] == "E13" and
                manifest["samples_per_tick"] == list(OSIDES_SAMPLES), "wrong mixed layout")
    else:
        require(manifest["bins"] == 14 and "samples_per_tick" not in manifest and
                manifest["inputs"] == "P19 R19 T21 U21 P16 R17 R18 T18 E19 B20".split() and
                manifest["skew"] == "A15" and manifest["perout"] == "C18", "wrong serial layout")
    require(manifest["part"] == "GW5AST-138C" and manifest["board"] == "neo-dock-31005" and
            manifest["frequency"] == 100000000 and "perout_copy" not in manifest and
            manifest["divmask"] == 0x300 and manifest["nref"] == 0 and
            manifest["mctc"] == 3 and manifest["internal"] == 1 and
            manifest["automatic"] is False and "trial" not in manifest, "wrong layout")
    return manifest["bins"]


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("action", choices=("save", "restore"))
    cli.add_argument("bdf")
    cli.add_argument("manifest", type=Path)
    cli.add_argument("file", type=Path)
    args = cli.parse_args()
    manifest = json.loads(read(args.manifest))
    with open("/run/lock/mctc-dock.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        dev = identify(args.bdf, manifest)
        rows = snapshot(dev)
        validate(rows, len(manifest["inputs"]) + manifest["internal"], manifest["bins"])
        state = dict(bdf=args.bdf, manifest=manifest)
        if args.action == "save":
            save(args.file, dict(state, rows=rows))
        else:
            data = json.loads(read(args.file))
            wanted = data.pop("rows")
            require(data == state, "different slot or image")
            restore(dev, wanted, manifest["bins"])


if __name__ == "__main__":
    main()
