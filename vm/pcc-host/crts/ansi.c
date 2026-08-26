/*
 * ansi.c -- the ANSI C89 library functions the 1988 Kronos clib lacked.
 * Compiled INTO clib.c (#include at its end under -DANSICLIB) so the
 * whole library stays one module, clib.cod.  Written in K&R style so
 * either front end compiles it; every scalar is one 32-bit word,
 * char* / void* are byte addresses.
 */

/* ---------------- stdlib (atoi/atol/system/rename already exist in clib.c) ---- */


/* strtoul: like strtol but unsigned (no overflow checking on 32 bits) */
unsigned long strtoul(s, endp, base) char *s, **endp; int base; {
	register unsigned long v = 0;
	register int c, d, neg = 0;
	char *start = s;

	while (*s == ' ' || *s == '\t' || *s == '\n') s++;
	if (*s == '+') s++;
	else if (*s == '-') { neg = 1; s++; }
	if ((base == 0 || base == 16) && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
		base = 16; s += 2;
	}
	else if (base == 0)
		base = (*s == '0') ? 8 : 10;
	for (;;) {
		c = *s;
		if (c >= '0' && c <= '9') d = c - '0';
		else if (c >= 'a' && c <= 'z') d = c - 'a' + 10;
		else if (c >= 'A' && c <= 'Z') d = c - 'A' + 10;
		else break;
		if (d >= base) break;
		v = v * base + d;
		s++;
	}
	if (endp) *endp = (s == start) ? start : s;
	return(neg ? -v : v);
}

long labs(n) long n; {
	return(n < 0 ? -n : n);
}

/* div/ldiv return a two-word structure; quot truncates toward zero on
   Kronos-2.6 (the QUOT op), matching ANSI */
struct _divt { int quot, rem; };

struct _divt div(num, den) int num, den; {
	struct _divt r;
	r.quot = num / den;
	r.rem = num - r.quot * den;
	return(r);
}

struct _divt ldiv(num, den) long num, den; {
	struct _divt r;
	r.quot = num / den;
	r.rem = num - r.quot * den;
	return(r);
}

#define _ATEXIT_MAX 32
static int (*_atexit_tab[_ATEXIT_MAX])();
static int _atexit_n = 0;

int atexit(fn) int (*fn)(); {
	if (_atexit_n >= _ATEXIT_MAX) return(-1);
	_atexit_tab[_atexit_n++] = fn;
	return(0);
}

_atexit_run() {
	while (_atexit_n > 0)
		(*_atexit_tab[--_atexit_n])();
}


/* strtod/atof: plain double accumulation -- the 1988 long-accumulation
   version returns 0 for everything on the machine (atof("3") == 0),
   which is why native builds never had a correct fractional float
   literal.  Precision is that of the 32-bit float anyway. */
double strtod(s, endp) register char *s; char **endp; {
	double val = 0.0;
	register int c, neg = 0, got = 0, dexp = 0, e = 0, eneg = 0;
	char *start = s;

	while (*s == ' ' || *s == '\t' || *s == '\n') s++;
	if (*s == '-') { neg = 1; s++; }
	else if (*s == '+') s++;
	/* at most 9 significant digits go into the accumulator (a float
	   holds 7): the rest only shift the decimal exponent */
	while ((c = *s) >= '0' && c <= '9') {
		if (got < 9) val = val * 10.0 + (c - '0'); else dexp++;
		s++; got++;
	}
	if (*s == '.') {
		s++;
		while ((c = *s) >= '0' && c <= '9') {
			if (got < 9) { val = val * 10.0 + (c - '0'); dexp--; }
			s++; got++;
		}
	}
	if (!got) { if (endp) *endp = start; return(0.0); }
	if (*s == 'e' || *s == 'E') {
		char *es = s + 1;
		if (*es == '-') { eneg = 1; es++; }
		else if (*es == '+') es++;
		if (*es >= '0' && *es <= '9') {
			while ((c = *es) >= '0' && c <= '9') { if (e < 1000) e = e * 10 + (c - '0'); es++; }
			s = es;
			dexp += eneg ? -e : e;
		}
	}
	if (dexp > 45) dexp = 45;
	if (dexp < -45) dexp = -45;
	{	/* one scaling operation: 10^|dexp| is exact in a float up to 1e10,
		   so build it in exact chunks and apply as few roundings as possible */
		double p = 1.0;
		register int n = dexp < 0 ? -dexp : dexp;
		while (n >= 10) { p = p * 1.0e10; n -= 10; }
		while (n > 0) { p = p * 10.0; n--; }
		val = dexp < 0 ? val / p : val * p;
	}
	if (endp) *endp = s;
	return(neg ? -val : val);
}

double atof(s) char *s; {
	return(strtod(s, (char **)0));
}

/* ---------------- string ---------------- */

char *memmove(dst, src, n) char *dst, *src; int n; {
	register char *d = dst, *s = src;
	if (d == s || n <= 0) return(dst);
	if (d < s || d >= s + n) {
		while (n-- > 0) *d++ = *s++;
	}
	else {
		d += n; s += n;
		while (n-- > 0) *--d = *--s;
	}
	return(dst);
}

