// i_video.c -- Kronos, step 1: no display.  The frame is rendered into
// screens[0] as always and counted; `-dump N` writes frame N (and every
// N-th after it with `-dumpevery`) to the file fNNNN.raw = the 768-byte
// palette (gamma applied) + 64000 pixels, so the VM's pictures can be looked
// at on Linux (vm/doom/raw2png.py).
//
// Kronos step 2 (2026-11-27): `-gpu` shows the frames on the panel through
// the Tang Nano 20K's GPU (doc/GPU.md), so DOOM must then run ON the 20K.
// Its I/O page is memory-mapped (word FFFFF000h + register; the GPU block
// is registers 100h..); the two DOOM frame buffers at words 1B8000h and
// 1BC000h lie above RAM_TOP, uncached, so the CPU's stores reach the SDRAM
// the scanout reads.  I_FinishUpdate copies screens[0] into the back buffer
// (clib's memcpy = one block move) and flips it at the next vblank
// (FB_NEXT).  The palette lives in the HOST (video_in): I_SetPalette fills
// kbusd's 256-colour mailbox at word 1B7F00h and the card's kbusd sends it
// over the bus (channel 7).  Not for the VM or the host board: there these
// addresses are out of range or the OS's own RAM.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "doomstat.h"
#include "i_system.h"
#include "v_video.h"
#include "m_argv.h"
#include "d_main.h"
#include "doomdef.h"

static byte	palette[768];
static int	frames;
static int	dumpat, dumpevery;
static int	fsumevery;	// -fsum N: a checksum of every N-th frame (no file I/O)
static unsigned	framesum (byte *p, int n);	// defined last (see gpu_palette)

#define GPU		((volatile int *) 0xFFFFF100)	// the 20K's GPU registers
#define G_VMODE		0	// 0 text, 1 framebuffer
#define G_FBBASE	1
#define G_FBNEXT	2	// becomes FB_BASE at the next vblank
#define G_STRIDE	3	// words per row
#define G_SRCW		4
#define G_SRCH		5
#define G_STATUS	6	// bit 1 = a flip is pending; 31..16 frames
#define G_WIN		8	// bit 0: the CPU may READ the GPU's memory
#define FB0		0x1B8000	// the DOOM frame buffers (word addresses)
#define FB1		0x1BC000
#define PALBOX		((volatile int *) 0x1B7F00)	// kbusd's palette mailbox
#define PALMAGIC	0x50414C38
// the 20K's memory-path counters (vm/vhdl/tang_nano_20k/src/perf_ctr.vhdl):
// 0 CTL (bit 0 run, bit 1 clear), 1 cycles, 2 SDRAM reads, 3 writes, 4 busy
// clocks, 5 row misses, 6 idle clocks, 7 accesses -- I/O words 050h-057h
#define PERF		((volatile int *) 0xFFFFF050)

static int	gpu;		// -gpu: the frames go to the 20K's GPU
static int	back;		// the frame buffer drawn next
static int	perfevery;	// -perf N: the counters, every N frames (the 20K only)

// Defined LAST: a Kronos module's procedures are numbered in the order they
// are defined, and the other modules call them by number, fixed when THEY
// were linked -- a function added before the old ones renumbers them all
// and breaks every caller not relinked and copied with it (2026-11-27).
static void gpu_palette (byte *rgb);

void I_ShutdownGraphics (void)
{
    static byte	rgb[768];
    int		i, r, g, b;

    if (!gpu)
	return;
    gpu = 0;
    GPU[G_VMODE] = 0;		// the host's console again
    for (i = 0; i < 256; i++)	// and the host's power-on palette, RGB332
    {
	r = i >> 5; g = (i >> 2) & 7; b = i & 3;
	rgb[3*i] = ((r << 3) | r) << 2;
	rgb[3*i+1] = ((g << 3) | g) << 2;
	rgb[3*i+2] = ((b << 4) | (b << 2) | b) << 2;
    }
    gpu_palette (rgb);
}

void I_StartFrame (void) {}

#ifdef kronos
void K_StartTic (void);		// k_input.c: the OS's keyboard and mouse
void I_StartTic (void) { K_StartTic (); }
#else
void I_StartTic (void) {}
#endif

void I_UpdateNoBlit (void) {}

