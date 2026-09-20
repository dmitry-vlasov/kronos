/* aopt -- peephole optimizer for Kronos pcc .a output.
 *
 * C port of bin/aopt.py so the pass can run NATIVELY on Kronos in the
 * cc.@ pipeline.  The Python is the reference implementation: this port
 * mirrors it rule for rule (including its exact case-sensitivity rules
 * and output spellings), and the gate is byte-identical output over the
 * whole .a corpus, with and without -w.
 *
 * Usage:   aopt [-w] [-s] [file.a]
 *   file.a       rewrite the file in place (the native cc.@ form)
 *   no file      filter stdin -> stdout (the host pipeline form)
 *   -w           whole-program void elision (R11).  ONLY for single-
 *                program builds -- NEVER libraries (clib) and never
 *                modules of a multi-module program.
 *   -s           per-rule counts on stderr.
 *   AOPT_WHOLEPROG / AOPT_STATS in the environment work like -w / -s
 *   where getenv() is real (the host); the flags are the native way.
 *
 * K&R C throughout -- the native Kronos pcc must compile this file
 * (that is the point: aopt is part of the self-hosted toolchain).
 */

#include <stdio.h>

extern char *malloc();
extern char *realloc();
extern void free();
extern char *getenv();
extern int strcmp();
extern int strlen();

/* ------------------------------------------------------------------ */
/* rule hit counters, R1..R11; [0] unused                             */
static int st[12];
static int sweephit;        /* any rule fired in the current sweep     */
static int wholeprog = 0;
static int wantstats = 0;

/* ------------------------------------------------------------------ */
/* the current line set: raw text pointers (into the input buffer or   */
/* generated strings) plus per-line normalized token info.             */
/*   norm = comment-stripped tokens joined by single spaces, NUL-      */
/*   terminated, so full-tuple equality is strcmp() and a 2-token      */
/*   constant pattern like ("cx","strcpy") is strcmp(norm,"cx strcpy").*/
static char **lraw;  static int *lrlen;  static int nln;
static char **lnorm; static short *lntok;   /* ntok capped at 3 */
static char *npool;

/* the emit side of a pass */
static char **oraw; static int *orlen; static int onln, ocap;

static char *inbuf; static int inlen;

/* ------------------------------------------------------------------ */
static int isws(c) int c;
{
 return c == ' ' || c == '\t' || c == '\n' || c == '\r'
     || c == '\f' || c == 013;
}

static int lower(c) int c;
{
 if (c >= 'A' && c <= 'Z') return c - 'A' + 'a';
 return c;
}

/* token at s (ends at ' ' or NUL) equals lowercase keyword kw,
   comparing case-insensitively -- python's t[x].lower() == kw */
static int ci_is(s, kw) char *s, *kw;
{
 while (*kw) {
  if (*s == '\0' || *s == ' ') return 0;
  if (lower(*s & 0xFF) != *kw) return 0;
  s++; kw++;
 }
 return *s == '\0' || *s == ' ';
}

/* token at s equals kw exactly (case-sensitive) */
static int tok_is(s, kw) char *s, *kw;
{
 while (*kw) {
  if (*s != *kw) return 0;
  s++; kw++;
 }
 return *s == '\0' || *s == ' ';
}

/* pointer to the second token of a norm, or 0 */
static char *tok2(s) char *s;
{
 while (*s && *s != ' ') s++;
 if (*s == ' ') return s + 1;
 return (char *)0;
}

/* exact compare of two single tokens (each ends at ' ' or NUL):
   0 when equal -- python's t[k] == t2[k] on token strings */
static int tcmp(a, b) char *a, *b;
{
 while (*a && *a != ' ' && *b && *b != ' ') {
  if (*a != *b) return 1;
  a++; b++;
 }
 if ((*a == '\0' || *a == ' ') && (*b == '\0' || *b == ' ')) return 0;
 return 1;
}

static int oom()
{
 fprintf(stderr, "aopt: out of memory\n");
 exit(1);
 return 0;
}

