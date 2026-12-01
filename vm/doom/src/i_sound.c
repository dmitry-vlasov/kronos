// i_sound.c -- Kronos: DOOM's sound effects on the 20K's 8-voice mixer
// (doc/GPU.md 8, step 2e (3); the hardware: vm/vhdl/gpu/card/gpu_aud.vhdl).
//
// The card's mixer plays 8-bit PCM straight from the SDRAM, so a sound needs
// no upload: I_StartSound points a voice at the DMX lump where W_CacheLumpNum
// put it (a byte address), at its own rate x the pitch, at DOOM's volume and
// stereo separation. A lump is PU_SOUND while a voice may still play it and
// PU_CACHE (purgeable) once none does, as DOS DOOM kept them; when it was just
// read in, the data cache is cleaned first (I/O 058h) -- the mixer reads the
// SDRAM, not the CPU's cache. The samples go to the OneChipBook inside the
// video stream and play on its DACs.
//
// On only with -gpu (the 20K: elsewhere these addresses are the OS's RAM or
// out of range) and when the card's line counter moves; -nosound / -nosfx
// keep it silent. No music yet (MUS needs a synthesizer).

#include <stdio.h>
#include "z_zone.h"
#include "i_system.h"
#include "i_sound.h"
#include "m_argv.h"
#include "m_misc.h"
#include "w_wad.h"
#include "doomdef.h"
#include "sounds.h"

char* sndserver_filename = "sndserver";	// m_misc's defaults point at it

#define AUD		((volatile int *) 0xFFFFF120)	// the card's sound block (I/O 120h)
#define A_ACTL		0	// bits 1..0 the source: 3 = the mixer
#define A_LINES		5	// lines sent: 48,363 a second
#define A_MSTAT		6	// bits 7..0 the voices on
#define A_VSEL		8	// the voice registers 9-13 address
#define A_VSTART	9	// byte address of the first sample
#define A_VEND		10	// byte address after the last
#define A_VSTEP		11	// bytes a line, 16.16
#define A_VVOL		12	// bits 7..0 left, 15..8 right
#define A_VCTL		13	// bit 0 on
#define CLEANREG	((volatile int *) 0xFFFFF058)	// the data cache's clean walk
#define RATE		48363	// the mixer's sample rate = the panel's line rate
#define NVOICE		8

static int snd_ok;			// the card's mixer is there and in use
static int vhandle[NVOICE];		// the handle each voice was last started for
static int vsfx[NVOICE];		// ...and its sound (0: none)
static int vage[NVOICE];
static int serial;
static int nplaying[NUMSFX];		// voices that may still play each lump

// 2^(k/64) in 16.16: DOOM's pitch is 64 steps an octave, 128 = as recorded
static int pow2[64] = {
    65536, 66250, 66971, 67700, 68438, 69183, 69936, 70698,
    71468, 72246, 73032, 73828, 74632, 75444, 76266, 77096,
    77936, 78785, 79642, 80510, 81386, 82273, 83169, 84074,
    84990, 85915, 86851, 87796, 88752, 89719, 90696, 91684,
    92682, 93691, 94711, 95743, 96785, 97839, 98905, 99982,
    101070, 102171, 103283, 104408, 105545, 106694, 107856, 109031,
    110218, 111418, 112631, 113858, 115098, 116351, 117618, 118899,
    120194, 121502, 122825, 124163, 125515, 126882, 128263, 129660
};

// Kronos: other modules call this one's procedures BY NUMBER, in the order
// they are defined -- the I_ entry points keep their old order, and the
// helpers come last (declared here; a prototype makes no procedure)
static int pitchstep (int rate, int pitch);
static int volumes (int vol, int sep);
static void release (int v);
static int owned (int handle);

void I_InitSound (void)
{
    int a, i;

    snd_ok = 0;
    if (!M_CheckParm ("-gpu") || M_CheckParm ("-nosound") || M_CheckParm ("-nosfx"))
    {
	printf ("I_InitSound: no sound%s\n", M_CheckParm ("-gpu") ? " (-nosound)" : " (only with -gpu)");
	return;
    }
    a = AUD[A_LINES];
    for (i = 0; i < 20000 && AUD[A_LINES] == a; i++)
	;
    if (AUD[A_LINES] == a)
    {
	printf ("I_InitSound: no sound (the card's mixer is not running)\n");
	return;
    }
    for (i = 0; i < NVOICE; i++)
    {
	AUD[A_VSEL] = i;
	AUD[A_VCTL] = 0;
	vhandle[i] = vsfx[i] = vage[i] = 0;
    }
    AUD[A_MSTAT] = 0;		// the late count
    AUD[A_ACTL] = 3;		// the mixer is the source
    snd_ok = 1;
    printf ("I_InitSound: the 20K's mixer, %d voices at %d Hz\n", NVOICE, RATE);
}

void I_UpdateSound (void) {}
void I_SubmitSound (void) {}

void I_ShutdownSound (void)
{
    int i;

    if (!snd_ok)
	return;
    for (i = 0; i < NVOICE; i++)
    {
	AUD[A_VSEL] = i;
	AUD[A_VCTL] = 0;
    }
    AUD[A_ACTL] = 0;
    snd_ok = 0;
}

void I_SetChannels (void) {}

// Kronos: follow the link as linuxdoom does (the chaingun is the pistol at
// another pitch), and -1 for a lump this WAD lacks instead of I_Error
int I_GetSfxLumpNum (sfxinfo_t* sfx)
{
    char namebuf[9];

    if (sfx->link)
	sfx = sfx->link;
    sprintf (namebuf, "ds%s", sfx->name);
    return W_CheckNumForName (namebuf);
}

