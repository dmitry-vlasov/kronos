/* tohex <file> -- dump a file as hex, 32 bytes (64 chars) per line, then
 * a trailer "tohex <file> <bytes> <sum>" (sum = byte sum mod 65521) so the
 * host can verify the capture.  The reverse of tools/uart/unhex.c: this is how
 * a natively built object gets OFF the board for byte-comparison.
 * K&R C, no big locals (a big local traps 4Ch): builds with either toolchain.
 */
#include "stdio.h"
char hx[] = "0123456789abcdef";
char line[80];
int main(argc, argv) int argc; char **argv; {
 FILE *f; long n, s; int c, i;
 if (argc != 2) { printf("usage: tohex <file>\n"); return 1; }
 f = fopen(argv[1], "r");
 if (f == 0) { printf("tohex: cannot open %s\n", argv[1]); return 1; }
 n = 0; s = 0; i = 0;
 while ((c = getc(f)) != EOF) {
  c &= 255;
  line[i++] = hx[(c >> 4) & 15]; line[i++] = hx[c & 15];
  n++; s = (s + c) % 65521;
  if (i >= 64) { line[i] = 0; printf("%s\n", line); i = 0; }
 }
 if (i > 0) { line[i] = 0; printf("%s\n", line); }
 fclose(f);
 printf("tohex %s %ld %ld\n", argv[1], n, s);
 return 0;
}