/* ------------------------------------------------------------------ */
/* build lnorm/lntok for the current lraw/lrlen set                    */
static void parse()
{
 int i, j, tk, poolsz;
 char *p, *w;

 poolsz = 0;
 for (i = 0; i < nln; i++) poolsz += lrlen[i] + 1;
 npool = malloc(poolsz + 1);
 lnorm = (char **)malloc(nln * sizeof(char *) + 4);
 lntok = (short *)malloc(nln * sizeof(short) + 4);
 if (npool == 0 || lnorm == 0 || lntok == 0) oom();
 w = npool;
 for (i = 0; i < nln; i++) {
  p = lraw[i];
  lnorm[i] = w;
  tk = 0;
  j = 0;
  while (j < lrlen[i] && p[j] != ';') {
   while (j < lrlen[i] && p[j] != ';' && isws(p[j] & 0xFF)) j++;
   if (j >= lrlen[i] || p[j] == ';') break;
   if (tk > 0) *w++ = ' ';
   tk++;
   while (j < lrlen[i] && p[j] != ';' && !isws(p[j] & 0xFF))
    *w++ = p[j++];
  }
  *w++ = '\0';
  lntok[i] = tk > 3 ? 3 : tk;
 }
}

static void unparse()
{
 free((char *)npool); free((char *)lnorm); free((char *)lntok);
 npool = 0; lnorm = 0; lntok = 0;
}

/* ------------------------------------------------------------------ */
/* emit machinery                                                      */
static void obegin()
{
 ocap = nln + 64;
 oraw = (char **)malloc(ocap * sizeof(char *));
 orlen = (int *)malloc(ocap * sizeof(int));
 if (oraw == 0 || orlen == 0) oom();
 onln = 0;
}

static void oline(p, l) char *p; int l;
{
 if (onln >= ocap) {
  ocap = ocap * 2;
  oraw = (char **)realloc((char *)oraw, ocap * sizeof(char *));
  orlen = (int *)realloc((char *)orlen, ocap * sizeof(int));
  if (oraw == 0 || orlen == 0) oom();
 }
 oraw[onln] = p; orlen[onln] = l; onln++;
}

static void ostr(s) char *s;
{
 oline(s, strlen(s));
}

/* a malloc'd formatted line -- never freed (small, bounded count) */
static void ogen1(a, b) char *a, *b;      /* "%s%s" */
{
 char *g;
 g = malloc(strlen(a) + strlen(b) + 1);
 if (g == 0) oom();
 sprintf(g, "%s%s", a, b);
 ostr(g);
}

static void ogen2(a, b, c) char *a, *b, *c;   /* "%s%s%s" */
{
 char *g;
 g = malloc(strlen(a) + strlen(b) + strlen(c) + 1);
 if (g == 0) oom();
 sprintf(g, "%s%s%s", a, b, c);
 ostr(g);
}

static void ogennum(a, v, c) char *a; int v; char *c;  /* "%s%d%s" */
{
 char *g;
 g = malloc(strlen(a) + 16 + strlen(c));
 if (g == 0) oom();
 sprintf(g, "%s%d%s", a, v, c);
 ostr(g);
}

/* install the emitted set as the current line set */
static void oswap()
{
 free((char *)lraw); free((char *)lrlen);
 lraw = oraw; lrlen = orlen; nln = onln;
 oraw = 0; orlen = 0;
}

/* ------------------------------------------------------------------ */
/* PURE op table: name, pops, pushes (only these enter R1/R7 windows)  */
struct pure { char *nm; int pops, pushes; };
static struct pure PURE[] = {
 { "li", 0, 1 }, { "lib", 0, 1 }, { "liw", 0, 1 },
 { "lw", 0, 1 }, { "lla", 0, 1 }, { "lga", 0, 1 },
 { "lsta", 0, 1 }, { "la", 0, 1 }, { "llw", 0, 1 },
 { "lsw", 1, 1 }, { "lsa", 1, 1 }, { "lxb", 2, 1 }, { "lxw", 2, 1 },
 { "shl2", 1, 1 }, { "shr2", 1, 1 }, { "not", 1, 1 }, { "neg", 1, 1 },
 { "add", 2, 1 }, { "sub", 2, 1 }, { "mul", 2, 1 }, { "div", 2, 1 },
 { "and", 2, 1 }, { "or", 2, 1 }, { "xor", 2, 1 },
 { "shl", 2, 1 }, { "shr", 2, 1 },
 { 0, 0, 0 }
};
#define MAXK 6

