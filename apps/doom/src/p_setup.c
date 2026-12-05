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
//	Do all the WAD I/O, get map description,
//	set up initial state and misc. LUTs.
//
//-----------------------------------------------------------------------------

static const char
rcsid[] = "$Id: p_setup.c,v 1.5 1997/02/03 22:45:12 b1 Exp $";


#include <math.h>
#include "m_argv.h"	// -kdebug

#include "z_zone.h"

#include "m_swap.h"
#include "m_bbox.h"

#include "g_game.h"

#include "i_system.h"
#include "w_wad.h"

#include "doomdef.h"
#include "p_local.h"

#include "s_sound.h"

#include "doomstat.h"


void	P_SpawnMapThing (mapthing_t*	mthing);


//
// MAP related Lookup tables.
// Store VERTEXES, LINEDEFS, SIDEDEFS, etc.
//
int		numvertexes;
vertex_t*	vertexes;

int		numsegs;
seg_t*		segs;

int		numsectors;
sector_t*	sectors;

int		numsubsectors;
subsector_t*	subsectors;

int		numnodes;
node_t*		nodes;

int		numlines;
line_t*		lines;

int		numsides;
side_t*		sides;


// BLOCKMAP
// Created from axis aligned bounding box
// of the map, a rectangular array of
// blocks of size ...
// Used to speed up collision detection
// by spatial subdivision in 2D.
//
// Blockmap size.
int		bmapwidth;
int		bmapheight;	// size in mapblocks
short*		blockmap;	// int for larger maps
// offsets in blockmap are from here
short*		blockmaplump;		
// origin of block map
fixed_t		bmaporgx;
fixed_t		bmaporgy;
// for thing chains
mobj_t**	blocklinks;		


// REJECT
// For fast sight rejection.
// Speeds up enemy AI by skipping detailed
//  LineOf Sight calculation.
// Without special effect, this could be
//  used as a PVS lookup as well.
//
byte*		rejectmatrix;


// Maintain single and multi player starting spots.
#define MAX_DEATHMATCH_STARTS	10

mapthing_t	deathmatchstarts[MAX_DEATHMATCH_STARTS];
mapthing_t*	deathmatch_p;
mapthing_t	playerstarts[MAXPLAYERS];





// Kronos: the sizes of the WAD's map records on disk (sizeof(mapvertex_t)
// etc. are larger here: short is 32 bits)
#define MV_SIZE		4
#define MSEG_SIZE	12
#define MSUB_SIZE	4
#define MSEC_SIZE	26
#define MNODE_SIZE	28
#define MTHING_SIZE	10
#define MLINE_SIZE	14
#define MSIDE_SIZE	30


//
// P_LoadVertexes
//
void P_LoadVertexes (int lump)
{
    byte*		data;
    int			i;
    vertex_t*		li;

    // Kronos: the WAD's records are read field by field (m_swap.h RS16:
    // short is 32 bits here and struct members are word-aligned)
    numvertexes = W_LumpLength (lump) / MV_SIZE;
    vertexes = Z_Malloc (numvertexes*sizeof(vertex_t),PU_LEVEL,0);	
    data = W_CacheLumpNum (lump,PU_STATIC);
    li = vertexes;
    for (i=0 ; i<numvertexes ; i++, li++)
    {
	li->x = RS16(data, i*MV_SIZE + 0)<<FRACBITS;
	li->y = RS16(data, i*MV_SIZE + 2)<<FRACBITS;
    }
    Z_Free (data);
}



