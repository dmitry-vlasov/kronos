/* fltest -- float relationals as values AND in branches (fcmp path) */
int fails;
ck(name, got, want) char *name; int got, want; {
 if (got != want) { fails++; printf("FAIL %s: %d want %d\n", name, got, want); }
}
main()
{
 double a, b;
 int r;
 a = 2.5; b = -1.5;
 ck("flt1", a > b, 1);   ck("flt0", a < b, 0);
 ck("fle", b <= a, 1);   ck("feq", a == 2.5, 1);
 ck("fne", a != b, 1);   ck("fneg", b < 0.0, 1);
 r = (a > 0.0) + (b > 0.0);
 ck("fsum", r, 1);
 if (b < 0.0) r = 7; else r = 8;
 ck("fif", r, 7);
 if (fails) printf("FLTEST: %d FAILURES\n", fails);
 else printf("FLTEST: ALL PASS\n");
 return 0;
}
