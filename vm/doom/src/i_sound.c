// i_sound.c -- Kronos: DOOM's sound effects on the 20K's 8-voice mixer
// (doc/GPU.md 8, step 2e (3); the hardware: vm/vhdl/gpu/card/gpu_aud.vhdl),
// and its MUSIC on the card's FM synthesizer (gpu_fm.vhdl, after the effects).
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
// keep it silent, -nomusic the music alone.
//
// The music: the MUS score (its events at 140 Hz) is played by DMX's OPL
// driver as DOOM 1.9 had it -- the GENMIDI patches from the WAD, 18 voices
// (an OPL3's two banks: double-voice instruments get both), voice stealing,
// volume curve, frequency curve and pitch bend ported from Chocolate Doom's
// i_oplmusic.c (GPL, as this source) -- but the register writes are not made
// at once: they go into the card's TIMED QUEUE (FMQ), each with its delay in
// lines, ~0.2 s ahead of the music; the card makes each one on its line, so
// the notes keep time at any frame rate. I_UpdateSound (every frame) and
// I_MusicPoll (from I_GetTime: the wipes) keep the queue filled. DMX's F-numbers
// are for the OPL's 49,716 Hz; the card's rate is 48,363, so each is scaled.

#include <stdio.h>
#include <stdlib.h>
#include "z_zone.h"
#include "i_system.h"
#include "i_sound.h"
#include "m_argv.h"
#include "m_misc.h"
#include "w_wad.h"
#include "doomdef.h"
#include "sounds.h"

char* sndserver_filename = "sndserver";	// m_misc's defaults point at it

#ifndef AUD				// (the host's test harness, vm/doom/fmtest/, brings its own)
#define AUD		((volatile int *) 0xFFFFF120)	// the card's sound block (I/O 120h)
#define FMOUT(r, v)	(AUD[r] = (v))			// an FM register access
#endif
#define A_ACTL		0	// bits 1..0 the source: 3 = the mixer
#define A_LINES		5	// lines sent: 48,363 a second
#define A_MSTAT		6	// bits 7..0 the voices on
#define A_VSEL		8	// the voice registers 9-13 address
#define A_VSTART	9	// byte address of the first sample
#define A_VEND		10	// byte address after the last
#define A_VSTEP		11	// bytes a line, 16.16
#define A_VVOL		12	// bits 7..0 left, 15..8 right
#define A_VCTL		13	// bit 0 on
#define A_FMW		14	// an FM register write: bits 16..8 the register, 7..0 the value
#define A_FMCTL		15	// bits 7..0 the FM volume (64 = x1), bit 8 silence all
#define A_FMQ		16	// a timed FM write: bits 31..17 its lines after the one before
#define A_FMQS		17	// r: writes queued; w: bit 0 flushes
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

// ---------------------------------------------------------------- music
#define NOPL		18	// OPL voices: two banks of nine
#define LEAD		9672	// lines the queue runs ahead of the music: 0.2 s
#define QMAX		300	// ...and at most this many writes (a group may add ~150 more)
#define FMVOL		255	// the FM volume against the effects (x4, the most; -fmvol N: 64 = x1)

static int fm_ok;			// the FM synthesizer is in use
static int fm_vol = FMVOL;
static unsigned char *genmidi;		// the GENMIDI lump: 175 instruments of 36 bytes
static unsigned char *mus_data, *mus_score, *mus_pos;
static int mus_on, mus_paused, mus_loop;
static int mus_volume = 127;		// DOOM's music volume, 0-127: caps every channel's
static int qtime;			// the line the last queued write is made on
static int etime, efrac;		// the line (and 140ths) the score has reached

typedef struct
{
    int index, array, op1, op2;		// the channel in its bank, the bank (0/256), operators
    int channel;			// the MUS channel playing it, -1: none
    int key, note;
    int instr, ivoice;			// GENMIDI instrument (-1: none loaded) and its voice
    int freq;				// DMX's frequency value
    int b0;				// what B0h holds, key bit aside
    int note_volume, car_volume, mod_volume, reg_pan;
} oplvoice_t;

typedef struct
{
    int instr, volume, volume_base, pan, bend, velocity;
} muschan_t;

