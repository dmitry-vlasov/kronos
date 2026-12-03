/* cachemodel_dline.c -- the 20K's DATA cache with longer lines, calibrated against
   silicon (2026-12-03, direction 8 cycle cuts: the stall split found DOOM's stall pool
   is 15.6 % D-cache waits = 391 K cycles a frame at 51 MHz, 2.507 M-cycle frame).

     gcc -O2 -o cmd tools/cachemodel_dline.c
     cmd doom_take.trace 94          (94 = frames in the trace: the fetch-count histogram's peak)

   Only the DATA side is modelled (fetch records skipped): the fetch side is 2.3 % of the frame.
   Each config: sets (log2), ways, words a line, and
     wv   WRITE-VALIDATE: a store miss allocates the line WITHOUT a fill (per-word valid bits);
          a later load of a word not yet valid fills the line (merging the dirty words)
     wbuf write-back BUFFER depth in lines: a dirty victim is parked and drained when the
          SDRAM is idle; the refill goes first. 0 = the victim is written before the refill.
     wbst write-back as ONE burst (a write-burst port) instead of one transaction a word.
   The SDRAM as built (sdram20k: auto-precharge on the CPU port, bank = 9..8^11..10^13..12):
   every CPU transaction opens a closed row -- read RD0 + (words-1), write WR0 a word (or
   WR0 + (words-1) as a burst), +1 when the same bank was written just before.
   CPU-visible cost of a miss = OV (the cache FSM's states) + those SDRAM cycles; OV and the
   two SDRAM constants are CALIBRATED (2026-12-03: 6/3/2 give 380 K against silicon's 391 K) so that "as built" reproduces silicon's 391 K. The
   way-predictor (MRU bit) mispredicts cost 1 cycle each (counted, reported).
   Time between records: (frame - D waits) / records a frame = the CPU's own pace, so the
   write buffer drains in realistic gaps. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int RD0 = 6, WR0 = 3, OV = 2;     /* the as-built constants, refined below */
typedef struct { int bits, ways, lw, wv, wbuf, wbst; const char *name; int ld; } Cfg;   /* ld: ONE dirty bit a line -- the whole line is written back */
typedef struct { unsigned tag; unsigned char dirty, valid, age; } Line;   /* valid/dirty: word masks */

static int last_wr_bank = -1;
static int bank_of(unsigned a) { return ((a >> 8) ^ (a >> 10) ^ (a >> 12)) & 3; }
static int sd_rd(unsigned a, int words) {
    int c = RD0 + (words - 1); int b = bank_of(a);
    if (b == last_wr_bank) c++;
    last_wr_bank = -1; return c;
}
static int sd_wr(unsigned a, int words, int burst) {
    int c = 0;
    for (int w = 0; w < (burst ? 1 : words); w++) {
        int b = bank_of(a + w);
        c += (burst ? WR0 + (words - 1) : WR0) + (b == last_wr_bank);
        last_wr_bank = b;
    }
    return c;
}
static int bitsof(unsigned m) { return __builtin_popcount(m); }

