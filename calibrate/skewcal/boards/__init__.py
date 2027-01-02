"""The boards that the program knows. Each is a module here with a BOARD in it.

In the repository the modules are in the boards' own directories,
board/NAME/calibrate/. A package can put them beside this file instead.
"""

import glob
import importlib
import os
import pkgutil

from .. import CalError

__path__ += sorted(glob.glob(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                          "../../../board/*/calibrate")))


def load():
    """{name: Board} for every board."""
    found = [importlib.import_module("%s.%s" % (__name__, m.name)).BOARD
             for m in pkgutil.iter_modules(__path__) if not m.name.startswith(("test_", "_"))]
    if not found:
        raise CalError("There are no board descriptions. Run the mctc-skew that "
                       "calibrate/build.sh makes.")
    return {b.name: b for b in found}


def identify(device):
    """The board that a device belongs to, from the device's directory in sysfs."""
    for board in load().values():
        if board.matches(device):
            return board
    raise CalError("%s is not on a board that this program knows." % device)