//
// P_LoadSegs
//
void P_LoadSegs (int lump)
{
    byte*		data;
    byte*		ml;
    int			i;
    seg_t*		li;
    line_t*		ldef;
    int			linedef;
    int			side;
	
    numsegs = W_LumpLength (lump) / MSEG_SIZE;
    segs = Z_Malloc (numsegs*sizeof(seg_t),PU_LEVEL,0);	
    memset (segs, 0, numsegs*sizeof(seg_t));
    data = W_CacheLumpNum (lump,PU_STATIC);
    li = segs;
    for (i=0 ; i<numsegs ; i++, li++)
    {
	ml = data + i*MSEG_SIZE;
	li->v1 = &vertexes[RS16(ml,0)];
	li->v2 = &vertexes[RS16(ml,2)];
	li->angle = RS16(ml,4)<<16;
	li->offset = RS16(ml,10)<<16;
	linedef = RS16(ml,6);
	ldef = &lines[linedef];
	li->linedef = ldef;
	side = RS16(ml,8);
	li->sidedef = &sides[ldef->sidenum[side]];
	li->frontsector = sides[ldef->sidenum[side]].sector;
	if (ldef-> flags & ML_TWOSIDED)
	    li->backsector = sides[ldef->sidenum[side^1]].sector;
	else
	    li->backsector = 0;
    }
    Z_Free (data);
}


//
// P_LoadSubsectors
//
void P_LoadSubsectors (int lump)
{
    byte*		data;
    int			i;
    subsector_t*	ss;
	
    numsubsectors = W_LumpLength (lump) / MSUB_SIZE;
    subsectors = Z_Malloc (numsubsectors*sizeof(subsector_t),PU_LEVEL,0);	
    data = W_CacheLumpNum (lump,PU_STATIC);
    memset (subsectors,0, numsubsectors*sizeof(subsector_t));
    ss = subsectors;
    for (i=0 ; i<numsubsectors ; i++, ss++)
    {
	ss->numlines = RS16(data, i*MSUB_SIZE + 0);
	ss->firstline = RS16(data, i*MSUB_SIZE + 2);
    }
    Z_Free (data);
}



//
// P_LoadSectors
//
void P_LoadSectors (int lump)
{
    byte*		data;
    byte*		ms;
    int			i;
    sector_t*		ss;
	
    numsectors = W_LumpLength (lump) / MSEC_SIZE;
    sectors = Z_Malloc (numsectors*sizeof(sector_t),PU_LEVEL,0);	
    memset (sectors, 0, numsectors*sizeof(sector_t));
    data = W_CacheLumpNum (lump,PU_STATIC);
    ss = sectors;
    for (i=0 ; i<numsectors ; i++, ss++)
    {
	ms = data + i*MSEC_SIZE;
	ss->floorheight = RS16(ms,0)<<FRACBITS;
	ss->ceilingheight = RS16(ms,2)<<FRACBITS;
	ss->floorpic = R_FlatNumForName((char *)ms + 4);
	ss->ceilingpic = R_FlatNumForName((char *)ms + 12);
	ss->lightlevel = RS16(ms,20);
	ss->special = RS16(ms,22);
	ss->tag = RS16(ms,24);
	ss->thinglist = NULL;
    }
    Z_Free (data);
}


//
// P_LoadNodes
//
void P_LoadNodes (int lump)
{
    byte*	data;
    byte*	mn;
    int		i;
    int		j;
    int		k;
    node_t*	no;
	
    numnodes = W_LumpLength (lump) / MNODE_SIZE;
    nodes = Z_Malloc (numnodes*sizeof(node_t),PU_LEVEL,0);	
    data = W_CacheLumpNum (lump,PU_STATIC);
    no = nodes;
    for (i=0 ; i<numnodes ; i++, no++)
    {
	mn = data + i*MNODE_SIZE;
	no->x = RS16(mn,0)<<FRACBITS;
	no->y = RS16(mn,2)<<FRACBITS;
	no->dx = RS16(mn,4)<<FRACBITS;
	no->dy = RS16(mn,6)<<FRACBITS;
	for (j=0 ; j<2 ; j++)
	{
	    no->children[j] = RU16(mn, 24 + 2*j);
	    for (k=0 ; k<4 ; k++)
		no->bbox[j][k] = RS16(mn, 8 + 8*j + 2*k)<<FRACBITS;
	}
    }
    Z_Free (data);
}


