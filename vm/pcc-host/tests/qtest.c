/* qtest -- probe whether the FPGA microcode implements the QUOT op (0xE3):
 * ANSI truncating division/remainder, vs the floor-semantics div/mod.
 * quot modes: 0=shr 1=quo 2=and 3=rem.
 * If the hardware lacks the op this TRAPs (invld instruction) -- that
 * outcome is the answer too.  VERIFIED 2026-08-25: the OneChipBook
 * microcode implements it (ALL PASS on the board). */
int quo(a, b)
int a, b;
{
 asm(" llw 5");
 asm(" llw 6");
 asm(" quot 1");
 asm(" rtn");
 return 0; /* not reached */
}

int rem(a, b)
int a, b;
{
 asm(" llw 5");
 asm(" llw 6");
 asm(" quot 3");
 asm(" rtn");
 return 0; /* not reached */
}

int fails;
ck(name, got, want)
char *name;
int got, want;
{
 if (got != want) { fails++; printf("FAIL %s: %d want %d\n", name, got, want); }
}

main()
{
 ck("q1", quo(-77, 4), -19);   /* ANSI trunc, NOT floor's -20 */
 ck("q2", quo(77, 4), 19);
 ck("r1", rem(-77, 8), -5);    /* ANSI trunc, NOT floor's 3 */
 ck("r2", rem(77, 8), 5);
 if (fails) printf("QTEST: %d FAILURES\n", fails);
 else printf("QTEST: ALL PASS -- hardware quot is ANSI\n");
 return 0;
}
