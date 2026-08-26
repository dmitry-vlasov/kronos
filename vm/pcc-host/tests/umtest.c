/* umtest -- unsigned MOD 2^n -> AND reduction (P2), plus the PLATFORM's
 * signed division semantics pinned down.
 */
int fails;
ck(name, got, want) char *name; int got, want; {
 if (got != want) { fails++; printf("FAIL %s: %d want %d\n", name, got, want); }
}
main()
{
 unsigned u;
 int s;
 u = 77; s = -77;
 ck("um8", u % 8, 5);   ck("um2", u % 2, 1);
 ck("um16", u % 16, 13); ck("um1", u % 1, 0);
 u = 0x80000005;
 ck("umtop", (int)(u % 4), 1);       /* top bit set: AND must still work */
 /* PLATFORM NOTE: the Kronos div/mod ops are FLOOR (Modula) semantics --
    -77/4 = -20, -77%8 = 3 -- not ANSI truncation (-19/-5).  K&R leaves
    negative division machine-dependent, so this is conforming here; the
    `quot` op would give ANSI semantics if ever needed. */
 ck("sm8", s % 8, 3);                /* signed stays on real (floor) MOD */
 ck("sd4", s / 4, -20);              /* signed div untouched (floor) */
 if (fails) printf("UMTEST: %d FAILURES\n", fails);
 else printf("UMTEST: ALL PASS\n");
 return 0;
}
