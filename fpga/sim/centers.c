// Compare the RTL's frozen histogram with the interface 0.1 calculation.
#include <stdint.h>
#include <assert.h>
extern int centers(int64_t *, uint32_t *, unsigned, uint64_t);

uint64_t reference_center(unsigned n, unsigned k)
{
	uint32_t counts[128];
	int64_t expected[128];

	assert(n <= 128 && k < n);
	for (unsigned i = 0; i < n; i++)
		counts[i] = (n == 12 && (i < 2 || i == 4 || i >= 10)) ? 0 : i + 1;
	counts[n / 2] += 4096;
	assert(!centers(expected, counts, n, 10737418240ULL));
	return expected[k];
}
