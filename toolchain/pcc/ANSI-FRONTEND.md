# An ANSI C (C89) front end for the Kronos C compiler -- study and plan

2026-08-26.  Study + plan (sections 1-5), then the implementation log at the end (DONE the same day).  Companion to
`MX-STUDY.md` (codegen) and `OPTIMIZATION.md` (the campaign).  The question:
the self-hosting toolchain (`rt2/`, /usr1/c2) is 1988 K&R pcc.  What does it
take to make it accept ANSI C89?

## 1. What the front end is today

The compiler binary is ONE pass: pass 1 (parse + semantics) hands NODE trees
in memory to pass 2 (`reader.c:225 p2compile(p)`), which emits `.a` text for
aopt/asm.  Pass-1 files (`dopcc/`, mirrored as `rt2/p_*.c`):

| file | lines | role | ANSI relevance |
|---|---|---|---|
| `cgram.c` | 1707 | **yacc-generated parser**, SysV yacc skeleton, 180 productions, 466 lines of tables + ~800 lines of semantic actions | grammar SOURCE IS LOST (only `# line N "cgram.y"` markers; nearest public ancestor = 4.3BSD `usr/src/lib/mip/cgram.y`, same rule names `fdeclarator/name_lp/name_list`, plus SysV-6.0 loop code).  Natively the tables are `asm()` `.int` blocks (pristine); host uses `deyacc.py` C arrays. |
| `scan.c` | 1259 | hand-written lexer, 30-word keyword table | no `const volatile signed`; `void` = `UNDEF` + FTN hack; no `\x` escapes, no `U` suffix, no adjacent-string concatenation, no `...` token |
| `pftn.c` | 2175 | declarations: `defid/tymerge/tyreduce`, K&R parameter protocol `ftnarg -> paramstk -> dclargs`, fixed `stab[SYMTSZ]`, dims in `dimtab[]` | no prototype storage; `fixtype` does the K&R param rewrites (float->double, array->ptr) |
| `trees.c` | 1567 | `buildtree`, `tymatch` (K&R unsigned-preserving arithmetic), `strargs` | **CALL does no argument checking or conversion at all** (`opact: case CALL: return OTHER`) |
| `code.c` | 964 | module prologue, `.var/.fun/.stk`, initializers, `bfcode` | initialised data = runtime store code in the module-init proc (no static data blocks except strings via `.dat`/`lsta`); **no automatic aggregate initialisation** (error 69) |

Preprocessor `docpp/cpp.c` (2184 lines) is Reiser's 1978 character-level cpp
("v1.1 14-Dec-87"), `#if` expressions parsed by a second lost-source yacc
parser (`cpy.c`).  It knows `define undef include if ifdef ifndef else endif
line` and `defined`.  It does NOT know `#elif` ("undefined control"), `#error`,
`#pragma`, `#`/`##` (passed through literally), `__STDC__`, `__DATE__/__TIME__`.

### Measured today (host `bin/cpp | bin/pcc`, scratchpad probes)

| construct | result |
|---|---|
| `int add(int a, int b) {...}`, `int f(void);`, `int g(int, char*);` | error 130 (syntax) -- prototypes |
| `const int k; volatile int v; signed char c;` | error 130 -- unknown keywords lex as NAMEs |
| `void *vp;` | error 65/92 -- `void` is not a type, `vp` never declared |
| `#elif` | "undefined control" |
| `#x`, `a##b` | passed through, then pcc error 55 |
| `"abc" "def"` | error 130 |
| `5U` | error 130 |
| `'\x41'` | error 54 |
| `long long` | error 81 (fine -- not C89) |
| `struct p q = mk(1,2);` / `int a[3]={1,2,3};` as locals | error 69 -- no auto aggregate init |
| `unsigned char/short/long`, enum, bitfields, fn pointers `(*fp)(1)`/`fp(2)`, struct assign/arg/return, typedef, register, goto, `#if defined(X)` | OK |

## 2. The target model any front end inherits (important, unusual)

Established by probes; ANSI code leans on these more than K&R code does.

- Every scalar is one 32-bit word: `sizeof(char)=1`, `sizeof(short)=sizeof(int)
  =sizeof(long)=sizeof(float)=sizeof(double)=sizeof(T*)=4`.  `double` IS a
  32-bit float (`SZDOUBLE 32`, `fmul`); `long == int`.  So `DBL_DIG` can never
  reach C89's 10 -- document as a deviation, like Modula's REAL.
- `char` objects inside arrays/structs are packed 4 per word (`lxb/sxb`,
  `char name[8]` = 2 words); a scalar `char` is a full word.  `struct {char
  name[8]; short n;}` = 3 words, `sizeof` = 12.
- **`char *` is a byte address (word*4), every other `T*` is a word address.**
  Casts emit `shl2`/`shr2` (`cp=(char*)ip` -> `lw ip; shl2`); a `char*` result
  assigned to `int*` converts with warning 16.  `(char*)ip + 4 == (char*)(ip+1)`
  holds.  **`void *` must be defined as a byte-address pointer** (the `char*`
  representation) with implicit conversion in both directions -- the existing
  `PCONVERT`/`clocal` path for `char*` already does the shifting.
- Parameters are one word each at ascending addresses (`varargs.h`:
  `va_start = &a0`, `va_arg = *(list)++`); `vfprintf/vsprintf` exist.  ANSI
  `<stdarg.h>` is therefore trivial: `va_start(ap,last) ap=(int*)&last+1`.
