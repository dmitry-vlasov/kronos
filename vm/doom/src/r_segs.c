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
//	All the clipping: columns, horizontal spans, sky columns.
//
//-----------------------------------------------------------------------------


static const char
rcsid[] = "$Id: r_segs.c,v 1.3 1997/01/29 20:10:19 b1 Exp $";





#include <stdlib.h>

#include "i_system.h"

#include "doomdef.h"
#include "doomstat.h"

#include "r_local.h"
#include "r_sky.h"
#include "w_wad.h"	// Kronos: lumpcache, W_CachePatchNum (R_RenderSegLoop)
#include "z_zone.h"
#include "k_mem.h"	// Kronos: word-at-a-time memset/memcpy

#ifdef kronos
extern int k_cdraw;	// k_draw.c: -cdraw, the C code instead of SYS 10h-14h
#endif
extern int*		texturewidthmask;	// r_data.c (R_RenderSegLoop)
extern short**		texturecolumnlump;
extern unsigned short**	texturecolumnofs;
extern byte**		texturecomposite;


// OPTIMIZE: closed two sided lines as single sided

// True if any of the segs textures might be visible.
boolean		segtextured;	

// False if the back side is the same plane.
boolean		markfloor;	
boolean		markceiling;

boolean		maskedtexture;
int		toptexture;
int		bottomtexture;
int		midtexture;


angle_t		rw_normalangle;
// angle to line origin
int		rw_angle1;	

//
// regular wall
//
int		rw_x;
int		rw_stopx;
angle_t		rw_centerangle;
fixed_t		rw_offset;
fixed_t		rw_distance;
fixed_t		rw_scale;
fixed_t		rw_scalestep;
fixed_t		rw_midtexturemid;
fixed_t		rw_toptexturemid;
fixed_t		rw_bottomtexturemid;

int		worldtop;
int		worldbottom;
int		worldhigh;
int		worldlow;

fixed_t		pixhigh;
fixed_t		pixlow;
fixed_t		pixhighstep;
fixed_t		pixlowstep;

fixed_t		topfrac;
fixed_t		topstep;

fixed_t		bottomfrac;
fixed_t		bottomstep;


lighttable_t**	walllights;

short*		maskedtexturecol;



//
// R_RenderMaskedSegRange
//
void
R_RenderMaskedSegRange
( drawseg_t*	ds,
  int		x1,
  int		x2 )
{
    unsigned	index;
    column_t*	col;
    int		lightnum;
    int		texnum;
    
    // Calculate light table.
    // Use different light tables
    //   for horizontal / vertical / diagonal. Diagonal?
    // OPTIMIZE: get rid of LIGHTSEGSHIFT globally
    curline = ds->curline;
    frontsector = curline->frontsector;
    backsector = curline->backsector;
    texnum = texturetranslation[curline->sidedef->midtexture];
	
    lightnum = (frontsector->lightlevel >> LIGHTSEGSHIFT)+extralight;

    if (curline->v1->y == curline->v2->y)
	lightnum--;
    else if (curline->v1->x == curline->v2->x)
	lightnum++;

    if (lightnum < 0)		
	walllights = scalelight[0];
    else if (lightnum >= LIGHTLEVELS)
	walllights = scalelight[LIGHTLEVELS-1];
    else
	walllights = scalelight[lightnum];

    maskedtexturecol = ds->maskedtexturecol;

    rw_scalestep = ds->scalestep;		
    spryscale = ds->scale1 + (x1 - ds->x1)*rw_scalestep;
    mfloorclip = ds->sprbottomclip;
    mceilingclip = ds->sprtopclip;
    
    // find positioning
    if (curline->linedef->flags & ML_DONTPEGBOTTOM)
    {
	dc_texturemid = frontsector->floorheight > backsector->floorheight
	    ? frontsector->floorheight : backsector->floorheight;
	dc_texturemid = dc_texturemid + textureheight[texnum] - viewz;
    }
    else
    {
	dc_texturemid =frontsector->ceilingheight<backsector->ceilingheight
	    ? frontsector->ceilingheight : backsector->ceilingheight;
	dc_texturemid = dc_texturemid - viewz;
    }
    dc_texturemid += curline->sidedef->rowoffset;
			
    if (fixedcolormap)
	dc_colormap = fixedcolormap;
    
    // draw the columns
    for (dc_x = x1 ; dc_x <= x2 ; dc_x++)
    {
	// calculate lighting
	if (maskedtexturecol[dc_x] != MAXSHORT)
	{
	    if (!fixedcolormap)
	    {
		index = spryscale>>LIGHTSCALESHIFT;

		if (index >=  MAXLIGHTSCALE )
		    index = MAXLIGHTSCALE-1;

		dc_colormap = walllights[index];
	    }
			
	    sprtopscreen = centeryfrac - FixedMul(dc_texturemid, spryscale);
	    dc_iscale = FixedRecip32 (spryscale);
	    
	    // draw the texture
	    col = (column_t *)( 
		(byte *)R_GetColumn(texnum,maskedtexturecol[dc_x]) -3);
			
	    R_DrawMaskedColumn (col);
	    maskedtexturecol[dc_x] = MAXSHORT;
	}
	spryscale += rw_scalestep;
    }
	
}




