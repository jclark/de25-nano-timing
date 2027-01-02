#!/usr/bin/env python3
"""Measure the relative delay (skew) of the MCTC's timestamp inputs.

    sudo ./mctc-skew                 guide the user from a web page
    ./mctc-skew --dry-run [BOARD]    the same with a simulated board
    sudo ./mctc-skew load FILE       apply a saved calibration

build.sh makes mctc-skew from this file and the rest of the program.
Python standard library only. See README.md.
"""

import argparse
import os
import signal
import sys
import threading

from skewcal import CalError, boards, calfile, ptp, sim, web
from skewcal.session import Session

DRY_RUN_BOARD = "de25-nano"


def drop_root():
    """Go back to the user who ran sudo, who then also owns the results.

    Call it once the devices are open. Nothing after that needs root.
    """
    uid, gid = int(os.environ.get("SUDO_UID", 0)), int(os.environ.get("SUDO_GID", 0))
    if os.geteuid() == 0 and uid:
        os.setgroups([])
        os.setgid(gid)
        os.setuid(uid)


def interrupt(*_):
    raise KeyboardInterrupt


def calibrate(args):
    if args.offline_pci:
        board = boards.identify(ptp.sysfs(os.stat(ptp.MCTC_DEV)))
        if not board.offline or args.dry_run or args.reclaim:
            raise CalError("offline PCI requires a supported idle PCI clock")
        return board.offline(board, args, serve)
    device = (sim.Device(boards.load()[args.dry_run], args.source) if args.dry_run
              else ptp.Device(args.reclaim, args.source))
    serve(args, device)


def serve(args, device):
    drop_root()
    session = Session(device, args.pairs, os.path.abspath(args.output))
    signal.signal(signal.SIGTERM, interrupt)
    worker = threading.Thread(target=session.run)
    worker.start()
    try:
        web.serve(session, args.bind, args.port)        # the front end
    except KeyboardInterrupt:
        pass
    finally:
        session.quit = True
        worker.join()


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "load":
        p = argparse.ArgumentParser(prog="mctc-skew load", description="Apply a saved calibration.")
        p.add_argument("file")
        p.add_argument("--force", action="store_true",
                       help="load a file made with another FPGA image")
        return calfile.load(p.parse_args(sys.argv[2:]))
    known = boards.load()
    sources = list(dict.fromkeys(s.name for b in known.values() for s in b.sources))
    p = argparse.ArgumentParser(
        prog="mctc-skew",
        description="Measure the skew of the MCTC's inputs, guided by a web page.",
        epilog="To apply a saved calibration: mctc-skew load FILE")
    p.add_argument("--source", choices=sources,
                   help="ring with variable or fixed division, or Ethernet PHC "
                        "(default: ring if available, otherwise ethernet)")
    p.add_argument("--dry-run", nargs="?", const=DRY_RUN_BOARD, choices=list(known),
                   metavar="BOARD",
                   help="simulate a board: needs no hardware and no root "
                        "(%s, default %s)" % (", ".join(known), DRY_RUN_BOARD))
    p.add_argument("--bind", default="0.0.0.0", metavar="ADDRESS",
                   help="address to serve on (default: all, so the local network can connect)")
    p.add_argument("--port", type=int, default=8080)
    p.add_argument("--output", default=".", metavar="DIR", help="where to save the results")
    p.add_argument("--pairs", type=int, default=2000,
                   help="edges to average for each input (default 2000)")
    p.add_argument("--offline-pci", action="store_true",
                   help="detach an idle PCI clock for raw capture and rebind on exit")
    p.add_argument("--reclaim", action="store_true",
                   help="use channels that are already enabled, for example after a crash")
    args = p.parse_args()
    if args.pairs < 10:
        p.error("--pairs needs at least 10 edges")
    calibrate(args)


if __name__ == "__main__":
    try:
        main()
    except (CalError, OSError) as e:
        sys.exit("mctc-skew: %s" % e)