/* PURE entry for the first token of norm s, or 0 */
static struct pure *pureof(s) char *s;
{
 struct pure *p;
 for (p = PURE; p->nm; p++)
  if (ci_is(s, p->nm)) return p;
 return (struct pure *)0;
}

/* R1/R7/R10 window check over lines [a, a+k): all pure, never dips
   below its own base, nets exactly +1 */
static int unit_ok(a, k) int a, k;
{
 int net, x;
 struct pure *p;
 net = 0;
 for (x = a; x < a + k; x++) {
  p = pureof(lnorm[x]);
  if (p == 0) return 0;
  if (net < p->pops) return 0;
  net += p->pushes - p->pops;
 }
 return net == 1;
}

/* comparison inversion table (R4) -- emitted spelling is lowercase */
static char *INVA[] = { "lss", "geq", "leq", "gtr", "equ", "neq", 0 };
static char *INVB[] = { "geq", "lss", "gtr", "leq", "neq", "equ", 0 };

/* ------------------------------------------------------------------ */
/* R10: strcpy-of-literal intrinsic.  One pass, before the peepholes.  */

static char **dlab; static char **dbyt; static int *dblen; static int nd;
static int nextlab;

/* decode a .dat string body: \ooo octal escapes only.  Returns a
   malloc'd byte array (len in *lenp), or 0 to refuse the literal.    */
static char *decode_dat(s, blen, lenp) char *s; int blen; int *lenp;
{
 char *out;
 int i, n, v, k;
 out = malloc(blen + 1);
 if (out == 0) oom();
 n = 0;
 i = 0;
 while (i < blen) {
  if (s[i] == '\\') {
   k = i + 1; v = 0;
   while (k < blen && k - i - 1 < 3 && s[k] >= '0' && s[k] <= '7') {
    v = v * 8 + (s[k] - '0'); k++;
   }
   if (k == i + 1) { free(out); return (char *)0; }
   out[n++] = v & 0xFF;
   i = k;
  } else {
   out[n++] = s[i++];
  }
 }
 *lenp = n;
 return out;
}

/* label of a raw line = its first whitespace-delimited token, copied */
static char *firsttok(p, l) char *p; int l;
{
 int a, b;
 char *r;
 a = 0;
 while (a < l && isws(p[a] & 0xFF)) a++;
 b = a;
 while (b < l && !isws(p[b] & 0xFF)) b++;
 if (b == a) return (char *)0;
 r = malloc(b - a + 1);
 if (r == 0) oom();
 for (l = a; l < b; l++) r[l - a] = p[l];
 r[b - a] = '\0';
 return r;
}

static int datof(lab) char *lab;    /* index into the dat table, or -1 */
{
 int i;
 for (i = 0; i < nd; i++)
  if (tcmp(lab, dlab[i]) == 0)
   return i;
 return -1;
}

static void scan_dats()
{
 int i, j, q1, q2, bl;
 char *p, *lab, *b;
 nd = 0;
 dlab = (char **)malloc(nln * sizeof(char *) + 4);
 dbyt = (char **)malloc(nln * sizeof(char *) + 4);
 dblen = (int *)malloc(nln * sizeof(int) + 4);
 if (dlab == 0 || dbyt == 0 || dblen == 0) oom();
 for (i = 0; i < nln; i++) {
  p = lraw[i];
  /* substring searches on the RAW line, as the python does */
  q1 = -1;
  for (j = 0; j + 4 <= lrlen[i]; j++)
   if (p[j] == '.' && p[j+1] == 'd' && p[j+2] == 'a' && p[j+3] == 't')
    { q1 = j; break; }
  if (q1 < 0) continue;
  q1 = -1; q2 = -1;
  for (j = 0; j < lrlen[i]; j++)
   if (p[j] == '"') { if (q1 < 0) q1 = j; q2 = j; }
  if (q1 < 0 || q2 <= q1) continue;
  lab = firsttok(p, lrlen[i]);
  if (lab == 0) continue;
  b = decode_dat(p + q1 + 1, q2 - q1 - 1, &bl);
  if (b == 0) { free(lab); continue; }
  /* overwrite an earlier entry with the same label (python dict) */
  for (j = 0; j < nd; j++)
   if (strcmp(dlab[j], lab) == 0) break;
  if (j < nd) { free(dlab[j]); free(dbyt[j]); }
  else nd++;
  dlab[j] = lab; dbyt[j] = b; dblen[j] = bl;
 }
}