int I_StartSound (int id, int vol, int sep, int pitch, int priority)
{
    unsigned char *d;
    int lump, fresh, len, rate, n, on, v, i, adr;

    if (!snd_ok || id < 1 || id >= NUMSFX)
	return -1;
    lump = S_sfx[id].lumpnum;
    if (lump < 0)
	return -1;
    fresh = lumpcache[lump] == 0;
    d = (unsigned char *) W_CacheLumpNum (lump, PU_SOUND);
    if (fresh)
	*CLEANREG = 0;		// the lump's words into the SDRAM, where the mixer reads
    len = W_LumpLength (lump);
    if (len < 8 || (d[0] | (d[1] << 8)) != 3)
    {
	if (!nplaying[id])
	    Z_ChangeTag (d, PU_CACHE);
	return -1;		// not a DMX sound
    }
    rate = d[2] | (d[3] << 8);
    n = d[4] | (d[5] << 8) | (d[6] << 16) | (d[7] << 24);
    if (n > len - 8)
	n = len - 8;

    // a free voice, else the one started longest ago
    on = AUD[A_MSTAT] & 255;
    v = -1;
    for (i = 0; i < NVOICE; i++)
	if (!((on >> i) & 1))
	{
	    v = i;
	    break;
	}
    if (v < 0)
    {
	v = 0;
	for (i = 1; i < NVOICE; i++)
	    if (vage[i] < vage[v])
		v = i;
    }
    release (v);
    adr = (int) (d + 8);	// a byte pointer: its byte address
    AUD[A_VSEL] = v;
    AUD[A_VCTL] = 0;
    AUD[A_VSTART] = adr;
    AUD[A_VEND] = adr + n;
    AUD[A_VSTEP] = pitchstep (rate, pitch);
    AUD[A_VVOL] = volumes (vol, sep);
    AUD[A_VCTL] = 1;
    serial++;
    vhandle[v] = (serial << 3) | v;
    vsfx[v] = id;
    vage[v] = serial;
    nplaying[id]++;
    return vhandle[v];
}

void I_StopSound (int handle)
{
    int v;

    if (!owned (handle))
	return;
    v = handle & 7;
    AUD[A_VSEL] = v;
    AUD[A_VCTL] = 0;
    release (v);
}

int I_SoundIsPlaying (int handle)
{
    int v;

    if (!owned (handle))
	return 0;
    v = handle & 7;
    if ((AUD[A_MSTAT] >> v) & 1)
	return 1;
    release (v);		// it ended by itself
    return 0;
}

void I_UpdateSoundParams (int handle, int vol, int sep, int pitch)
{
    int v, rate;
    unsigned char *d;

    if (!owned (handle) || !vsfx[handle & 7])
	return;
    v = handle & 7;
    d = (unsigned char *) lumpcache[S_sfx[vsfx[v]].lumpnum];
    if (!d)
	return;
    rate = d[2] | (d[3] << 8);
    AUD[A_VSEL] = v;
    AUD[A_VVOL] = volumes (vol, sep);
    AUD[A_VSTEP] = pitchstep (rate, pitch);
}

void I_InitMusic (void) {}
void I_ShutdownMusic (void) {}
void I_SetMusicVolume (int volume) {}
void I_SetSfxVolume (int volume) {}
void I_PauseSong (int handle) {}
void I_ResumeSong (int handle) {}
int I_RegisterSong (void* data) { return 1; }
void I_PlaySong (int handle, int looping) {}
void I_StopSong (int handle) {}
void I_UnRegisterSong (int handle) {}
int I_QrySongPlaying (int handle) { return 0; }

// ---------------------------------------------------------------- helpers

// the voice's step: the lump's rate at the mixer's, times 2^((pitch-128)/64)
static int pitchstep (int rate, int pitch)
{
    int base, e, oct, s;

    base = (rate * 65536 + RATE / 2) / RATE;
    e = pitch - 128;
    oct = 0;
    while (e < 0) { e += 64; oct--; }
    while (e >= 64) { e -= 64; oct++; }
    s = (base * (pow2[e] >> 2)) >> 14;
    if (oct > 0)
	s <<= oct;
    else
	s >>= -oct;
    if (s > 0x3FFFF)
	s = 0x3FFFF;
    return s;
}

// DOOM's volume (0-15) and separation (0 left .. 128 centre .. 255 right) as
// the left and right volumes (0-255), with linuxdoom's x^2 law
static int volumes (int vol, int sep)
{
    int amp, s, l, r;

    if (vol < 0) vol = 0;
    if (vol > 15) vol = 15;
    amp = vol * 16;
    s = sep + 1;
    l = amp - ((amp * s * s) >> 16);
    s = s - 257;
    r = amp - ((amp * s * s) >> 16);
    if (l < 0) l = 0;
    if (r < 0) r = 0;
    return l | (r << 8);
}

// the voice no longer plays its lump: purgeable once no voice does
static void release (int v)
{
    int id = vsfx[v];
    int lump;

    if (!id)
	return;
    vsfx[v] = 0;
    if (--nplaying[id] > 0)
	return;
    lump = S_sfx[id].lumpnum;
    if (lump >= 0 && lumpcache[lump])
	Z_ChangeTag (lumpcache[lump], PU_CACHE);
}

static int owned (int handle)
{
    return snd_ok && handle > 0 && vhandle[handle & 7] == handle;
}
