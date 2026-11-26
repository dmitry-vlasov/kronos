/* qdiv -- compiled with pcc -q: signed / and % truncate toward zero (ANSI),
   through the QUOT instruction (E3h 1 = quotient, 3 = remainder), and
   unsigned comparisons are unsigned (sign bits flipped, then the signed op) */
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
	{
		unsigned big = (unsigned)vol(-16), small = (unsigned)vol(5), ang180 = 0x80000000u, a90 = 0x40000000u;
		eq(big > small, 1, "u big>small"); eq(big < small, 0, "u big<small");
		eq(big >= small, 1, "u big>=small"); eq(big <= small, 0, "u big<=small");
		eq(small < big, 1, "u small<big"); eq(ang180 > a90, 1, "ANG180>ANG90");
		eq(ang180 >= ang180, 1, "ANG180>=ANG180"); eq(ang180 + a90 > ang180, 1, "ANG270>ANG180");
		if (big > small) x = 1; else x = 0; eq(x, 1, "if u big>small");
		if (big <= small) x = 1; else x = 0; eq(x, 0, "if u big<=small");
		if (small >= big) x = 1; else x = 0; eq(x, 0, "if u small>=big");
		if (ang180 + a90 < a90) x = 1; else x = 0; eq(x, 0, "if ANG270<ANG90");
		x = 0; while (small < big && x < 3) x++; eq(x, 3, "while u small<big");
		eq(vol(-1) < vol(1), 1, "signed -1<1 still signed");
	}
	printf(bad ? "QDIV FAIL %d\n" : "QDIV PASS\n", bad);
	return 0;
}
