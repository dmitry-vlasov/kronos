// fmtest -- DOOM's music driver (../src/i_sound.c) on the host: the MUS
// sequencer and DMX's OPL logic as the card runs them, against a model of
// the card's timed queue (gpu_fm's FMQ); every register write the card would
// make goes to stdout as "line register value" (C: FMCTL), for render.py.
//   fmtest GENMIDI.lmp D_E1M1.lmp SECONDS [VOLUME 0-15] [FPS]
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fakeaud[32];
static int line;
static void fmout (int r, int v);
#define AUD fakeaud
#define FMOUT(r, v) fmout (r, v)
#include "../src/i_sound.c"

// what i_sound.c's effects half links against (unused here)
void **lumpcache;
sfxinfo_t S_sfx[NUMSFX];
int M_CheckParm (char *p) { return 0; }
int W_CheckNumForName (char *n) { return -1; }
void *W_CacheLumpName (char *n, int t) { return 0; }
void *W_CacheLumpNum (int l, int t) { return 0; }
int W_LumpLength (int l) { return 0; }
void Z_ChangeTag2 (void *p, int t) {}
void I_Error (char *e, ...) { fprintf (stderr, "I_Error %s\n", e); exit (1); }

// the queue: as gpu_fm -- a write counts its lines from the one before it,
// or from its arrival in an empty queue
#define QN 4096
static int qd[QN], qw[QN], qh, qt, hwait, qmax;
static void apply (int w) { printf ("%d %d %d\n", line, w >> 8 & 511, w & 255); }
static int qlen (void) { return qt - qh; }
static void drain (void)
{
    while (qlen () && hwait <= 0)
    {
	apply (qw[qh % QN]);
	qh++;
	if (qlen ())
	    hwait = qd[qh % QN];
    }
    fakeaud[A_FMQS] = qlen ();
}
static void fmout (int r, int v)
{
    if (r == A_FMW)
	apply (v & 0x1ffff);
    else if (r == A_FMCTL)
	printf ("%d C %d\n", line, v & 511);
    else if (r == A_FMQS)
    {
	if (v & 1)
	    qh = qt;
	fakeaud[A_FMQS] = 0;
    }
    else if (r == A_FMQ)
    {
	if (qlen () >= 512)
	{
	    fprintf (stderr, "line %d: the queue overflowed\n", line);
	    return;
	}
	if (!qlen ())
	    hwait = (unsigned) v >> 17;
	qd[qt % QN] = (unsigned) v >> 17;
	qw[qt % QN] = v & 0x1ffff;
	qt++;
	if (qlen () > qmax)
	    qmax = qlen ();
	drain ();
    }
}

static unsigned char *load (char *path)
{
    FILE *f = fopen (path, "rb");
    long n;
    unsigned char *b;

    if (!f)
    {
	perror (path);
	exit (1);
    }
    fseek (f, 0, SEEK_END);
    n = ftell (f);
    fseek (f, 0, SEEK_SET);
    b = malloc (n);
    if (fread (b, 1, n, f) != (size_t) n)
	exit (1);
    fclose (f);
    return b;
}

int main (int argc, char **argv)
{
    int n, frame, vol;

    genmidi = load (argv[1]);
    n = atoi (argv[3]) * RATE;
    vol = argc > 4 ? atoi (argv[4]) : 8;
    frame = RATE / (argc > 5 ? atoi (argv[5]) : 20);
    fm_ok = 1;
    opl_reset ();
    I_SetMusicVolume (127);
    I_SetMusicVolume (vol);
    I_RegisterSong (load (argv[2]));
    I_PlaySong (1, 1);
    for (line = 0; line < n; line++)
    {
	fakeaud[A_LINES] = line;
	if (qlen () && hwait > 0)
	    hwait--;
	drain ();
	if (line % frame == 0)
	    I_UpdateSound ();
    }
    fprintf (stderr, "fmtest: %d lines, the queue at most %d writes\n", n, qmax);
    return 0;
}