static void scan_maxlab()
{
 int i, v, digs;
 char *s;
 int maxlab;
 maxlab = 0;
 for (i = 0; i < nln; i++) {
  s = lnorm[i];
  while (*s) {
   /* token starts at s */
   if (*s == 'M') {
    v = 0; digs = 0;
    s++;
    while (*s >= '0' && *s <= '9') { v = v * 10 + (*s - '0'); digs++; s++; }
    while (*s == ':') s++;
    if ((*s == '\0' || *s == ' ') && digs > 0 && v > maxlab)
     maxlab = v;
   }
   while (*s && *s != ' ') s++;
   while (*s == ' ') s++;
  }
 }
 nextlab = maxlab + 1;
 if (nextlab < 30000) nextlab = 30000;
}

static char *newlab()
{
 char *g;
 g = malloc(16);
 if (g == 0) oom();
 nextlab++;
 sprintf(g, "M%d", nextlab);
 return g;
}

static void strcpy_intrinsic()
{
 int i, j, w, di, total, W, x, k, tl;
 char *fast, *end;
 char *lit;

 scan_dats();
 scan_maxlab();
 obegin();
 i = 0;
 while (i < nln) {
  /* memory-convention (default-ABI) shape, anchored at entr:
     entr K / lsta Mx / shl2 / <pure dst <=4> / store / li N / decs /
     cx strcpy / drop */
  di = -1;
  if (lntok[i] == 2 && ci_is(lnorm[i], "entr")
      && i + 3 < nln && lntok[i+1] == 2 && ci_is(lnorm[i+1], "lsta")
      && lntok[i+2] == 1 && ci_is(lnorm[i+2], "shl2"))
   di = datof(tok2(lnorm[i+1]));
  if (di >= 0) {
   j = i + 3;
   w = 0;
   x = 0;
   while (j < nln && w <= 4) {
    if (lntok[j] == 0) break;
    if (strcmp(lnorm[j], "store") == 0) {
     x = (w >= 1 && unit_ok(i + 3, w)
          && j + 4 < nln
          && lntok[j+1] == 2 && ci_is(lnorm[j+1], "li")
          && strcmp(lnorm[j+2], "decs") == 0
          && strcmp(lnorm[j+3], "cx strcpy") == 0
          && strcmp(lnorm[j+4], "drop") == 0);
     break;
    }
    w++; j++;
   }
   if (x) {
    lit = dbyt[di];
    total = dblen[di] + 1;
    W = total / 4;
    fast = newlab(); end = newlab();
    st[10]++;
    for (x = 0; x < w; x++) oline(lraw[i+3+x], lrlen[i+3+x]);
    ostr("\tli\t3\n");
    ostr("\tand\n");
    ogen2("\tjcnd\t", fast, "\n");
    for (x = i; x <= j + 4; x++) oline(lraw[x], lrlen[x]);
    ogen2("\tjump\t", end, "\n");
    ogen1(fast, ":\n");
    /* The word move's two operands (dst word address, literal word address)
       are consumed by `move` ALONE.  A literal shorter than 4 bytes gives
       W == 0 and no `move`, so emitting them anyway leaves two words on the
       expression stack -- and the next `store` (= SaveAStack) flushes the
       WHOLE stack into the callee's frame, shifting every argument by two
       slots.  That is how strcpy(p, "") in tmpnam handed strcat a pool WORD
       address as its destination, and strcat then scribbled over whatever
       loaded module lived at a quarter of it.  Emit them only with the move. */
    if (W > 0) {
     for (x = 0; x < w; x++) oline(lraw[i+3+x], lrlen[i+3+x]);
     ostr(" shr2\n");
     oline(lraw[i+1], lrlen[i+1]);
     ogennum("\tli\t", W, "\n");
     ostr("\tmove\n");
    }
    for (k = W * 4; k < total; k++) {
     tl = (k < dblen[di]) ? (lit[k] & 0xFF) : 0;
     ostr("\tli\t0\n");
     for (x = 0; x < w; x++) oline(lraw[i+3+x], lrlen[i+3+x]);
     ogennum("\tlsa\t", k, "\n");
     ogennum("\tli\t", tl, "\n");
     ostr("\tsxb\n");
    }
    ogen1(end, ":\n");
    i = j + 5;
    continue;
   }
  }
  /* E-stack (-f) shape */
  di = -1;
  if (lntok[i] == 2 && ci_is(lnorm[i], "lsta")
      && i + 2 < nln && lntok[i+1] == 1 && ci_is(lnorm[i+1], "shl2"))
   di = datof(tok2(lnorm[i]));
  if (di >= 0) {
   /* pure dst window of <= 4 lines, then cx strcpy + drop */
   j = i + 2;
   w = 0;
   x = 0;                       /* hit flag */
   while (j < nln && w <= 4) {
    if (lntok[j] == 0) break;
    if (strcmp(lnorm[j], "cx strcpy") == 0) {
     x = (w >= 1 && unit_ok(i + 2, w)
          && j + 1 < nln && strcmp(lnorm[j+1], "drop") == 0);
     break;
    }
    w++; j++;
   }
   if (x) {
    lit = dbyt[di];
    total = dblen[di] + 1;
    W = total / 4;
    fast = newlab(); end = newlab();
    st[10]++;
    for (x = 0; x < w; x++) oline(lraw[i+2+x], lrlen[i+2+x]);
    ostr("\tli\t3\n");
    ostr("\tand\n");
    ogen2("\tjcnd\t", fast, "\n");
    oline(lraw[i], lrlen[i]);
    oline(lraw[i+1], lrlen[i+1]);
    for (x = 0; x < w; x++) oline(lraw[i+2+x], lrlen[i+2+x]);
    ostr(" cx strcpy\n");
    ostr(" drop\n");
    ogen2("\tjump\t", end, "\n");
    ogen1(fast, ":\n");
    if (W > 0) {                        /* see the note on the shape above */
     for (x = 0; x < w; x++) oline(lraw[i+2+x], lrlen[i+2+x]);
     ostr(" shr2\n");
     oline(lraw[i], lrlen[i]);
     ogennum("\tli\t", W, "\n");
     ostr("\tmove\n");
    }
    for (k = W * 4; k < total; k++) {
     tl = (k < dblen[di]) ? (lit[k] & 0xFF) : 0;
     ostr("\tli\t0\n");
     for (x = 0; x < w; x++) oline(lraw[i+2+x], lrlen[i+2+x]);
     ogennum("\tlsa\t", k, "\n");
     ogennum("\tli\t", tl, "\n");
     ostr("\tsxb\n");
    }
    ogen1(end, ":\n");
    i = j + 2;
    continue;
   }
  }
  oline(lraw[i], lrlen[i]);
  i++;
 }
 oswap();
}

