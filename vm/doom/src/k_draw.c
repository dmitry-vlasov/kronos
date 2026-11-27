// k_draw.c -- Kronos (2026-11-27): the parameter blocks of R_DrawColumn's and
// R_DrawSpan's microcode instructions (SYS 10h / 11h, r_draw.c). A module of
// their own so that r_draw's exported variables keep their offsets.

int	k_dcblk[7];	// dest, n, frac, step, source, colormap, stride
int	k_dsblk[8];	// dest, n, xfrac, yfrac, xstep, ystep, source, colormap
int	k_cdraw = -1;	// -1: -cdraw not looked at yet; 0 the instructions, 1 C
