/* cachemodel20k_v2.c -- the Tang Nano 20K's memory path on a vm/int KRONOS_MEMTRACE trace
   (2026-11-28, ROADMAP direction 6: what a DOOM frame's misses cost and what a different
   data cache would buy). Extends cachemodel20k.c with:
     - lines of 1, 2 or 4 words (a store miss fills the line when it is longer than a word),
     - the SDRAM's open-row policy (sdram20k: row = word bits 20..10, bank = 9..8) on the
       transaction stream, in controller cycles at 46 MHz: read 5 (row open) / 6 (bank closed)
       / 8 (another row open), +1 a word for a burst; write 2 / 3 / 5, +1 a word,
     - where the misses fall: per 4K-word region, the top ones.
     gcc -O2 -o cm2 tools/cachemodel20k_v2.c
     cm2 demo1.trace FRAMES [uncached_from_word]
   FRAMES = how many frames the trace holds (a fetch-count histogram's peak: code run once a frame).
   Prints per FRAME: I and D fills, write-backs, SDRAM cycles. The CPU's cost of a transaction is the
   controller's cycles plus the cache's own (CACHE and READ/WRITE state changes, ~2): measure it. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { int bits, ways, lw; unsigned *tag; unsigned char *dirty, *age; } C;
static void cinit(C *c, int bits, int ways, int lw) {
    memset(c, 0, sizeof *c); c->bits = bits; c->ways = ways; c->lw = lw;
    size_t n = (size_t)ways << bits;
    c->tag = malloc(n * 4); c->dirty = calloc(n, 1); c->age = calloc(n, 1);
    for (size_t i = 0; i < n; i++) c->tag[i] = ~0u;
}
/* SDRAM open-row model */
static unsigned orow[4]; static int oopen[4]; static long sd_cyc;
static int noburst;
static int rrobin, rrbit;   /* RR=1: the OneChipBook's replacement -- one global round-robin bit, not LRU */   /* NOBURST=1: a line's further words are separate row-hit transactions (read 5, write 2) */
static int sdmap, sdclosed;   /* SDMAP: 0 row|bank(9..8)|col (as built), 1 bank ^= bits 11..10, 2 bank = bits 20..19,
                                 3 bank ^= bits 13..12 ^ 11..10; SDCLOSED=1: every access closes its row (auto-precharge) */