/* ------------------------------------------------------------------ */
/* R11: whole-program void elision (opt-in, single-program builds)     */

static void wholeprog_void()
{
 char **fname; int *fa, *fb, *felig; int nf;
 char **cname; int *ccnt, *call; int nc;
 char **lpcn; int nlpc;
 int i, j, k, ok, any;
 char *cur, *fn, *s;

 fname = (char **)malloc(nln * sizeof(char *) + 4);
 fa = (int *)malloc(nln * sizeof(int) + 4);
 fb = (int *)malloc(nln * sizeof(int) + 4);
 felig = (int *)malloc(nln * sizeof(int) + 4);
 cname = (char **)malloc(nln * sizeof(char *) + 4);
 ccnt = (int *)malloc(nln * sizeof(int) + 4);
 call = (int *)malloc(nln * sizeof(int) + 4);
 lpcn = (char **)malloc(nln * sizeof(char *) + 4);
 if (fname == 0 || fa == 0 || fb == 0 || felig == 0 || cname == 0
     || ccnt == 0 || call == 0 || lpcn == 0) oom();
 nf = 0; nc = 0; nlpc = 0;

 /* function extents (a dict: a re-declared name overwrites) */
 cur = 0;
 for (i = 0; i < nln; i++) {
  s = lnorm[i];
  if (lntok[i] >= 2 && (tok_is(s, ".fun") || tok_is(s, ".vfn"))) {
   cur = tok2(s);
   for (j = 0; j < nf; j++)
    if (strcmp(fname[j], cur) == 0) break;
   if (j == nf) nf++;
   fname[j] = cur; fa[j] = i; fb[j] = i;
  } else if (lntok[i] >= 2 && tok_is(s, ".end") && cur) {
   for (j = 0; j < nf; j++)
    if (strcmp(fname[j], cur) == 0) { fb[j] = i; break; }
   cur = 0;
  }
 }
 /* NOTE: fname[]/cname[] point at the SECOND token onward of a norm
    line, so strcmp() on them compares "name" or "name rest..." --
    exactly like the python tuples do for the 2-token lines involved. */

 /* address-taken names: any line with a token 'lpc' (ci) contributes
    every token after its first */
 for (i = 0; i < nln; i++) {
  s = lnorm[i];
  ok = 0;
  j = 0;
  while (s[j]) {
   if (ci_is(s + j, "lpc")) { ok = 1; break; }
   while (s[j] && s[j] != ' ') j++;
   while (s[j] == ' ') j++;
  }
  if (ok) {
   s = tok2(s);
   while (s) {
    lpcn[nlpc++] = s;
    s = tok2(s);
   }
  }
 }

 /* call sites */
 for (i = 0; i < nln; i++) {
  s = lnorm[i];
  if (lntok[i] == 2 && ci_is(s, "cx")) {
   fn = tok2(s);
   ok = (i + 1 < nln && strcmp(lnorm[i+1], "drop") == 0);
   for (j = 0; j < nc; j++)
    if (strcmp(cname[j], fn) == 0) break;
   if (j == nc) { nc++; cname[j] = fn; ccnt[j] = 0; call[j] = 1; }
   ccnt[j]++;
   if (!ok) call[j] = 0;
  }
 }

 /* eligibility */
 any = 0;
 for (j = 0; j < nf; j++) {
  felig[j] = 0;
  ok = 0;
  for (k = 0; k < nlpc; k++)
   if (strcmp(lpcn[k], fname[j]) == 0) { ok = 1; break; }
  if (ok) continue;
  for (k = 0; k < nc; k++)
   if (strcmp(cname[k], fname[j]) == 0) break;
  if (k == nc || ccnt[k] < 1 || !call[k]) continue;
  ok = 0;                       /* any rtn at all? */
  for (i = fa[j]; i < fb[j]; i++) {
   if (strcmp(lnorm[i], "rtn") == 0) {
    ok = 1;
    if (i <= fa[j] || strcmp(lnorm[i-1], "li 0") != 0) { ok = -1; break; }
   }
  }
  if (ok == 1) { felig[j] = 1; any = 1; }
 }
 if (!any) {
  free((char *)fname); free((char *)fa); free((char *)fb);
  free((char *)felig); free((char *)cname); free((char *)ccnt);
  free((char *)call); free((char *)lpcn);
  return;
 }

 /* deletion pass */
 obegin();
 fn = 0;                        /* current function name, python-style:
                                   not reset at .end */
 for (i = 0; i < nln; i++) {
  s = lnorm[i];
  if (lntok[i] >= 2 && (tok_is(s, ".fun") || tok_is(s, ".vfn")))
   fn = tok2(s);
  ok = 0;
  if (fn) {
   for (j = 0; j < nf; j++)
    if (felig[j] && strcmp(fname[j], fn) == 0) { ok = 1; break; }
  }
  if (ok && strcmp(s, "li 0") == 0
      && i + 1 < nln && strcmp(lnorm[i+1], "rtn") == 0) {
   st[11]++;
   continue;
  }
  if (strcmp(s, "drop") == 0 && i > 0 && lntok[i-1] == 2
      && ci_is(lnorm[i-1], "cx")) {
   cur = tok2(lnorm[i-1]);
   ok = 0;
   for (j = 0; j < nf; j++)
    if (felig[j] && strcmp(fname[j], cur) == 0) { ok = 1; break; }
   if (ok) continue;
  }
  oline(lraw[i], lrlen[i]);
 }
 free((char *)fname); free((char *)fa); free((char *)fb);
 free((char *)felig); free((char *)cname); free((char *)ccnt);
 free((char *)call); free((char *)lpcn);
 oswap();
}

