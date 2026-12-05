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
// DESCRIPTION:
//	Endianess handling, swapping 16bit and 32bit.
//
//-----------------------------------------------------------------------------


#ifndef __M_SWAP__
#define __M_SWAP__


#ifdef __GNUG__
#pragma interface
#endif


// Endianess handling.
// WAD files are stored little endian.
#ifdef __BIG_ENDIAN__
short	SwapSHORT(short);
long	SwapLONG(long);
#define SHORT(x)	((short)SwapSHORT((unsigned short) (x)))
#define LONG(x)         ((long)SwapLONG((unsigned long) (x)))
#else
#define SHORT(x)	(x)
#define LONG(x)         (x)
#endif

// Kronos: short is 32 bits and every struct member is word-aligned, so the
// WAD's packed records are read field by field from a byte pointer p at
// byte offset o (little endian; RS16 sign-extends, RU16 does not).
#define RU8(p,o)	((int)((byte *)(p))[o])
#define RU16(p,o)	(RU8(p,o) | (RU8(p,(o)+1) << 8))
#define RS16(p,o)	((RU16(p,o) ^ 0x8000) - 0x8000)
#define RS32(p,o)	(RU16(p,o) | (RU8(p,(o)+2) << 16) | (RU8(p,(o)+3) << 24))




#endif
//-----------------------------------------------------------------------------
//
// $Log:$
//
//-----------------------------------------------------------------------------
