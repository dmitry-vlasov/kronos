/* cachemodel_lines.c -- cachemodel20k extended with LINE SIZE (step 4's
   measurement): the 20K's I-cache is word-granular, so a cold straight-line
   run pays one full miss PER WORD. Longer lines amortize that against the
   SDRAM's open row. Trace format as cachemodel20k.c (word addr in 29..0,
   kind in 31..30: 0 rd, 1 wr, 2 fetch).
     gcc -O2 -o /tmp/cml cachemodel_lines.c && /tmp/cml doom_take.trace
   Cost model per I config: fills*MISS0 + fills*(wpl-1)*SEQ cycles, MISS0=11
   (measured: 493K istall / ~45K misses on demo1), SEQ=2.5 (open-row word). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct { int bits, ways, lsh; unsigned *tag; unsigned char *dirty, *age; long rd, wr, rmiss, wmiss, wb; } C;
static void cinit(C *c, int bits, int ways, int lsh) {
    memset(c, 0, sizeof *c); c->bits = bits; c->ways = ways; c->lsh = lsh;
    size_t n = (size_t)ways << bits;
    c->tag = malloc(n * 4); c->dirty = calloc(n, 1); c->age = calloc(n, 1);
    for (size_t i = 0; i < n; i++) c->tag[i] = ~0u;
}
static void cfree(C *c) { free(c->tag); free(c->dirty); free(c->age); }
static void acc(C *c, unsigned a, int wr) {
    unsigned la = a >> c->lsh;
    unsigned set = la & ((1u << c->bits) - 1); size_t base = (size_t)set * c->ways;
    if (wr) c->wr++; else c->rd++;
    for (int w = 0; w < c->ways; w++)
        if (c->tag[base + w] == la) { if (wr) c->dirty[base + w] = 1;
            for (int v = 0; v < c->ways; v++) c->age[base + v] = (v == w) ? 0 : 1; return; }
    int vict = 0; for (int w = 0; w < c->ways; w++) if (c->age[base + w] || c->tag[base + w] == ~0u) { vict = w; if (c->tag[base+w]==~0u) break; }
    if (c->tag[base + vict] != ~0u && c->dirty[base + vict]) c->wb++;
    c->tag[base + vict] = la; c->dirty[base + vict] = wr;
    for (int v = 0; v < c->ways; v++) c->age[base + v] = (v == vict) ? 0 : 1;
    if (wr) c->wmiss++; else c->rmiss++;
}
int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); if (!f) return 1;
    fseek(f, 0, SEEK_END); long n = ftell(f) / 4; rewind(f);
    unsigned *t = malloc(n * 4); if (fread(t, 4, n, f) != (size_t)n) return 1;
    unsigned top = argc > 2 ? strtoul(argv[2], 0, 0) : 0x1B0000;
    /* I-cache variants: bits = SETS (of lines), ways, lsh = log2 words/line.
       BSRAM: data = words*4/18Kbit blocks (32b wide), tags = sets*ways (32b). */
    struct { int b, w, l; const char *note; } gi[] = {
        {11,1,0, "as built (2048 w, 8 BSRAM)"},
        {10,2,0, "2-way, same words (8)"},
        {10,1,1, "2-word lines, same words (6: tags halve)"},
        { 9,2,1, "2-way 2-word lines, same words (6)"},
        {10,2,1, "2-way 2-word = 4096 w (10)"},
        { 9,1,2, "4-word lines, same words (5)"},
        { 9,2,2, "2-way 4-word = 4096 w (9)"},
        {11,1,1, "2-word lines, 4096 w (10)"},
        {12,1,0, "word lines, 4096 w (+8: reference)"},
    };
    int ngi = sizeof gi / sizeof gi[0];
    long nf = 0, nd = 0, nunc = 0;
    for (long j = 0; j < n; j++) {
        unsigned kind = t[j] >> 30, a = t[j] & 0x3FFFFFFF;
        if (kind == 2) nf++; else if (a >= top) nunc++; else nd++;
    }
    printf("trace %ld accesses: fetch %ld, data %ld, uncached %ld\n", n, nf, nd, nunc);
    /* frames in this window: ~422K instr/frame, fetch records ~ one per
       fetched word; report per-1M-fetches so configs compare cleanly */
    for (int k = 0; k < ngi; k++) {
        C i; cinit(&i, gi[k].b, gi[k].w, gi[k].l);
        for (long j = 0; j < n; j++) {
            unsigned kind = t[j] >> 30, a = t[j] & 0x3FFFFFFF;
            if (kind == 2) acc(&i, a, 0);
        }
        double fills = (double)i.rmiss;
        double est = fills * 11.0 + fills * ((1 << gi[k].l) - 1) * 2.5;
        printf("I %2d sets x %d way x %d-word  miss/1M-fetch %6.0f  est I-stall cyc/1M-fetch %7.0f  %s\n",
               1 << gi[k].b, gi[k].w, 1 << gi[k].l,
               1e6 * fills / nf, 1e6 * est / nf, gi[k].note);
        cfree(&i);
    }
    /* the D side today (11 bits x 2 ways x 1-word), for context + line test */
    struct { int b, w, l; } gd[] = { {11,2,0}, {11,2,1}, {10,2,1} };
    for (int k = 0; k < 3; k++) {
        C d; cinit(&d, gd[k].b, gd[k].w, gd[k].l);
        for (long j = 0; j < n; j++) {
            unsigned kind = t[j] >> 30, a = t[j] & 0x3FFFFFFF;
            if (kind == 2 || a >= top) continue;
            acc(&d, a, kind == 1);
        }
        printf("D %2d sets x %d way x %d-word  rd miss %5.2f%%  wr miss %5.2f%%  wb/1M-acc %6.0f\n",
               1 << gd[k].b, gd[k].w, 1 << gd[k].l,
               100.0 * d.rmiss / (d.rd ? d.rd : 1), 100.0 * d.wmiss / (d.wr ? d.wr : 1),
               1e6 * (double)d.wb / (nd ? nd : 1));
        cfree(&d);
    }
    return 0;
}