static oplvoice_t voices[NOPL];
static int free_list[NOPL], free_num;
static int alloc_list[NOPL], alloc_num;
static muschan_t chans[16];
static int opl_ops[2][9] = {
    { 0x00, 0x01, 0x02, 0x08, 0x09, 0x0a, 0x10, 0x11, 0x12 },
    { 0x03, 0x04, 0x05, 0x0b, 0x0c, 0x0d, 0x13, 0x14, 0x15 }
};

// DMX's frequency curve: OPL F-numbers at 49,716 Hz, 32 steps a semitone
static int freq_curve[668] = {
    307, 307, 308, 308, 309, 310, 310, 311, 311, 312, 312, 313,
    313, 314, 315, 315, 316, 316, 317, 317, 318, 319, 319, 320,
    320, 321, 322, 322, 323, 323, 324, 324, 325, 326, 326, 327,
    327, 328, 329, 329, 330, 330, 331, 332, 332, 333, 333, 334,
    335, 335, 336, 336, 337, 338, 338, 339, 339, 340, 341, 341,
    342, 343, 343, 344, 344, 345, 346, 346, 347, 347, 348, 349,
    349, 350, 351, 351, 352, 353, 353, 354, 354, 355, 356, 356,
    357, 358, 358, 359, 360, 360, 361, 362, 362, 363, 364, 364,
    365, 366, 366, 367, 368, 368, 369, 370, 370, 371, 372, 372,
    373, 374, 374, 375, 376, 376, 377, 378, 378, 379, 380, 380,
    381, 382, 382, 383, 384, 385, 385, 386, 387, 387, 388, 389,
    389, 390, 391, 392, 392, 393, 394, 394, 395, 396, 397, 397,
    398, 399, 399, 400, 401, 402, 402, 403, 404, 404, 405, 406,
    407, 407, 408, 409, 410, 410, 411, 412, 413, 413, 414, 415,
    416, 416, 417, 418, 419, 419, 420, 421, 422, 422, 423, 424,
    425, 425, 426, 427, 428, 429, 429, 430, 431, 432, 432, 433,
    434, 435, 436, 436, 437, 438, 439, 440, 440, 441, 442, 443,
    444, 444, 445, 446, 447, 448, 448, 449, 450, 451, 452, 452,
    453, 454, 455, 456, 457, 457, 458, 459, 460, 461, 462, 462,
    463, 464, 465, 466, 467, 467, 468, 469, 470, 471, 472, 472,
    473, 474, 475, 476, 477, 478, 478, 479, 480, 481, 482, 483,
    484, 485, 485, 486, 487, 488, 489, 490, 491, 492, 493, 493,
    494, 495, 496, 497, 498, 499, 500, 501, 502, 502, 503, 504,
    505, 506, 507, 508, 509, 510, 511, 512, 513, 513, 514, 515,
    516, 517, 518, 519, 520, 521, 522, 523, 524, 525, 526, 527,
    528, 528, 529, 530, 531, 532, 533, 534, 535, 536, 537, 538,
    539, 540, 541, 542, 543, 544, 545, 546, 547, 548, 549, 550,
    551, 552, 553, 554, 555, 556, 557, 558, 559, 560, 561, 562,
    563, 564, 565, 566, 567, 568, 569, 570, 571, 572, 573, 574,
    575, 576, 577, 578, 580, 581, 582, 583, 584, 585, 586, 587,
    588, 589, 590, 591, 592, 593, 594, 595, 596, 598, 599, 600,
    601, 602, 603, 604, 605, 606, 607, 608, 610, 611, 612, 613,
    614, 615, 616, 617, 618, 620, 621, 622, 623, 624, 625, 626,
    627, 629, 630, 631, 632, 633, 634, 635, 637, 638, 639, 640,
    641, 642, 644, 645, 646, 647, 648, 649, 651, 652, 653, 654,
    655, 656, 658, 659, 660, 661, 662, 664, 665, 666, 667, 668,
    670, 671, 672, 673, 674, 676, 677, 678, 679, 681, 682, 683,
    684, 686, 687, 688, 689, 690, 692, 693, 694, 695, 697, 698,
    699, 701, 702, 703, 704, 706, 707, 708, 709, 711, 712, 713,
    715, 716, 717, 718, 720, 721, 722, 724, 725, 726, 728, 729,
    730, 732, 733, 734, 736, 737, 738, 740, 741, 742, 744, 745,
    746, 748, 749, 750, 752, 753, 754, 756, 757, 758, 760, 761,
    763, 764, 765, 767, 768, 770, 771, 772, 774, 775, 777, 778,
    779, 781, 782, 784, 785, 786, 788, 789, 791, 792, 794, 795,
    796, 798, 799, 801, 802, 804, 805, 807, 808, 809, 811, 812,
    814, 815, 817, 818, 820, 821, 823, 824, 826, 827, 829, 830,
    832, 833, 835, 836, 838, 839, 841, 842, 844, 845, 847, 848,
    850, 851, 853, 855, 856, 858, 859, 861, 862, 864, 865, 867,
    869, 870, 872, 873, 875, 876, 878, 880, 881, 883, 884, 886,
    888, 889, 891, 892, 894, 896, 897, 899, 900, 902, 904, 905,
    907, 909, 910, 912, 914, 915, 917, 919, 920, 922, 924, 925,
    927, 929, 930, 932, 934, 935, 937, 939, 940, 942, 944, 945,
    947, 949, 951, 952, 954, 956, 957, 959, 961, 963, 964, 966,
    968, 970, 971, 973, 975, 977, 978, 980, 982, 984, 986, 987,
    989, 991, 993, 995, 996, 998, 1000, 1002, 1004, 1005, 1007, 1009,
    1011, 1013, 1014, 1016, 1018, 1020, 1022, 876
};