char *strstr(s, sub) char *s, *sub; {
	register char *a, *b;
	if (*sub == 0) return(s);
	for (; *s; s++) {
		if (*s != *sub) continue;
		a = s; b = sub;
		while (*b && *a == *b) { a++; b++; }
		if (*b == 0) return(s);
	}
	return((char *)0);
}

char *strerror(n) int n; {
	extern char *sys_errlist[];
	extern int sys_nerr;
	static char unk[32];
	if (n >= 0 && n < sys_nerr) return(sys_errlist[n]);
	sprintf(unk, "Unknown error %d", n);
	return(unk);
}

int strcoll(a, b) char *a, *b; {
	return(strcmp(a, b));
}

int strxfrm(dst, src, n) char *dst, *src; int n; {
	register int len = strlen(src);
	if (n > 0) {
		strncpy(dst, src, n);
		if (len >= n) dst[n - 1] = 0;
	}
	return(len);
}

/* ---------------- stdio ---------------- */

int remove(name) char *name; {
	return(unlink(name));
}


int setvbuf(f, buf, mode, size) char *f, *buf; int mode, size; {
	/* the SysV stdio only knows fully buffered and unbuffered */
	if (mode == 4 /* _IONBF */) setbuf(f, (char *)0);
	else if (buf) setbuf(f, buf);
	return(0);
}

int fgetpos(f, pos) char *f; long *pos; {
	extern long ftell();
	*pos = ftell(f);
	return(*pos < 0 ? -1 : 0);
}

int fsetpos(f, pos) char *f; long *pos; {
	return(fseek(f, *pos, 0));
}

/* snprintf/vsnprintf: format into a scratch buffer, then copy at most n-1
   characters (the SysV _doprnt has no length limit of its own) */
static char _snbuf[4096];

int vsnprintf(s, n, fmt, ap) char *s, *fmt; int n; int *ap; {	/* ap = va_list = int * */
	register int len;
	len = vsprintf(_snbuf, fmt, ap);
	if (n > 0) {
		if (len >= n) { strncpy(s, _snbuf, n - 1); s[n - 1] = 0; }
		else strcpy(s, _snbuf);
	}
	return(len);
}

int snprintf(s, n, fmt, va_alist) char *s, *fmt; int n; va_dcl {
	return(vsnprintf(s, n, fmt, &a0));
}

/* two-phase module initialization (see doasm/asm1.c): every module's
   procedure 0 registers its _modinit here; _main runs them before main() */
#define _NINIT 128
static void (*_init_tab[_NINIT])();  /* void: _modinit pushes no value (a cf without drop) */
static int _init_n = 0;

void _reginit(fn) void (*fn)(); {
	if (_init_n < _NINIT) _init_tab[_init_n++] = fn;
}

void _runinit() {
	register int i;
	for (i = 0; i < _init_n; i++) (*_init_tab[i])();
	_init_n = 0;
}

/* ---------------- signal (no asynchronous signals on Excelsior) ------- */

#define _NSIG 16
static int (*_sig_tab[_NSIG])();

int (*signal(sig, fn))() int sig; int (*fn)(); {
	int (*old)();
	if (sig < 0 || sig >= _NSIG) return((int (*)())-1);
	old = _sig_tab[sig];
	_sig_tab[sig] = fn;
	return(old);
}

int raise(sig) int sig; {
	int (*fn)();
	if (sig < 0 || sig >= _NSIG) return(-1);
	fn = _sig_tab[sig];
	if (fn == (int (*)())1) return(0);	/* SIG_IGN */
	if (fn == 0) { exit(128 + sig); }	/* SIG_DFL: terminate */
	_sig_tab[sig] = 0;
	(*fn)(sig);
	return(0);
}

/* ---------------- locale: "C" only ---------------- */

static char *_lc_empty = "";
static char *_lc_point = ".";

char *setlocale(cat, name) int cat; char *name; {
	static char cname[] = "C";
	if (name == 0 || *name == 0 || (name[0] == 'C' && name[1] == 0))
		return(cname);
	return((char *)0);
}

struct _lconv {
	char *decimal_point, *thousands_sep, *grouping;
	char *int_curr_symbol, *currency_symbol, *mon_decimal_point;
	char *mon_thousands_sep, *mon_grouping, *positive_sign, *negative_sign;
	char int_frac_digits, frac_digits, p_cs_precedes, p_sep_by_space;
	char n_cs_precedes, n_sep_by_space, p_sign_posn, n_sign_posn;
};
static struct _lconv _lc;

struct _lconv *localeconv() {
	_lc.decimal_point = _lc_point;
	_lc.thousands_sep = _lc.grouping = _lc.int_curr_symbol =
	_lc.currency_symbol = _lc.mon_decimal_point = _lc.mon_thousands_sep =
	_lc.mon_grouping = _lc.positive_sign = _lc.negative_sign = _lc_empty;
	_lc.int_frac_digits = _lc.frac_digits = _lc.p_cs_precedes =
	_lc.p_sep_by_space = _lc.n_cs_precedes = _lc.n_sep_by_space =
	_lc.p_sign_posn = _lc.n_sign_posn = 127;
	return(&_lc);
}