- **Prototypes change NOTHING in the ABI.** The C89 default argument
  promotions (char->int, float->double) are representation no-ops here, and
  the K&R `fixtype` rewrites (float param -> double) are identical in size.
  A prototyped and an unprototyped call to the same function push the same
  words.  This removes the usual hardest part of adding prototypes.
- Per-module limits baked into the module format: 255 functions (`code.c:155`),
  253 globals, `SYMTSZ 6000` natively.  Not front-end issues, but ANSI
  programs (DOOM-sized) will meet them per file.
- `TWORD` is 32 bits: 4-bit base type (all 16 codes used, `UNDEF..ULONG`) +
  fourteen 2-bit `PTR/FTN/ARY` modifiers.  **There is no code left for a real
  `VOID` or for qualifiers.**  Keep `void` = `UNDEF` (as now: `TVOID = FTN`,
  `void*` = `PTR` with base `UNDEF`) and keep `const/volatile` OUT of the type
  word (a symtab flag, or simply accepted and dropped).

## 3. The C89 delta, itemised

Lexer (`scan.c`, small): keywords `const volatile signed` (+ `...`), integer
suffixes `u/U/l/L` in any combination, `\x` and `\a` escapes, adjacent string
literal concatenation (do it in `lxstr`: after the closing quote skip
whitespace/newlines, continue if the next char is `"`), `L'x'`/`L"..."` (treat
as plain), trigraphs (ignore).

Parser (needs a new parser -- see §4): parameter type lists with abstract
declarators and `...`; `void` as a type specifier in every position (`void f
(void)`, `void *`, `(void)expr` casts); qualifiers in specifiers and after
`*`; abstract declarators everywhere (`sizeof(int(*)(int))`); auto aggregate
initialisers with brace elision; `enum` in casts; `#pragma` lines ignored.

Semantics (`pftn.c`/`trees.c`, the real work):
1. Prototype storage: stash the parameter list in `dimtab` after the array
   dims, exactly the way `tyreduce/tymerge` stash ARY dims (modern pcc's
   `union dimfun`): `[nparams | ELLIPSIS flag] [TWORD, dimoff, sizoff]...`.
   `symtab.dimoff` already indexes it; K&R declarations get `nparams = -1`.
2. Definitions with prototypes: declare each parameter directly as `PARAM`
   with its type (what `ftnarg` + the arg-declaration list do in two steps
   today), then `dclargs()` as now.  Old-style definitions keep the old path.
3. Redeclaration checks in `defid`: prototype vs prototype, prototype vs K&R
   definition (compatible after default promotions -- trivially true here).
4. `buildtree(CALL)`: walk the `CM` argument list against the prototype --
   convert each argument to the parameter type with `makety` (int<->float is
   the only conversion that emits code; `ffct`/`fmul` show FP is real),
   diagnose count mismatch (unless `...`), pointer/int mixing; unprototyped
   calls keep today's behaviour.  This is the piece that also fixes the
   K&R-arity-mismatch hazard that sank the `-f` E-stack ABI: prototyped
   programs are arity-clean by construction, so `-f` becomes safe for them.
5. `void *`: compatible with every object pointer without warning, both ways;
   no arithmetic; `sizeof(void)` error.
6. `tymatch`: pcc is unsigned-preserving (K&R), C89 is value-preserving --
   on THIS target they coincide, because `unsigned char/short` are 32 bits
   and cannot be represented in `int`.  No change needed.
7. `code.c`: automatic aggregate initialisers -- reuse `beginit/doinit/endinit`
   with an AUTO target: the module-init store loop it already generates for
   globals becomes stores at function entry.  Struct-from-call init (`struct p
   q = mk(1,2)`) = an assignment.
8. `.vfn/.void` emission must survive unchanged: aopt R11 (whole-program void
   elision) depends on it.

Preprocessor: full ANSI token-based cpp (`#elif #error #pragma`, `#`, `##`,
prescan/rescan rules, `__STDC__ __FILE__ __LINE__ __DATE__ __TIME__`, `#if`
with `defined` and unsigned/long arithmetic, `#include` search path, `-D/-U/-I`).

Headers + library (`include/`, `crts/clib.c`, all K&R today): every header
rewritten with prototypes (needs the front end first); new `stddef.h`
(`size_t=unsigned`, `ptrdiff_t`, `NULL`, `offsetof`), `stdarg.h`, `stdlib.h`,
`limits.h` (`CHAR_BIT 8` for array chars; note scalar chars are words),
`float.h` (32-bit `double`), `signal.h`/`time.h`/`locale.h` stubs.  Missing C89
functions (clib inventory checked): `strstr memmove strerror atexit strtoul
labs div ldiv setvbuf remove rename fgetpos fsetpos raise signal clock time
difftime mktime strftime strcoll strxfrm setlocale localeconv system`
(`time()` is a stub returning 0 in every shipped image -- don't rebuild
`c_run.cod`, see memory `modula-def-time-version-keys`).

## 4. How to build it -- options

### A. Extend the 1988 pass 1 in place, replacing only the yacc parser  (RECOMMENDED)

The grammar tables cannot be changed (no `.y`, no yacc on Kronos, and a
regenerated table would compile natively into ~2.5k-entry runtime-store
initialisers or need an inverse of `deyacc.py` to emit `asm()` blocks).  So
replace `cgram.c` with a **hand-written recursive-descent parser**
(`cparse.c`, est. 1500-2000 lines) that calls the SAME semantic entry points
(`bdty mkty tymerge defid nidcl ftnarg dclargs buildtree ecomp beginit doinit
endinit ilbrace irbrace addcase adddef swstart swend savebc resetbc deflab
branch getlab ftnend bccode ...`) and drives the same globals (`curclass
blevel stwart instruct reached brklab contlab flostat retstat`).  The ~800
lines of yacc actions port nearly verbatim -- they are already plain C on
`yypvt[-n]` values.  Recursive descent also kills the `stwart=SEENAME`
typedef-context hack (26 sites), which is exactly what breaks `int f(mytype
x)`; the parser decides "prototype vs identifier list" by peeking at the token
after `(` (type keyword / typedef name / `void` => prototype).

