/* strtest -- verify the word-optimized clib string ops (strlen/strcpy/memcpy)
 * across ALL alignment combinations and lengths 0..69, with 0x55 canaries to
 * catch any block-move overrun.  Prints one FAIL line per defect, then a
 * final verdict line "STRTEST: ALL PASS" / "STRTEST: n FAILURES".
 */
int  strlen();
char *strcpy(), *memcpy();

char src[120], dst[120];
int fails;

fill(p, n)
register char *p;
register int n;
{
 register int i;

 for (i = 0; i < n; i++)
  p[i] = 'A' + i % 26;
 p[n] = 0;
}

main()
{
 int a1, a2, len, i;
 char *s, *d;

 /* --- strlen: every alignment, every length --- */
 for (a1 = 0; a1 < 4; a1++)
  for (len = 0; len < 70; len++) {
   s = src + a1;
   fill(s, len);
   i = strlen(s);
   if (i != len) { fails++; printf("FAIL strlen a%d l%d -> %d\n", a1, len, i); }
  }

 /* --- strcpy: dst align x src align x length, with canaries --- */
 for (a1 = 0; a1 < 4; a1++)
  for (a2 = 0; a2 < 4; a2++)
   for (len = 0; len < 70; len++) {
    s = src + a2; d = dst + a1;
    fill(s, len);
    for (i = 0; i < 110; i++) dst[i] = 0x55;
    if (strcpy(d, s) != d) { fails++; printf("FAIL strcpy ret a%d/%d l%d\n", a1, a2, len); }
    for (i = 0; i < len; i++)
     if (d[i] != s[i]) { fails++; printf("FAIL strcpy data a%d/%d l%d i%d\n", a1, a2, len, i); break; }
    if (d[len] != 0) { fails++; printf("FAIL strcpy nul a%d/%d l%d\n", a1, a2, len); }
    for (i = a1 + len + 1; i < 110; i++)
     if (dst[i] != 0x55) { fails++; printf("FAIL strcpy overrun a%d/%d l%d at %d\n", a1, a2, len, i); break; }
    for (i = 0; i < a1; i++)
     if (dst[i] != 0x55) { fails++; printf("FAIL strcpy underrun a%d/%d l%d\n", a1, a2, len); break; }
   }

 /* --- memcpy: dst align x src align x length, with canaries --- */
 for (a1 = 0; a1 < 4; a1++)
  for (a2 = 0; a2 < 4; a2++)
   for (len = 0; len < 70; len++) {
    s = src + a2; d = dst + a1;
    for (i = 0; i < 110; i++) { src[i] = 'a' + i % 26; dst[i] = 0x55; }
    if (memcpy(d, s, len) != d) { fails++; printf("FAIL memcpy ret a%d/%d l%d\n", a1, a2, len); }
    for (i = 0; i < len; i++)
     if (d[i] != s[i]) { fails++; printf("FAIL memcpy data a%d/%d l%d i%d\n", a1, a2, len, i); break; }
    for (i = a1 + len; i < 110; i++)
     if (dst[i] != 0x55) { fails++; printf("FAIL memcpy overrun a%d/%d l%d at %d\n", a1, a2, len, i); break; }
    for (i = 0; i < a1; i++)
     if (dst[i] != 0x55) { fails++; printf("FAIL memcpy underrun a%d/%d l%d\n", a1, a2, len); break; }
   }

 if (fails) printf("STRTEST: %d FAILURES\n", fails);
 else printf("STRTEST: ALL PASS\n");
 return 0;
}