/* ---------------- time ---------------- */

struct _tm {
	int tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year;
	int tm_wday, tm_yday, tm_isdst;
};
static struct _tm _tmbuf;
static int _mdays[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };

static int _isleap(y) int y; {
	return((y % 4 == 0 && y % 100 != 0) || y % 400 == 0);
}

long clock() {
	extern long time();
	return(time((long *)0));	/* CLOCKS_PER_SEC is 1: no finer clock */
}

double difftime(a, b) long a, b; {
	return((double)(a - b));
}

/* seconds since 1970-01-01 (UTC) -> broken down; no time zones here */
struct _tm *gmtime(tp) long *tp; {
	register long t = *tp;
	register int days, y, m;
	days = t / 86400;
	t -= (long)days * 86400;
	if (t < 0) { t += 86400; days--; }
	_tmbuf.tm_sec = t % 60;
	_tmbuf.tm_min = (t / 60) % 60;
	_tmbuf.tm_hour = t / 3600;
	_tmbuf.tm_wday = (days + 4) % 7;	/* 1970-01-01 was a Thursday */
	if (_tmbuf.tm_wday < 0) _tmbuf.tm_wday += 7;
	y = 1970;
	while (days < 0) { y--; days += 365 + _isleap(y); }
	while (days >= 365 + _isleap(y)) { days -= 365 + _isleap(y); y++; }
	_tmbuf.tm_year = y - 1900;
	_tmbuf.tm_yday = days;
	for (m = 0; m < 12; m++) {
		int md = _mdays[m] + (m == 1 && _isleap(y));
		if (days < md) break;
		days -= md;
	}
	_tmbuf.tm_mon = m;
	_tmbuf.tm_mday = days + 1;
	_tmbuf.tm_isdst = 0;
	return(&_tmbuf);
}

struct _tm *localtime(tp) long *tp; {
	return(gmtime(tp));
}

long mktime(tm) struct _tm *tm; {
	register long days = 0;
	register int y, m;
	y = tm->tm_year + 1900;
	if (y >= 1970) { for (m = 1970; m < y; m++) days += 365 + _isleap(m); }
	else { for (m = y; m < 1970; m++) days -= 365 + _isleap(m); }
	for (m = 0; m < tm->tm_mon && m < 12; m++)
		days += _mdays[m] + (m == 1 && _isleap(y));
	days += tm->tm_mday - 1;
	return(((days * 24 + tm->tm_hour) * 60 + tm->tm_min) * 60 + tm->tm_sec);
}

static char *_wday[7] = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
static char *_mon[12] = { "Jan", "Feb", "Mar", "Apr", "May", "Jun",
			  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

char *asctime(tm) struct _tm *tm; {
	static char buf[32];
	sprintf(buf, "%s %s %2d %02d:%02d:%02d %d\n",
		_wday[tm->tm_wday % 7], _mon[tm->tm_mon % 12], tm->tm_mday,
		tm->tm_hour, tm->tm_min, tm->tm_sec, tm->tm_year + 1900);
	return(buf);
}

/* the 1988 library has a ctime() over the (stubbed) bridge; keep it --
   ANSI code that wants ctime(&t) gets asctime(localtime(&t)) below */
char *_ansi_ctime(tp) long *tp; {
	return(asctime(localtime(tp)));
}

int strftime(s, maxn, fmt, tm) char *s, *fmt; int maxn; struct _tm *tm; {
	register char *out = s;
	char tmp[40];
	register char *t;
	register int c, n;

	while ((c = *fmt++) != 0) {
		if (c != '%') { t = tmp; tmp[0] = c; tmp[1] = 0; }
		else {
			t = tmp;
			switch (c = *fmt++) {
			case 'a': strcpy(tmp, _wday[tm->tm_wday % 7]); break;
			case 'b': strcpy(tmp, _mon[tm->tm_mon % 12]); break;
			case 'd': sprintf(tmp, "%02d", tm->tm_mday); break;
			case 'H': sprintf(tmp, "%02d", tm->tm_hour); break;
			case 'j': sprintf(tmp, "%03d", tm->tm_yday + 1); break;
			case 'm': sprintf(tmp, "%02d", tm->tm_mon + 1); break;
			case 'M': sprintf(tmp, "%02d", tm->tm_min); break;
			case 'S': sprintf(tmp, "%02d", tm->tm_sec); break;
			case 'y': sprintf(tmp, "%02d", tm->tm_year % 100); break;
			case 'Y': sprintf(tmp, "%d", tm->tm_year + 1900); break;
			case '%': strcpy(tmp, "%"); break;
			case 0: fmt--; tmp[0] = 0; break;
			default: tmp[0] = '%'; tmp[1] = c; tmp[2] = 0; break;
			}
		}
		n = strlen(t);
		if (out - s + n >= maxn) return(0);
		strcpy(out, t);
		out += n;
	}
	*out = 0;
	return(out - s);
}
