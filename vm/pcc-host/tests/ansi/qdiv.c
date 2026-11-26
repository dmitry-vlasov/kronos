/* qdiv -- compiled with pcc -q: signed / and % truncate toward zero (ANSI),
   through the QUOT instruction (E3h 1 = quotient, 3 = remainder) */
#include <stdio.h>
static int bad;
static void eq(int got, int want, const char *what)
{
	if (got != want) { printf("FAIL %s = %d, want %d\n", what, got, want); bad++; }
}
int vol(int x) { return x; }    /* keeps the compiler from folding */
int main(void)
{
	int a = vol(-77), b = vol(4), c = vol(8), x;
	unsigned u = (unsigned)vol(77);
	eq(a / b, -19, "-77/4");     eq(a % c, -5, "-77%8");
	eq(vol(77) / vol(-4), -19, "77/-4"); eq(vol(77) % vol(-8), 5, "77%-8");
	eq(a / vol(-4), 19, "-77/-4"); eq(a % vol(-8), -5, "-77%-8");
	eq(vol(77) / b, 19, "77/4"); eq(vol(77) % c, 5, "77%8");
	eq(a / 2, -38, "-77/2 const"); eq(a % 2, -1, "-77%2 const");
	eq(a / 16, -4, "-77/16 const"); eq(a % 16, -13, "-77%16 const");
	x = a; x /= 4; eq(x, -19, "x/=4"); x = a; x %= 4; eq(x, -1, "x%=4");
	eq((int)(u / 4), 19, "unsigned 77/4"); eq((int)(u % 8), 5, "unsigned 77%8");
	eq(vol(-65536 * 3) / 65536, -3, "fixed -3.0/1.0"); eq(vol(-1) / 2, 0, "-1/2");
	printf(bad ? "QDIV FAIL %d\n" : "QDIV PASS\n", bad);
	return 0;
}