//
// P_LoadThings
//
void P_LoadThings (int lump)
{
    byte*		data;
    byte*		mb;
    int			i;
    mapthing_t		thing;
    mapthing_t*		mt = &thing;
    int			numthings;
    boolean		spawn;
	
    data = W_CacheLumpNum (lump,PU_STATIC);
    numthings = W_LumpLength (lump) / MTHING_SIZE;
    for (i=0 ; i<numthings ; i++)
    {
	mb = data + i*MTHING_SIZE;
	mt->x = RS16(mb,0);
	mt->y = RS16(mb,2);
	mt->angle = RS16(mb,4);
	mt->type = RS16(mb,6);
	mt->options = RS16(mb,8);
	spawn = true;

	// Do not spawn cool, new monsters if !commercial
	if ( gamemode != commercial)
	{
	    switch(mt->type)
	    {
	      case 68:	// Arachnotron
	      case 64:	// Archvile
	      case 88:	// Boss Brain
	      case 89:	// Boss Shooter
	      case 69:	// Hell Knight
	      case 67:	// Mancubus
	      case 71:	// Pain Elemental
	      case 65:	// Former Human Commando
	      case 66:	// Revenant
	      case 84:	// Wolf SS
		spawn = false;
		break;
	    }
	}
	if (spawn == false)
	    break;

	P_SpawnMapThing (mt);
    }
    Z_Free (data);
}


//
// P_LoadLineDefs
// Also counts secret lines for intermissions.
//
void P_LoadLineDefs (int lump)
{
    byte*		data;
    int			i;
    byte*		mld;
    line_t*		ld;
    vertex_t*		v1;
    vertex_t*		v2;
	
    numlines = W_LumpLength (lump) / MLINE_SIZE;
    lines = Z_Malloc (numlines*sizeof(line_t),PU_LEVEL,0);	
    memset (lines, 0, numlines*sizeof(line_t));
    data = W_CacheLumpNum (lump,PU_STATIC);
	
    ld = lines;
    for (i=0 ; i<numlines ; i++, ld++)
    {
	mld = data + i*MLINE_SIZE;
	ld->flags = RS16(mld,4);
	ld->special = RS16(mld,6);
	ld->tag = RS16(mld,8);
	v1 = ld->v1 = &vertexes[RS16(mld,0)];
	v2 = ld->v2 = &vertexes[RS16(mld,2)];
	ld->dx = v2->x - v1->x;
	ld->dy = v2->y - v1->y;
	
	if (!ld->dx)
	    ld->slopetype = ST_VERTICAL;
	else if (!ld->dy)
	    ld->slopetype = ST_HORIZONTAL;
	else
	{
	    if (FixedDiv (ld->dy , ld->dx) > 0)
		ld->slopetype = ST_POSITIVE;
	    else
		ld->slopetype = ST_NEGATIVE;
	}
		
	if (v1->x < v2->x)
	{
	    ld->bbox[BOXLEFT] = v1->x;
	    ld->bbox[BOXRIGHT] = v2->x;
	}
	else
	{
	    ld->bbox[BOXLEFT] = v2->x;
	    ld->bbox[BOXRIGHT] = v1->x;
	}

	if (v1->y < v2->y)
	{
	    ld->bbox[BOXBOTTOM] = v1->y;
	    ld->bbox[BOXTOP] = v2->y;
	}
	else
	{
	    ld->bbox[BOXBOTTOM] = v2->y;
	    ld->bbox[BOXTOP] = v1->y;
	}

	ld->sidenum[0] = RS16(mld,10);
	ld->sidenum[1] = RS16(mld,12);

	if (ld->sidenum[0] != -1)
	    ld->frontsector = sides[ld->sidenum[0]].sector;
	else
	    ld->frontsector = 0;

	if (ld->sidenum[1] != -1)
	    ld->backsector = sides[ld->sidenum[1]].sector;
	else
	    ld->backsector = 0;
    }
	
    Z_Free (data);
}


//
// P_LoadSideDefs
//
void P_LoadSideDefs (int lump)
{
    byte*		data;
    byte*		msd;
    int			i;
    side_t*		sd;
	
    numsides = W_LumpLength (lump) / MSIDE_SIZE;
    sides = Z_Malloc (numsides*sizeof(side_t),PU_LEVEL,0);	
    memset (sides, 0, numsides*sizeof(side_t));
    data = W_CacheLumpNum (lump,PU_STATIC);
    sd = sides;
    for (i=0 ; i<numsides ; i++, sd++)
    {
	msd = data + i*MSIDE_SIZE;
	sd->textureoffset = RS16(msd,0)<<FRACBITS;
	sd->rowoffset = RS16(msd,2)<<FRACBITS;
	sd->toptexture = R_TextureNumForName((char *)msd + 4);
	sd->bottomtexture = R_TextureNumForName((char *)msd + 12);
	sd->midtexture = R_TextureNumForName((char *)msd + 20);
	sd->sector = &sectors[RS16(msd,28)];
    }
    Z_Free (data);
}


