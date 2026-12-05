/* limits.h -- ANSI C for the Kronos pcc.  A char in an array is a byte;
   a scalar char, short, int and long are all one 32-bit word. */
#ifndef _LIMITS_H
#define _LIMITS_H
#define CHAR_BIT	8
#define SCHAR_MIN	(-128)
#define SCHAR_MAX	127
#define UCHAR_MAX	255
#define CHAR_MIN	SCHAR_MIN
#define CHAR_MAX	SCHAR_MAX
#define MB_LEN_MAX	1
#define SHRT_MIN	(-2147483647-1)
#define SHRT_MAX	2147483647
#define USHRT_MAX	4294967295U
#define INT_MIN		(-2147483647-1)
#define INT_MAX		2147483647
#define UINT_MAX	4294967295U
#define LONG_MIN	(-2147483647-1)
#define LONG_MAX	2147483647
#define ULONG_MAX	4294967295U
#endif
