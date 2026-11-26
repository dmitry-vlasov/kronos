// Emacs style mode select   -*- C++ -*- 
//-----------------------------------------------------------------------------
//
// $Id:$
//
// Copyright (C) 1993-1996 by id Software, Inc.
//
// This source is available for distribution and/or modification
// only under the terms of the DOOM Source Code License as
// published by id Software. All rights reserved.
//
// The source is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// FITNESS FOR A PARTICULAR PURPOSE. See the DOOM Source Code License
// for more details.
//
// $Log:$
//
// DESCRIPTION:
//	Fixed point implementation.
//
//-----------------------------------------------------------------------------


static const char
rcsid[] = "$Id: m_bbox.c,v 1.1 1997/02/03 22:45:10 b1 Exp $";

#include "stdlib.h"

#include "doomtype.h"
#include "i_system.h"

#ifdef __GNUG__
#pragma implementation "m_fixed.h"
#endif
#include "m_fixed.h"




// Kronos: no 64-bit integers (and double is a 32-bit float), so both are
// done in 32 bits.  FixedMul = bits 16..47 of the 64-bit product, from the
// 16-bit halves (a = ah*2^16 + al, al >= 0; >> on int is arithmetic, i.e.
// floors, exactly as the 64-bit shift did).  Every term wraps mod 2^32 like
// the original's (fixed_t) cast.

fixed_t
FixedMul
( fixed_t	a,
  fixed_t	b )
{
    int		ah = a >> FRACBITS, bh = b >> FRACBITS;
    unsigned	al = a & 0xffff, bl = b & 0xffff;

    return ((ah * bh) << FRACBITS) + ah * (int)bl + (int)al * bh
	   + (int)((al * bl) >> FRACBITS);
}



//
// FixedDiv, C version.
//

fixed_t
FixedDiv
( fixed_t	a,
  fixed_t	b )
{
    if ( (abs(a)>>14) >= abs(b))
	return (a^b)<0 ? MININT : MAXINT;
    return FixedDiv2 (a,b);
}



// (a << 16) / b truncated toward zero, as the 64-bit original.  FixedDiv
// guarantees |a| / |b| < 2^14, so the quotient fits; the 16 fraction bits
// come from a shift-subtract that keeps every value below 2^31 (pcc's
// unsigned compares are the signed instructions).
fixed_t
FixedDiv2
( fixed_t	a,
  fixed_t	b )
{
    int		neg = (a ^ b) < 0;
    int		ua = a < 0 ? -a : a, ub = b < 0 ? -b : b;
    int		q, r, i;

    if (ub == 0)
	I_Error ("FixedDiv: divide by zero");
    if (ua < 0)			// a == MININT
	ua = MAXINT;
    q = ua / ub;
    r = ua % ub;
    for (i = 0; i < FRACBITS; i++)
    {
	q <<= 1;
	if (r >= ub - r)
	{
	    r -= ub - r;
	    q |= 1;
	}
	else
	    r += r;
    }
    return neg ? -q : q;
}


// Kronos: 0xffffffffu / b for 0 < b < 2^31 (r_segs' dc_iscale).  pcc's
// unsigned division is the signed instruction, so 0xffffffffu / b came out
// as -1 / b.  (2^32 - 1) = 2 (q b + r) + 1 with q, r = (2^31 - 1) / b, % b,
// so the quotient is 2q + (2r + 1 >= b), compared without overflow.
unsigned
FixedRecip32 (int b)
{
    int q = MAXINT / b, r = MAXINT % b;

    return (unsigned)(q + q) + (r >= b - r - 1 ? 1 : 0);
}

// Kronos: a / b for unsigned a (any value) and 0 < b < 2^31.  pcc's unsigned
// division is the signed instruction (wrong once a >= 2^31); halve a, divide,
// double, and correct by one (the unsigned compare is right under pcc -q).
unsigned
UDiv (unsigned a, unsigned b)
{
    unsigned q, r;

    if ((int)a >= 0)
	return (unsigned)((int)a / (int)b);
    q = (unsigned)((int)(a >> 1) / (int)b) << 1;
    r = a - q * b;
    if (r >= b)
	q++;
    return q;
}