//
// P_LoadBlockMap
//
void P_LoadBlockMap (int lump)
{
    int		i;
    int		count;
    byte*	data;
	
    // Kronos: the lump's 16-bit entries widened into a native short array
    count = W_LumpLength (lump)/2;
    data = W_CacheLumpNum (lump,PU_STATIC);
    blockmaplump = Z_Malloc (count*sizeof(short),PU_LEVEL,0);
    for (i=0 ; i<count ; i++)
	blockmaplump[i] = RS16(data, 2*i);
    Z_Free (data);
    blockmap = blockmaplump+4;
		
    bmaporgx = blockmaplump[0]<<FRACBITS;
    bmaporgy = blockmaplump[1]<<FRACBITS;
    bmapwidth = blockmaplump[2];
    bmapheight = blockmaplump[3];
	
    // clear out mobj chains
    count = sizeof(*blocklinks)* bmapwidth*bmapheight;
    blocklinks = Z_Malloc (count,PU_LEVEL, 0);
    memset (blocklinks, 0, count);
}



//
// P_GroupLines
// Builds sector line lists and subsector sector numbers.
// Finds block bounding boxes for sectors.
//
void P_GroupLines (void)
{
    line_t**		linebuffer;
    int			i;
    int			j;
    int			total;
    line_t*		li;
    sector_t*		sector;
    subsector_t*	ss;
    seg_t*		seg;
    fixed_t		bbox[4];
    int			block;
	
    // look up sector number for each subsector
    ss = subsectors;
    for (i=0 ; i<numsubsectors ; i++, ss++)
    {
	seg = &segs[ss->firstline];
	ss->sector = seg->sidedef->sector;
    }

    // count number of lines in each sector
    li = lines;
    total = 0;
    for (i=0 ; i<numlines ; i++, li++)
    {
	total++;
	li->frontsector->linecount++;

	if (li->backsector && li->backsector != li->frontsector)
	{
	    li->backsector->linecount++;
	    total++;
	}
    }
	
    // build line tables for each sector	
    linebuffer = Z_Malloc (total*sizeof(*linebuffer), PU_LEVEL, 0);
    sector = sectors;
    for (i=0 ; i<numsectors ; i++, sector++)
    {
	M_ClearBox (bbox);
	sector->lines = linebuffer;
	li = lines;
	for (j=0 ; j<numlines ; j++, li++)
	{
	    if (li->frontsector == sector || li->backsector == sector)
	    {
		*linebuffer++ = li;
		M_AddToBox (bbox, li->v1->x, li->v1->y);
		M_AddToBox (bbox, li->v2->x, li->v2->y);
	    }
	}
	if (linebuffer - sector->lines != sector->linecount)
	    I_Error ("P_GroupLines: miscounted");
			
	// set the degenmobj_t to the middle of the bounding box
	sector->soundorg.x = (bbox[BOXRIGHT]+bbox[BOXLEFT])/2;
	sector->soundorg.y = (bbox[BOXTOP]+bbox[BOXBOTTOM])/2;
		
	// adjust bounding box to map blocks
	block = (bbox[BOXTOP]-bmaporgy+MAXRADIUS)>>MAPBLOCKSHIFT;
	block = block >= bmapheight ? bmapheight-1 : block;
	sector->blockbox[BOXTOP]=block;

	block = (bbox[BOXBOTTOM]-bmaporgy-MAXRADIUS)>>MAPBLOCKSHIFT;
	block = block < 0 ? 0 : block;
	sector->blockbox[BOXBOTTOM]=block;

	block = (bbox[BOXRIGHT]-bmaporgx+MAXRADIUS)>>MAPBLOCKSHIFT;
	block = block >= bmapwidth ? bmapwidth-1 : block;
	sector->blockbox[BOXRIGHT]=block;

	block = (bbox[BOXLEFT]-bmaporgx-MAXRADIUS)>>MAPBLOCKSHIFT;
	block = block < 0 ? 0 : block;
	sector->blockbox[BOXLEFT]=block;
    }
	
}


