import contextlib
import io
import unittest

from pairs import compare, frames


class PairTests(unittest.TestCase):
    def setUp(self):
        self.channels = list(range(8))
        self.events = [(ch, bool(n % 2), n*500000 + ch/4)
                       for n in range(10) for ch in reversed(self.channels)]

    def groups(self, events):
        return list(frames(events, self.channels, 500000))

    def test_all_pairs(self):
        train = dict(run="a", groups=self.groups(self.events), channels=self.channels,
                     skew=[i/4 for i in self.channels], build={}, rows=[], half_ns=500000)
        self.assertEqual(len(train["groups"]), 8)
        test = dict(train, run="b", groups=self.groups(
            [(ch, f, t+0.125*(ch == 7)) for ch, f, t in self.events]))
        log = io.StringIO()
        with contextlib.redirect_stdout(log):
            compare(train, test)
        self.assertEqual(len(log.getvalue().splitlines()), 58)
        self.assertIn("0-7 fall 1750.0 125.0 125.0 125.0 125.0 125.0 0.0", log.getvalue())
        with self.assertRaisesRegex(ValueError, "independent"):
            compare(train, train)

    def test_lost_and_duplicate(self):
        for skip in [1, 8, 16, -1]:
            with self.assertRaises(ValueError):
                self.groups(self.events[:21]+self.events[21+skip:])


if __name__ == "__main__":
    unittest.main()
