// k_draw.c -- Kronos (2026-11-27): the parameter blocks of R_DrawColumn's and
// R_DrawSpan's microcode instructions (SYS 10h / 11h, r_draw.c). A module of
// their own so that r_draw's exported variables keep their offsets.

int	k_dcblk[7];	// dest, n, frac, step, source, colormap, stride
int	k_dsblk[8];	// dest, n, xfrac, yfrac, xstep, ystep, source, colormap
int	k_cdraw = -1;	// -1: -cdraw not looked at yet; 0 the instructions, 1 C

// k_memset, k_memcpy (k_mem.h). The words go with MOVE (C0h: pops the count,
// the source and destination word addresses), which copies upwards one word at
// a time, each read after the previous write -- in the microcode and in the VM
// -- so a MOVE from word w to w + 1 carries a pattern word along a fill. The
// asm reads the locals by slot (pcc: the parameters are 5, 6, 7, the locals
// follow in the order declared); check build/k_draw.a after any change here.
// Kronos only (k_mem.h maps memset/memcpy to them there): gcc cannot assemble
// the asm, and the host model keeps the C library's.
#ifdef kronos
void *
k_memset (void *d, int c, int n)
{
    char	*p = d;
    int		w, dst, src, cnt;

    while (n > 0 && ((int) p & 3))
    {
	*p++ = c;
	n--;
    }
    if (n >= 4)
    {
	w = c & 255;
	w |= w << 8;
	w |= w << 16;
	*(int *) p = w;
	cnt = (n >> 2) - 1;
	if (cnt > 0)
	{
	    src = (int) p >> 2;
	    dst = src + 1;
	    asm (" llw 10");
	    asm (" llw 11");
	    asm (" llw 12");
	    asm (" move");
	}
	p += n & ~3;
	n &= 3;
    }
    while (n > 0)
    {
	*p++ = c;
	n--;
    }
    return d;
}

void *
k_memcpy (void *d, const void *s, int n)
{
    char	*p = d;
    const char	*q = s;
    int		dst, src, cnt;

    if (n >= 8 && (((int) p ^ (int) q) & 3) == 0)
    {
	while ((int) p & 3)
	{
	    *p++ = *q++;
	    n--;
	}
	cnt = n >> 2;
	dst = (int) p >> 2;
	src = (int) q >> 2;
	asm (" llw 10");
	asm (" llw 11");
	asm (" llw 12");
	asm (" move");
	p += n & ~3;
	q += n & ~3;
	n &= 3;
    }
    while (n > 0)
    {
	*p++ = *q++;
	n--;
    }
    return d;
}
#endif