static void dumpframe (void)
{
    char	name[16];
    FILE	*f;

    sprintf (name, "f%04d.raw", frames);
    f = fopen (name, "w");
    if (!f)
    {
	printf ("I_FinishUpdate: cannot write %s\n", name);
	return;
    }
    fwrite (palette, 1, 768, f);
    fwrite (screens[0], 1, SCREENWIDTH*SCREENHEIGHT, f);
    fclose (f);
    printf ("frame %d -> %s\n", frames, name);
}

void I_FinishUpdate (void)
{
    frames++;
    if (frames <= 5 && M_CheckParm ("-kdebug"))
	printf ("kdebug: frame %d\n", frames);
    if (frames % 500 == 0)
	printf ("frame %d gametic %d\n", frames, gametic);
    // -perf N: run the 20K's counters from the first frame; every N frames
    // stop them, print them and start them again cleared, so the printing
    // is not counted
    if (perfevery && frames == 1)
	PERF[0] = 3;
    if (perfevery && frames % perfevery == 0)
    {
	PERF[0] = 0;
	printf ("P %d %u %u %u %u %u %u %u\n", frames, PERF[1], PERF[2], PERF[3],
		PERF[4], PERF[5], PERF[6], PERF[7]);
	PERF[0] = 3;
    }
    // -fsum N: compare the frames of two builds without writing files (the
    // Kronos -dump runs died in the OS's file writes, 2026-11-27)
    if (fsumevery && frames % fsumevery == 0)
	printf ("S %d %08x\n", frames, framesum (screens[0], SCREENWIDTH*SCREENHEIGHT));
    if (dumpat && (frames == dumpat
		   || (dumpevery && frames > dumpat && (frames - dumpat) % dumpevery == 0)))
	dumpframe ();
    if (gpu)
    {
	while (GPU[G_STATUS] & 2)	// the last flip still waits for its vblank
	    ;
	memcpy ((char *) (int *) back, screens[0], SCREENWIDTH*SCREENHEIGHT);
	GPU[G_FBNEXT] = back;
	back = back == FB0 ? FB1 : FB0;
    }
}

void I_ReadScreen (byte* scr)
{
    memcpy (scr, screens[0], SCREENWIDTH*SCREENHEIGHT);
}

void I_SetPalette (byte* pal)
{
    int i;

    for (i = 0; i < 768; i++)
	palette[i] = gammatable[usegamma][pal[i]];
    if (gpu)
	gpu_palette (palette);
}

void I_InitGraphics (void)
{
    int i = M_CheckParm ("-dump");

    if (i && i < myargc-1)
	dumpat = atoi (myargv[i+1]);
    i = M_CheckParm ("-fsum");
    if (i && i < myargc-1)
	fsumevery = atoi (myargv[i+1]);
    i = M_CheckParm ("-dumpevery");
    if (i && i < myargc-1)
	dumpevery = atoi (myargv[i+1]);
    i = M_CheckParm ("-perf");
    if (i && i < myargc-1)
	perfevery = atoi (myargv[i+1]);
    if (M_CheckParm ("-gpu"))
    {
	GPU[G_WIN] = 1;		// the mailbox's sequence word is read back
	memset ((char *) (int *) FB0, 0, SCREENWIDTH*SCREENHEIGHT);
	memset ((char *) (int *) FB1, 0, SCREENWIDTH*SCREENHEIGHT);
	GPU[G_FBBASE] = FB0;
	GPU[G_STRIDE] = SCREENWIDTH/4;
	GPU[G_SRCW] = SCREENWIDTH;
	GPU[G_SRCH] = SCREENHEIGHT;
	GPU[G_VMODE] = 1;
	back = FB1;
	gpu = 1;
	gpu_palette (palette);
	printf ("I_InitGraphics: the 20K's GPU, 320x200 double-buffered\n");
	return;
    }
    printf ("I_InitGraphics: no display (frames counted%s)\n", dumpat ? ", some dumped" : "");
}

// kbusd's mailbox: the 768 bytes, then a new sequence number, then the magic
static void gpu_palette (byte *rgb)
{
    memcpy ((char *) (PALBOX + 2), rgb, 768);
    PALBOX[1] = PALBOX[1] + 1;
    PALBOX[0] = PALMAGIC;
}

// FNV-1a over the frame's bytes: 32-bit unsigned arithmetic only, so pcc and
// gcc compute the same value
static unsigned framesum (byte *p, int n)
{
    unsigned	h = 2166136261u;
    int		i;

    for (i = 0; i < n; i++)
	h = (h ^ p[i]) * 16777619u;
    return h;
}
