/* unpack <archive> [destdir/] -- extract a flat archive (destdir must exist).
 * Format (produced by tools/uart/mkarch.py): repeated records
 *     <name> <decimal-length>\n <length raw bytes>
 * Written in K&R C so it builds with either Kronos toolchain; pushing ONE
 * archive beats pushing N files (each file costs ~25 s of console handshakes).
 */
#include "stdio.h"
char buf[4096];   /* NB: a 64 KB static here traps 4Ch (E-stack) -- the .alb `alloc` is not the C heap */
int main(argc, argv) int argc; char **argv; {
 FILE *in, *out; char name[128]; char *pfx; long len, got, n; int c, i, files;
 files = 0;
 if (argc < 2 || argc > 3) { printf("usage: unpack <archive> [destdir/]\n"); return 1; }
 pfx = (argc == 3) ? argv[2] : "";
 in = fopen(argv[1], "r");
 if (in == 0) { printf("cannot open %s\n", argv[1]); return 1; }
 for (;;) {
  i = 0;
  { char *q = pfx; while (*q) name[i++] = *q++; }
  for (;;) {
   c = getc(in);
   if (c == EOF) { printf("unpack: %d files\n", files); fclose(in); return 0; }
   if (c == ' ') break;
   if (i < 127) name[i++] = c;
  }
  name[i] = 0;
  len = 0;
  for (;;) { c = getc(in); if (c == '\n') break; if (c >= '0' && c <= '9') len = len*10 + (c - '0'); }
  out = fopen(name, "w");
  if (out == 0) { printf("cannot create %s\n", name); fclose(in); return 1; }
  for (got = 0; got < len; got += n) {
   n = len - got; if (n > (long)sizeof(buf)) n = (long)sizeof(buf);
   n = (long)fread(buf, 1, (int)n, in);
   if (n <= 0) { printf("short read on %s\n", name); fclose(out); fclose(in); return 1; }
   fwrite(buf, 1, (int)n, out);
  }
  fclose(out); files++;
  printf("  %s %ld\n", name, len);
 }
}
