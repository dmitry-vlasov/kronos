/* cachemodel20k.c -- the Tang Nano 20K's split cache, modelled on a vm/int
   KRONOS_MEMTRACE trace (2026-11-27, ROADMAP direction 6: how much of a DOOM
   frame is cache misses, and what more ways or sets would buy).

     gcc -O2 -o /tmp/cachemodel20k tools/cachemodel20k.c
     KRONOS_MEMTRACE=demo1.trace KRONOS_MEMTRACE_N=67108864 <run the VM>   (kill -TERM mid-run)
     /tmp/cachemodel20k demo1.trace [uncached_from_word]

   The trace: one word per access, word address in bits 29..0, kind in 31..30
   (0 read, 1 write, 2 instruction fetch -- one per fetched WORD, absolute since
   2026-11-27; SYS 10h/11h record their pixel accesses). The model: separate
   instruction and data arrays, one-word lines, data write-back with a store
   allocating its line (a one-word line needs no fill), LRU within a set. The
   20K as built is "11 bits x 1 way" for both (2048 + 2048 words); an index
   wider than 11 bits leaves the page offset (see src/mk_datacache_dm.py), so
   the 13/14-bit rows are for comparison only.
   First result (demo1 frames ~1950-2000, 67M accesses): as built, data reads
   miss 9.3 %, fetches 3.5 %, writebacks 3.8 % of data accesses = ~87 K memory
   transactions per 1 M accesses; 2 ways x 2048 = ~54 K; 4 ways x 2048 = ~41 K. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct { int bits, ways; unsigned *tag; unsigned char *dirty, *age; long rd, wr, rmiss, wmiss, wb; } C;
static void cinit(C *c, int bits, int ways) {
    memset(c, 0, sizeof *c); c->bits = bits; c->ways = ways;
    size_t n = (size_t)ways << bits;
    c->tag = malloc(n * 4); c->dirty = calloc(n, 1); c->age = calloc(n, 1);
    for (size_t i = 0; i < n; i++) c->tag[i] = ~0u;
}
static void acc(C *c, unsigned a, int wr) {
    unsigned set = a & ((1u << c->bits) - 1); size_t base = (size_t)set * c->ways;
    if (wr) c->wr++; else c->rd++;
    for (int w = 0; w < c->ways; w++)
        if (c->tag[base + w] == a) { if (wr) c->dirty[base + w] = 1;
            for (int v = 0; v < c->ways; v++) c->age[base + v] = (v == w) ? 0 : 1; return; }
    int vict = 0; for (int w = 0; w < c->ways; w++) if (c->age[base + w] || c->tag[base + w] == ~0u) { vict = w; if (c->tag[base+w]==~0u) break; }
    if (c->tag[base + vict] != ~0u && c->dirty[base + vict]) c->wb++;
    c->tag[base + vict] = a; c->dirty[base + vict] = wr;
    for (int v = 0; v < c->ways; v++) c->age[base + v] = (v == vict) ? 0 : 1;
    if (wr) c->wmiss++; else c->rmiss++;
}
int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); if (!f) return 1;
    fseek(f, 0, SEEK_END); long n = ftell(f) / 4; rewind(f);
    unsigned *t = malloc(n * 4); if (fread(t, 4, n, f) != (size_t)n) return 1;
    unsigned top = argc > 2 ? strtoul(argv[2], 0, 0) : 0x1B0000;   /* uncached above */
    struct { int b, w; } g[] = { {10,1}, {11,1}, {10,2}, {11,2}, {11,4}, {13,1}, {14,1} };
    int ng = sizeof g / sizeof g[0];
    long nf = 0, nd = 0, nunc = 0;
    for (int k = 0; k < ng; k++) {
        C d, i; cinit(&d, g[k].b, g[k].w); cinit(&i, g[k].b, g[k].w);
        nf = nd = nunc = 0;
        for (long j = 0; j < n; j++) {
            unsigned a = t[j] & 0x3FFFFFFF, kind = t[j] >> 30;
            if (kind == 2) { nf++; acc(&i, a, 0); continue; }
            if (a >= top) { nunc++; continue; }
            nd++; acc(&d, a, kind == 1);
        }
        printf("%2d bits x %d way (%5d words each): fetch miss %6.3f%%  data rd miss %6.3f%%  wr miss %6.3f%%  wb %6.3f%%  | per 1M acc: I %ld  D %ld  WB %ld\n",
               g[k].b, g[k].w, g[k].w << g[k].b, 100.0 * i.rmiss / i.rd, 100.0 * d.rmiss / (d.rd ? d.rd : 1),
               100.0 * d.wmiss / (d.wr ? d.wr : 1), 100.0 * d.wb / (nd ? nd : 1),
               (long)(1e6 * i.rmiss / n), (long)(1e6 * d.rmiss / n), (long)(1e6 * d.wb / n));
    }
    printf("trace %ld accesses: fetch %ld, data %ld, uncached %ld\n", n, nf, nd, nunc);
    return 0;
}