static long sd_n, sd_hit, sd_closed, sd_rowmiss, sd_since, sd_apwait;
static int last_wr_bank = -1;   /* SDCLOSED=3: auto-precharge; a WRITE's bank needs 1 CLK + 7.5 ns + tRP: the next access to it waits 1 */
static void sd(unsigned a, int wr, int words) {
    int bank = (a >> 8) & 3; unsigned row = (a >> 10) & 0x7FF; int c;
    if (sdmap == 1) bank ^= (a >> 10) & 3;
    else if (sdmap == 2) { bank = (a >> 19) & 3; row = ((a >> 8) & 0x7FF); }
    else if (sdmap == 3) bank ^= ((a >> 10) ^ (a >> 12)) & 3;
    if (++sd_since >= 10) { sd_since = 0; memset(oopen, 0, sizeof oopen); }   /* a refresh closes every bank ~ every 10 txns */
    sd_n++;
    if (sdclosed == 3 && bank == last_wr_bank) { sd_cyc++; sd_apwait++; }
    last_wr_bank = (sdclosed == 3 && wr) ? bank : -1;
    if (oopen[bank] && orow[bank] == row) { c = wr ? 2 : 5; sd_hit++; }
    else if (!oopen[bank]) { c = wr ? 3 : 6; sd_closed++; }
    else { c = wr ? 5 : 8; sd_rowmiss++; }
    if (sdclosed == 2) memset(oopen, 0, sizeof oopen);   /* SDCLOSED=2: only the bank just used stays open */
    oopen[bank] = sdclosed != 1 && sdclosed != 3; orow[bank] = row;
    sd_cyc += c + (words - 1) * (noburst ? (wr ? 2 : 5) : 1);
}
static long nfill, nwb, nwbw;
static long rmiss_reg[1 << 10];
/* returns 1 on a miss */
static int acc(C *c, unsigned a, int wr, int count_region) {
    unsigned line = a / c->lw;
    unsigned set = line & ((1u << c->bits) - 1); size_t base = (size_t)set * c->ways;
    for (int w = 0; w < c->ways; w++)
        if (c->tag[base + w] == line) {
            if (wr) c->dirty[base + w] = 1;
            for (int v = 0; v < c->ways; v++) if (c->age[base + v] < 255) c->age[base + v]++;
            c->age[base + w] = 0; return 0;
        }
    int vict = 0, best = -1, inval = -1;
    for (int w = 0; w < c->ways; w++) {
        if (c->tag[base + w] == ~0u) { if (inval < 0) inval = w; continue; }
        if (c->age[base + w] > best) { best = c->age[base + w]; vict = w; }
    }
    if (inval >= 0) vict = inval;
    else if (rrobin && c->ways > 1) { vict = rrbit % c->ways; rrbit++; }
    if (c->tag[base + vict] != ~0u && c->dirty[base + vict]) {
        nwb++; nwbw += c->lw; sd(c->tag[base + vict] * c->lw, 1, c->lw);
    }
    c->tag[base + vict] = line; c->dirty[base + vict] = wr;
    for (int v = 0; v < c->ways; v++) if (c->age[base + v] < 255) c->age[base + v]++;
    c->age[base + vict] = 0;
    if (!wr || c->lw > 1) { nfill++; sd(line * c->lw, 0, c->lw); if (count_region) rmiss_reg[(a >> 12) & 1023]++; }
    return 1;
}
int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); if (!f) return 1;
    double frames = argc > 2 ? atof(argv[2]) : 1;
    fseek(f, 0, SEEK_END); long n = ftell(f) / 4; rewind(f);
    unsigned *t = malloc(n * 4); if (fread(t, 4, n, f) != (size_t)n) return 1;
    unsigned top = argc > 3 ? strtoul(argv[3], 0, 0) : 0x1B0000;
    noburst = getenv("NOBURST") != 0; rrobin = getenv("RR") != 0;
    sdmap = getenv("SDMAP") ? atoi(getenv("SDMAP")) : 0; sdclosed = getenv("SDCLOSED") ? atoi(getenv("SDCLOSED")) : 0;
    struct { const char *name; int ib, iw, il, db, dw, dl; int unified; } g[] = {
        { "as built: I 2048x1, D 2048x1    ", 11, 1, 1, 11, 1, 1 },
        { "D 1024 sets x 2 ways (2048 words)", 11, 1, 1, 10, 2, 1 },
        { "D 2048 x 2 ways (4096 words)     ", 11, 1, 1, 11, 2, 1 },
        { "D 4096 x 1 (4096 words, DM)      ", 11, 1, 1, 12, 1, 1 },
        { "D 2048 x 4 ways (8192 words)     ", 11, 1, 1, 11, 4, 1 },
        { "D 4096 x 2 ways (8192 words)     ", 11, 1, 1, 12, 2, 1 },
        { "D 1024 x 2-word lines (DM 2048 w)", 11, 1, 1, 10, 1, 2 },
        { "D 512 x 4-word lines (DM 2048 w) ", 11, 1, 1,  9, 1, 4 },
        { "D 1024x2 ways x 2-word (4096 w)  ", 11, 1, 1, 10, 2, 2 },
        { "D 1024x2 ways x 4-word (8192 w)  ", 11, 1, 1, 10, 2, 4 },
        { "I 2048x2 + D 2048x2              ", 11, 2, 1, 11, 2, 1 },
        { "I 1024x2-word + D 2048x2         ", 10, 1, 2, 11, 2, 1 },
        { "UNIFIED 2048 x 2 ways (4096 w)   ",  0, 0, 0, 11, 2, 1, 1 },
        { "UNIFIED 2048 x 1 (2048 w, the 9K)",  0, 0, 0, 11, 1, 1, 1 },
        { "UNIFIED 1024 x 4 ways (4096 w)   ",  0, 0, 0, 10, 4, 1, 1 },
    };
    int ng = sizeof g / sizeof g[0];
    if (getenv("ONLY0")) ng = 1;
    long nf = 0, nr = 0, nw = 0, nunc = 0;
    for (long j = 0; j < n; j++) { unsigned k = t[j] >> 30; if (k == 2) nf++; else if ((t[j] & 0x3FFFFFFF) >= top) nunc++; else if (k) nw++; else nr++; }
    printf("trace %ld accesses = %.1f frames; a frame: fetch %.0f K, data reads %.0f K, writes %.0f K, uncached %.0f\n",
           n, frames, nf / frames / 1e3, nr / frames / 1e3, nw / frames / 1e3, nunc / frames);
    printf("%-34s %9s %9s %9s %9s %10s %8s\n", "per frame", "I fills", "D fills", "wbacks", "txns", "SDRAM cyc", "+2/txn");
    for (int k = 0; k < ng; k++) {
        C d, i; cinit(&d, g[k].db, g[k].dw, g[k].dl); cinit(&i, g[k].unified ? 1 : g[k].ib, g[k].unified ? 1 : g[k].iw, g[k].unified ? 1 : g[k].il);
        memset(oopen, 0, sizeof oopen); sd_cyc = 0; nfill = nwb = nwbw = 0; sd_n = sd_hit = sd_closed = sd_rowmiss = 0;
        if (k == 0) memset(rmiss_reg, 0, sizeof rmiss_reg);
        long ifill = 0;
        for (long j = 0; j < n; j++) {
            unsigned a = t[j] & 0x3FFFFFFF, kind = t[j] >> 30;
            if (kind == 2) { long f0 = nfill; acc(g[k].unified ? &d : &i, a, 0, 0); ifill += nfill - f0; continue; }
            if (a >= top) continue;
            acc(&d, a, kind == 1, k == 0);
        }
        long dfill = nfill - ifill, txn = nfill + nwb;
        printf("%-34s %9.0f %9.0f %9.0f %9.0f %10.0f %8.0f\n", g[k].name, ifill / frames, dfill / frames,
               nwb / frames, txn / frames, sd_cyc / frames, (sd_cyc + 2.0 * txn) / frames);
        if (getenv("ONLY0")) printf("   SDRAM: row open %.1f%%, bank closed %.1f%%, other row open %.1f%%, %.2f cyc/txn, AP waits %.1f%%\n",
               100.0 * sd_hit / sd_n, 100.0 * sd_closed / sd_n, 100.0 * sd_rowmiss / sd_n, (double)sd_cyc / sd_n, 100.0 * sd_apwait / sd_n);
        free(d.tag); free(d.dirty); free(d.age); free(i.tag); free(i.dirty); free(i.age);
    }
    /* where the as-built data misses fall */
    printf("as built, data fills by 4K-word region (per frame):");
    for (int r = 0; r < 12; r++) {
        int best = 0; for (int q = 1; q < 1024; q++) if (rmiss_reg[q] > rmiss_reg[best]) best = q;
        if (!rmiss_reg[best]) break;
        printf(" %05xh:%.0f", best << 12, rmiss_reg[best] / frames); rmiss_reg[best] = 0;
    }
    printf("\n");
    return 0;
}
