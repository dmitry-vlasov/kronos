/* csum <file> -- print "<file> <bytes> <sum>" where sum = byte sum mod 65521.
 * Verifies a deployed file against the host (python: sum(open(f,'rb').read())%65521).
 * K&R C, no big statics: builds with either Kronos toolchain.
 */
#include "stdio.h"
int main(argc, argv) int argc; char **argv; {
 FILE *f; long n, s; int c;
 if (argc != 2) { printf("usage: csum <file>\n"); return 1; }
 f = fopen(argv[1], "r");
 if (f == 0) { printf("csum: cannot open %s\n", argv[1]); return 1; }
 n = 0; s = 0;
 while ((c = getc(f)) != EOF) { n++; s = (s + (c & 255)) % 65521; }
 fclose(f);
 printf("csum %s %ld %ld\n", argv[1], n, s);
 return 0;
}
