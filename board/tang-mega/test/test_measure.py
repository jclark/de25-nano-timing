import unittest

from measure import Loopback, Q, SECOND, summarize


class Measurements(unittest.TestCase):
    def setUp(self):
        base = 1730000000 * SECOND
        self.rates = {0: 1, 8: 1, 9: 1000}
        self.data = {ch: [base + ch*Q//4 + (n*(SECOND+20000*Q+ch*Q)+rate//2)//rate
                          for n in range(8*rate)]
                     for ch, rate in self.rates.items()}

    def test_rates(self):
        result = summarize(self.data, self.rates, 8)
        self.assertEqual(result[0]["period_ns"], 1000020000)
        self.assertAlmostEqual(result[8]["phase_ns"][0], 2/1.00002)
        self.assertAlmostEqual(result[9]["drift_ns_s"], 9/1.00002)
        result = summarize(self.data, {8: 1, 9: 1000}, 8)
        self.assertAlmostEqual(result[9]["drift_ns_s"], 1/1.000020008)

    def test_host_window(self):
        data = {9: self.data[9][:-2]}
        self.assertEqual(summarize(data, {9: 1000}, 8)[9]["count"], 7998)
        with self.assertRaisesRegex(ValueError, "too few"):
            summarize(data, {9: 1000}, 9)

    def test_loopback(self):
        loop = Loopback()
        loop.target = 1730000000999999999
        edges = [loop.target*Q + n*SECOND + 8*Q + Q//4 for n in range(6)]
        self.assertEqual(loop.check(edges, 6), dict(min_ns=8.25, max_ns=8.25, stddev_ns=0))
        for count in (5, 7):
            with self.assertRaisesRegex(ValueError, "pulses"):
                loop.check(edges, count)
        edges[0] += 22*Q
        with self.assertRaisesRegex(ValueError, "target"):
            loop.check(edges, 6)

    def test_pmod(self):
        loop = Loopback(1, 1000)
        loop.target = 1730000000999999999
        edges = [(loop.target + n*1000000 + 7)*Q + (n%2)*Q//4 for n in range(1000)]
        self.assertEqual(loop.check(edges, 1000),
                         dict(min_ns=7, max_ns=7.25, stddev_ns=0.125))
        with self.assertRaisesRegex(ValueError, "pulses"):
            loop.check(edges[1:], 1000)

    def test_slip(self):
        for offset in (100, -100, 1000000):
            data = dict(self.data)
            data[9] = [t + (i >= 1234)*offset*Q for i, t in enumerate(data[9])]
            with self.assertRaisesRegex(ValueError, "outlier"):
                summarize(data, self.rates, 8)

    def test_absent(self):
        self.data[8] = []
        with self.assertRaisesRegex(ValueError, "too few"):
            summarize(self.data, self.rates, 8)
