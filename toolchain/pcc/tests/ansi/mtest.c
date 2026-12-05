/* mtest -- allocator torture for the Kronos ANSI clib (crts/clib.c).
   Deterministic malloc/free/realloc mix, every live block filled with a
   slot-derived pattern, so any overlap between two live blocks or any block
   the allocator hands out twice shows up as a wrong byte.  Written after the
   GROWMIN scare (a "128 KB arena growth corrupts a_asm" verdict that turned
   out to be a garbled input file), to have something that answers the
   question "is malloc sound at this GROWMIN?" in one VM boot:

     DEFS="-DGROWMIN=131072" BUILD=crts/build3_128k crts/build_ansi.sh
     tests/ansi/build.sh && tests/ansi/mkvol.py --clib crts/build3_128k ...
     CMDS='cd /usr1/t;mtest 3000'

   Needs a bigger heap than the other gate programs (build.sh links it with
   -h 4000); the default 3000 iterations peak at ~550 KB live.  Usage:
   mtest [iterations].  Prints "mtest: ALL PASS" or the first bad byte. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NSLOT 128

static unsigned long seed = 12345UL;
static unsigned rnd(unsigned n)
{
    seed = seed * 1103515245UL + 12345UL;
    return (unsigned)((seed >> 8) % n);
}

static char *blk[NSLOT];
static unsigned len[NSLOT];
static unsigned char tag[NSLOT];

static int bad = 0;

static void fill(int i)
{
    unsigned j;
    for (j = 0; j < len[i]; j++) blk[i][j] = (char)(tag[i] + (j & 63));
}

static int check(int i)
{
    unsigned j;
    for (j = 0; j < len[i]; j++)
        if ((unsigned char)blk[i][j] != (unsigned char)(tag[i] + (j & 63))) {
            printf("CORRUPT slot %d ptr %lx len %u at %u: got %u want %u\n",
                   i, (unsigned long)blk[i], len[i], j,
                   (unsigned)(unsigned char)blk[i][j],
                   (unsigned)(unsigned char)(tag[i] + (j & 63)));
            return 1;
        }
    return 0;
}

static int checkall(void)
{
    int i, n = 0;
    for (i = 0; i < NSLOT; i++)
        if (blk[i] && check(i)) { n++; if (n > 3) break; }
    return n;
}

int main(argc, argv)
int argc; char **argv;
{
    long it, nit = 3000;
    int i, op;
    unsigned sz;
    char *p;
    unsigned long peak = 0, live = 0;

    if (argc > 1) nit = atol(argv[1]);
    printf("mtest: %ld iterations, %d slots\n", nit, NSLOT);
    for (it = 0; it < nit; it++) {
        i = (int)rnd(NSLOT);
        op = (int)rnd(10);
        if (blk[i] == 0) {
            sz = (rnd(10) < 7) ? 8 + rnd(240) : 500 + rnd(30000);
            p = malloc(sz);
            if (p == 0) { printf("malloc(%u) FAILED at it %ld (live %lu)\n", sz, it, live); break; }
            blk[i] = p; len[i] = sz; tag[i] = (unsigned char)(i * 7 + 3);
            live += sz; fill(i);
        } else if (op < 4) {
            if (check(i)) { bad = 1; printf("  (before free, it %ld)\n", it); break; }
            live -= len[i]; free(blk[i]); blk[i] = 0; len[i] = 0;
        } else if (op < 7) {
            unsigned ns = (rnd(10) < 7) ? 8 + rnd(240) : 500 + rnd(30000);
            if (check(i)) { bad = 1; printf("  (before realloc, it %ld)\n", it); break; }
            p = realloc(blk[i], ns);
            if (p == 0) { printf("realloc(%u) FAILED at it %ld\n", ns, it); break; }
            /* contents up to min(old,new) must survive */
            {   unsigned k, m = len[i] < ns ? len[i] : ns;
                for (k = 0; k < m; k++)
                    if ((unsigned char)p[k] != (unsigned char)(tag[i] + (k & 63))) {
                        printf("REALLOC LOST DATA slot %d it %ld at %u (old %u new %u)\n",
                               i, it, k, len[i], ns);
                        bad = 1; break;
                    }
            }
            if (bad) break;
            live = live - len[i] + ns;
            blk[i] = p; len[i] = ns; fill(i);
        } else {
            if (check(i)) { bad = 1; printf("  (spot check, it %ld)\n", it); break; }
        }
        if (live > peak) peak = live;
        if ((it % 200) == 0) {
            if (checkall()) { bad = 1; printf("  (sweep at it %ld)\n", it); break; }
            printf("  it %ld live %lu peak %lu\n", it, live, peak);
        }
    }
    if (!bad && checkall()) bad = 1;
    printf("mtest: %s (peak live %lu)\n", bad ? "FAILED" : "ALL PASS", peak);
    return bad;
}
