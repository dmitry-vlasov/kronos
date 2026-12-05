/* stddef.h -- ANSI C for the Kronos pcc (every scalar is one 32-bit word) */
#ifndef _STDDEF_H
#define _STDDEF_H
typedef unsigned int size_t;
typedef int ptrdiff_t;
typedef int wchar_t;
#ifndef NULL
#define NULL 0
#endif
#define offsetof(type, member) ((size_t)(char *)&((type *)0)->member)
#endif
