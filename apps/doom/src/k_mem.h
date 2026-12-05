// k_mem.h -- Kronos (2026-11-27): word-at-a-time memset and memcpy (in k_draw.c)
// for the modules that fill or copy every frame (r_plane, r_segs, r_data,
// v_video). clib's memset is a byte loop and its memcpy moves words only when
// both pointers are word-aligned; clib is shared by every C program on both
// machines, so DOOM carries its own. Include it after every other header.
#ifdef kronos
void	*k_memset (void *d, int c, int n);
void	*k_memcpy (void *d, const void *s, int n);
#define memset	k_memset
#define memcpy	k_memcpy
#endif
