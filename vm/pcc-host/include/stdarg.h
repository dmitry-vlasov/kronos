/*
 * stdarg.h -- ANSI variable arguments for the Kronos C compiler.
 *
 * Every parameter occupies one 32-bit word at ascending addresses, so
 * the argument after `last' is the next word (see varargs.h, which has
 * used this layout since 1986).
 */
#ifndef _STDARG_H
#define _STDARG_H

typedef int *va_list;

#define va_start(ap, last)  ((ap) = (int *)&(last) + 1)
#define va_arg(ap, type)    ((type)(*(ap)++))
#define va_end(ap)          ((void)0)

#endif