int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); if (!f) { perror(argv[1]); return 1; }
    double frames = argc > 2 ? atof(argv[2]) : 94;
    double frame_cyc = 2507057, dwait_sil = 391376;
    fseek(f, 0, SEEK_END); long n = ftell(f) / 4; rewind(f);
    unsigned *t = malloc(n * 4); if (fread(t, 4, n, f) != (size_t)n) return 1;
    long nd = 0; for (long j = 0; j < n; j++) if ((t[j] >> 30) != 2) nd++;
    double pace = (frame_cyc - dwait_sil) / (nd / frames);   /* CPU cycles between data records */
    if (getenv("RD0")) RD0 = atoi(getenv("RD0"));
    if (getenv("WR0")) WR0 = atoi(getenv("WR0"));
    if (getenv("OV")) OV = atoi(getenv("OV"));
    /* BSRAM (2026-12-03): 4096 data words is the most that fits (8 blocks; 8192 = +8, only 4 free) */
    Cfg g[] = {
        { 11, 2, 1, 0, 0, 0, "AS BUILT 2048x2x1 (4096 w)      " },
        { 11, 2, 1, 0, 1, 0, "  + 1-line write buffer         " },
        {  9, 2, 4, 0, 0, 0, "512x2x4 line-dirty, 4 single wb ", 1 },
        {  9, 2, 4, 0, 0, 1, "512x2x4 burst wb                " },
        {  9, 2, 4, 0, 1, 0, "512x2x4 line-dirty single + wbuf", 1 },
        {  9, 2, 4, 0, 1, 1, "512x2x4 burst wb + wbuf1        " },
        {  9, 2, 4, 0, 2, 1, "512x2x4 burst wb + wbuf2        " },
        { 10, 2, 2, 0, 0, 0, "1024x2x2 line-dirty, 2 single wb", 1 },
        { 10, 2, 2, 0, 0, 1, "1024x2x2 burst wb               " },
        { 10, 2, 2, 0, 1, 1, "1024x2x2 burst wb + wbuf1       " },
        {  8, 4, 4, 0, 0, 1, "256x4x4 burst wb                " },
        {  9, 4, 2, 0, 0, 1, "512x4x2 burst wb                " },
        { 10, 2, 4, 0, 0, 1, "(8192 w, does NOT fit) 1024x2x4 " },
    };
    int ng = sizeof g / sizeof g[0];
    if (getenv("ONLY")) ng = atoi(getenv("ONLY"));
    printf("trace %ld records, %.0f frames, %.0f data records a frame, CPU pace %.2f cyc/record; RD0 %d WR0 %d OV %d\n",
           n, frames, nd / frames, pace, RD0, WR0, OV);
    printf("%-33s %8s %8s %8s %8s %9s %9s %8s\n", "per frame", "fills", "wbacks", "wbwords", "mispred",
           "D wait", "vs built", "frame");
    double base = 0;
    for (int k = 0; k < ng; k++) {
        Cfg c = g[k]; int lw = c.lw; unsigned full = (1u << lw) - 1;
        size_t nl = (size_t)c.ways << c.bits; Line *L = calloc(nl, sizeof *L);
        for (size_t i = 0; i < nl; i++) L[i].tag = ~0u;
        long fills = 0, wbs = 0, wbw = 0, mis = 0; double stall = 0, now = 0;
        int wq = 0; double wq_done[16];
        last_wr_bank = -1;
        for (long j = 0; j < n; j++) {
            unsigned kind = t[j] >> 30; if (kind == 2) continue;
            unsigned a = t[j] & 0x3FFFFFFF; int wr = kind == 1;
            now += pace;
            /* retire buffered write-backs whose time has come */
            while (wq && wq_done[0] <= now) { memmove(wq_done, wq_done + 1, --wq * sizeof(double)); }
            unsigned la = a / lw, wi = a % lw, set = la & ((1u << c.bits) - 1);
            Line *s = L + (size_t)set * c.ways; int hw = -1;
            for (int w = 0; w < c.ways; w++) if (s[w].tag == la) hw = w;
            double cost = 0;
            if (hw >= 0) {
                Line *x = s + hw;
                if (x->age != 0) { mis++; cost += 1; }          /* way predictor: MRU = age 0 */
                if (!wr && !(x->valid >> wi & 1)) {              /* write-validated line, word not there */
                    double sdfree = wq ? wq_done[wq - 1] : 0;    /* simplification: wait for the queue */
                    if (sdfree > now) cost += sdfree - now;
                    cost += OV + sd_rd(la * lw, lw); fills++; x->valid = full;
                }
                if (wr) { x->dirty |= 1u << wi; x->valid |= 1u << wi; }
                for (int w = 0; w < c.ways; w++) s[w].age = w != hw;
            } else {
                int v = 0; for (int w = 0; w < c.ways; w++) if (s[w].tag == ~0u || s[w].age) { v = w; if (s[w].tag == ~0u) break; }
                Line *x = s + v;
                int wbc = 0, dw = x->tag != ~0u && x->dirty ? (c.wbst || c.ld ? lw : bitsof(x->dirty)) : 0;
                if (dw) { wbs++; wbw += dw; }
                int need_fill = !(wr && (lw == 1 || c.wv));
                if (dw && c.wbuf) {
                    /* park the victim; if the buffer is full wait for its oldest to drain */
                    if (wq == c.wbuf) { if (wq_done[0] > now) cost += wq_done[0] - now; memmove(wq_done, wq_done + 1, --wq * sizeof(double)); }
                } else if (dw) {
                    if (wq) { double d = wq_done[wq - 1]; if (d > now) cost += d - now; wq = 0; }
                    cost += OV + sd_wr(x->tag * lw, dw, c.wbst); wbc = 1;
                }
                if (need_fill) {
                    if (!c.wbuf && wq) { double d = wq_done[wq - 1]; if (d > now) cost += d - now; wq = 0; }
                    cost += (wbc ? 0 : OV) + sd_rd(la * lw, lw); fills++;
                } else if (!wbc) cost += 1;                     /* the store miss's own state */
                if (dw && c.wbuf) {
                    /* the buffered write-back starts when the SDRAM is next free (after this fill
                       and after any write-back ahead of it) */
                    double st = now + cost; if (wq && wq_done[wq - 1] > st) st = wq_done[wq - 1];
                    wq_done[wq++] = st + sd_wr(x->tag * lw, dw, c.wbst);
                }
                x->tag = la; x->dirty = wr ? 1u << wi : 0;
                x->valid = need_fill ? full : 1u << wi;
                for (int w = 0; w < c.ways; w++) s[w].age = w != v;
            }
            stall += cost; now += cost;
        }
        double st = stall / frames;
        if (k == 0) base = st;
        printf("%-33s %8.0f %8.0f %8.0f %8.0f %9.0f %+8.1f%% %+7.2f%%\n", c.name, fills / frames, wbs / frames,
               wbw / frames, mis / frames, st, 100.0 * (st - base) / base, 100.0 * (st - base) / frame_cyc);
        free(L);
    }
    return 0;
}