//
// P_SetupLevel
//
void
P_SetupLevel
( int		episode,
  int		map,
  int		playermask,
  skill_t	skill)
{
    int		i;
    char	lumpname[9];
    int		lumpnum;
	
    totalkills = totalitems = totalsecret = wminfo.maxfrags = 0;
    wminfo.partime = 180;
    for (i=0 ; i<MAXPLAYERS ; i++)
    {
	players[i].killcount = players[i].secretcount 
	    = players[i].itemcount = 0;
    }

    // Initial height of PointOfView
    // will be set by player think.
    players[consoleplayer].viewz = 1; 

    // Make sure all sounds are stopped before Z_FreeTags.
    S_Start ();			

    
#if 0 // UNUSED
    if (debugfile)
    {
	Z_FreeTags (PU_LEVEL, MAXINT);
	Z_FileDumpHeap (debugfile);
    }
    else
#endif
	Z_FreeTags (PU_LEVEL, PU_PURGELEVEL-1);


    // UNUSED W_Profile ();
    P_InitThinkers ();

    // if working with a devlopment map, reload it
    W_Reload ();			
	   
    // find map name
    if ( gamemode == commercial)
    {
	if (map<10)
	    sprintf (lumpname,"map0%d", map);
	else
	    sprintf (lumpname,"map%d", map);
    }
    else
    {
	lumpname[0] = 'E';
	lumpname[1] = '0' + episode;
	lumpname[2] = 'M';
	lumpname[3] = '0' + map;
	lumpname[4] = 0;
    }

    lumpnum = W_GetNumForName (lumpname);
	
    leveltime = 0;
	
    // note: most of this ordering is important	
    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_LoadBlockMap\n");
    P_LoadBlockMap (lumpnum+ML_BLOCKMAP);
    P_LoadVertexes (lumpnum+ML_VERTEXES);
    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_LoadSectors\n");
    P_LoadSectors (lumpnum+ML_SECTORS);
    P_LoadSideDefs (lumpnum+ML_SIDEDEFS);

    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_LoadLineDefs\n");
    P_LoadLineDefs (lumpnum+ML_LINEDEFS);
    P_LoadSubsectors (lumpnum+ML_SSECTORS);
    P_LoadNodes (lumpnum+ML_NODES);
    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_LoadSegs\n");
    P_LoadSegs (lumpnum+ML_SEGS);
	
    rejectmatrix = W_CacheLumpNum (lumpnum+ML_REJECT,PU_LEVEL);
    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_GroupLines\n");
    P_GroupLines ();

    bodyqueslot = 0;
    deathmatch_p = deathmatchstarts;
    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_LoadThings\n");
    P_LoadThings (lumpnum+ML_THINGS);
    
    // if deathmatch, randomly spawn the active players
    if (deathmatch)
    {
	for (i=0 ; i<MAXPLAYERS ; i++)
	    if (playeringame[i])
	    {
		players[i].mo = NULL;
		G_DeathMatchSpawnPlayer (i);
	    }
			
    }

    // clear special respawning que
    iquehead = iquetail = 0;		
	
    // set up world state
    if (M_CheckParm ("-kdebug")) printf ("kdebug: P_SpawnSpecials\n");
    P_SpawnSpecials ();
	
    // build subsector connect matrix
    //	UNUSED P_ConnectSubsectors ();

    // preload graphics
    if (M_CheckParm ("-kdebug")) printf ("kdebug: R_PrecacheLevel\n");
    if (precache)
	R_PrecacheLevel ();
    if (M_CheckParm ("-kdebug")) printf ("kdebug: level set up\n");

    //printf ("free memory: 0x%x\n", Z_FreeMemory());

}



//
// P_Init
//
void P_Init (void)
{
    P_InitSwitchList ();
    P_InitPicAnims ();
    R_InitSprites (sprnames);
}



