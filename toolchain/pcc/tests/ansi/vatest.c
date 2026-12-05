/* vatest -- stdarg through the library: vsprintf, vsnprintf, the
   measure-then-format idiom, and nested variadic calls */
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <stdlib.h>
int fails;
static void ck(const char *n, int got, int want) { if (got != want) { fails++; printf("FAIL %s: %d want %d\n", n, got, want); } }
static int fmt1(char *buf, const char *fmt, ...)
{
	va_list ap; int len;
	va_start(ap, fmt); len = vsprintf(buf, fmt, ap); va_end(ap);
	return len;
}
static int fmt2(char *buf, size_t n, const char *fmt, ...)
{
	va_list ap; int len;
	va_start(ap, fmt); len = vsnprintf(buf, n, fmt, ap); va_end(ap);
	return len;
}
static char *fmt3(const char *fmt, ...)	/* measure, allocate, format */
{
	va_list ap; int len; char *p;
	va_start(ap, fmt);
	len = vsnprintf(NULL, 0, fmt, ap);
	va_end(ap);
	p = malloc(len + 1);
	va_start(ap, fmt);
	vsnprintf(p, len + 1, fmt, ap);
	va_end(ap);
	return p;
}
static int pr(const char *fmt, ...)
{
	va_list ap; int len; char buf[128];
	va_start(ap, fmt); len = vsprintf(buf, fmt, ap); va_end(ap);
	printf("%s", buf);
	return len;
}
int main(void)
{
	char b[64]; char *p;
	ck("fmt1", fmt1(b, "%d-%s-%c", 42, "ab", 'z'), 7);
	ck("fmt1-txt", strcmp(b, "42-ab-z"), 0);
	ck("fmt2", fmt2(b, 4, "%d%d%d", 12, 34, 56), 6);
	ck("fmt2-txt", strcmp(b, "123"), 0);
	p = fmt3("x=%d y=%s", 7, "q");
	ck("fmt3", strcmp(p, "x=7 y=q"), 0);
	ck("pr", pr("VATEST %d %d\n", 1, 2), 11);
	if (fails) printf("VATEST: %d FAILURES\n", fails); else printf("VATEST: ALL PASS\n");
	return fails;
}