/* ------------------------------------------------------------------ */
/* the peephole sweep (R1..R9), one pass; caller loops to fixpoint     */

static void optimize()
{
 int i, j, k, x, done7, matched;
 char *s, *p2;
 struct pure *pu;

 obegin();
 i = 0;
 while (i < nln) {
  s = lnorm[i];

  /* R3: jump to the label on the next code line */
  if (lntok[i] == 2 && ci_is(s, "jump")) {
   j = i + 1;
   while (j < nln && lntok[j] == 0) j++;
   if (j < nln && lntok[j] == 1) {
    p2 = lnorm[j];
    k = strlen(p2);
    x = strlen(tok2(s) ? tok2(s) : "");
    /* label line == target + ':'  (exact case) */
    if (k == x + 1 && p2[k-1] == ':' && x > 0) {
     p2 = tok2(s);
     for (x = 0; p2[x] && p2[x] == lnorm[j][x]; x++) ;
     if (lnorm[j][x] == ':' && (p2[x] == '\0' || p2[x] == ' ')) {
      st[3]++; sweephit++;
      i++;
      continue;
     }
    }
   }
  }

  /* R8/R9: li 0 + equ -> not; li 0 + identity op -> both gone */
  if (lntok[i] == 2 && ci_is(s, "li") && tok_is(tok2(s), "0")) {
   j = i + 1;
   if (j < nln && lntok[j] == 1) {
    p2 = lnorm[j];
    if (ci_is(p2, "equ")) {
     st[8]++; sweephit++;
     ostr("\tnot\n");
     i += 2;
     continue;
    }
    if (ci_is(p2, "add") || ci_is(p2, "sub")
        || ci_is(p2, "or") || ci_is(p2, "xor")) {
     st[9]++; sweephit++;
     i += 2;
     continue;
    }
   }
  }

  /* R4/R5: cmp + not -> inverted cmp;  not + not -> nothing */
  if (lntok[i] == 1) {
   j = i + 1;
   if (j < nln && lntok[j] == 1 && ci_is(lnorm[j], "not")) {
    for (k = 0; INVA[k]; k++)
     if (ci_is(s, INVA[k])) break;
    if (INVA[k]) {
     st[4]++; sweephit++;
     ogen2("\t", INVB[k], "\n");
     i += 2;
     continue;
    }
    if (ci_is(s, "not")) {
     st[5]++; sweephit++;
     i += 2;
     continue;
    }
   }
  }

  /* R6: add + lsw 0 -> lxw;  R7: add + pure(+1) window + ssw 0 */
  if (lntok[i] == 1 && ci_is(s, "add")) {
   j = i + 1;
   if (j < nln && lntok[j] == 2 && ci_is(lnorm[j], "lsw")
       && tok_is(tok2(lnorm[j]), "0")) {
    st[6]++; sweephit++;
    ostr("\tlxw\n");
    i += 2;
    continue;
   }
   done7 = 0;
   for (k = 1; k <= 8; k++) {
    if (j + k >= nln) break;
    x = 0;
    for (x = j; x < j + k; x++)
     if (lntok[x] == 0) break;
    if (x < j + k) break;              /* None in window */
    if (lntok[j+k] == 2 && ci_is(lnorm[j+k], "ssw")
        && tok_is(tok2(lnorm[j+k]), "0") && unit_ok(j, k)) {
     st[7]++; sweephit++;
     for (x = j; x < j + k; x++) oline(lraw[x], lrlen[x]);
     ostr("\tsxw\n");
     i = j + k + 1;
     done7 = 1;
     break;
    }
    if (pureof(lnorm[j+k-1]) == 0) break;
   }
   if (done7) continue;
  }

  /* R2: store then reload of the same slot */
  if (lntok[i] == 2 && (ci_is(s, "slw") || ci_is(s, "sw"))) {
   j = i + 1;
   if (j < nln && lntok[j] == 2) {
    p2 = ci_is(s, "slw") ? "llw" : "lw";
    if (ci_is(lnorm[j], p2) && tok2(s) && tok2(lnorm[j])
        && strcmp(tok2(s), tok2(lnorm[j])) == 0) {
     st[2]++; sweephit++;
     ostr("\tcopt\n");
     oline(lraw[i], lrlen[i]);
     i += 2;
     continue;
    }
   }
  }

  /* R1: an immediately repeated pure unit -> second copy = copt */
  matched = 0;
  if (lntok[i] >= 1 && pureof(s) != 0) {
   for (k = MAXK; k >= 1; k--) {
    if (i + 2 * k > nln) continue;
    x = 1;
    for (j = i; j < i + 2 * k; j++)
     if (lntok[j] == 0) { x = 0; break; }
    if (x)
     for (j = 0; j < k; j++)
      if (strcmp(lnorm[i+j], lnorm[i+k+j]) != 0) { x = 0; break; }
    if (!x) continue;
    if (!unit_ok(i, k)) continue;
    for (j = i; j < i + k; j++) oline(lraw[j], lrlen[j]);
    ostr("\tcopt\n");
    st[1]++; sweephit++;
    i += 2 * k;
    matched = 1;
    break;
   }
  }
  if (matched) continue;

  oline(lraw[i], lrlen[i]);
  i++;
 }
 oswap();
}