Everything else (`scan pftn trees code`, all of pass 2, aopt, asm, clink) is
extended, not replaced, so the campaign codegen and the 11 gates carry over.

Bootstrap discipline: write the new code in the K&R/ANSI **common subset**
(K&R-style definitions, no prototypes, no `//`, no `const`) until the closure
gate passes, so stage 0 can be built by the existing /c2 compiler and the
`rt2/` byte-identity gate keeps working.  Once the ANSI compiler compiles
itself (stage 2 == stage 3), the sources may switch to ANSI.

Gate for the parser swap: **byte-identical `.a` over the whole corpus** (17
toolchain modules + clib + 11 gates + kmm + dry3) with the old and the new
parser -- the same technique that gated `aopt.c` against `aopt.py`.

### B. The preprocessor

1. Stopgap (days): patch Reiser cpp -- `#elif`, `#error`, `#pragma` (ignore),
   `__STDC__`; skip `#`/`##` (hard in a character-level expander).  Enough
   for most 1990s ANSI code that does not paste tokens.
2. Real fix: a small **token-based cpp** in the common subset (est. 1500-2500
   lines; the `#if` evaluator hand-written, no yacc, small tables).  Modern
   pcc's `cc/cpp` (BSD, C99-complete, ~5k lines) is a good reference/donor but
   is ANSI C with a yacc `cpy.y` -- port ideas, not files.

### C. Adopt modern pcc's pass 1 (Anders Magnusson's pcc, BSD, C11)

`cc/ccom/{cgram.y pftn.c trees.c scan.l init.c symtabs.c ...}` (~15k lines,
ANSI C, dynamic symtab, prototypes in `union dimfun`, `argcast`, `chkftn`).
The complete front end exists -- but its NODE model, `pass1.h`, and its
pass-1->pass-2 contract differ entirely from the 1988 `in.op/fn.cdim/fn.csiz`
trees that the Kronos pass 2 (`reader/match/order/local2`, the stack-machine
matcher) consumes, and its own pass 2 is register-centric (graph-colouring
`regs.c`).  Realistically = a NEW Kronos port of a 30k-line compiler needing
flex/yacc, dynamic memory, and a static-data story for the tables, then
re-tuning aopt R1-R11 to different output shapes.  Weeks to months; high
reward, but not the first step.  Revisit if A stalls or C99 becomes the goal.

### D. A different ANSI compiler with a Kronos backend (lcc bytecode backend,
chibicc, tcc, cproc+qbe)

lcc's frontend is a complete C89 front end and its `bytecode.c` backend
targets a stack machine much like M-code -- the closest fit outside pcc.  But
it is a second compiler: the ABI, `_main` template, clib intrinsics, aopt and
the sound-ABI work would all need re-validation.  Not "a front end for the
Kronos C compiler"; keep as a fallback.

## 5. Plan (option A) with gates

0. Gates first: an ANSI mini-suite (`tests/ansi/*.c`: prototypes, `void*`,
   qualifiers, auto aggregates, string concat, suffixes, cpp `#elif/#/##`,
   stdarg) run through the existing VM pty oracle beside the 11 gates.
1. Lexer-only quick wins that need NO new tokens: suffixes, escapes, string
   concatenation; `signed` -> `TYPE(INT)`; **lexer silently eats `const` and
   `volatile`** (turns a lot of ANSI code into K&R-acceptable code at once);
   `void *` accepted in `tymerge` (PTR + UNDEF as byte pointer).  Ship as an
   interim /c2 update if useful.
2. `cparse.c` recursive-descent parser reproducing the K&R grammar exactly;
   gate = byte-identical `.a` corpus.  Delete `cgram.c`.
3. Prototypes: dimtab storage, prototyped definitions, `defid` checks, CALL
   `argcast`, `(void)`, `...`.  Gate: the ANSI suite + the corpus (K&R code
   must still produce identical `.a`).
4. Auto aggregate initialisers; `void` as expression type (`(void)f()`).
5. cpp: B.1 immediately, B.2 when the parser lands.
6. Headers with prototypes, `stddef/stdarg/stdlib/limits/float`, the missing
   clib functions (`strstr memmove strerror atexit strtoul ...`), stubs for
   `signal/time`.
7. Third world `/usr1/c3` (never mix with /c or /c2 -- different clibs),
   `build_native3.sh`, closure: the ANSI compiler compiled by itself
   byte-identical (mod timestamps), 17/17 + the new modules.

Rough size: parser ~2k, pftn/trees ~800, scan ~200, code ~150, cpp ~2k,
headers+clib ~1.5k lines -- about 6-7k lines of new/changed C, all in the
common subset.  The single biggest risk is not the compiler but the data
model: byte-oriented ANSI code (`memcpy` over structs, WAD-style
`short`-in-byte-stream layouts) still meets 32-bit `short`/`char` words.


---

# Implementation log (2026-08-26) -- DONE, option A as planned

## What exists now

