/* littest -- verify the strcpy-of-LITERAL intrinsic (aopt R10):
 * aligned fast path (guarded inline move + static tail), misaligned
 * fallback path (the real call), exact-multiple-of-4 lengths, short
 * literals, canaries against overrun, and literals with octal escapes.
 */
int fails;
char buf[80];
char *strcpy();
int strcmp();

ck(name, cond)
char *name;
int cond;
{
 if (!cond) { fails++; printf("FAIL %s\n", name); }
}

wipe()
{
 int i;
 for (i = 0; i < 80; i++) buf[i] = 0x55;
}

/* The fast path must leave the expression stack EMPTY.  `store` flushes the
   WHOLE stack into the callee's frame, so anything the intrinsic forgets to
   pop shifts every argument of the NEXT call by that many slots.  A literal
   under 4 bytes emits no `move`, and R10 used to push the move's two word
   addresses anyway -- which is how clib's tmpnam (strcpy(p, "") then
   strcat(p, seed2)) handed strcat a POOL WORD ADDRESS as its destination and
   let it scribble over a loaded module (fixed 2026-08-29). */
argck(name, a, b)
char *name;
int a, b;
{
 if (a != 11 || b != 22) {
  fails++;
  printf("FAIL %s: args a=%d b=%d want 11 22\n", name, a, b);
 }
}

main()
{
 char *p;
 int i;

 /* aligned dst, 30 chars + NUL = 31 bytes (7 words + 3 tail) */
 wipe();
 strcpy(buf, "DHRYSTONE PROGRAM, SOME STRING");
 ck("a30", strcmp(buf, "DHRYSTONE PROGRAM, SOME STRING") == 0);
 ck("a30n", buf[30] == 0);
 ck("a30c", buf[31] == 0x55 && buf[40] == 0x55);   /* canary intact */

 /* aligned dst, 3 chars + NUL = 4 bytes exactly (1 word, no tail) */
 wipe();
 strcpy(buf, "abc");
 ck("a3", buf[0]=='a' && buf[1]=='b' && buf[2]=='c' && buf[3]==0);
 ck("a3c", buf[4] == 0x55);

 /* aligned dst, short literal (all-tail, no move) */
 wipe();
 strcpy(buf, "xy");
 ck("a2", buf[0]=='x' && buf[1]=='y' && buf[2]==0 && buf[3]==0x55);

 /* empty literal */
 wipe();
 strcpy(buf, "");
 ck("a0", buf[0]==0 && buf[1]==0x55);

 /* MISALIGNED dst -> the guard must take the fallback call */
 for (i = 1; i <= 3; i++) {
  wipe();
  p = buf + i;
  strcpy(p, "HELLO WORLD FROM THE SLOW PATH!");
  ck("m", strcmp(p, "HELLO WORLD FROM THE SLOW PATH!") == 0);
  ck("mc", buf[0] == 0x55);                        /* underrun canary */
  ck("mn", p[31] == 0);
 }

 /* literal with an octal escape (newline) */
 wipe();
 strcpy(buf, "line\012end");
 ck("esc", buf[4] == 10 && buf[8] == 0 && strcmp(buf, "line\012end") == 0);

 /* the copy must not leak expression-stack words into the next call */
 wipe(); strcpy(buf, "");     argck("args0", 11, 22);
 wipe(); strcpy(buf, "x");    argck("args1", 11, 22);
 wipe(); strcpy(buf, "xy");   argck("args2", 11, 22);
 wipe(); strcpy(buf, "abc");  argck("args3", 11, 22);
 wipe(); strcpy(buf, "abcd"); argck("args4", 11, 22);
 wipe(); strcpy(buf, "abcdefg"); argck("args7", 11, 22);
 wipe(); p = buf + 1; strcpy(p, ""); argck("args0m", 11, 22);

 /* return value must still be dst -- value context is NOT rewritten,
    so this exercises the untouched call path */
 wipe();
 p = strcpy(buf, "RETVAL");
 ck("ret", p == buf && strcmp(buf, "RETVAL") == 0);

 if (fails) printf("LITTEST: %d FAILURES\n", fails);
 else printf("LITTEST: ALL PASS\n");
 return 0;
}
