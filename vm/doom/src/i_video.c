// i_video.c -- Kronos, step 1: no display.  The frame is rendered into
// screens[0] as always and counted; `-dump N` writes frame N (and every
// N-th after it with `-dumpevery`) to the file fNNNN.raw = the 768-byte
// palette (gamma applied) + 64000 pixels, so the VM's pictures can be looked
// at on Linux (vm/doom/raw2png.py).  The GPU card's driver comes later.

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

void I_ShutdownGraphics (void) {}

void I_StartFrame (void) {}

void I_StartTic (void) {}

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
    if (dumpat && (frames == dumpat
		   || (dumpevery && frames > dumpat && (frames - dumpat) % dumpevery == 0)))
	dumpframe ();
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
}

void I_InitGraphics (void)
{
    int i = M_CheckParm ("-dump");

    if (i && i < myargc-1)
	dumpat = atoi (myargv[i+1]);
    i = M_CheckParm ("-dumpevery");
    if (i && i < myargc-1)
	dumpevery = atoi (myargv[i+1]);
    printf ("I_InitGraphics: no display (frames counted%s)\n", dumpat ? ", some dumped" : "");
}