| piece | where | state |
|---|---|---|
| Recursive-descent parser replacing yacc `cgram.c` | `dopcc/cparse.c` (~1450 lines then, ~2000 by 2026-11; K&R C) | **byte-identical `.a` on the whole K&R corpus** (85 files: toolchain, clib, kmm, dhrystone, cutil, probes) -- `tests/corpus_gate.sh` |
| ANSI syntax | `cparse.c`, `scan.c` | prototypes in declarations, definitions, abstract declarators and function-pointer declarators; `(void)`; `...`; `const/volatile/signed` (accepted, no effect on this machine); `void *`; `"a" "b"` concatenation; `U`/`L` suffixes; `\x`/`\a` escapes; `L'x'`/`L"..."` |
| Prototype semantics | `pftn.c` (`sproto` in `struct symtab`, record in `dimtab`), `trees.c argcast()` | argument conversion "as if by assignment" for direct calls of prototyped functions (int<->float is the only real conversion; pointer/int diagnostics); arity errors 132/133; prototype/definition mismatch 134; K&R definition arity checked against a prior prototype |
| `void *` | `manifest.h` (`TNULL` moved to `PTR|FARG`; `ISVOIDP`), `trees.c chkpun/ptmatch`, `code.c clocal`, `match.c ttype` | byte-address representation (like `char *`), silent conversion to/from any object pointer, `void` arithmetic = error 136 |
| Automatic aggregate initializers | `pftn.c beginit/endinit/mkhidden/autocopy/autoasg` | hidden static twin (`_$initN`) built by the existing static-initializer code, then one block `move` into the automatic; unknown-size arrays get their storage after the initializer; `struct x = expr;` is an assignment; **union initializers** (first member) added for both static and automatic |
| Variadic functions | `code.c bfcode` (`varargfn`) | a `...` definition reserves 31 parameter words (what `va_dcl` declared) so the caller-stored extra actuals are not overlaid by locals; `include3/stdarg.h` = `&last + 1` |
| Preprocessor | `docpp/cpp.c` | `#elif` (with a taken-branch stack), `#error`, `#pragma` (ignored), `__STDC__`, `__DATE__/__TIME__` (fixed strings), `#x` stringize, `a ## b` paste (by adjacency, the Reiser way), actual pre-expansion for the `XSTR(x) STR(x)` / `XCAT` idioms (a lone identifier naming an object-like macro), blanks around actuals trimmed, pools symsiz 3000 / SBSIZE 60000 natively |
| Headers | `include3/` | `stddef stdarg stdlib string stdio ctype limits float errno assert math setjmp signal time locale` with prototypes; `include/` (K&R) untouched and still used to build the toolchain itself |
| Library | `crts/ansi.c`, hooked into `clib.c` under `-DANSICLIB`, built by `crts/build_ansi.sh` -> `crts/build3/` | `strtoul labs div ldiv atexit(+exit hook) memmove strstr strerror strcoll strxfrm remove setvbuf fgetpos fsetpos signal raise setlocale localeconv clock difftime gmtime localtime mktime asctime strftime` (`atoi atol system rename time` already existed) |
| Messages | `common.c msgget` | built-in texts for the new codes 132-139 (the `pccerr.msg` file lacks them) |
| Native world | `rt3/` (`build_native3.sh`, `mkvol3.py`, `closure.sh`, `cmpobj.py`, `BOOTSTRAP3.md`) | `/usr1/c3`: 17 modules cross-built with the ANSI compiler; closure = native `ct` of every module + `linkc3` + byte-compare + native `cc anstest`/`cc cpptest` |
| Gates | `tests/corpus_gate.sh` (K&R identity), `tests/ansi/anstest.c` (60 runtime checks), `tests/ansi/cpptest.c` (30 checks), `tests/ansi/build.sh` + `mkvol.py` (VM run) | anstest ALL PASS, cpptest ALL PASS in the VM with the host-built /c3 binaries |

`bin/pcc` and `bin/cpp` are now the ANSI front end (build.sh); the K&R
binaries are kept as `bin/{cpp,pcc,asm,clink,libr}.knr` (git-ignored) for the
corpus gate and the K&R world: build.sh at commit 7369632 (pre-ANSI), outputs
renamed to `*.knr`.  The "85 files" of the corpus include the `.i` files of
git-ignored build products (`rt2/build`, `crts/build`, `tests/build`,
`mmbuild/mmverify.i`, `ccx/chello.i`); a fresh clone has only the ~52
preprocessed fresh by the gate (pristine cutil/, test/, tests/corpus/), and
`rt2/build` can no longer be regenerated (rt2 is frozen).
`rt2/build_native2.sh` is frozen (dopcc/ moved on; /c2 stays as built).

## Bugs found on the way (all pre-existing, all fixed)

- **Host-assembled float literals were 4x too large** (`doasm/asm1.c`
  added `KRONOS_BIT` = +2 to the IEEE exponent for the 1987 NS32000 host;
  the VM/FPGA are plain IEEE).  Invisible to fltest (comparisons are
  scale-invariant), caught by `(int)7.9 == 31`.  Native builds were never
  affected (`#if unix`).
- **Subscripting a string literal in place** (`"ab"[i]`) indexed `stab[]`
  with the negative label and emitted `la Mn` -- `local2.c adrload` now
  emits `lsta; shl2; lsa`.
