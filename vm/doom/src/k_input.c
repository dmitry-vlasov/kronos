// k_input.c -- Kronos (2026-11-28): DOOM's keyboard and mouse from the OS.
//
// The keys come from Excelsior's Keyboard module (the task's KEY device: the
// serial console, or kterm's terminal on the bus) and the mouse from its CPD
// module (the task's CPD device: busmouse's /dev/mou0, which kterm feeds
// with the host's USB mouse), both called through the link stubs in kstub/.
//
// A terminal sends characters, not key presses and releases: a held key is
// one character, then -- after the keyboard's autorepeat delay (~500 ms) --
// one every ~100 ms. Every character is an ev_keydown, as the typematic
// repeats were under DOS, and the release (ev_keyup) is made up when the
// characters stop: k_first tics after a key that has not repeated yet (so
// a held key is not let go during the autorepeat delay; a tap therefore
// lasts that long), k_rep tics after its last repeat. The keyboard repeats
// only the last key pressed, so two held keys do not work: turn with the
// mouse, move with the keys. -kfirst N and -krep N (tics) change the times.
//
// The mouse's moves are summed over a tic (DOOM takes one mouse event's move
// per tic) and a button counts as down for a tic if it was down at any time
// in it, so a short click is not lost.
//
// The keys: the arrows, Esc (or `, since Esc alone waits in the terminal
// driver for an escape sequence -- Esc Esc gives one), Enter, Tab,
// Backspace, F1-F12 (F5 is the kterm terminal's mouse mode), the printable
// characters (letters as lower case), and x = fire (Ctrl cannot be sent).
#ifdef kronos
#include <stdlib.h>
#include "doomdef.h"
#include "d_event.h"
#include "d_main.h"
#include "m_argv.h"
#include "i_system.h"
#include "doomstat.h"

modula void k_kbread ();	// Keyboard.read (VAR ch: CHAR)
modula int  k_kbready ();	// Keyboard.ready (): INTEGER
modula void k_cpdread ();	// CPD.read (VAR x, y: INTEGER; VAR keys: BITSET)
modula int  k_cpdready ();	// CPD.ready (): INTEGER

#define NDOWN	8

int	k_first = 20;		// tics: a key without a repeat yet (~570 ms)
int	k_rep = 6;		// tics: after the last repeat (~170 ms)
int	k_init;
int	k_ndown;		// the keys held down: DOOM key, the tic of its
int	k_dkey[NDOWN];		//   last character, and whether it has repeated
int	k_dlast[NDOWN];
int	k_drep[NDOWN];
int	k_mbtn;			// the mouse buttons now
int	k_mrep;			// the buttons the last ev_mouse reported
int	k_quit;			// -kquit N: I_Quit at tic N (as the quit prompt's y)

static void k_post (int type, int a, int b, int c)
{
    event_t	ev;

    ev.type = type;
    ev.data1 = a;
    ev.data2 = b;
    ev.data3 = c;
    D_PostEvent (&ev);
}

// an Excelsior key code -> a DOOM key, -1 = none
static int k_xlate (int c)
{
    switch (c)
    {
      case 0200: return KEY_UPARROW;
      case 0201: return KEY_DOWNARROW;
      case 0202: return KEY_RIGHTARROW;
      case 0203: return KEY_LEFTARROW;
      case 033:
      case '`': return KEY_ESCAPE;
      case 015:
      case 012: return KEY_ENTER;
      case 011: return KEY_TAB;
      case 010:
      case 0177: return KEY_BACKSPACE;
      case 'x':
      case 'X': return KEY_RCTRL;
      case 0220: return KEY_F1;
      case 0221: return KEY_F2;
      case 0222: return KEY_F3;
      case 0223: return KEY_F4;
      case 0224: return KEY_F5;
      case 0225: return KEY_F6;
      case 0226: return KEY_F7;
      case 0227: return KEY_F8;
      case 0230: return KEY_F9;
      case 0231: return KEY_F10;
      case 0232: return KEY_F11;
      case 0233: return KEY_F12;
    }
    if (c >= 'A' && c <= 'Z')
	return c - 'A' + 'a';
    if (c >= ' ' && c < 0177)
	return c;
    return -1;
}

static void k_keys (int now)
{
    int		c, k, i, n;

    for (n = 0; n < 32 && k_kbready () > 0; n++)
    {
	c = 0;
	k_kbread (&c);
	k = k_xlate (c & 255);
	if (k < 0)
	    continue;
	for (i = 0; i < k_ndown && k_dkey[i] != k; i++)
	    ;
	if (i < k_ndown)
	    k_drep[i] = 1;		// held: a repeat (or tapped again)
	else
	{
	    if (k_ndown == NDOWN)	// full: the oldest goes up
	    {
		k_post (ev_keyup, k_dkey[0], 0, 0);
		k_ndown--;
		k_dkey[0] = k_dkey[k_ndown];
		k_dlast[0] = k_dlast[k_ndown];
		k_drep[0] = k_drep[k_ndown];
	    }
	    i = k_ndown++;
	    k_dkey[i] = k;
	    k_drep[i] = 0;
	}
	k_dlast[i] = now;
	k_post (ev_keydown, k, 0, 0);
    }
    for (i = 0; i < k_ndown; )
    {
	if (now - k_dlast[i] > (k_drep[i] ? k_rep : k_first))
	{
	    k_post (ev_keyup, k_dkey[i], 0, 0);
	    k_ndown--;
	    k_dkey[i] = k_dkey[k_ndown];
	    k_dlast[i] = k_dlast[k_ndown];
	    k_drep[i] = k_drep[k_ndown];
	}
	else
	    i++;
    }
}

static void k_mouse (void)
{
    int		x, y, b, dx, dy, any, n;

    dx = dy = 0;
    any = k_mbtn;
    for (n = 0; n < 32 && k_cpdready () > 0; n++)
    {
	x = y = b = 0;
	k_cpdread (&x, &y, &b);
	dx += x;
	dy += y;
	k_mbtn = b & 7;
	any |= k_mbtn;			// down at any time in the tic: down
    }
    if (n || k_mrep != k_mbtn)		// dy > 0 = up = forward
    {
	if (!n)
	    any = k_mbtn;		// a click's release, a tic later
	k_post (ev_mouse, any, dx << 2, dy << 2);
	k_mrep = any;
    }
}

void K_StartTic (void)
{
    int		p;

    if (!k_init)
    {
	k_init = 1;
	if ((p = M_CheckParm ("-kfirst")) && p < myargc - 1)
	    k_first = atoi (myargv[p+1]);
	if ((p = M_CheckParm ("-krep")) && p < myargc - 1)
	    k_rep = atoi (myargv[p+1]);
	if ((p = M_CheckParm ("-kquit")) && p < myargc - 1)
	    k_quit = atoi (myargv[p+1]);
    }
    if (k_quit && gametic >= k_quit)
	I_Quit ();
    k_keys (I_GetTime ());
    k_mouse ();
}
#endif
