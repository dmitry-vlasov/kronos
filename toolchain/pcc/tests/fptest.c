/* fptest -- calls through function POINTERS under the E-stack calling
 * convention (m2calls).  The compiler passes (cpp's fastab, pcc's optab,
 * qsort callbacks) live on this path; the original campaign corpus never
 * exercised it once.
 */
int g;

int add1(x)
int x;
{
 g = g + x;
 return x + 1;
}

int mul2(x)
int x;
{
 return x * 2;
}

int two(a, b)
int a, b;
{
 return a * 10 + b;
}

int (*fp)();
int (*tab[3])();

main()
{
 int r, s, t2, fails;

 fails = 0;
 fp = add1;
 r = (*fp)(41);
 if (r != 42 || g != 41) { fails++; printf("FAIL direct-var: %d %d\n", r, g); }
 tab[0] = add1; tab[1] = mul2; tab[2] = two;
 s = (*tab[1])(21);
 if (s != 42) { fails++; printf("FAIL table: %d\n", s); }
 t2 = (*tab[2])(4, 2);
 if (t2 != 42) { fails++; printf("FAIL two-arg: %d\n", t2); }
 if (fails) printf("FPTEST: %d FAILURES\n", fails);
 else printf("FPTEST: ALL PASS\n");
 return 0;
}