- `ftitle[100]` overflowed on long host paths (now 256).
- `lookup()` hashed the *pointer value* of a name: with ASLR the symbol
  slot order differed run to run.  Twice during the gate runs the old
  binary emitted `li 0 %&` (a NAME whose rval had become NONAME --
  `jumpjj++` in a_asm2.c, a local in p_pftn.c) while the same binary in
  isolation never did; 100+ manual runs and valgrind found nothing.  The
  hash is now content-based (deterministic; gate still 85/85), which makes
  any recurrence reproducible.  Left as an open note: the native compiler
  has fixed heap addresses and the rt2 closure was clean, but a host
  cross-build could in principle have produced such a word.

## Deviations from ANSI C89 (documented, deliberate)

- The data model: `char` in arrays is a byte, scalar `char`/`short` are
  words; `double` is the 32-bit float; `sizeof(int)==4`, `CHAR_BIT 8`.
- Prototypes attach to *named functions* only; calls through function
  pointers get no argument conversion (there is no room in `TWORD`).
- `const`/`volatile`/`signed` are accepted and ignored (no read-only
  diagnostics; `signed char` == `char`).
- cpp: `##` operands ARE pre-expanded when they are lone macro names
  (`CAT(p, V)` -> `p3`, ANSI says `pV`); function-like macro calls inside
  actuals are expanded by the rescan, not before substitution
  (`XSTR(SQ(1))` -> `"SQ(1)"`); formals inside string literals in a body
  are still substituted (the K&R behaviour).  Trigraphs, `#line` with
  macros, `defined` outside `#if`: as before.
- No `long long`, no `long double` distinct from `double`, no wide
  characters (`L"..."` == `"..."`).
- The 255 functions / 253 globals per module limits of the .cod format.

## Native bootstrap (the /c3 world) -- what the VM taught

- The compiler is run as **`p_code`** (the module with `main`), never
  `p_cparse`: every module carries the `_main` template, so the wrong one
  "runs" -- with itself as root module its globals are zeroed after init
  (`wloop_level` -> 0 -> cerror 296, `varargfn` garbage).  The first sweep
  chased that ghost through aopt, clib and `.sfn` ordering.
- Native `atof/strtod/%f` returned 0 for everything (`atof("3") == 0`), so
  NO native build had ever assembled a fractional float literal
  correctly (the K&R closure had none).  `crts/ansi.c` now carries a
  plain double-accumulating `strtod`, and the native FCON format is
  `%.9e` (`macdefs.h`; the 1988 `_doprnt` mangles 18 digits on a 32-bit
  float).  Verified natively: anstest/cpptest/fpnat ALL PASS compiled BY
  THE MACHINE.
- The toolchain's own modules must be preprocessed with the SAME defines
  as on the host: `ct` (`-DKRONOS2 -DBUG4`) only for `p_*`, `ck` for the
  rest -- `asm.h` sizes its tables on `KRONOS2`.
- One VM session can die (`#process ... cause: [4Dh]`) after a couple of
  big native compiles; `closure.sh` runs one module per boot (`PER=1`).
- Closure (rt3/closure.sh, cmpobj.py ignores the .o timestamp word and
  the two .cod time words): **CLOSED 34/34 byte-identical** (final sweep,
  PER=1, ct/ck recipe); the sweep before the recipe fix was 30/34 with
  exactly the four `KRONOS2` objects differing.

## What to do next (updated 2026-12)

Done since: /c3 on the OneChipBook, built natively there
(`rt3/board/README.md`, 2026-08-28); Metamath on the board (below); DOOM
(`apps/doom`, ROADMAP direction 6) -- and, as predicted, its problems were the
data model, not the front end (see "After Metamath: the DOOM changes" at the
end).  Open: if cpp fidelity becomes a problem, replace Reiser's cpp with a
token-based one (option B.2 in the plan above).


---

# Metamath on Kronos (2026-08-26) -- the first real ANSI program

`/home/dmitry/dev/metamath-exe/src` (46k lines, C99-flavoured: `//`
comments, `<stdbool.h>`, `inline`, `restrict`, `for (long i = ...)`,
declarations after statements, `__func__`, `snprintf`) now compiles with
`bin/cpp -Iinclude3 | bin/pcc | aopt | asm | clink` -- **16/16 modules,
0 errors, 51 warnings** -- links (490 KB of code in 16 .cod), and RUNS in
the VM: `metamath "read anatomy.mm" "verify proof *" "exit"` reads the
file, parses 8 statements and reports **"All proofs in the database were
verified"**.  (7.5 MB VM; the real set.mm needs the 32 MB board.)

What it took (all in the front end / toolchain, no source edits):