// MIDI volume (0-127) to DMX's level
static int vol_map[128] = {
    0, 1, 3, 5, 6, 8, 10, 11, 13, 14, 16, 17, 19, 20, 22, 23,
    25, 26, 27, 29, 30, 32, 33, 34, 36, 37, 39, 41, 43, 45, 47, 49,
    50, 52, 54, 55, 57, 59, 60, 61, 63, 64, 66, 67, 68, 69, 71, 72,
    73, 74, 75, 76, 77, 79, 80, 81, 82, 83, 84, 84, 85, 86, 87, 88,
    89, 90, 91, 92, 92, 93, 94, 95, 96, 96, 97, 98, 99, 99, 100, 101,
    101, 102, 103, 103, 104, 105, 105, 106, 107, 107, 108, 109, 109, 110, 110, 111,
    112, 112, 113, 113, 114, 114, 115, 115, 116, 117, 117, 118, 118, 119, 119, 120,
    120, 121, 121, 122, 122, 123, 123, 123, 124, 124, 125, 125, 126, 126, 127, 127
};

// Kronos: other modules call this one's procedures BY NUMBER, in the order
// they are defined -- the I_ entry points keep their old order (a new one
// goes after the last), and the helpers come last (declared here; a
// prototype makes no procedure)
static int pitchstep (int rate, int pitch);
static int volumes (int vol, int sep);
static void release (int v);
static int owned (int handle);
static void oplw (int reg, int val);
static void opl_reset (void);
static void mus_silence (void);
static void mus_fill (void);
static void mus_group (void);
static void mus_channels (void);
static unsigned char *instr_at (int n);
static unsigned char *voice_data (oplvoice_t *v);
static void release_voice (int index);
static void load_op (int op, unsigned char *d, int maxlevel, int *level);
static void set_instrument (oplvoice_t *v, int instr, int ivoice);
static void set_voice_volume (oplvoice_t *v, int volume);
static void update_freq (oplvoice_t *v);
static void voice_key_on (int ch, int instr, int ivoice, int note, int key, int volume);
static void key_on_event (int ch, int key, int volume);
static void key_off_event (int ch, int key);
static void replace_voice (void);
static void set_channel_volume (int ch, int volume);
static void set_channel_pan (int ch, int pan);
static void all_notes_off (int ch);
static void pitch_bend (int ch, int bend);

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

    // the music: the FM synthesizer and the GENMIDI patches
    fm_ok = 0;
    if (M_CheckParm ("-nomusic") || W_CheckNumForName ("GENMIDI") < 0)
	return;
    genmidi = (unsigned char *) W_CacheLumpName ("GENMIDI", PU_STATIC);
    if (genmidi[0] != '#' || genmidi[1] != 'O' || genmidi[2] != 'P' || genmidi[3] != 'L')
	return;
    fm_ok = 1;
    a = M_CheckParm ("-fmvol");
    if (a && a < myargc - 1)
	fm_vol = atoi (myargv[a + 1]) & 255;
    opl_reset ();
    printf ("I_InitSound: music on the FM synthesizer, %d voices\n", NOPL);
}

