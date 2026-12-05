/* anstest -- runtime gate for the ANSI C front end of the Kronos pcc.
 * Every construct below is ANSI C89 that the 1988 K&R front end
 * rejected.  Prints one FAIL line per defect, then
 * "ANSTEST: ALL PASS" / "ANSTEST: n FAILURES". */
#include <stdio.h>
#include <stdarg.h>
#include <string.h>

int fails;

static void ck(const char *name, int got, int want)
{
	if (got != want) {
		fails++;
		printf("FAIL %s: %d want %d\n", name, got, want);
	}
}

/* ---- prototypes: declarations, definitions, conversions ---- */
int add(int a, int b);
double half(double x) { return x / 2; }
int trunc_(double d) { return (int)d; }
int cf(char c) { return c + 1; }
const char *first(const char *s) { return s; }
void nothing(void) { }
int knr();                       /* old style declaration */
int knr(a, b) int a, b; { return a * b; }
typedef int T;
int tf(T x) { return x + 100; }
int arr0(int a[]) { return a[0]; }
int (*fp)(int, int);

int add(int a, int b) { return a + b; }

int sum(int n, ...)
{
	va_list ap;
	int s = 0;
	va_start(ap, n);
	while (n-- > 0)
		s += va_arg(ap, int);
	va_end(ap);
	return s;
}

const char *pick(int n, ...)
{
	va_list ap;
	const char *s = "";
	va_start(ap, n);
	while (n-- > 0)
		s = va_arg(ap, const char *);
	va_end(ap);
	return s;
}

/* ---- structures by value with prototypes ---- */
struct p { int x, y; };
struct p mk(int x, int y) { struct p r; r.x = x; r.y = y; return r; }
int sumxy(struct p q) { return q.x + q.y; }

/* ---- nested initializers ---- */
struct q { int a; char name[8]; struct p pt; };

int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

int main(void)
{
	int i = 3;
	void *vp;
	int *ip;
	char *cp;
	const int k = 3;
	volatile int v = 4;
	char buf[16];
	char *const pc = buf;
	unsigned u = 4000000000U;
	long l = 10L;
	unsigned long ul = 0x10UL;
	signed char sc = -1;
	unsigned char uc = 255;
	int a[3] = { 1, 2, 3 };
	int b[] = { 4, 5, 6, 7 };
	char s[] = "hi";
	char t[8] = "abc";
	int m[2][3] = { { 1, 2, 3 }, { 4, 5, 6 } };
	struct p w = { 8, 9 };
	struct p z = mk(1, 2);
	struct q nq = { 5, "bob", { 6, 7 } };
	union { int n; char c[4]; } un = { 0x41 };
	static int st = 42;
	int j;

	/* prototyped calls and argument conversion */
	ck("add", add(2, 3), 5);
	ck("half-int-arg", (int)(half(3) * 10), 15);   /* int 3 -> double 3.0 */
	ck("trunc-float-arg", trunc_(7.9), 7);
	ck("char-param", cf('a'), 'b');
	ck("first", first("xyz")[2], 'z');
	nothing();
	ck("knr", knr(6, 7), 42);
	ck("typedef-param", tf(1), 101);
	ck("array-param", arr0(b), 4);
	fp = add;
	ck("fnptr", fp(20, 22), 42);
	ck("fnptr2", (*fp)(1, 1), 2);
	ck("stdarg", sum(4, 10, 20, 30, 40), 100);
	ck("stdarg0", sum(0), 0);
	ck("stdarg-str", strcmp(pick(2, "one", "two"), "two"), 0);
	ck("fib", fib(10), 55);

	/* void * */
	vp = &i;
	ip = vp;
	*ip = 7;
	ck("voidp-int", i, 7);
	ck("voidp-eq", vp == (void *)&i, 1);
	ck("voidp-ne", vp != (void *)&j, 1);
	vp = t;
	cp = vp;
	ck("voidp-char", cp[1], 'b');
	vp = s;
	ck("voidp-char2", ((char *)vp)[0], 'h');
	ck("sizeof-voidp", sizeof(void *), sizeof(char *));

	/* qualifiers */
	ck("const", k + 1, 4);
	ck("volatile", v * 2, 8);
	pc[0] = 'q'; pc[1] = 0;
	ck("constptr", buf[0], 'q');

	/* literals */
	ck("strcat-lit", strlen("abc" "def"), 6);
	ck("strcat-sizeof", sizeof("ab" "cd"), 5);
	ck("hex-esc", '\x41', 65);
	ck("bel-esc", '\a', 7);
	ck("hex-esc-str", "\x41\x42"[1], 66);
	ck("unsigned-lit", u > 3000000000U, 1);
	ck("long-lit", (int)l, 10);
	ck("ulong-lit", (int)ul, 16);
	ck("signed-char", sc < 0, 1);
	ck("unsigned-char", uc + 1, 256);

	/* automatic aggregates */
	ck("auto-arr", a[0] + a[1] + a[2], 6);
	ck("auto-arr-unsized", b[3], 7);
	ck("auto-arr-sizeof", sizeof(b) / sizeof(b[0]), 4);
	ck("auto-str", s[1], 'i');
	ck("auto-str-sizeof", sizeof(s), 3);
	ck("auto-str-nul", s[2], 0);
	ck("auto-str-sized", t[2], 'c');
	ck("auto-str-sized-nul", t[3], 0);
	ck("auto-str-len", strlen(t), 3);
	ck("auto-2d", m[1][2], 6);
	ck("auto-2d-b", m[0][1] + m[1][0], 6);
	ck("auto-struct", w.x * 10 + w.y, 89);
	ck("auto-struct-expr", z.x * 10 + z.y, 12);
	ck("auto-nested", nq.a + nq.pt.x + nq.pt.y, 18);
	ck("auto-nested-str", strcmp(nq.name, "bob"), 0);
	ck("auto-union", un.n, 0x41);
	ck("static-local", st, 42);
	z = w;
	ck("struct-assign", z.y, 9);
	ck("struct-byval", sumxy(mk(3, 4)), 7);
	ck("struct-byval2", sumxy(w), 17);
	for (j = 0; j < 3; j++)
		a[j] = a[j] * 2;
	ck("auto-arr-mod", a[2], 6);
	{
		int inner[2] = { 11, 22 };
		ck("auto-inner", inner[0] + inner[1], 33);
	}
	(void)add(1, 1);

	if (fails)
		printf("ANSTEST: %d FAILURES\n", fails);
	else
		printf("ANSTEST: ALL PASS\n");
	return fails;
}