| area | change |
|---|---|
| cpp | `//` comments; **indented directives** (`  #define` -- Reiser only took `#` in column 1); `__func__` (as `"?"`) |
| lexer | `inline`, `restrict` (ignored qualifiers) |
| parser | unary `+`; **declarations after statements** and `for (decl; ...)` (own scope); typedef names inside parameter lists after a qualifier; `x++`/`x--` on doubles (`(x += 1) - 1`) |
| types | **enums are ints**: when the K&R rules reject an operand mix (`array + ENUMCONST`, `cond ? NUL : *p`) the operands are retried as int (byte-identical for everything K&R accepted); the enum-clash warnings are gone |
| tables | `TREESZ` 500 -> 4000 (a 12-term `&&` chain of `strcmp` calls); asm `JUMPLAB`/`DATLAB` 500 -> 4000 (help texts have 1200 string literals per module); **MAXIDENT 15 -> 31** (`interactiveUnify` vs `interactiveUnifyStep` collided at 15 -- the .o name field widened, so the K&R world's `bin/*.knr` tools and `crts/build` stay at 15) |
| statics | block-scope `static` locals of one name in two functions were ONE variable to the assembler (`cmath.c`'s two `p[]` coefficient tables!) -- now decorated `name$N` when they clash |
| symtab | struct member lists held stale indices after `clearst()` rehashed entries -> "illegal member use" warnings and, for non-unique member names, a wrong-slot lookup; lists are re-pointed on every move |
| stdarg | the `v*printf` prototypes said `char *ap`; a `va_list` is `int *` -> the pointer got shifted x4.  Caught by vatest/print2 |
| **module init** | **two-phase initialization**: `T *p = &other_module.member` was a load-order lottery (Metamath's mmdata<->mminou import cycle made it certain to fail).  asm now keeps only the `.alb` allocations in procedure 0, moves the `.inb` initializers into a per-module `_modinit` registered with `_reginit`, and `_main` runs `_runinit()` before `main()` |
| char scalars | `char c; f(&c)`: `c` is a word but the pointer is a byte pointer -- the callee stores byte 0 and the other three stay garbage (`switch (cmdType)` -> Metamath bug 1745).  `&c` of a scalar declared char now emits `(c = c & 255, &c)` (flag SCHARV) |
| clib | `free(NULL)` is a no-op (Metamath's exit path) |

Gate status after all that: `tests/corpus_gate.sh` 85/85 *modulo two
deliberate fixes* (`tests/gate_norm.py` strips the `$N` decorations and
the `&c` masking sequence); anstest/cpptest/vatest/ftest/fpnat ALL PASS.

Open items from the Metamath run (SUPERSEDED by part 2 below: the heap
notes were wrong, the exit fault was pointer punning):
- **Heap**: clib's malloc assumes `sbrk` grows contiguously; the Modula
  bridge's `_sbrk` hands out separate `Heap.ALLOCATE` blocks, so once the
  initial arena (`asm -h <KB>`, default 512) is exhausted, blocks land
  outside `allocs..alloct` (`free` now reports and ignores them instead of
  asserting).  Size the heap generously (`-h 2000` in the VM, `-h 24000`
  on the board) until malloc learns about non-contiguous arenas.
- At `exit`, after a successful verify, clib's free-list walk asserts
  (`q>p&&q<alloct`, clib.c:284): something corrupts a block header
  during the session -- probably a byte/word size assumption in
  Metamath's pool allocator under this data model.  Not yet chased.
- Long command lines confuse the Excelsior shell's line editor: keep
  `metamath "..." "..."` invocations short (or use a command file).

Reproducible recipe: `../../apps/metamath/build_mm.sh` (cross-build all 16
modules, link in dependency order, stage a volume, run
`metamath "read anatomy.mm" "verify proof *" "exit"` in the VM; ~5 s).

**Sources and data (what is not in this repo).**  The Metamath sources are
metamath-exe, https://github.com/metamath/metamath-exe at commit **50179d3**
("Add test cases about minimization (#170)"): `git clone` it and point
`MMSRC=<clone>/src` at it (the scripts' default is the author's
`/home/dmitry/dev/metamath-exe/src`); its `tests/` feed `run_suite.py` and
the `anatomy.mm` run.  The board build is the same script with
`HEAPKB=24000 OUT=$PWD/apps/metamath/build_board (from the repo root) NORUN=1`, deployed with
`tools/uart/pushcod.sh /usr1/mm build_board/*.cod` plus
`crts/build3/{clib,c_run,k_run,env}.cod`.  The set-*.mm databases are set.mm
cut after N statements (not in the repo); `../../apps/metamath/mkslice.sh IN OUT`
drops their `$( Begin/End/Skip $[ file $] $)` marker lines (-> `set-3000f.mm`,
`set-100000f.mm`).  `kmm` in OPTIMIZATION.md is a different program: the K&R
slurp verifier `mmbuild/kmm.c` (built by `tests/build_tests.sh`).
Exit behaviour varies between builds: either the clib assertion above or
two `free: pointer ... outside the arena 68b85..6a183 ignored` lines --
note that with `-h 2000` the reported arena is only ~5600 words, i.e.
malloc's `sbrk` growth is NOT landing in the `-h` arena contiguously
(first lead for the heap work: bridge `_sbrk` vs `heapkb` in the asm
`_main` template).

# Metamath, part 2 (2026-08-26 evening) -- the exit fault, the data model, the test suite

**Result: metamath-exe's own test suite runs in the VM: 30/32 pass**
(`../../apps/metamath/run_suite.py`; the 2 failures, issue129 and underscores,
execute a quoted operating-system command -- `"cat file"` via `system()`,
which the bridge did not implement).  **Since 2026-08-28 that is 32 ok, 0
failed** -- see the `system()` section below.  The proof assistant works
(`prove`, `minimize`, `show new_proof`), big-unifier.mm verifies with
`-h 5900`, and a clean run frees every heap block (0 problems in the
allocator trace).  The earlier "heap corruption at exit" was NOT clib's
malloc and NOT non-contiguous sbrk (`_stargs` allocates one arena, `_sbrk`
carves it contiguously -- the earlier note was wrong).

## Root cause: pointer punning under the byte/word split

Kronos `char*`/`void*` are byte addresses, every other `T*` a word address;
the compiler converts on every cast/assignment/prototyped call.  Two C idioms
defeat that, and both are invisible on ordinary machines:

1. **Lvalue punning** -- Metamath keeps `nmbrString*`/`pntrString*` values in
   `pntrString` (`void*`) arrays and accesses the slots two ways: as values,
   `(nmbrString *)(a[i])` (converted, fine), and as punned lvalues,
   `*(nmbrString **)(&a[i])` (NOT converted): a stored byte address is read
   back as a word address (x4), or a punned write is read back as a value
   (/4).  `cleanWrkProof` freed `mathStringPtrs[step]` through the pun ->
   `poolFree(4*ptr)` -> the "outside the arena" frees at exit.
2. **Variadic arguments** -- `nmbrCat(x, a[i], NULL)`: a `void*` passed
   through `...` reaches `va_arg(ap, nmbrString *)` unconverted (the byte
   address is used as a word pointer -> garbage lengths, `bug(1327)`, the
   `poolMalloc 1887963480` out-of-memory in `minimize`).

Neither the split representation nor its opposite (`void*` as word) can
satisfy both directions; only a uniform pointer representation would make
the pristine sources work.  That is a compiler-model decision (deferred, see
"What next"); the pragmatic fix is a **semantics-preserving source
rewrite**, `../../apps/metamath/kronos_pun.py`, applied by `build_mm.sh` at build
time (PUN=0 compiles the pristine sources):
- `nmbrLet((nmbrString **)(&E), V)` -> `nmbrLetSlot(&(E), V)` (105 sites;
  the helper reads the slot through a value cast, calls nmbrLet on a typed
  temporary, stores it back; same for pntrLet/free_*String);
- `(nmbrString **)(&(*p))` where `p` is declared `nmbrString **` is NOT a
  pun (the cast is a no-op) -> `p` (5 henty* sites; the first rewriter
  version treated them as slots and stored raw word addresses -- caught by
  an instrumented run, see below);
- `unifyH(..., (pntrString **)(&E), ...)` / `purgeStateVector((pntrString
  **)(&E))` -> `FNSlot` wrappers generated from the prototypes;
- every argument of `nmbrCat`/`pntrCat` gets an explicit `(nmbrString *)`
  / `(pntrString *)` cast (79 arguments; a no-op where the type matches).
The script is declaration-aware (it checks the base object's declared
type and lists anything it cannot classify).

## Debugging tools that found it (all kept)

- `crts/clib.c -DMTRACE`: malloc/free/realloc trace on stderr plus a
  heap-walk "W blocks busy" at each entry; `crts/build_ansi.sh` takes
  BUILD=<dir> DEFS=-DMTRACE to build such a clib next to the real one.
- `../../apps/metamath/mtrace_check.py`: replays a VM log (records may be glued
  to stdout text on the same line), reports invalid frees, overlapping
  live blocks and "a busy block turned idle without free()".
- `../../apps/metamath/instrument.py`: adds guest-side catches to a rewritten
  source tree -- sentinel integrity (`g_NmbrNull`/`g_PntrNull`), poolFree of
  static or x4 pointers, word/byte range checks on every pointer entering
  the pool layer, an address map of the statics at startup.
- `vm/int`: `KRONOS_WATCH=<hex word address>` makes the VM report every
  write that changes that word (registers + code bytes around PC).  Static
  addresses drift between runs (OS heap), so guest-side checks were the
  decisive tool; the watch is there for the next deterministic case.
- `build_mm.sh`: HEAPKB (default 6000), NOBUILD, NOAOPT, PUN, CLIBDIR,
  MMCMDS/MMRAW/MMEXTRA.  `run_suite.py [TEST...]` drives the whole
  metamath-exe suite exactly like `tests/run_test.sh` (`metamath X.mm <
  X.cmd` -- the Excelsior shell redirects stdin with `< file`, space
  required).

## Two OS-side findings

- **Directories with more than ~64 entries**: mkvol-built volumes list the
  extra entries but the OS cannot resolve them (`no such entry`); every
  staging script now keeps directories small (one volume per test).
- **The deployed bridge stubbed `unlink`/`rename`** (`bridge/c_run.m`).
  Implemented: `_unlink` -> `BIO.unlink` (errno = BIO.error), `_rename` =
  `BIO.open` + `BIO.link` under the new name + `BIO.close` + unlink old
  (an existing target is replaced).  Rebuilt with the native `mx` in the VM
  against the SYSTEM syms only (`{ SYM='. /sym /usr/sym' mxOUT=*=. } mx
  k_run.d; ... c_run.d; ... k_run.m; ... c_run.m`, four commands, no local
  BIO.d/Heap.d/... compiles -- those mint fresh keys and the loader then
  says `recompile "lowLevel": time conflict with "c_run"`).  Deployed to
  `bridge/bin/`, installed into `crts/build3/` by `build_ansi.sh` (the ANSI world; `tests/ansi/mkvol.py` prefers the bridge
  next to `--clib`, the K&R world keeps `ktool/bin`).  `tests/ansi/fileops.c`
  exercises remove/rename; deleting an OPEN file fails with OS code 143.
- clib: `realloc(NULL, n)` is `malloc(n)` under ANSICLIB.

## `system()` -- an OS command from a C task (2026-08-28)

`bridge/c_run.m`'s `_system` was a stub returning -1; `clib.c`'s `system()`
has always just forwarded to it.  It now runs the command through
**`Execute.run_task(name, null, "", args, TRUE)`** and waits:

- `system(NULL)` -> 1 ("there is a command processor");
- clean exit -> 0; abort/HALT -> `Execute.error` (never 0); could not start
  (no such command) -> -1.
- Execute takes the task name and its arguments separately, so `_system`
  splits on the first blank.  That covers `"cat file"`, which is what C
  programs ask for.  The full command syntax (pipes, `{}` preludes, `&`)
  would mean importing `Shell`, and Shell drags half the OS into the import
  list of *every* C program.

Gate: `tests/ansi/systest.c` (system(NULL), `cat` of a file it wrote, a
missing command) -> `SYSTEST: ALL PASS`.  Rebuild the bridge with the recipe
above (four `mx` calls), then `crts/build_ansi.sh`.

**Cost, and why the Metamath gate's heap moved 6000 -> 5900 KB:** importing
Execute pulls Signals/Tasks/Lexicon/defErrors in behind it, about 50 KB of
extra loaded code.  The VM has only 7.5 MB (`Memory.h` reserves 8 MB upward
for the IGD480 aperture), and the old `HEAPKB=6000` for the 491 KB metamath
sat right at that ceiling: with the new bridge it fails to start with
`HALT(80h) no memory`.  Measured ceiling: 5950 works, 6000 does not.
`build_mm.sh` now defaults to 5900, at which anatomy.mm and big-unifier.mm
both still verify.  On the board (32 MB, `-h 24000`) none of this matters.

## What next

- The pointer-model decision for DOOM-class code: a uniform byte-address
  pointer mode in pcc (every word-pointer dereference shifts) would make
  punning/varargs code work unmodified; cost is a compiler project plus a
  small per-dereference slowdown.  The rewrite approach is enough for
  Metamath.
- Board: /c3 + Metamath + set.mm on the OneChipBook -- DONE, next section.
- (2026-12) DOOM was ported with SOURCE changes instead (apps/doom/README.md,
  "Pointers"); a uniform-pointer mode is still not implemented (ROADMAP
  direction 6, open question 1).

# Metamath on the OneChipBook (2026-08-27)

Deployed over UART (`tools/uart/pushcod.sh`: hex via `rx3`, on-board `unhex`,
checksums) into `/usr1/mm`: the 16 modules built with `HEAPKB=24000` plus the
ANSI runtime (`clib.cod c_run.cod k_run.cod env.cod`).  Verified on the board
(`cd /usr1/mm; metamath "read X.mm" "verify proof *" "exit"`):

| database | statements | $p | verify | notes |
|---|---|---|---|---|
| anatomy.mm, demo0.mm | 8, 19 | 1 | 0 s | |
| big-unifier.mm | 29 | 2 | 23 s | the unifier stress test |
| set-3000 (425 KB) | 973 | 258 | 5.00 s | kmm: 7.2 s |
| **set-100000 (5.2 MB)** | **35308** | **9135** | **1086 s** | ~23 min wall incl. the 5 MB read; kmm: 232 s |

Two things found on the way:
- **clib's malloc grew the arena 512 bytes at a time and walks every block
  before each growth** -> Metamath's parse quadratic in the statements (VM:
  set-3000 2 s, set-10000 19 s; the first set-100000 attempt on the board was
  silent for hours).  Fixed under ANSICLIB with 128 KB growth steps (linear:
  set-10000 13 s total).  Rewinding free()'s roving pointer was not it.
- **The board auto-sleeps after 20 min without a PS/2 key or console output**
  (SUSPEND_TO_RAM.md); UART input neither counts nor wakes it, so a silent
  compute over the serial console is lost.  `sleeptime <sec>` (drivers/onechipbook,
  rebuilt with mx into /usr1/c) raises it -- 36000 s set for this work; it
  resets to 1200 s on power-cycle.
- The set-*.mm slices carry `$( Begin/End/Skip $[ file $] $)` include markers
  that the original Metamath resolves (kmm ignored comments): strip those
  lines first (the user's suggestion) -- `set-3000f.mm`, `set-100000f.mm`
  (`../../apps/metamath/mkslice.sh`).
- A compute-bound C program ignores ^C on the board; only the Modula
  receivers blocked in key.read break.  Metamath's command line takes a
  leading `/` as a switch: quote absolute paths or cd first.

# After Metamath: the DOOM changes (2026-11) and the December world

DOOM (`apps/doom`) drove a second round of front-end and toolchain work; each
is in the commit named, and none changes K&R output (corpus gate 85/85 at
36f12de):

| change | commit |
|---|---|
| `pcc -q`: signed `/` and `%` truncate toward zero through `QUOT 1`/`QUOT 3` instead of the flooring `DIV`/`MOD` (Modula semantics, the 1988 default) | c9d935f |
| `pcc -q`: unsigned comparisons compare unsigned (sign bits flipped, then the signed instruction); a warning at each unsigned `/` `%` (still the signed instruction) | 5391fec, f6c1c70 |
| a string that exactly fills its char array drops the NUL (`char n[8] = "spida1d1"` was error 76); gate `tests/ansi/strmat.c` | 36f12de |
| char-matrix rows initialised by strings that start mid-word (error 222); compound assignment to an enum lvalue (error 94) | 627493f |
| asm and clink learn the opcodes with an operand byte they did not know: QUOT, PCOP, LPA, LPW, SPW, SYS (DOOM's microcode drawers are `asm(" sys 16")`) | 4613738 |
| clink: two libraries in one link no longer crash it (DOOM links `clib.lib` + `kstub/kos.lib`) | dbbc46b |

Gate for `-q`: `tests/ansi/qdiv.c` (built with `-q` by `tests/ansi/build.sh`).

**The bridge was re-keyed to the December world** (7ddbb24, 2026-09-12,
doc/MIGRATION-RUNBOOK.md 1.4): `bridge/bin/{c_run,k_run}.cod`, and with them
everything built against `crts/build3`, load only on the December-2025 image
(`excelsior/xd/xd1.dsk`, the board since 2026-09-12).  `vm/int/tools/vmdrive.py`
boots copies of that image by default.  The rt3 closure (34/34) has not been
re-run since these November changes.
