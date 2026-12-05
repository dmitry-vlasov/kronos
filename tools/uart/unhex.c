/* unhex in.hex out -- decode a hex-text file (whitespace ignored) to binary;
   prints "unhex: N bytes sum S" (S = sum of bytes mod 65521) for the host to compare */
#include <stdio.h>
int hv(c) int c; {
 if (c >= '0' && c <= '9') return c - '0';
 if (c >= 'a' && c <= 'f') return c - 'a' + 10;
 if (c >= 'A' && c <= 'F') return c - 'A' + 10;
 return -1;
}
int main(argc, argv) int argc; char **argv; {
 FILE *in, *out; int c, hi, lo, n, sum;
 n = 0; sum = 0;
 if (argc != 3) { printf("usage: unhex in.hex out\n"); return 1; }
 in = fopen(argv[1], "r"); if (in == 0) { printf("cannot open %s\n", argv[1]); return 1; }
 out = fopen(argv[2], "w"); if (out == 0) { printf("cannot create %s\n", argv[2]); return 1; }
 for (;;) {
  do { c = getc(in); if (c == EOF) goto done; hi = hv(c); } while (hi < 0);
  do { c = getc(in); if (c == EOF) goto done; lo = hv(c); } while (lo < 0);
  putc(hi * 16 + lo, out); n++; sum = (sum + hi * 16 + lo) % 65521;
 }
done:
 fclose(out); fclose(in);
 printf("unhex: %d bytes sum %d\n", n, sum);
 return 0;
}