//
// R_RenderSegLoop
// Draws zero, one, or two textures (and possibly a masked
//  texture) for walls.
// Can draw or mark the starting pixel of floor and ceiling
//  textures.
// CALLED: CORE LOOPING ROUTINE.
//
#define HEIGHTBITS		12
#define HEIGHTUNIT		(1<<HEIGHTBITS)

// Kronos (2026-11-28): the same loop with its repeated work taken out.
// ceilingclip[rw_x] and floorclip[rw_x] are read once a column (cc, fc: cc
// follows the top tier's store, which the bottom tier reads); the planes'
// top/bottom arrays and each tier's texture tables are fetched once a call;
// FixedRecip32 is inline with one division instead of two (r = MAXINT -
// q * b is MAXINT % b); R_GetColumn's patch case is inline and remembers its
// last patch per tier: W_CachePatchNum is called again only for another lump
// or when lumpcache no longer holds the block (purged) -- the calls it skips
// would have set the tag to PU_CACHE again and returned the same block.  A
// composite texture's column is inline too once the composite exists (it
// is made, by R_GetColumn, on the first use).  On the Kronos (without
// -cdraw, with R_DrawColumn as colfunc) the texture column, the light and the
// reciprocal are SYS 16h, and the column goes straight to SYS 14h, without
// R_DrawColumn's call and checks
// (the clip arrays keep yl..yh inside the view).  The results are those of
// the original loop, column for column.
void R_RenderSegLoop (void)
{
    // The asm below names locals by slot (pcc: locals from 5 in the order
    // declared): add new ones at the end and check build/r_segs.a.
    angle_t		angle;		// local 5
    unsigned		index;		// 6
    int			yl;		// 7
    int			yh;		// 8
    int			mid;		// 9
    fixed_t		texturecolumn;	// 10
    int			top;		// 11
    int			bottom;		// 12
    int			cc, fc;		// 13, 14
    int			q, r;		// 15, 16
    byte		*src;		// 17
    byte		*ctop, *cbot;	// 18, 19
    byte		*ftop, *fbot;	// 20, 21
    int			fast;		// 22
    int			col, lump;	// 23, 24
    int			mmask, tmask, bmask;
    short		*mlumps, *tlumps, *blumps;
    unsigned short	*mofs, *tofs, *bofs;
    int			mlump, tlump, blump;
    byte		*mptr, *tptr, *bptr;

    fast = 0;
#ifdef kronos
    fast = !k_cdraw && colfunc == (void (*) (void)) R_DrawColumn;
#endif
    ctop = cbot = ftop = fbot = 0;
    if (markceiling)
    {
	ctop = ceilingplane->top;
	cbot = ceilingplane->bottom;
    }
    if (markfloor)
    {
	ftop = floorplane->top;
	fbot = floorplane->bottom;
    }
    mmask = tmask = bmask = 0;
    mlumps = tlumps = blumps = 0;
    mofs = tofs = bofs = 0;
    mlump = tlump = blump = 0;		// lump 0 is never a patch column's
    mptr = tptr = bptr = 0;
    if (midtexture)
    {
	mmask = texturewidthmask[midtexture];
	mlumps = texturecolumnlump[midtexture];
	mofs = texturecolumnofs[midtexture];
    }
    if (toptexture)
    {
	tmask = texturewidthmask[toptexture];
	tlumps = texturecolumnlump[toptexture];
	tofs = texturecolumnofs[toptexture];
    }
    if (bottomtexture)
    {
	bmask = texturewidthmask[bottomtexture];
	blumps = texturecolumnlump[bottomtexture];
	bofs = texturecolumnofs[bottomtexture];
    }
    texturecolumn = 0;
    src = 0;

    for ( ; rw_x < rw_stopx ; rw_x++)
    {
	cc = ceilingclip[rw_x];
	fc = floorclip[rw_x];

	// mark floor / ceiling areas
	yl = (topfrac+HEIGHTUNIT-1)>>HEIGHTBITS;

	// no space above wall?
	if (yl < cc+1)
	    yl = cc+1;

	if (markceiling)
	{
	    top = cc+1;
	    bottom = yl-1;

	    if (bottom >= fc)
		bottom = fc-1;

	    if (top <= bottom)
	    {
		ctop[rw_x] = top;
		cbot[rw_x] = bottom;
	    }
	}

	yh = bottomfrac>>HEIGHTBITS;

	if (yh >= fc)
	    yh = fc-1;

	if (markfloor)
	{
	    top = yh+1;
	    bottom = fc-1;
	    if (top <= cc)
		top = cc+1;
	    if (top <= bottom)
	    {
		ftop[rw_x] = top;
		fbot[rw_x] = bottom;
	    }
	}

	// texturecolumn and lighting are independent of wall tiers
	if (segtextured)
	{
#ifdef kronos
	    if (fast)
	    {
		// SYS 16h (2026-11-28): the C below in one instruction --
		// pops rw_distance, the angle sum, finetangent, rw_scale,
		// walllights, rw_offset; pushes texturecolumn, the colormap
		// and iscale (dc_x is R_DrawColumn's: the column goes to SYS
		// 14h with rw_x below).
		asm (" lw rw_offset");
		asm (" lw walllights");
		asm (" lw rw_scale");
		asm (" lw finetangent");
		asm (" lw rw_x");		// rw_centerangle + xtoviewangle[rw_x]
		asm (" lw xtoviewangle");
		asm (" lxw");
		asm (" lw rw_centerangle");
		asm (" add");
		asm (" lw rw_distance");
		asm (" sys 22");
		asm (" sw dc_iscale");
		asm (" sw dc_colormap");
		asm (" slw 10");		// texturecolumn
	    }
	    else
#endif
	    {
		// calculate texture offset
		angle = (rw_centerangle + xtoviewangle[rw_x])>>ANGLETOFINESHIFT;
		texturecolumn = rw_offset-FixedMul(finetangent[angle],rw_distance);
		texturecolumn >>= FRACBITS;
		// calculate lighting
		index = rw_scale>>LIGHTSCALESHIFT;

		if (index >=  MAXLIGHTSCALE )
		    index = MAXLIGHTSCALE-1;

		dc_colormap = walllights[index];
		dc_x = rw_x;
		q = MAXINT / rw_scale;		// FixedRecip32 (rw_scale)
		r = MAXINT - q * rw_scale;
		dc_iscale = (unsigned)(q + q) + (r >= rw_scale - r - 1);
	    }
	}

	// draw the wall tiers
	if (midtexture)
	{
	    // single sided line
	    col = texturecolumn & mmask;
	    lump = mlumps[col];
	    if (lump > 0)
	    {
		if (lump != mlump || (byte *)lumpcache[lump] != mptr)
		{
		    mptr = (byte *)W_CachePatchNum (lump, PU_CACHE);
		    mlump = lump;
		}
		src = mptr + mofs[col];
	    }
	    else if (texturecomposite[midtexture])	// R_GetColumn's composite case
		src = texturecomposite[midtexture] + mofs[col];
	    else
		src = R_GetColumn (midtexture, texturecolumn);
#ifdef kronos
	    if (fast)
	    {
		if (yl <= yh)
		{
		    asm (" llw 7");		// dest = ylookup[yl] + columnofs[rw_x]
		    asm (" lw ylookup");
		    asm (" lxw");
		    asm (" lw rw_x");
		    asm (" lw columnofs");
		    asm (" lxw");
		    asm (" add");
		    asm (" llw 8");		// n = yh - yl + 1
		    asm (" llw 7");
		    asm (" sub");
		    asm (" lsa 1");
		    asm (" llw 7");		// frac
		    asm (" lw centery");
		    asm (" sub");
		    asm (" lw dc_iscale");
		    asm (" mul");
		    asm (" lw rw_midtexturemid");
		    asm (" add");
		    asm (" lw dc_iscale");	// step
		    asm (" llw 17");		// source
		    asm (" lw dc_colormap");
		    asm (" li 320");
		    asm (" sys 20");
		}
	    }
	    else
#endif
	    {
		dc_yl = yl;
		dc_yh = yh;
		dc_texturemid = rw_midtexturemid;
		dc_source = src;
		colfunc ();
	    }
	    ceilingclip[rw_x] = viewheight;
	    floorclip[rw_x] = -1;
	}
	else
	{
	    // two sided line
	    if (toptexture)
	    {
		// top wall
		mid = pixhigh>>HEIGHTBITS;
		pixhigh += pixhighstep;

		if (mid >= fc)
		    mid = fc-1;

		if (mid >= yl)
		{
		    col = texturecolumn & tmask;
		    lump = tlumps[col];
		    if (lump > 0)
		    {
			if (lump != tlump || (byte *)lumpcache[lump] != tptr)
			{
			    tptr = (byte *)W_CachePatchNum (lump, PU_CACHE);
			    tlump = lump;
			}
			src = tptr + tofs[col];
		    }
		    else if (texturecomposite[toptexture])	// R_GetColumn's composite case
			src = texturecomposite[toptexture] + tofs[col];
		    else
			src = R_GetColumn (toptexture, texturecolumn);
#ifdef kronos
		    if (fast)
		    {
			asm (" llw 7");		// dest = ylookup[yl] + columnofs[rw_x]
			asm (" lw ylookup");
			asm (" lxw");
			asm (" lw rw_x");
			asm (" lw columnofs");
			asm (" lxw");
			asm (" add");
			asm (" llw 9");		// n = mid - yl + 1
			asm (" llw 7");
			asm (" sub");
			asm (" lsa 1");
			asm (" llw 7");		// frac
			asm (" lw centery");
			asm (" sub");
			asm (" lw dc_iscale");
			asm (" mul");
			asm (" lw rw_toptexturemid");
			asm (" add");
			asm (" lw dc_iscale");	// step
			asm (" llw 17");	// source
			asm (" lw dc_colormap");
			asm (" li 320");
			asm (" sys 20");
		    }
		    else
#endif
		    {
			dc_yl = yl;
			dc_yh = mid;
			dc_texturemid = rw_toptexturemid;
			dc_source = src;
			colfunc ();
		    }
		    ceilingclip[rw_x] = cc = mid;
		}
		else
		    ceilingclip[rw_x] = cc = yl-1;
	    }
	    else
	    {
		// no top wall
		if (markceiling)
		    ceilingclip[rw_x] = cc = yl-1;
	    }

	    if (bottomtexture)
	    {
		// bottom wall
		mid = (pixlow+HEIGHTUNIT-1)>>HEIGHTBITS;
		pixlow += pixlowstep;

		// no space above wall?
		if (mid <= cc)
		    mid = cc+1;

		if (mid <= yh)
		{
		    col = texturecolumn & bmask;
		    lump = blumps[col];
		    if (lump > 0)
		    {
			if (lump != blump || (byte *)lumpcache[lump] != bptr)
			{
			    bptr = (byte *)W_CachePatchNum (lump, PU_CACHE);
			    blump = lump;
			}
			src = bptr + bofs[col];
		    }
		    else if (texturecomposite[bottomtexture])	// R_GetColumn's composite case
			src = texturecomposite[bottomtexture] + bofs[col];
		    else
			src = R_GetColumn (bottomtexture, texturecolumn);
#ifdef kronos
		    if (fast)
		    {
			asm (" llw 9");		// dest = ylookup[mid] + columnofs[rw_x]
			asm (" lw ylookup");
			asm (" lxw");
			asm (" lw rw_x");
			asm (" lw columnofs");
			asm (" lxw");
			asm (" add");
			asm (" llw 8");		// n = yh - mid + 1
			asm (" llw 9");
			asm (" sub");
			asm (" lsa 1");
			asm (" llw 9");		// frac
			asm (" lw centery");
			asm (" sub");
			asm (" lw dc_iscale");
			asm (" mul");
			asm (" lw rw_bottomtexturemid");
			asm (" add");
			asm (" lw dc_iscale");	// step
			asm (" llw 17");	// source
			asm (" lw dc_colormap");
			asm (" li 320");
			asm (" sys 20");
		    }
		    else
#endif
		    {
			dc_yl = mid;
			dc_yh = yh;
			dc_texturemid = rw_bottomtexturemid;
			dc_source = src;
			colfunc ();
		    }
		    floorclip[rw_x] = mid;
		}
		else
		    floorclip[rw_x] = yh+1;
	    }
	    else
	    {
		// no bottom wall
		if (markfloor)
		    floorclip[rw_x] = yh+1;
	    }

	    if (maskedtexture)
	    {
		// save texturecol
		//  for backdrawing of masked mid texture
		maskedtexturecol[rw_x] = texturecolumn;
	    }
	}

	rw_scale += rw_scalestep;
	topfrac += topstep;
	bottomfrac += bottomstep;
    }
}




