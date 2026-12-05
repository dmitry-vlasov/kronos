// i_system.c -- Kronos (Excelsior OS, the ANSI C world of toolchain/pcc).

#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <ctype.h>
#include <stdarg.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>

#include "doomdef.h"
#include "m_misc.h"
#include "m_argv.h"
#include "i_video.h"
#include "i_sound.h"
#include "d_net.h"
#include "g_game.h"
#include "i_system.h"

// the zone: -mb N on the command line (default 4: the VM has 7.5 MB in
// all, the code and clib's arena take the rest)
int	mb_used = 4;

void I_Tactile (int on, int off, int total) { on = off = total = 0; }

ticcmd_t	emptycmd;
ticcmd_t*	I_BaseTiccmd (void) { return &emptycmd; }

int I_GetHeapSize (void) { return mb_used*1024*1024; }

byte* I_ZoneBase (int* size)
{
    byte *p;
    int i = M_CheckParm ("-mb");

    if (i && i < myargc-1)
	mb_used = atoi (myargv[i+1]);
    *size = mb_used*1024*1024;
    p = (byte *) malloc (*size);
    if (!p)
	I_Error ("I_ZoneBase: no %d MB for the zone", mb_used);
    return p;
}

// I_GetTime: tics of 1/35 s.  Kronos (2026-11-28): the OS's millisecond
// clock, Time.sys_time (milisec) -- the 50 Hz tick -- called through the
// link stub kstub/Time.c; elsewhere clib's time() in whole seconds
// (CLOCKS_PER_SEC is 1).  A timedemo does not depend on it (its wipe is
// stepped as the whole-second clock stepped it, d_main.c).
#ifdef kronos
modula int k_systime ();	// Time.sys_time (unit): 2 = milliseconds since boot
#endif
int I_GetTime (void)
{
    static long basetime = 0;
#ifdef kronos
    long t;

    I_MusicPoll ();			// the music's queue, also through the wipes (i_sound.c)
    t = k_systime (2);

    if (!basetime)
	basetime = t;
    t -= basetime;			// ms since the first call: 24 days before it wraps
    return (int)(t / 1000 * TICRATE + t % 1000 * TICRATE / 1000);
#else
    long t = time ((long *)0);

    if (!basetime)
	basetime = t;
    return (int)(t - basetime) * TICRATE;
#endif
}

void I_Init (void)
{
    I_InitSound ();
}

void I_Quit (void)
{
    D_QuitNetGame ();
    I_ShutdownSound ();
    I_ShutdownMusic ();
    M_SaveDefaults ();
    I_ShutdownGraphics ();
    exit (0);
}

void I_WaitVBL (int count) {}
void I_BeginRead (void) {}
void I_EndRead (void) {}

byte* I_AllocLow (int length)
{
    byte* mem = (byte *) malloc (length);

    if (!mem)
	I_Error ("I_AllocLow: no %d bytes", length);
    memset (mem, 0, length);
    return mem;
}

// alloca.h: start-up only, never freed
void *I_Alloca (int size)
{
    void *p = malloc (size);

    if (!p)
	I_Error ("I_Alloca: no %d bytes", size);
    return p;
}

#ifdef kronos	// libc stand-ins: the host build (hostbuild.sh) has the real ones

// sys/stat.h: the size is all DOOM asks for
int fstat (int fd, struct stat *st)
{
    long here = lseek (fd, 0L, 1);

    st->st_size = lseek (fd, 0L, 2);
    st->st_mode = 0;
    lseek (fd, here, 0);
    return st->st_size < 0 ? -1 : 0;
}

int mkdir (const char *path, int mode) { return -1; }

// unistd.h: the C bridge's _access always fails (toolchain/pcc/bridge/c_run.m);
// a file DOOM can open is a file that exists
int I_Access (char *path, int amode)
{
    int fd = open (path, (amode & W_OK) ? O_RDWR : O_RDONLY);

    if (fd < 0)
	return -1;
    close (fd);
    return 0;
}

#endif

extern boolean demorecording;

void I_Error (char *error, ...)
{
    va_list	argptr;

    va_start (argptr, error);
    fprintf (stderr, "Error: ");
    vfprintf (stderr, error, argptr);
    fprintf (stderr, "\n");
    va_end (argptr);
    fflush (stderr);
    if (demorecording)
	G_CheckDemoStatus ();
    D_QuitNetGame ();
    I_ShutdownSound ();		// Kronos: the card's voices off (a timedemo ends here)
    I_ShutdownGraphics ();
    exit (-1);
}

#ifdef kronos
// strings.h: clib has no strcasecmp/strncasecmp (w_wad, r_data, d_main use them)
int strncasecmp (const char *a, const char *b, int n)
{
    int ca, cb;

    for ( ; n > 0; n--, a++, b++)
    {
	ca = toupper ((unsigned char)*a);
	cb = toupper ((unsigned char)*b);
	if (ca != cb)
	    return ca - cb;
	if (!ca)
	    break;
    }
    return 0;
}

int strcasecmp (const char *a, const char *b)
{
    return strncasecmp (a, b, MAXINT);
}
#endif
