/* wptest -- verify whole-program void elision (aopt R11, AOPT_WHOLEPROG=1).
 * Functions whose results are always dropped lose their li 0/rtn + caller
 * drop pair; functions whose results are USED anywhere must be untouched;
 * mixed-use and real-return-value functions must be untouched.
 * BUILD THIS TEST WITH AOPT_WHOLEPROG=1.
 */
int fails;
int g;

ck(name, got, want)
char *name;
int got, want;
{
 if (got != want) { fails++; printf("FAIL %s: %d want %d\n", name, got, want); }
}

/* result never used anywhere -> eligible for elision */
sideonly(x)
int x;
{
 g = g + x;
}

/* early return path, still never used -> eligible */
early(x)
int x;
{
 if (x < 0) return;
 g = g * 2 + x;
}

/* result USED at one site -> must keep the value ABI */
int used(x)
int x;
{
 return x + 5;
}

/* used at one site, dropped at another -> mixed, must keep */
int mixed(x)
int x;
{
 return x * 3;
}

main()
{
 int r;

 g = 0;
 sideonly(7);
 sideonly(3);
 ck("side", g, 10);
 early(-5);
 ck("early1", g, 10);
 early(4);
 ck("early2", g, 24);
 r = used(10);
 ck("used", r, 15);
 mixed(2);                 /* dropped here */
 r = mixed(4);             /* used here */
 ck("mixed", r, 12);
 ck("ckworks", 1, 1);
 if (fails) printf("WPTEST: %d FAILURES\n", fails);
 else printf("WPTEST: ALL PASS\n");
 return 0;
}
