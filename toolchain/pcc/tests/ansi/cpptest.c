/* cpptest -- runtime gate for the ANSI additions to the Kronos cpp:
 * #elif, #error/#pragma acceptance, __STDC__, # stringizing, ## pasting,
 * and the ANSI headers.  Prints FAIL lines, then "CPPTEST: ALL PASS". */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <limits.h>
#include <stddef.h>

int fails;

static void ck(const char *name, int got, int want)
{
	if (got != want) {
		fails++;
		printf("FAIL %s: %d want %d\n", name, got, want);
	}
}

#define STR(x) #x
#define XSTR(x) STR(x)
#define CAT(a, b) a ## b
#define XCAT(a, b) CAT(a, b)
#define VERSION 3
#define SQUARE(x) ((x) * (x))
#define EMPTY
#define MULTI(a, b, c) (a + b + c)

#pragma something ignored

#if VERSION == 1
int which = 1;
#elif VERSION == 2
int which = 2;
#elif VERSION == 3
int which = 3;
#else
int which = 0;
#endif

#if VERSION > 5
#error this must not be compiled
#elif defined(VERSION) && !defined(NOTDEF)
int elifdef = 1;
#else
int elifdef = 0;
#endif

#ifdef __STDC__
int stdc = __STDC__;
#else
int stdc = -1;
#endif

int CAT(foo, bar) = 7;
int XCAT(v, VERSION) = 33;

struct point { int x, y; };

int main(void)
{
	char buf[32];
	div_t d;

	ck("elif", which, 3);
	ck("elif-defined", elifdef, 1);
	ck("stdc", stdc, 1);
	ck("stringize", strcmp(STR(hello), "hello"), 0);
	ck("stringize-x", strcmp(XSTR(VERSION), "3"), 0);
	ck("stringize-sp", strcmp(STR(a + b), "a + b"), 0);
	ck("paste", foobar, 7);
	ck("paste-x", v3, 33);
	ck("nested", SQUARE(SQUARE(2)), 16);
	ck("multi", MULTI(1, 2, 3), 6);
	ck("empty", EMPTY 5, 5);
	ck("line", __LINE__ > 60, 1);
	ck("file", strcmp(__FILE__, "") != 0, 1);
	ck("int-max", INT_MAX, 2147483647);
	ck("char-bit", CHAR_BIT, 8);
	ck("offsetof", offsetof(struct point, y), sizeof(int));
	ck("sizeof-size_t", sizeof(size_t), sizeof(int));
	ck("atoi", atoi("123"), 123);
	ck("atoi-neg", atoi("  -45x"), -45);
	ck("strtoul", (int)strtoul("ff", (char **)0, 16), 255);
	ck("strtol-base", (int)strtol("-0x10", (char **)0, 0), -16);
	ck("labs", (int)labs(-5L), 5);
	d = div(17, 5);
	ck("div", d.quot * 10 + d.rem, 32);
	{
		const char *h = "hello world";	/* pcc keeps every literal separate */
		ck("strstr", strstr(h, "o w") - h, 4);
	}
	ck("strstr-none", strstr("abc", "x") == (char *)0, 1);
	strcpy(buf, "abcdef");
	memmove(buf + 2, buf, 4);
	ck("memmove-fwd", strcmp(buf, "ababcd"), 0);
	strcpy(buf, "abcdef");
	memmove(buf, buf + 2, 4);
	ck("memmove-back", strcmp(buf, "cdefef"), 0);
	sprintf(buf, "%s-%d", "x", 5);
	ck("sprintf", strcmp(buf, "x-5"), 0);
	ck("strerror", strerror(2) != (char *)0, 1);

	if (fails)
		printf("CPPTEST: %d FAILURES\n", fails);
	else
		printf("CPPTEST: ALL PASS\n");
	return fails;
}