//
// R_StoreWallRange
// A wall segment will be drawn
//  between start and stop pixels (inclusive).
//
void
R_StoreWallRange
( int	start,
  int	stop )
{
    fixed_t		hyp;
    fixed_t		sineval;
    angle_t		distangle, offsetangle;
    fixed_t		vtop;
    int			lightnum;

    // don't overflow and crash
    if (ds_p == &drawsegs[MAXDRAWSEGS])
	return;		
		
#ifdef RANGECHECK
    if (start >=viewwidth || start > stop)
	I_Error ("Bad R_RenderWallRange: %d to %d", start , stop);
#endif
    
    sidedef = curline->sidedef;
    linedef = curline->linedef;

    // mark the segment as visible for auto map
    linedef->flags |= ML_MAPPED;
    
    // calculate rw_distance for scale calculation
    rw_normalangle = curline->angle + ANG90;
    offsetangle = abs(rw_normalangle-rw_angle1);
    
    if (offsetangle > ANG90)
	offsetangle = ANG90;

    distangle = ANG90 - offsetangle;
    hyp = R_PointToDist (curline->v1->x, curline->v1->y);
    sineval = finesine[distangle>>ANGLETOFINESHIFT];
    rw_distance = FixedMul (hyp, sineval);
		
	
    ds_p->x1 = rw_x = start;
    ds_p->x2 = stop;
    ds_p->curline = curline;
    rw_stopx = stop+1;
    
    // calculate scale at both ends and step
    ds_p->scale1 = rw_scale = 
	R_ScaleFromGlobalAngle (viewangle + xtoviewangle[start]);
    
    if (stop > start )
    {
	ds_p->scale2 = R_ScaleFromGlobalAngle (viewangle + xtoviewangle[stop]);
	ds_p->scalestep = rw_scalestep = 
	    (ds_p->scale2 - rw_scale) / (stop-start);
    }
    else
    {
	// UNUSED: try to fix the stretched line bug
#if 0
	if (rw_distance < FRACUNIT/2)
	{
	    fixed_t		trx,try;
	    fixed_t		gxt,gyt;

	    trx = curline->v1->x - viewx;
	    try = curline->v1->y - viewy;
			
	    gxt = FixedMul(trx,viewcos); 
	    gyt = -FixedMul(try,viewsin); 
	    ds_p->scale1 = FixedDiv(projection, gxt-gyt)<<detailshift;
	}
#endif
	ds_p->scale2 = ds_p->scale1;
    }
    
    // calculate texture boundaries
    //  and decide if floor / ceiling marks are needed
    worldtop = frontsector->ceilingheight - viewz;
    worldbottom = frontsector->floorheight - viewz;
	
    midtexture = toptexture = bottomtexture = maskedtexture = 0;
    ds_p->maskedtexturecol = NULL;
	
    if (!backsector)
    {
	// single sided line
	midtexture = texturetranslation[sidedef->midtexture];
	// a single sided line is terminal, so it must mark ends
	markfloor = markceiling = true;
	if (linedef->flags & ML_DONTPEGBOTTOM)
	{
	    vtop = frontsector->floorheight +
		textureheight[sidedef->midtexture];
	    // bottom of texture at bottom
	    rw_midtexturemid = vtop - viewz;	
	}
	else
	{
	    // top of texture at top
	    rw_midtexturemid = worldtop;
	}
	rw_midtexturemid += sidedef->rowoffset;

	ds_p->silhouette = SIL_BOTH;
	ds_p->sprtopclip = screenheightarray;
	ds_p->sprbottomclip = negonearray;
	ds_p->bsilheight = MAXINT;
	ds_p->tsilheight = MININT;
    }
    else
    {
	// two sided line
	ds_p->sprtopclip = ds_p->sprbottomclip = NULL;
	ds_p->silhouette = 0;
	
	if (frontsector->floorheight > backsector->floorheight)
	{
	    ds_p->silhouette = SIL_BOTTOM;
	    ds_p->bsilheight = frontsector->floorheight;
	}
	else if (backsector->floorheight > viewz)
	{
	    ds_p->silhouette = SIL_BOTTOM;
	    ds_p->bsilheight = MAXINT;
	    // ds_p->sprbottomclip = negonearray;
	}
	
	if (frontsector->ceilingheight < backsector->ceilingheight)
	{
	    ds_p->silhouette |= SIL_TOP;
	    ds_p->tsilheight = frontsector->ceilingheight;
	}
	else if (backsector->ceilingheight < viewz)
	{
	    ds_p->silhouette |= SIL_TOP;
	    ds_p->tsilheight = MININT;
	    // ds_p->sprtopclip = screenheightarray;
	}
		
	if (backsector->ceilingheight <= frontsector->floorheight)
	{
	    ds_p->sprbottomclip = negonearray;
	    ds_p->bsilheight = MAXINT;
	    ds_p->silhouette |= SIL_BOTTOM;
	}
	
	if (backsector->floorheight >= frontsector->ceilingheight)
	{
	    ds_p->sprtopclip = screenheightarray;
	    ds_p->tsilheight = MININT;
	    ds_p->silhouette |= SIL_TOP;
	}
	
	worldhigh = backsector->ceilingheight - viewz;
	worldlow = backsector->floorheight - viewz;
		
	// hack to allow height changes in outdoor areas
	if (frontsector->ceilingpic == skyflatnum 
	    && backsector->ceilingpic == skyflatnum)
	{
	    worldtop = worldhigh;
	}
	
			
	if (worldlow != worldbottom 
	    || backsector->floorpic != frontsector->floorpic
	    || backsector->lightlevel != frontsector->lightlevel)
	{
	    markfloor = true;
	}
	else
	{
	    // same plane on both sides
	    markfloor = false;
	}
	
			
	if (worldhigh != worldtop 
	    || backsector->ceilingpic != frontsector->ceilingpic
	    || backsector->lightlevel != frontsector->lightlevel)
	{
	    markceiling = true;
	}
	else
	{
	    // same plane on both sides
	    markceiling = false;
	}
	
	if (backsector->ceilingheight <= frontsector->floorheight
	    || backsector->floorheight >= frontsector->ceilingheight)
	{
	    // closed door
	    markceiling = markfloor = true;
	}
	

	if (worldhigh < worldtop)
	{
	    // top texture
	    toptexture = texturetranslation[sidedef->toptexture];
	    if (linedef->flags & ML_DONTPEGTOP)
	    {
		// top of texture at top
		rw_toptexturemid = worldtop;
	    }
	    else
	    {
		vtop =
		    backsector->ceilingheight
		    + textureheight[sidedef->toptexture];
		
		// bottom of texture
		rw_toptexturemid = vtop - viewz;	
	    }
	}
	if (worldlow > worldbottom)
	{
	    // bottom texture
	    bottomtexture = texturetranslation[sidedef->bottomtexture];

	    if (linedef->flags & ML_DONTPEGBOTTOM )
	    {
		// bottom of texture at bottom
		// top of texture at top
		rw_bottomtexturemid = worldtop;
	    }
	    else	// top of texture at top
		rw_bottomtexturemid = worldlow;
	}
	rw_toptexturemid += sidedef->rowoffset;
	rw_bottomtexturemid += sidedef->rowoffset;
	
	// allocate space for masked texture tables
	if (sidedef->midtexture)
	{
	    // masked midtexture
	    maskedtexture = true;
	    ds_p->maskedtexturecol = maskedtexturecol = lastopening - rw_x;
	    lastopening += rw_stopx - rw_x;
	}
    }
    
    // calculate rw_offset (only needed for textured lines)
    segtextured = midtexture | toptexture | bottomtexture | maskedtexture;

    if (segtextured)
    {
	offsetangle = rw_normalangle-rw_angle1;
	
	if (offsetangle > ANG180)
	    offsetangle = -offsetangle;

	if (offsetangle > ANG90)
	    offsetangle = ANG90;

	sineval = finesine[offsetangle >>ANGLETOFINESHIFT];
	rw_offset = FixedMul (hyp, sineval);

	if (rw_normalangle-rw_angle1 < ANG180)
	    rw_offset = -rw_offset;

	rw_offset += sidedef->textureoffset + curline->offset;
	rw_centerangle = ANG90 + viewangle - rw_normalangle;
	
	// calculate light table
	//  use different light tables
	//  for horizontal / vertical / diagonal
	// OPTIMIZE: get rid of LIGHTSEGSHIFT globally
	if (!fixedcolormap)
	{
	    lightnum = (frontsector->lightlevel >> LIGHTSEGSHIFT)+extralight;

	    if (curline->v1->y == curline->v2->y)
		lightnum--;
	    else if (curline->v1->x == curline->v2->x)
		lightnum++;

	    if (lightnum < 0)		
		walllights = scalelight[0];
	    else if (lightnum >= LIGHTLEVELS)
		walllights = scalelight[LIGHTLEVELS-1];
	    else
		walllights = scalelight[lightnum];
	}
    }
    
    // if a floor / ceiling plane is on the wrong side
    //  of the view plane, it is definitely invisible
    //  and doesn't need to be marked.
    
  
    if (frontsector->floorheight >= viewz)
    {
	// above view plane
	markfloor = false;
    }
    
    if (frontsector->ceilingheight <= viewz 
	&& frontsector->ceilingpic != skyflatnum)
    {
	// below view plane
	markceiling = false;
    }

    
    // calculate incremental stepping values for texture edges
    worldtop >>= 4;
    worldbottom >>= 4;
	
    topstep = -FixedMul (rw_scalestep, worldtop);
    topfrac = (centeryfrac>>4) - FixedMul (worldtop, rw_scale);

    bottomstep = -FixedMul (rw_scalestep,worldbottom);
    bottomfrac = (centeryfrac>>4) - FixedMul (worldbottom, rw_scale);
	
    if (backsector)
    {	
	worldhigh >>= 4;
	worldlow >>= 4;

	if (worldhigh < worldtop)
	{
	    pixhigh = (centeryfrac>>4) - FixedMul (worldhigh, rw_scale);
	    pixhighstep = -FixedMul (rw_scalestep,worldhigh);
	}
	
	if (worldlow > worldbottom)
	{
	    pixlow = (centeryfrac>>4) - FixedMul (worldlow, rw_scale);
	    pixlowstep = -FixedMul (rw_scalestep,worldlow);
	}
    }
    
    // render it
    if (markceiling)
	ceilingplane = R_CheckPlane (ceilingplane, rw_x, rw_stopx-1);
    
    if (markfloor)
	floorplane = R_CheckPlane (floorplane, rw_x, rw_stopx-1);

    R_RenderSegLoop ();

    
    // save sprite clipping info
    if ( ((ds_p->silhouette & SIL_TOP) || maskedtexture)
	 && !ds_p->sprtopclip)
    {
	memcpy (lastopening, ceilingclip+start, sizeof(short)*(rw_stopx-start));	// Kronos: was 2*
	ds_p->sprtopclip = lastopening - start;
	lastopening += rw_stopx - start;
    }
    
    if ( ((ds_p->silhouette & SIL_BOTTOM) || maskedtexture)
	 && !ds_p->sprbottomclip)
    {
	memcpy (lastopening, floorclip+start, sizeof(short)*(rw_stopx-start));	// Kronos: was 2*
	ds_p->sprbottomclip = lastopening - start;
	lastopening += rw_stopx - start;	
    }

    if (maskedtexture && !(ds_p->silhouette&SIL_TOP))
    {
	ds_p->silhouette |= SIL_TOP;
	ds_p->tsilheight = MININT;
    }
    if (maskedtexture && !(ds_p->silhouette&SIL_BOTTOM))
    {
	ds_p->silhouette |= SIL_BOTTOM;
	ds_p->bsilheight = MAXINT;
    }
    ds_p++;
}

