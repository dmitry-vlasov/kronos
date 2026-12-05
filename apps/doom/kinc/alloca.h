/* alloca.h for DOOM on Kronos: there is no alloca; DOOM uses it only at start-up
   (w_wad's directory, r_data's lookup tables), so a malloc that is never freed
   is enough (I_Alloca in i_system.c) */
#ifndef _ALLOCA_H
#define _ALLOCA_H
void *I_Alloca(int size);
#define alloca(n) I_Alloca(n)
#endif
