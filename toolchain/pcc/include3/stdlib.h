/* stdlib.h -- ANSI C for the Kronos pcc */
#ifndef _STDLIB_H
#define _STDLIB_H
#include <stddef.h>
#define EXIT_SUCCESS	0
#define EXIT_FAILURE	1
#define RAND_MAX	32767
#define MB_CUR_MAX	1
typedef struct { int quot, rem; } div_t;
typedef struct { long quot, rem; } ldiv_t;
double atof(const char *s);
int atoi(const char *s);
long atol(const char *s);
double strtod(const char *s, char **end);
long strtol(const char *s, char **end, int base);
unsigned long strtoul(const char *s, char **end, int base);
int rand(void);
void srand(unsigned seed);
void *calloc(size_t n, size_t size);
void *malloc(size_t size);
void *realloc(void *p, size_t size);
void free(void *p);
void abort(void);
int atexit(void (*fn)(void));
void exit(int status);
char *getenv(const char *name);
int system(const char *cmd);
void *bsearch(const void *key, const void *base, size_t n, size_t size,
	int (*cmp)(const void *, const void *));
void qsort(void *base, size_t n, size_t size,
	int (*cmp)(const void *, const void *));
int abs(int n);
long labs(long n);
div_t div(int num, int den);
ldiv_t ldiv(long num, long den);
#endif
