#!/usr/bin/env python3
"""skew.py with the tests' own board added: skew_testboard.py --dry-run testboard"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import skew                     # noqa: E402
from skewcal import boards      # noqa: E402

boards.__path__.append(os.path.join(HERE, "boards"))

if __name__ == "__main__":
    skew.main()