void I_UpdateSound (void)
{
    if (fm_ok && mus_on && !mus_paused)
	mus_fill ();
}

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
    if (fm_ok)
    {
	mus_on = 0;
	FMOUT (A_FMQS, 1);
	FMOUT (A_FMCTL, 256 | fm_vol);	// every operator silenced
	fm_ok = 0;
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

void I_InitMusic (void) {}		// in I_InitSound

void I_ShutdownMusic (void)
{
    if (fm_ok)
    {
	mus_on = 0;
	mus_silence ();
    }
}

// DOOM gives 0-15 (the menu's slider), and 127 first: DMX's channel cap is 0-127
void I_SetMusicVolume (int volume)
{
    int i;

    if (volume <= 15)
	volume *= 8;
    if (volume > 127)
	volume = 127;
    if (volume == mus_volume)
	return;
    mus_volume = volume;
    if (!fm_ok)
	return;
    for (i = 0; i < 16; i++)
	set_channel_volume (i, chans[i].volume_base);
}

void I_SetSfxVolume (int volume) {}

void I_PauseSong (int handle)
{
    if (fm_ok && mus_on)
    {
	mus_paused = 1;
	mus_silence ();
    }
}

void I_ResumeSong (int handle)
{
    mus_paused = 0;			// the next fill starts from now
}

int I_RegisterSong (void* data)
{
    unsigned char *d = (unsigned char *) data;

    if (d[0] != 'M' || d[1] != 'U' || d[2] != 'S' || d[3] != 0x1a)
	return 0;
    mus_data = d;
    return 1;
}

void I_PlaySong (int handle, int looping)
{
    if (!fm_ok || !mus_data || handle != 1)
	return;
    mus_silence ();
    mus_score = mus_data + (mus_data[6] | (mus_data[7] << 8));
    mus_pos = mus_score;
    mus_loop = looping;
    mus_channels ();
    qtime = etime = AUD[A_LINES];	// the score starts now
    efrac = 0;
    mus_on = 1;
    mus_paused = 0;
    mus_fill ();
}

void I_StopSong (int handle)
{
    if (fm_ok && mus_on)
    {
	mus_on = 0;
	mus_silence ();
    }
}

void I_UnRegisterSong (int handle)
{
    if (mus_on)
	I_StopSong (handle);
    mus_data = 0;
}

int I_QrySongPlaying (int handle)
{
    return mus_on;
}

// Kronos: from I_GetTime, so that the queue stays filled through the wipes
void I_MusicPoll (void)
{
    if (fm_ok && mus_on && !mus_paused)
	mus_fill ();
}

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

// ---------------------------------------------------------------- music

// a register write: into the timed queue on the score's line while the music
// plays, else at once
static void oplw (int reg, int val)
{
    int d;

    if (!mus_on || mus_paused)
    {
	FMOUT (A_FMW, (reg << 8) | val);
	return;
    }
    d = etime - qtime;
    if (d < 0)
	d = 0;
    while (d > 32767)
    {
	FMOUT (A_FMQ, (32767 << 17) | 0xff00);	// a filler: register FFh, which nothing reads
	d -= 32767;
    }
    FMOUT (A_FMQ, (d << 17) | (reg << 8) | val);
    qtime = etime;
}

// every register as an OPL comes up; every voice free
static void opl_reset (void)
{
    int i, b, r;

    FMOUT (A_FMQS, 1);
    FMOUT (A_FMCTL, 256 | fm_vol);
    for (b = 0; b < 512; b += 256)
    {
	for (r = 0x20; r < 0xf6; r++)
	    FMOUT (A_FMW, ((b + r) << 8) | ((r >= 0x40 && r < 0x56) ? 0x3f : 0));
    }
    FMOUT (A_FMW, (0x001 << 8) | 0x20);
    for (i = 0; i < NOPL; i++)
    {
	voices[i].index = i % 9;
	voices[i].array = (i / 9) << 8;
	voices[i].op1 = opl_ops[0][i % 9];
	voices[i].op2 = opl_ops[1][i % 9];
	voices[i].channel = -1;
	voices[i].instr = -1;
	voices[i].freq = 0;
	voices[i].b0 = 0;
	free_list[i] = i;
    }
    free_num = NOPL;
    alloc_num = 0;
}

// the queue dropped, every voice keyed off now (their releases ring out)
static void mus_silence (void)
{
    int i, p;

    FMOUT (A_FMQS, 1);
    p = mus_on;
    mus_on = 0;				// oplw writes at once
    while (alloc_num > 0)
	release_voice (0);
    for (i = 0; i < NOPL; i++)
	FMOUT (A_FMW, ((voices[i].array + 0xb0 + voices[i].index) << 8) | voices[i].b0);
    mus_on = p;
}

static void mus_channels (void)
{
    int i;

    for (i = 0; i < 16; i++)
    {
	chans[i].instr = 0;
	chans[i].volume_base = 100;
	chans[i].volume = mus_volume < 100 ? mus_volume : 100;
	chans[i].pan = 0x30;
	chans[i].bend = 0;
	chans[i].velocity = 127;
    }
}

// the score up to LEAD lines ahead
static void mus_fill (void)
{
    int now = AUD[A_LINES];

    if ((AUD[A_FMQS] & 2047) == 0)
    {					// the queue ran dry (or never ran): the score goes on from now
	if (qtime - now < 0)
	    qtime = now;			// a write into an empty queue counts from its arrival
	if (etime - qtime < 0)
	{
	    etime = qtime;
	    efrac = 0;
	}
    }
    while (mus_on && etime - now < LEAD && (AUD[A_FMQS] & 2047) < QMAX)
	mus_group ();
}

// one group of events, then its delay
static void mus_group (void)
{
    int desc, ch, key, b, ctl, val, t;

    for (;;)
    {
	desc = *mus_pos++;
	ch = desc & 15;
	switch ((desc >> 4) & 7)
	{
	  case 0:				// release a key
	    key_off_event (ch, *mus_pos++ & 127);
	    break;
	  case 1:				// press one (its volume may follow)
	    key = *mus_pos++;
	    if (key & 0x80)
		chans[ch].velocity = *mus_pos++ & 127;
	    key &= 127;
	    if (chans[ch].velocity)
		key_on_event (ch, key, chans[ch].velocity);
	    else
		key_off_event (ch, key);
	    break;
	  case 2:				// pitch wheel: 128 = none, DMX keeps 7 bits
	    pitch_bend (ch, (*mus_pos++ >> 1) - 64);
	    break;
	  case 3:				// system: 10 sounds off, 11 notes off
	    ctl = *mus_pos++;
	    if (ctl == 10 || ctl == 11)
		all_notes_off (ch);
	    break;
	  case 4:				// a controller
	    ctl = *mus_pos++;
	    val = *mus_pos++;
	    if (ctl == 0)
		chans[ch].instr = val & 127;
	    else if (ctl == 3)
		set_channel_volume (ch, val & 127);
	    else if (ctl == 4)
		set_channel_pan (ch, val & 127);
	    break;
	  case 5:				// the end of a measure
	    break;
	  case 6:				// the end of the score
	    if (mus_loop)
	    {
		mus_pos = mus_score;
		mus_channels ();
	    }
	    else
	    {
		mus_on = 0;
	    }
	    return;
	  default:
	    mus_pos++;
	    break;
	}
	if (desc & 0x80)
	    break;
    }
    t = 0;
    do
    {
	b = *mus_pos++;
	t = t * 128 + (b & 127);
    } while (b & 0x80);
    // 140 ticks a second = 345 + 63/140 lines a tick
    etime += t * 345;
    efrac += t * 63;
    etime += efrac / 140;
    efrac %= 140;
}

static unsigned char *instr_at (int n)
{
    return genmidi + 8 + 36 * n;
}

static unsigned char *voice_data (oplvoice_t *v)
{
    return instr_at (v->instr) + 4 + 16 * v->ivoice;
}

static void release_voice (int index)
{
    oplvoice_t *v;
    int i, n;

    n = alloc_list[index];
    v = &voices[n];
    oplw ((v->array + 0xb0 + v->index), v->b0);		// key off
    v->channel = -1;
    v->note = 0;
    alloc_num--;
    for (i = index; i < alloc_num; i++)
	alloc_list[i] = alloc_list[i + 1];
    free_list[free_num++] = n;
}

// an operator's registers from a GENMIDI operator (tremolo, attack, sustain,
// waveform, scale, level); the carrier starts silent until its volume is set
static void load_op (int op, unsigned char *d, int maxlevel, int *level)
{
    int l;

    l = d[4];
    if (maxlevel)
	l |= 0x3f;
    else
	l |= d[5];
    *level = l;
    oplw (0x40 + op, l);
    oplw (0x20 + op, d[0]);
    oplw (0x60 + op, d[1]);
    oplw (0x80 + op, d[2]);
    oplw (0xe0 + op, d[3]);
}

static void set_instrument (oplvoice_t *v, int instr, int ivoice)
{
    unsigned char *d;
    int modulating;

    if (v->instr == instr && v->ivoice == ivoice)
	return;
    v->instr = instr;
    v->ivoice = ivoice;
    d = voice_data (v);
    modulating = (d[6] & 1) == 0;
    load_op (v->op2 + v->array, d + 7, 1, &v->car_volume);
    load_op (v->op1 + v->array, d, !modulating, &v->mod_volume);
    oplw (v->array + 0xc0 + v->index, d[6] | v->reg_pan);
}

static void set_voice_volume (oplvoice_t *v, int volume)
{
    unsigned char *d;
    int midi_volume, full_volume, car_volume, mod_volume;

    v->note_volume = volume;
    d = voice_data (v);
    midi_volume = 2 * (vol_map[chans[v->channel].volume] + 1);
    full_volume = (vol_map[v->note_volume] * midi_volume) >> 9;
    car_volume = 0x3f - full_volume;
    if (car_volume != (v->car_volume & 0x3f))
    {
	v->car_volume = car_volume | (v->car_volume & 0xc0);
	oplw (v->array + 0x40 + v->op2, v->car_volume);
	if ((d[6] & 1) != 0 && d[5] != 0x3f)
	{
	    mod_volume = d[5];
	    if (mod_volume < car_volume)
		mod_volume = car_volume;
	    mod_volume |= v->mod_volume & 0xc0;
	    if (mod_volume != v->mod_volume)
	    {
		v->mod_volume = mod_volume;
		oplw (v->array + 0x40 + v->op1, mod_volume | (d[4] & 0xc0));
	    }
	}
    }
}

// DMX's frequency for the voice, then scaled to the card's rate
static void update_freq (oplvoice_t *v)
{
    unsigned char *ins, *d;
    int note, fi, sub, oct, freq, fnum, blk;

    ins = instr_at (v->instr);
    d = voice_data (v);
    note = v->note;
    if (!(ins[0] & 1))
    {
	fi = d[14] | (d[15] << 8);
	if (fi & 0x8000)
	    fi -= 0x10000;
	note += fi;
    }
    while (note < 0)
	note += 12;
    while (note > 95)
	note -= 12;
    fi = 64 + 32 * note + chans[v->channel].bend;
    if (v->ivoice != 0)
	fi += (ins[2] / 2) - 64;
    if (fi < 0)
	fi = 0;
    if (fi < 284)
	freq = freq_curve[fi];
    else
    {
	sub = (fi - 284) % (12 * 32);
	oct = (fi - 284) / (12 * 32);
	if (oct >= 7)
	    oct = 7;
	freq = freq_curve[sub + 284] | (oct << 10);
    }
    if (freq == v->freq)
	return;
    v->freq = freq;
    fnum = ((freq & 1023) * 67369 + 32768) >> 16;	// x 49716 / 48363
    blk = (freq >> 10) & 7;
    if (fnum > 1023)
    {
	if (blk < 7)
	{
	    fnum = (fnum + 1) >> 1;
	    blk++;
	}
	else
	    fnum = 1023;
    }
    v->b0 = (blk << 2) | (fnum >> 8);
    oplw (v->array + 0xa0 + v->index, fnum & 0xff);
    oplw (v->array + 0xb0 + v->index, v->b0 | 0x20);
}

static void voice_key_on (int ch, int instr, int ivoice, int note, int key, int volume)
{
    oplvoice_t *v;
    int n, i;

    if (free_num == 0)
	return;
    n = free_list[0];
    free_num--;
    for (i = 0; i < free_num; i++)
	free_list[i] = free_list[i + 1];
    alloc_list[alloc_num++] = n;
    v = &voices[n];
    v->channel = ch;
    v->key = key;
    if (instr_at (instr)[0] & 1)
	v->note = instr_at (instr)[3];		// a fixed pitch
    else
	v->note = note;
    v->reg_pan = chans[ch].pan;
    set_instrument (v, instr, ivoice);
    set_voice_volume (v, volume);
    v->freq = 0;
    update_freq (v);
}

static void key_on_event (int ch, int key, int volume)
{
    int instr, note;

    note = key;
    if (ch == 15)				// percussion: an instrument a key
    {
	if (key < 35 || key > 81)
	    return;
	instr = 128 + key - 35;
	note = 60;
    }
    else
	instr = chans[ch].instr;
    if (free_num == 0)
	replace_voice ();
    voice_key_on (ch, instr, 0, note, key, volume);
    if (instr_at (instr)[0] & 4)		// a double voice
	voice_key_on (ch, instr, 1, note, key, volume);
}

static void key_off_event (int ch, int key)
{
    int i;

    for (i = 0; i < alloc_num; i++)
	if (voices[alloc_list[i]].channel == ch && voices[alloc_list[i]].key == key)
	{
	    release_voice (i);
	    i--;
	}
}

// all voices busy: a second voice, else the one on the highest channel
static void replace_voice (void)
{
    int i, r;

    r = 0;
    for (i = 0; i < alloc_num; i++)
	if (voices[alloc_list[i]].ivoice != 0
	    || voices[alloc_list[i]].channel >= voices[alloc_list[r]].channel)
	    r = i;
    release_voice (r);
}

static void set_channel_volume (int ch, int volume)
{
    int i;

    chans[ch].volume_base = volume;
    if (volume > mus_volume)
	volume = mus_volume;
    chans[ch].volume = volume;
    for (i = 0; i < NOPL; i++)
	if (voices[i].channel == ch)
	    set_voice_volume (&voices[i], voices[i].note_volume);
}

// MUS pan: 0 left .. 64 centre .. 127 right; OPL3's C0h bit 4 = left, 5 = right
static void set_channel_pan (int ch, int pan)
{
    int p, i;
    unsigned char *d;

    if (pan >= 96)
	p = 0x20;
    else if (pan <= 48)
	p = 0x10;
    else
	p = 0x30;
    if (chans[ch].pan == p)
	return;
    chans[ch].pan = p;
    for (i = 0; i < NOPL; i++)
	if (voices[i].channel == ch)
	{
	    voices[i].reg_pan = p;
	    d = voice_data (&voices[i]);
	    oplw (voices[i].array + 0xc0 + voices[i].index, d[6] | p);
	}
}

static void all_notes_off (int ch)
{
    int i;

    for (i = 0; i < alloc_num; i++)
	if (voices[alloc_list[i]].channel == ch)
	{
	    release_voice (i);
	    i--;
	}
}

// the bent voices go to the end of the list (as DMX: they are stolen last)
static void pitch_bend (int ch, int bend)
{
    int i, n, m, k;
    int bent[NOPL];

    chans[ch].bend = bend;
    n = m = 0;
    for (i = 0; i < alloc_num; i++)
    {
	k = alloc_list[i];
	if (voices[k].channel == ch)
	{
	    update_freq (&voices[k]);
	    bent[m++] = k;
	}
	else
	    alloc_list[n++] = k;
    }
    for (i = 0; i < m; i++)
	alloc_list[n + i] = bent[i];
}