/* ------------------------------------------------------------------ */
static void readall(f) FILE *f;
{
 int cap, n, r;
 cap = 65536; n = 0;
 inbuf = malloc(cap);
 if (inbuf == 0) oom();
 for (;;) {
  if (n == cap) {
   cap *= 2;
   inbuf = realloc(inbuf, cap);
   if (inbuf == 0) oom();
  }
  r = fread(inbuf + n, 1, cap - n, f);
  if (r <= 0) break;
  n += r;
 }
 inlen = n;
}

static void splitlines()
{
 int i, a, cnt;
 cnt = 0;
 for (i = 0; i < inlen; i++)
  if (inbuf[i] == '\n') cnt++;
 if (inlen > 0 && inbuf[inlen-1] != '\n') cnt++;
 lraw = (char **)malloc(cnt * sizeof(char *) + 4);
 lrlen = (int *)malloc(cnt * sizeof(int) + 4);
 if (lraw == 0 || lrlen == 0) oom();
 nln = 0;
 a = 0;
 for (i = 0; i < inlen; i++) {
  if (inbuf[i] == '\n') {
   lraw[nln] = inbuf + a; lrlen[nln] = i - a + 1; nln++;
   a = i + 1;
  }
 }
 if (a < inlen) {
  lraw[nln] = inbuf + a; lrlen[nln] = inlen - a; nln++;
 }
}

