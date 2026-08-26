int err(a, b, c) int a, b, c; { return a; }
main()
{
 int i, s;
 s = 0;
 for (i = 0; i < 40; i++)
  s += err(1);          /* 1 arg to a 3-ary: legal 1988 K&R practice */
 printf("AMTEST: s=%d\n", s);
 if (s == 40) printf("AMTEST: ALL PASS\n");
 else printf("AMTEST: FAIL\n");
 return 0;
}
