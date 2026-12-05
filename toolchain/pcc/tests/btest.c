/* btest -- verify relational operators USED AS VALUES (the 1c bare-comparison
 * codegen). Covers ==, !=, <, <=, >, >= in value position, chained uses,
 * function args, array indexing by comparisons, and ! mixed in.
 */
int fails;

ck(name, got, want)
char *name;
int got, want;
{
 if (got != want) { fails++; printf("FAIL %s: got %d want %d\n", name, got, want); }
}

int id(x) int x; { return x; }

main()
{
 int a, b, t[4];
 int r;

 a = 3; b = 5;
 ck("eq0", a == b, 0);  ck("eq1", a == 3, 1);
 ck("ne1", a != b, 1);  ck("ne0", b != 5, 0);
 ck("lt1", a < b, 1);   ck("lt0", b < a, 0);   ck("lt0e", a < 3, 0);
 ck("le1", a <= 3, 1);  ck("le0", b <= a, 0);
 ck("gt1", b > a, 1);   ck("gt0", a > b, 0);   ck("gt0e", a > 3, 0);
 ck("ge1", a >= 3, 1);  ck("ge0", a >= b, 0);
 /* value flows: assignment, argument, arithmetic, index */
 r = (a < b) + (b > a) + (a == 3);
 ck("sum3", r, 3);
 ck("arg", id(a != b), 1);
 t[0] = 10; t[1] = 20; t[2] = 30; t[3] = 40;
 ck("index", t[(a < b) + (b < a)], 20);
 r = (a < b) * 7 - (a > b) * 9;
 ck("arith", r, 7);
 /* negations */
 ck("not1", !(a == b), 1);  ck("not0", !(a != b), 0);
 ck("notv", !a, 0);  ck("notz", !(a - 3), 1);
 /* comparisons of expressions incl. calls */
 ck("call1", id(a) == 3, 1);
 ck("call2", id(a) < id(b), 1);
 /* boolean of boolean */
 ck("bb", (a < b) == 1, 1);
 ck("bb0", (a > b) == 1, 0);
 /* branch contexts must be unchanged */
 if (a < b) r = 1; else r = 0;
 ck("if", r, 1);
 while (a < b) a++;
 ck("while", a, 5);

 if (fails) printf("BTEST: %d FAILURES\n", fails);
 else printf("BTEST: ALL PASS\n");
 return 0;
}