int main(argc, argv) int argc; char **argv;
{
 int i, before;
 char *fnam;
 FILE *f;

 fnam = 0;
 for (i = 1; i < argc; i++) {
  if (argv[i][0] == '-' && argv[i][1] == 'w' && argv[i][2] == '\0')
   wholeprog = 1;
  else if (argv[i][0] == '-' && argv[i][1] == 's' && argv[i][2] == '\0')
   wantstats = 1;
  else
   fnam = argv[i];
 }
 if (getenv("AOPT_WHOLEPROG")) wholeprog = 1;
 if (getenv("AOPT_STATS")) wantstats = 1;

 if (fnam) {
  f = fopen(fnam, "r");
  if (f == 0) {
   fprintf(stderr, "aopt: cannot open %s\n", fnam);
   exit(1);
  }
  readall(f);
  fclose(f);
 } else
  readall(stdin);

 splitlines();

 parse();
 strcpy_intrinsic();
 unparse();
 if (wholeprog) {
  parse();
  wholeprog_void();
  unparse();
 }
 for (;;) {
  before = nln;
  sweephit = 0;
  parse();
  optimize();
  unparse();
  if (sweephit == 0 && nln == before) break;
 }

 if (fnam) {
  f = fopen(fnam, "w");
  if (f == 0) {
   fprintf(stderr, "aopt: cannot rewrite %s\n", fnam);
   exit(1);
  }
 } else
  f = stdout;
 for (i = 0; i < nln; i++)
  fwrite(lraw[i], 1, lrlen[i], f);
 if (fnam) fclose(f);
 else fflush(stdout);

 if (wantstats) {
  /* several small calls, not one big one: the E-stack calling
     convention takes only ~5 simple args per call (pcc error 131),
     and stderr itself expands to &_iob[2] which costs depth too */
  FILE *e;
  e = stderr;
  fprintf(e, "aopt: R1(dup)=%d R2(st-ld)=%d R3(jmp)=%d ",
   st[1], st[2], st[3]);
  fprintf(e, "R4(cmp-not)=%d R5(notnot)=%d R6(lxw)=%d ",
   st[4], st[5], st[6]);
  fprintf(e, "R7(sxw)=%d R8(eq0)=%d R9(id0)=%d ",
   st[7], st[8], st[9]);
  fprintf(e, "R10(strcpy-lit)=%d R11(void)=%d\n", st[10], st[11]);
 }
 return 0;
}
