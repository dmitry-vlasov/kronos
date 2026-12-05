/*
 * cparse.c -- hand-written recursive-descent parser for the Kronos pcc.
 *
 * Replaces the yacc-generated cgram.c (whose cgram.y source is lost).
 * Grammar = the 180 productions listed in cgram.c's yyreds[] (the
 * 4.3BSD/SysV-6.0 pcc grammar as adapted for Kronos); every semantic
 * action is carried over verbatim and fires at the same point relative
 * to the lexer as yacc's LALR(1) driver fired it.  That timing matters:
 * the lexer's typedef/tag/member lookup is steered by `stwart', and both
 * string literals (getstr() reads the body lazily) and asm("...") blocks
 * (printed by the lexer) are consumed from the input when the token
 * AFTER them is scanned.  So this parser keeps ONE token of lookahead
 * (two only after NAME at statement start, and after LP in a term --
 * exactly where yacc also had to look ahead), and never scans past a
 * STRING before acting on it.
 *
 * Written in K&R C so the K&R toolchain can bootstrap it.
 */

# include "mfile1.h"

/* SS. 27.feb.87 the following vars were brought from pcc v6.0 */
int wloop_level = LL_BOT; /* specifies while loop code gen.,test at loop bottom */
int floop_level = LL_BOT; /* specifies for loop code gen.,test at loop bottom */
static int fake = 0;

static char fakename[24]; /* room enough for pattern */

YYSTYPE yylval, yyval;
int varargfn = 0;  /* ansi: the function being defined has a `...' prototype */
int yychar = -1;  /* the current lookahead, for the precedence warnings */
int yynerrs;

/* ---------------------------------------------------------------- */
/* token buffer                                                       */

struct tokbuf {
 int tok;
 YYSTYPE val;
 CONSZ lcon;
 double dc;
 };

static struct tokbuf tb[2];
static int ntb = 0;   /* number of buffered tokens */
static int errskip = 0;  /* tokens to consume before the next syntax error report */

static
lexone( t ) struct tokbuf *t; {
 register c;
 c = yylex();
 if( c < 0 ) c = 0;
 t->tok = c;
 t->val = yylval;
 t->lcon = lastcon;
 t->dc = dcon;
 }

static
peek(){
 if( ntb == 0 ){ lexone( &tb[0] ); ntb = 1; }
 yychar = tb[0].tok;
 return( tb[0].tok );
 }

static
peek2(){
 if( ntb == 0 ) peek();
 if( ntb == 1 ){ lexone( &tb[1] ); ntb = 2; }
 return( tb[1].tok );
 }

/* consume the lookahead; restore the lexer's value globals for it */
static
next(){
 register t;
 if( ntb == 0 ) peek();
 t = tb[0].tok;
 yylval = tb[0].val;
 lastcon = tb[0].lcon;
 dcon = tb[0].dc;
 if( ntb == 2 ) tb[0] = tb[1];
 --ntb;
 if( errskip ) --errskip;
 return( t );
 }

static
synerr(){
 if( errskip == 0 ){
  uerror( 130 );  /* illegal syntax */
  ++yynerrs;
  }
 errskip = 3;
 }

static
expect( t ){
 if( peek() == t ){ next(); return( 1 ); }
 synerr();
 return( 0 );
 }

/* skip to a synchronizing token after a syntax error */
static
skipto( t1, t2 ){
 register c;
 for(;;){
  c = peek();
  if( c == 0 ) return;
  if( c == t1 || c == t2 ) return;
  if( c == STRING ){ tfree( getstr() ); continue; }
  next();
  }
 }

/* ---------------------------------------------------------------- */
/* things that used to live in cgram.y's C section                    */

NODE *
mkty( t, d, s ) unsigned t; {
 return( block( TYPE, NIL, NIL, t, d, s ) );
 }

NODE *
bdty( op, p, v ) NODE *p; {
 register NODE *q;

 q = block( op, p, NIL, INT, 0, INT );

 switch( op ){

 case UNARY MUL:
 case UNARY CALL:
  break;

 case LB:
  q->in.right = bcon(v);
  break;

 case NAME:
  q->tn.rval = v;
  break;

 default:
  cerror( 247 );  /* bad bdty */
  }

 return( q );
 }

dstash( n ){ /* put n into the dimension table */
 if( curdim >= DIMTABSZ-1 ){
  cerror( 248 );  /* dimension table overflow */
  }
 dimtab[ curdim++ ] = n;
 }

savebc() {
 if( psavbc > & asavbc[BCSZ-4 ] ){
  cerror( 249 );  /* whiles, fors, etc. too deeply nested */
  }
 *psavbc++ = brklab;
 *psavbc++ = contlab;
 *psavbc++ = flostat;
 *psavbc++ = swx;
 flostat = 0;
 }

resetbc(mask){

 swx = *--psavbc;
 flostat = *--psavbc | (flostat&mask);
 contlab = *--psavbc;
 brklab = *--psavbc;

 }

addcase(p) NODE *p; { /* add case to switch */

 p = optim( p );  /* change enum to ints */
 if( p->in.op != ICON ){
  uerror( 113 );  /* non-constant case expression */
  return;
  }
 if( swp == swtab ){
  uerror( 114 );  /* case not in switch */
  return;
  }
 if( swp >= &swtab[SWITSZ] ){
  cerror( 250 );  /* switch table overflow */
  }
 swp->sval = p->tn.lval;
 deflab( swp->slab = getlab() );
 ++swp;
 tfree(p);
 }


adddef(){ /* add default case to switch */
 if( swtab[swx].slab >= 0 ){
  uerror( 115 );  /* duplicate default in switch */
  return;
  }
 if( swp == swtab ){
  uerror( 116 );  /* default not inside switch */
  return;
  }
 deflab( swtab[swx].slab = getlab() );
 }


swstart(){
 /* begin a switch block */
 if( swp >= &swtab[SWITSZ] ){
  cerror( 250 );  /* switch table overflow */
  }
 swx = swp - swtab;
 swp->slab = -1;
 ++swp;
 }

swend(){ /* end a switch block */

 register struct sw *swbeg, *p, *q, *r, *r1;
 CONSZ temp;
 int tempi;

 swbeg = &swtab[swx+1];

 /* sort */

 r1 = swbeg;
 r = swp-1;

 while( swbeg < r ){
  /* bubble largest to end */
  for( q=swbeg; q<r; ++q ){
   if( q->sval > (q+1)->sval ){
    /* swap */
    r1 = q+1;
    temp = q->sval;
    q->sval = r1->sval;
    r1->sval = temp;
    tempi = q->slab;
    q->slab = r1->slab;
    r1->slab = tempi;
    }
   }
  r = r1;
  r1 = swbeg;
  }

 /* it is now sorted */

 for( p = swbeg+1; p<swp; ++p ){
  if( p->sval == (p-1)->sval ){
   uerror( 117, tempi=p->sval ); /* duplicate case in switch, %d */
   return;
   }
  }

 genswitch( swbeg-1, swp-swbeg );
 swp = swbeg-1;
 }


ftnend(){ /* end of function */
 if( retlab != NOLAB ){ /* inside a real function */
  efcode();
  }
 checkst(0);
 retstat = 0;
 tcheck();
 curclass = SNULL;
 brklab = contlab = retlab = NOLAB;
 flostat = 0;
 if( nerrors == 0 ){
  if( psavbc != & asavbc[0] )
   cerror( 216 );  /* bcsave error */
  if( paramno != 0 )
   cerror( 217 );  /* parameter reset error */
  if( swx != 0 )
   cerror( 218 );  /* switch error */
  }
 psavbc = &asavbc[0];
 paramno = 0;
 autooff = AUTOINIT;
 regvar = MAXRVAR;
 reached = 1;
 swx = 0;
 swp = swtab;
 }

yyaccpt() {
 ftnend ();
}

/* ---------------------------------------------------------------- */
/* token classes                                                      */

/* can t start `attributes' (a declaration)? */
static
isattr( t ){
 return( t == CLASS || t == TYPE || t == STRUCT || t == ENUM || t == QUAL );
 }

/* can t start `type' (a cast or sizeof type)? */
static
istype( t ){
 return( t == TYPE || t == STRUCT || t == ENUM || t == QUAL );
 }

/* ansi: is the lookahead a typedef name scanned with typedefs off? */
static
istdname(){
 return( peek() == NAME && stab[tb[0].val.intval].sclass == TYPEDEF );
 }

/* ansi: can the lookahead start a parameter declaration? */
static
ispstart(){
 register t;
 t = peek();
 return( istype( t ) || t == CLASS || t == ELLIPSIS || istdname() );
 }

/* ansi: a parsed parameter type list */
struct pdecl {
 NODE *ptype;  /* the specifier node */
 NODE *pdcl;  /* the declarator tree, NIL once consumed */
 NODE *pleaf;  /* its NAME leaf, NIL if abstract */
 int pname;  /* symtab index of the name, -1 if abstract */
 int pclass;  /* storage class given (SNULL or REGISTER) */
 };
struct plist {
 int isproto;  /* 1: parameter type list; 0: K&R name list or () */
 int n;
 int ellipsis;
 struct pdecl p[MAXPARAM];
 };

static NODE *specifiers();
static NODE *pdeclarator();
static parse_params();

/* can t start a declarator? */
static
isdecl( t ){
 return( t == NAME || t == MUL || t == LP );
 }

/* ---------------------------------------------------------------- */
/* expressions                                                        */

static NODE *term();
static NODE *expr();
static NODE *cast_type();
static NODE *null_decl();
static con_e();

/* binary operator precedence; 0 = not a binary operator */
static
binprec( t ){
 switch( t ){
 case CM: return( 1 );
 case ASSIGN: return( 2 );
 case QUEST: return( 3 );
 case OROR: return( 4 );
 case ANDAND: return( 5 );
 case OR: return( 6 );
 case ER: return( 7 );
 case AND: return( 8 );
 case EQUOP: return( 9 );
 case RELOP: return( 10 );
 case SHIFTOP: return( 11 );
 case PLUS:
 case MINUS: return( 12 );
 case MUL:
 case DIVOP: return( 13 );
  }
 return( 0 );
 }

/* can token t be followed by ASSIGN to form an assignment operator? */
static
isasgop( t ){
 return( t==MUL || t==DIVOP || t==PLUS || t==MINUS || t==SHIFTOP
  || t==AND || t==OR || t==ER );
 }

/*
 * e:  the yacc grammar's `e', with precedence climbing.
 * minprec 1 = allow the comma operator (`e'), 2 = `e %prec CM'.
 */
static NODE *
expr( minprec ){
 register NODE *l, *r;
 register t, p, op;
 NODE *m;

 l = term();
 for(;;){
  t = peek();
  p = binprec( t );
  if( p == 0 || p < minprec ) return( l );
  op = tb[0].val.intval;
  next();

  if( t == QUEST ){
   m = expr( 1 );
   expect( COLON );
   r = expr( 3 );
   l = buildtree( QUEST, l, buildtree( COLON, m, r ) );
   continue;
   }
  if( t == ASSIGN ){
   r = expr( 2 );
   l = buildtree( ASSIGN, l, r );
   continue;
   }
  if( t == CM ){
   r = expr( 2 );
   l = buildtree( COMOP, l, r );
   continue;
   }
  if( isasgop( t ) && peek() == ASSIGN ){
   /* e op ASSIGN e :  %prec ASSIGN, right associative */
   next();
   r = expr( 2 );
   l = buildtree( ASG op, l, r );
   continue;
   }
  /* ordinary left associative binary operator */
  r = expr( p+1 );
  /* the precedence-confusion warnings of the original grammar */
  if( hflag ){
   peek();
   switch( t ){
   case RELOP:
   case EQUOP:
   preconf:
    if( yychar==RELOP||yychar==EQUOP||yychar==AND||yychar==OR||yychar==ER )
     werror( 23 );  /* precedence confusion possible: parenthesize! */
    break;
   case PLUS:
   case MINUS:
    if( yychar==SHIFTOP ) werror( 23 );
    break;
   case SHIFTOP:
    if( yychar==PLUS||yychar==MINUS ) werror( 23 );
    break;
   case AND:
   case OR:
   case ER:
    if( yychar==RELOP||yychar==EQUOP ) goto preconf;
    break;
    }
   }
  l = buildtree( op, l, r );
  }
 }

/* function call arguments after the LP: `funct_idn RP' | `funct_idn elist RP' */
static NODE *
callargs( f ) NODE *f; {
 register NODE *a, *r;

 if( peek() == RP ){
  next();
  return( buildtree( UNARY CALL, f, NIL ) );
  }
 a = expr( 2 );
 while( peek() == CM ){
  next();
  r = expr( 2 );
  a = buildtree( CM, a, r );
  }
 expect( RP );
 return( buildtree( CALL, f, a ) );
 }

/* the postfix part of `term': term INCOP | term LB e RB | term LP ... RP | term STROP NAME */
static NODE *
postfix( t ) register NODE *t; {
 register op, n;
 register NODE *e;

 for(;;){
  switch( peek() ){

  case INCOP:
   op = tb[0].val.intval;
   next();
   if( ISFLOAT( t->in.type ) ){
    /* ansi: x++ / x-- on a double -- pass 2 has no float INCR/DECR
       template, so (x += 1) - 1 and (x -= 1) + 1 */
    t = buildtree( op==INCR ? ASG PLUS : ASG MINUS, t, bcon(1) );
    t = buildtree( op==INCR ? MINUS : PLUS, t, bcon(1) );
    }
   else
    t = buildtree( op, t, bcon(1) );
   continue;

  case LB:
   next();
   e = expr( 1 );
   expect( RB );
   t = buildtree( UNARY MUL, buildtree( PLUS, t, e ), NIL );
   continue;

  case LP:
   /* funct_idn: term LP */
   next();
   t = callargs( t );
   continue;

  case STROP:
   op = tb[0].val.intval;
   next();
   if( peek() != NAME ){ synerr(); return( t ); }
   n = tb[0].val.intval;
   next();
   if( op == DOT ){
    if( notlval( t ) )
     uerror( 124 );  /* struct reference must be addressable */
    t = buildtree( UNARY AND, t, NIL );
    }
   idname = n;
   t = buildtree( STREF, t, buildtree( NAME, NIL, NIL ) );
   continue;

  default:
   return( t );
   }
  }
 }

static NODE *
term(){
 register NODE *t;
 register op, n;
 NODE *q;

 switch( peek() ){

 case MUL:
  next();
  t = term();
  return( buildtree( UNARY MUL, t, NIL ) );

 case AND:
  next();
  if( peek() == NAME && (stab[tb[0].val.intval].sflags & SCHARV) ){
   /* ansi: &c of a scalar declared char (a plain identifier, no
      postfix).  The variable is a word (the K&R Kronos model) but the
      pointer is a byte pointer: whoever stores through it writes byte 0
      only, so clean the other three bytes first:  (c = c & 255, &c) */
   register NODE *a;
   n = tb[0].val.intval;
   if( peek2() != LB && peek2() != LP && peek2() != STROP && peek2() != INCOP ){
    next();
    idname = n; a = buildtree( NAME, NIL, NIL );
    idname = n; q = buildtree( NAME, NIL, NIL );
    a = buildtree( ASSIGN, a, buildtree( AND, q, bcon(255) ) );
    idname = n; t = buildtree( NAME, NIL, NIL );
    stab[n].suse = -lineno;
    return( buildtree( COMOP, a, buildtree( UNARY AND, t, NIL ) ) );
    }
   }
  t = term();
  if( ISFTN(t->in.type) || ISARY(t->in.type) ){
   werror( 25 );  /* & before array or funct: ignored */
   return( t );
   }
  return( buildtree( UNARY AND, t, NIL ) );

 case MINUS:
  next();
  t = term();
  return( buildtree( UNARY MINUS, t, NIL ) );

 case PLUS:  /* ansi: unary plus */
  next();
  t = term();
  return( t );

 case UNOP:
  op = tb[0].val.intval;
  next();
  t = term();
  return( buildtree( op, t, NIL ) );

 case INCOP:
  op = tb[0].val.intval;
  next();
  t = term();
  return( buildtree( op==INCR ? ASG PLUS : ASG MINUS, t, bcon(1) ) );

 case SIZEOF:
  next();
  if( peek() == LP && istype( peek2() ) ){
   next();
   t = cast_type();
   expect( RP );
   return( postfix( doszof( t ) ) );
   }
  t = term();
  return( doszof( t ) );

 case LP:
  if( istype( peek2() ) ){
   /* LP cast_type RP term */
   next();
   q = cast_type();
   expect( RP );
   t = term();
   t = buildtree( CAST, q, t );

  /* carefully, now ...
  /* paintdown in buildtree returns the right child, thus
  /* we don't have to FREE nodes and return the right child here--
  /* we know this by the cast being tossed and having an ICON in
  /* hand upon the return from buildtree */

   if( t->in.op != ICON ){
    t->in.left->in.op = FREE;
    t->in.op = FREE;
    t = t->in.right;
    }
   return( t );
   }
  next();
  t = expr( 1 );
  expect( RP );
  return( postfix( t ) );

 case NAME:
  n = tb[0].val.intval;
  next();
  if( peek() == LP ){
   /* funct_idn: NAME LP */
   next();
   if( stab[n].stype == UNDEF ){
    q = block( FREE, NIL, NIL, FTN|INT, 0, INT );
    q->tn.rval = n;
    defid( q, EXTERN );
    }
   idname = n;
   t = buildtree( NAME, NIL, NIL );
   stab[idname].suse = -lineno;
   t = callargs( t );
   return( postfix( t ) );
   }
  idname = n;
  /* recognize identifiers in initializations */
  if( blevel==0 && stab[idname].stype == UNDEF ) {
   werror( 26, stab[idname].sname ); /* undeclared initializer name %s */
   q = block( FREE, NIL, NIL, INT, 0, INT );
   q->tn.rval = idname;
   defid( q, EXTERN );
   }
  t = buildtree( NAME, NIL, NIL );
  stab[n].suse = -lineno;
  return( postfix( t ) );

 case ICON:
  n = tb[0].val.intval;
  next();
  t = bcon( 0 );
  t->tn.lval = lastcon;
  t->tn.rval = NONAME;
  if( n & 2 ) t->fn.csiz = t->in.type = UNSIGNED;  /* ansi: U suffix */
  else if( n ) t->fn.csiz = t->in.type = ctype( LONG );
  return( postfix( t ) );

 case FCON:
  next();
  t = buildtree( FCON, NIL, NIL );
  t->fpn.dval = dcon;
  return( postfix( t ) );

 case STRING:
  next();
  t = getstr();  /* get string contents */
  return( postfix( t ) );

 default:
  synerr();
  if( peek() != 0 && peek() != SM && peek() != RC && peek() != RP ) next();
  return( bcon( 0 ) );
  }
 }

/* con_e: { $$=instruct; stwart=instruct=0; } e  ={ $$ = icons($2); instruct=$1; } */
static
con_e(){
 register saved, v;
 register NODE *e;

 saved = instruct;
 stwart = instruct = 0;
 e = expr( 2 );
 v = icons( e );
 instruct = saved;
 return( v );
 }

/* ---------------------------------------------------------------- */
/* types                                                              */

static NODE *struct_dcl();
static NODE *enum_dcl();

/*
 * specifiers: the yacc grammar's `type' (allowclass == 0) or
 * `attributes' (allowclass == 1), extended for ansi: any number of
 * qualifier words, and class words anywhere in the list.
 *   type: TYPE | TYPE TYPE | TYPE TYPE TYPE | struct_dcl | enum_dcl
 *   attributes: class type | type class | class | type | type class type
 */
static NODE *
specifiers( allowclass ){
 register NODE *t, *t2, *t3, *nd;
 register n, c, sawclass;

 t = t2 = t3 = NIL;
 n = 0;
 sawclass = 0;
 for(;;){
  c = peek();
  if( c == QUAL ){ next(); continue; }
  if( c == CLASS ){
   if( !allowclass ) break;
   curclass = tb[0].val.intval;
   next();
   sawclass = 1;
   continue;
   }
  if( c == TYPE ){
   nd = tb[0].val.nodep;
   next();
   }
  else if( c == NAME && n == 0 && stab[tb[0].val.intval].sclass == TYPEDEF ){
   /* a typedef name scanned with typedefs off (after `(' in a parameter
      list, or after a qualifier there): still a type here */
   register struct symtab *sp = &stab[tb[0].val.intval];
   nd = mkty( sp->stype, sp->dimoff, sp->sizoff );
   next();
   }
  else if( c == STRUCT ) nd = struct_dcl();
  else if( c == ENUM ) nd = enum_dcl();
  else break;
  if( n == 0 ) t = nd;
  else if( n == 1 ) t2 = nd;
  else if( n == 2 ) t3 = nd;
  else {
   synerr();
   nd->in.op = FREE;
   }
  ++n;
  }
 if( allowclass && !sawclass ) curclass = SNULL;
 if( n == 0 ) return( mkty( INT, 0, INT ) );
 if( n >= 2 ){
  t->in.type = types( t->in.type, t2->in.type, n >= 3 ? t3->in.type : UNDEF );
  t2->in.op = FREE;
  if( n >= 3 ) t3->in.op = FREE;
  }
 return( t );
 }

static NODE *
type(){
 if( !istype( peek() ) ){
  synerr();
  return( mkty( INT, 0, INT ) );
  }
 return( specifiers( 0 ) );
 }

static NODE *
attributes(){
 return( specifiers( 1 ) );
 }

static declarator_list();

/* type_declaration: type declarator_list | type */
static
type_declaration(){
 register NODE *t;

 t = type();
 if( isdecl( peek() ) || peek() == COLON ){
  declarator_list( t );
  curclass = SNULL;
  stwart = 0;
  t->in.op = FREE;
  return;
  }
 if( curclass != MOU ){
  curclass = SNULL;
  }
 else {
  sprintf( fakename, "$%dFAKE", fake++ );
  /* No need to hash this, we won't look it up */
  defid( tymerge(t, bdty(NAME,NIL,lookup( fakename, SMOS ))), curclass );
  werror( 19 ); /* struct typed union member must be named */
  }
 stwart = 0;
 t->in.op = FREE;
 }

/* struct_dcl: str_head LC type_dcl_list optsemi RC | STRUCT NAME */
static NODE *
struct_dcl(){
 register soru, n, h;

 soru = tb[0].val.intval;
 next();  /* STRUCT */
 n = -1;
 if( peek() == NAME ){
  n = tb[0].val.intval;
  next();
  if( peek() != LC ) return( rstruct( n, soru ) );
  }
 if( peek() != LC ){
  synerr();
  return( mkty( INT, 0, INT ) );
  }
 /* str_head */
 h = bstruct( n, soru );
 stwart = 0;
 next();  /* LC */
 /* type_dcl_list optsemi */
 for(;;){
  type_declaration();
  if( peek() != SM ) break;
  next();
  if( peek() == RC ) break;
  }
 expect( RC );
 return( dclstruct( h ) );
 }

/* enum_dcl: enum_head LC moe_list optcomma RC | ENUM NAME */
static NODE *
enum_dcl(){
 register n, h, v;
 NODE *r;

 next();  /* ENUM */
 n = -1;
 if( peek() == NAME ){
  n = tb[0].val.intval;
  next();
  if( peek() != LC ){
   r = rstruct( n, 0 );
   stwart = instruct;
   return( r );
   }
  }
 if( peek() != LC ){
  synerr();
  return( mkty( INT, 0, INT ) );
  }
 /* enum_head */
 h = bstruct( n, 0 );
 stwart = SEENAME;
 next();  /* LC */
 /* moe_list optcomma */
 for(;;){
  if( peek() != NAME ){ synerr(); break; }
  n = tb[0].val.intval;
  next();
  if( peek() == ASSIGN ){
   next();
   v = con_e();
   strucoff = v;
   moedef( n );
   }
  else moedef( n );
  if( peek() != CM ) break;
  next();
  if( peek() == RC ) break;
  }
 expect( RC );
 return( dclstruct( h ) );
 }

/* cast_type: type null_decl */
static NODE *
cast_type(){
 register NODE *t, *d, *r;

 t = type();
 d = null_decl();
 r = tymerge( t, d );
 r->in.op = NAME;
 t->in.op = FREE;
 return( r );
 }

/* null_decl: the abstract declarator of a cast */
static NODE *
null_decl(){
 register NODE *d;
 register v;

 if( peek() == MUL ){
  next();
  while( peek() == QUAL ) next();  /* ansi */
  d = null_decl();
  return( bdty( UNARY MUL, d, 0 ) );
  }
 if( peek() == LP ){
  next();
  if( peek() == RP || ispstart() ){
   /* ansi: also `( parameter-type-list )' -- parsed and dropped */
   if( peek() != RP ) parse_params( (struct plist *)0 );
   expect( RP );
   d = bdty( UNARY CALL, bdty(NAME,NIL,-1), 0 );
   }
  else {
   d = null_decl();
   expect( RP );
   if( peek() == LP ){
    next();
    if( peek() != RP ) parse_params( (struct plist *)0 );
    expect( RP );
    d = bdty( UNARY CALL, d, 0 );
    }
   }
  }
 else d = bdty( NAME, NIL, -1 );

 while( peek() == LB ){
  next();
  if( peek() == RB ){
   next();
   d = bdty( LB, d, 0 );
   }
  else {
   v = con_e();
   expect( RB );
   if( (int)v <= 0 )
    werror( 20 ); /* zero or negative subscript */
   d = bdty( LB, d, v );
   }
  }
 return( d );
 }

/* ---------------------------------------------------------------- */
/* declarations                                                       */

/*
 * ansi: free the unconsumed nodes of a parameter list.
 */
static
pfree( pl ) struct plist *pl; {
 register i;
 register struct pdecl *pd;

 if( pl == NIL ) return;
 for( i = 0; i < pl->n; ++i ){
  pd = &pl->p[i];
  if( pd->pdcl != NIL ){
   tymerge( pd->ptype, pd->pdcl );  /* reduces & frees the declarator */
   pd->ptype->in.op = FREE;
   pd->pdcl = NIL;
   }
  }
 pl->n = 0;
 }

/*
 * ansi: stash a prototype in the dimension table:
 *   [nparams] [ellipsis flag] { [type] [dimoff] [sizoff] }...
 * from a parameter list (definition == 0) or from the declared
 * parameters of a function definition (definition == 1).
 */
static
mkproto( pl, definition ) struct plist *pl; {
 register i, pr;
 register struct pdecl *pd;
 register NODE *q;
 register struct symtab *sp;
 int pt[MAXPARAM], pdim[MAXPARAM], psz[MAXPARAM];

 /* reduce every parameter first: tymerge() stashes array dimensions
    into dimtab itself, so the record must be written afterwards */
 for( i = 0; i < pl->n; ++i ){
  pd = &pl->p[i];
  if( definition && pd->pname >= 0 ){
   sp = &stab[pd->pname];
   pt[i] = (int)sp->stype; pdim[i] = sp->dimoff; psz[i] = sp->sizoff;
   }
  else if( pd->pdcl != NIL ){
   q = tymerge( pd->ptype, pd->pdcl );
   fixtype( q, PARAM );  /* char->int, float->double, array->pointer */
   pt[i] = (int)q->in.type; pdim[i] = q->fn.cdim; psz[i] = q->fn.csiz;
   pd->ptype->in.op = FREE;
   pd->pdcl = NIL;
   }
  else {
   pt[i] = INT; pdim[i] = 0; psz[i] = INT;
   }
  }
 pr = curdim;
 dstash( pl->n );
 dstash( pl->ellipsis );
 for( i = 0; i < pl->n; ++i ){
  dstash( pt[i] ); dstash( pdim[i] ); dstash( psz[i] );
  }
 return( pr );
 }

/* ansi: do two prototypes agree? */
static
sameproto( a, b ){
 register i, n;
 TWORD t;

 if( dimtab[a] != dimtab[b] || dimtab[a+1] != dimtab[b+1] ) return( 0 );
 n = dimtab[a];
 for( i = 0; i < n; ++i ){
  t = dimtab[a+2+3*i];
  if( t != (TWORD)dimtab[b+2+3*i] ) return( 0 );
  if( BTYPE(t) == STRTY || BTYPE(t) == UNIONTY || BTYPE(t) == ENUMTY )
   if( dimtab[a+4+3*i] != dimtab[b+4+3*i] ) return( 0 );
  }
 return( 1 );
 }

/* ansi: attach prototype pr to function symbol idn */
static
attachpr( idn, pr ){
 register struct symtab *sp;

 sp = &stab[idn];
 if( !ISFTN( sp->stype ) ) return;
 if( sp->sproto == 0 ) sp->sproto = pr;
 else if( !sameproto( sp->sproto, pr ) )
  uerror( 134, sp->sname );  /* prototype mismatch */
 }

/* ansi: attach the parameter list of a declaration, or drop it */
static
attach( idn, pl ) struct plist *pl; {
 if( pl == NIL ) return;
 if( pl->isproto && idn >= 0 && ISFTN( stab[idn].stype ) )
  attachpr( idn, mkproto( pl, 0 ) );
 pfree( pl );
 }

/*
 * ansi: the specifiers of a parameter declaration.  The first token
 * after `(' was scanned with typedefs off, so a NAME that is a typedef
 * counts as a type here.
 */
static NODE *
pspec(){
 register NODE *t;
 register struct symtab *sp;

 if( istdname() ){
  sp = &stab[tb[0].val.intval];
  t = mkty( sp->stype, sp->dimoff, sp->sizoff );
  next();
  curclass = SNULL;
  while( peek() == QUAL || peek() == CLASS ){
   if( peek() == CLASS ) curclass = tb[0].val.intval;
   next();
   }
  return( t );
  }
 return( specifiers( 1 ) );
 }

/*
 * ansi: parameter-type-list, after the `(' -- up to (not including)
 * the `)'.  Fills pl, or parses and drops everything when pl is NIL.
 */
static
parse_params( pl ) struct plist *pl; {
 register struct pdecl *pd;
 register NODE *t, *d;
 NODE *leaf;
 int savedclass, cls, n;

 savedclass = curclass;
 n = 0;
 if( pl != NIL ){ pl->isproto = 1; pl->n = 0; pl->ellipsis = 0; }

 /* ( void ) */
 if( peek() == TYPE && tb[0].val.nodep->in.type == UNDEF && peek2() == RP ){
  tb[0].val.nodep->in.op = FREE;
  next();
  curclass = savedclass;
  return;
  }

 for(;;){
  if( peek() == ELLIPSIS ){
   next();
   if( pl != NIL ) pl->ellipsis = 1;
   break;
   }
  if( !ispstart() ){
   uerror( 138 );  /* bad parameter declaration */
   skipto( RP, SM );
   break;
   }
  t = pspec();
  cls = curclass;
  leaf = NIL;
  d = pdeclarator( &leaf );
  if( pl != NIL && n < MAXPARAM ){
   pd = &pl->p[n];
   pd->ptype = t;
   pd->pdcl = d;
   pd->pleaf = leaf;
   pd->pname = leaf != NIL ? leaf->tn.rval : -1;
   pd->pclass = cls;
   pl->n = n+1;
   }
  else {
   if( pl != NIL && n == MAXPARAM ) uerror( 139, MAXPARAM );
   tymerge( t, d );
   t->in.op = FREE;
   }
  ++n;
  if( peek() != CM ) break;
  next();
  }
 curclass = savedclass;
 }

/*
 * ansi: a parameter declarator -- a declarator whose NAME may be
 * missing (abstract), with parameter lists allowed after `('.
 * *leafp is set to the NAME node when there is one.
 */
static NODE *
pdeclarator( leafp ) NODE **leafp; {
 register NODE *d;
 register n, v;

 if( peek() == MUL ){
  next();
  while( peek() == QUAL ) next();
  d = pdeclarator( leafp );
  return( bdty( UNARY MUL, d, 0 ) );
  }
 if( peek() == LP ){
  next();
  if( peek() == RP || ispstart() ){
   /* abstract function declarator:  int (int)  */
   d = bdty( NAME, NIL, -1 );
   if( peek() != RP ) parse_params( (struct plist *)0 );
   expect( RP );
   d = bdty( UNARY CALL, d, 0 );
   }
  else {
   d = pdeclarator( leafp );
   expect( RP );
   }
  }
 else if( peek() == NAME ){
  n = tb[0].val.intval;
  next();
  d = bdty( NAME, NIL, n );
  *leafp = d;
  }
 else d = bdty( NAME, NIL, -1 );

 for(;;){
  if( peek() == LP ){
   next();
   if( peek() != RP ) parse_params( (struct plist *)0 );
   expect( RP );
   d = bdty( UNARY CALL, d, 0 );
   }
  else if( peek() == LB ){
   next();
   if( peek() == RB ){
    next();
    d = bdty( LB, d, 0 );
    }
   else {
    v = con_e();
    expect( RB );
    if( (int)v <= 0 )
     werror( 20 ); /* zero or negative subscript */
    d = bdty( LB, d, v );
    }
   }
  else break;
  }
 return( d );
 }

/*
 * declarator: parses an nfdeclarator or an fdeclarator.  *isf is set
 * when it is an fdeclarator, i.e. contains `NAME LP ... RP' (name_lp);
 * the parameter list of that name_lp goes to *pl (ansi prototypes:
 * pl->isproto), or is dropped when pl is NIL.
 */
static NODE *
declarator( isf, pl ) int *isf; struct plist *pl; {
 register NODE *d;
 register n, v;

 if( peek() == MUL ){
  next();
  while( peek() == QUAL ) next();  /* ansi:  * const  */
  d = declarator( isf, pl );
  return( bdty( UNARY MUL, d, 0 ) );
  }
 if( peek() == LP ){
  next();
  d = declarator( isf, pl );
  expect( RP );
  }
 else if( peek() == NAME ){
  n = tb[0].val.intval;
  next();
  if( peek() == LP ){
   /* name_lp: NAME LP */
   next();
   /* turn off typedefs for argument names */
   stwart = SEENAME;
   if( stab[n].sclass == SNULL )
    stab[n].stype = FTN;
   *isf = 1;
   if( pl != NIL ){ pl->isproto = 0; pl->n = 0; pl->ellipsis = 0; }
   if( peek() == NAME && !istdname() ){
    /* name_list */
    for(;;){
     ftnarg( tb[0].val.intval );
     next();
     stwart = SEENAME;
     if( peek() != CM ) break;
     next();
     if( peek() != NAME ){ synerr(); break; }
     }
    if( blevel!=0 )
     uerror( 120 );  /* func declaration in bad context */
    }
   else if( peek() != RP ){
    /* ansi: parameter type list */
    parse_params( pl );
    }
   expect( RP );
   d = bdty( UNARY CALL, bdty(NAME,NIL,n), 0 );
   stwart = 0;
   }
  else {
   d = bdty( NAME, NIL, n );
   *isf = 0;
   }
  }
 else {
  synerr();
  *isf = 0;
  return( NIL );
  }

 /* postfix: LP RP | LB RB | LB con_e RB */
 for(;;){
  if( peek() == LP ){
   next();
   if( peek() != RP ) parse_params( (struct plist *)0 );  /* ansi */
   expect( RP );
   d = bdty( UNARY CALL, d, 0 );
   }
  else if( peek() == LB ){
   next();
   if( peek() == RB ){
    next();
    d = bdty( LB, d, 0 );
    }
   else {
    v = con_e();
    expect( RB );
    if( (int)v <= 0 )
     werror( 20 ); /* zero or negative subscript */
    d = bdty( LB, d, v );
    }
   }
  else break;
  }
 return( d );
 }

/*
 * declarator_list ( always preceded by attributes t ):
 *   declarator | declarator_list CM | declarator_list CM declarator
 * declarator: fdeclarator | nfdeclarator | nfdeclarator COLON con_e | COLON con_e
 */
static
declarator_list( t ) NODE *t; {
 register NODE *d;
 register v;
 int isf;
 struct plist pl;

 pl.n = 0; pl.isproto = 0; pl.ellipsis = 0;
 for(;;){
  if( peek() == COLON ){
   next();
   v = con_e();
   if( !(instruct&INSTRUCT) )
    uerror( 118 );  /* field outside of structure */
   falloc( stab, v, -1, t );  /* alignment or hole */
   d = NIL;
   }
  else {
   d = declarator( &isf, &pl );
   if( d != NIL && !isf && peek() == COLON ){
    next();
    v = con_e();
    if( !(instruct&INSTRUCT) )
     uerror( 118 );  /* field outside of structure */
    if( v<0 || v >= FIELD ){
     uerror( 119 );  /* illegal field size */
     v = 1;
     }
    defid( tymerge(t,d), FIELD|v );
    d = NIL;
    }
   }
  if( d != NIL ){
   d = tymerge(t,d);
   defid( d, curclass);
   attach( d != NIL ? d->tn.rval : -1, &pl );
   }
  else pfree( &pl );
  stwart = instruct;
  if( peek() != CM ) break;
  next();
  if( !isdecl( peek() ) && peek() != COLON ) break;
  }
 }

/*
 * init_declarator ( always preceded by attributes t ):
 *   nfdeclarator | fdeclarator | xnfdeclarator ASSIGN e
 *   | xnfdeclarator ASSIGN LC init_list optcomma RC
 */
static init_list();

static
init_declarator( t, d, isf, pl ) NODE *t, *d; struct plist *pl; {
 register NODE *e;
 register idx;

 if( d == NIL ){ pfree( pl ); return; }
 if( isf ){
  d = tymerge(t,d);
  defid( d, uclass(curclass) );
  attach( d->tn.rval, pl );
  return;
  }
 pfree( pl );
 if( peek() != ASSIGN ){
  nidcl( tymerge(t,d) );
  return;
  }
 /* xnfdeclarator */
 defid( d = tymerge(t,d), curclass);
 idx = d->tn.rval;
 next();  /* ASSIGN */
 if( peek() != LC && (stab[idx].sclass == AUTO || stab[idx].sclass == REGISTER)
   && (stab[idx].stype == STRTY || stab[idx].stype == UNIONTY) ){
  /* ansi: automatic structure initialized from an expression */
  e = expr( 2 );
  autoasg( idx, e );
  return;
  }
 beginit(idx);
 if( peek() == LC ){
  next();
  init_list();
  expect( RC );
  endinit();
  }
 else {
  e = expr( 2 );
  doinit( e );
  endinit();
  }
 }

/* initializer: e | ibrace init_list optcomma RC */
static
initializer(){
 register NODE *e;

 if( peek() == LC ){
  next();
  ilbrace();
  init_list();
  expect( RC );
  irbrace();
  return;
  }
 e = expr( 2 );
 doinit( e );
 }

/* init_list optcomma */
static
init_list(){
 for(;;){
  initializer();
  if( peek() != CM ) break;
  next();
  if( peek() == RC ) break;
  }
 }

/* init_dcl_list ( preceded by attributes t ) */
static
init_dcl_list( t ) NODE *t; {
 register NODE *d;
 int isf;
 struct plist pl;

 for(;;){
  pl.n = 0; pl.isproto = 0; pl.ellipsis = 0;
  d = declarator( &isf, &pl );
  init_declarator( t, d, isf, &pl );
  if( peek() != CM ) break;
  next();
  if( !isdecl( peek() ) ) break;
  }
 }

/* declaration (of function arguments): attributes declarator_list SM | attributes SM */
static
declaration(){
 register NODE *t;

 t = attributes();
 if( peek() != SM ) declarator_list( t );
 if( !expect( SM ) ) skipto( SM, LC );
 curclass = SNULL;
 t->in.op = FREE;
 }

/* ---------------------------------------------------------------- */
/* statements                                                         */

static statement();

/* begin: open a block scope */
static
blockbegin(){
 if( blevel == 1 ) dclargs();
 ++blevel;
 if( psavbc > &asavbc[BCSZ-2] )
  cerror( 252 );  /* "nesting too deep" */
 *psavbc++ = regvar;
 *psavbc++ = autooff;
 }

/* the actions at the RC of a compound statement */
static
blockend(){
 --blevel;
 if( blevel == 1 ) blevel = 0;
 clearst( blevel );
 checkst( blevel );
 autooff = *--psavbc;
 regvar = *--psavbc;
 }

/* a declaration inside a block: attributes [init_dcl_list] SM */
static
blockdecl(){
 register NODE *t;

 t = attributes();
 if( peek() != SM ) init_dcl_list( t );
 if( !expect( SM ) ) skipto( SM, RC );
 t->in.op = FREE;
 }

/* compoundstmt: begin dcl_stat_list stmt_list RC */
static
compoundstmt(){
 expect( LC );
 blockbegin();

 /* dcl_stat_list */
 while( isattr( peek() ) ) blockdecl();

 /* stmt_list */
 bccode();
 while( peek() != RC && peek() != 0 ) statement();
 expect( RC );
 blockend();
 }

/* .e : e | empty */
static NODE *
opt_e(){
 if( peek() == SM || peek() == RP ) return( (NODE *)0 );
 return( expr( 1 ) );
 }

static statement2();
static forstmt();

static
statement(){
 register NODE *e, *e2, *e3;
 register l1, l2, n;
 NODE *q, *temp;

 switch( peek() ){

 case LC:
  compoundstmt();
  return;

 case TYPE:
 case CLASS:
 case STRUCT:
 case ENUM:
 case QUAL:
  /* c99: a declaration after statements (same block scope) */
  blockdecl();
  return;

 case IF:
  next();
  expect( LP );
  e = expr( 1 );
  expect( RP );
  /* ifprefix */
  ecomp( buildtree( CBRANCH, e, bcon( l1=getlab()) ) ) ;
  reached = 1;
  statement();
  if( peek() == ELSE ){
   next();
   /* ifelprefix */
   if( reached ) branch( l2 = getlab() );
   else l2 = NOLAB;
   deflab( l1 );
   reached = 1;
   statement();
   if( l2 != NOLAB ){
    deflab( l2 );
    reached = 1;
    }
   }
  else {
   deflab( l1 );
   reached = 1;
   }
  return;

 case WHILE:
  next();
  expect( LP );
  e = expr( 1 );
  expect( RP );
  savebc();
  if (!reached)
   werror( 22 );  /* "loop not entered at top" */
  reached = 1;
  brklab = getlab();
  contlab = getlab();
  l1 = NOLAB;
  if( wloop_level == LL_BOT ){
   if (e->in.op==ICON && e->tn.lval != 0)
   {
    flostat = FLOOP;
    tfree(e);
    deflab(contlab);
   }
   else
   {
    branch(contlab);
    deflab(l1 = getlab());
   }
  }
  else
   cerror( 296 ); /* bad for loop code gen value */
  statement();
  if( wloop_level == LL_BOT ){ /* test at loop bottom */
   if (flostat & FLOOP)
    branch(contlab);
   else
   {
    reached = 1;
    deflab(contlab);
    ecomp(buildtree(CBRANCH,
     buildtree(NOT, e, NIL),
     bcon(l1)));
   }
  }
  else
   cerror( 296 ); /* bad while loop code gen value */
  reached= ((flostat & FBRK) || !(flostat & FLOOP)) ? 1:0;
  deflab(brklab);
  resetbc(0);
  return;

 case DO:
  next();
  /* doprefix */
  savebc();
  if( !reached )
   werror( 22 );  /* loop not entered at top */
  brklab = getlab();
  contlab = getlab();
  deflab( l1 = getlab() );
  reached = 1;
  statement();
  expect( WHILE );
  expect( LP );
  e = expr( 1 );
  expect( RP );
  expect( SM );
  deflab( contlab );
  if( flostat & FCONT ) reached = 1;
  ecomp( buildtree( CBRANCH, buildtree( NOT, e, NIL ), bcon( l1 ) ) );
  deflab( brklab );
  reached = 1;
  resetbc(0);
  return;

 case FOR:
  next();
  expect( LP );
  if( isattr( peek() ) ){
   /* c99: for ( declaration ; ... )  -- the loop gets its own scope */
   blockbegin();
   blockdecl();
   forstmt( (NODE *)0 );
   blockend();
   return;
   }
  e = opt_e();
  expect( SM );
  forstmt( e );
  return;

 default:
  statement2();
  return;
  }
 }

/* the rest of a for statement after the first clause (e) and its SM */
static
forstmt( e ) NODE *e; {
 register NODE *e2, *e3;
 register l1, l2;
 {
  e2 = opt_e();
  expect( SM );
  /* the mid-rule action: runs before the third expression is scanned */
  if (e)
   ecomp(e);
  else if (!reached)
   werror( 22 ); /* loop not entered at top*/
  savebc();
  contlab = getlab();
  brklab = getlab();
  reached = 1;
  l1 = NOLAB;  /* the test label */
  if ( floop_level == LL_BOT ){ /* test at loop bottom */
   if (!e2)
    flostat |= FLOOP;
   else if (e2->in.op == ICON && e2->tn.lval != 0)
   {
    flostat |= FLOOP;
    tfree(e2);
    e2 = (NODE *)0;
   }
   else
    branch(l1 = getlab());
   deflab(l2 = getlab());
  }
  else
   cerror( 296 ); /* "bad for loop code gen. value" */
  e3 = opt_e();
  expect( RP );
  statement();
  if (flostat & FCONT)
  {
   deflab(contlab);
   reached = 1;
  }
  if (e3)
   ecomp(e3);
  if(floop_level == LL_BOT){ /* test at loop bottom */
   if (e2)
    deflab(l1);
   /*FALLTHROUGH*/
  /* case LL_DUP: /* dup. test at top & bottom */
   if (e2)
   {
    ecomp(buildtree(CBRANCH,
     buildtree(NOT, e2, NIL),
     bcon(l2)));
   }
   else
    branch(l2);
  }
  else
   cerror( 296 ); /* bad for loop code gen. value*/

  deflab(brklab);
  reached =((flostat & FBRK) || !(flostat & FLOOP))? 1:0;
  resetbc(0);
  return;
  }
 }

/* the statement cases after `for' (split for the forstmt helper) */
static
statement2(){
 register NODE *e, *e2, *e3;
 register l1, l2, n;
 NODE *q, *temp;

 switch( peek() ){

 case SWITCH:
  next();
  expect( LP );
  e = expr( 1 );
  expect( RP );
  /* switchpart */
  savebc();
  brklab = getlab();
  ecomp( buildtree( FORCE, e, NIL ) );
  branch( l1 = getlab() );
  swstart();
  reached = 0;
  statement();
  if( reached ) branch( brklab );
  deflab( l1 );
  swend();
  deflab(brklab);
  if( (flostat&FBRK) || !(flostat&FDEF) ) reached = 1;
  resetbc(FCONT);
  return;

 case BREAK:
  next();
  expect( SM );
  if( brklab == NOLAB )
   uerror( 121 );  /* illegal break */
  else if(reached) branch( brklab );
  flostat |= FBRK;
  if( brkflag ) goto rch;
  reached = 0;
  return;

 case CONTINUE:
  next();
  expect( SM );
  if( contlab == NOLAB )
   uerror( 122 );  /* illegal continue */
  else branch( contlab );
  flostat |= FCONT;
  goto rch;

 case RETURN:
  next();
  if( peek() == SM ){
   next();
   retstat |= NRETVAL;
/* MK 08.sep.86 function must sometimes return a value */
   if (BTYPE(stab[curftn].stype) != UNDEF)
/* tbl */            printf( "\tli\t0\n" );
   branch( retlab );
  rch:
   if( !reached )
    werror( 18 );  /* statement not reached */
   reached = 0;
   return;
   }
  e = expr( 1 );
  expect( SM );
  idname = curftn;
  temp = buildtree( NAME, NIL, NIL );
  if(temp->in.type == TVOID)
   uerror( 123, stab[idname].sname); /* void func %s cannot return value */
  temp->in.type = DECREF( temp->in.type );
  temp = buildtree( RETURN, temp, e );
  /* now, we have the type of the RHS correct */
  temp->in.left->in.op = FREE;
  temp->in.op = FREE;
  ecomp( buildtree( FORCE, temp->in.right, NIL ) );
  retstat |= RETVAL;
  branch( retlab );
  reached = 0;
  return;

 case GOTO:
  next();
  if( peek() != NAME ){ synerr(); skipto( SM, RC ); return; }
  n = tb[0].val.intval;
  next();
  expect( SM );
  q = block( FREE, NIL, NIL, INT|ARY, 0, INT );
  q->tn.rval = idname = n;
  defid( q, ULABEL );
  stab[idname].suse = -lineno;
  branch( stab[idname].offset );
  goto rch;

 case SM:
  next();
  return;

 case CASE:
  next();
  e = expr( 1 );
  expect( COLON );
  addcase( e );
  reached = 1;
  statement();
  return;

 case DEFAULT:
  next();
  expect( COLON );
  reached = 1;
  adddef();
  flostat |= FDEF;
  statement();
  return;

 case NAME:
  if( peek2() == COLON ){
   n = tb[0].val.intval;
   next();
   next();
   q = block( FREE, NIL, NIL, INT|ARY, 0, LABEL );
   q->tn.rval = n;
   defid( q, LABEL );
   reached = 1;
   statement();
   return;
   }
  /* fall through: expression statement */

 default:
  if( peek() == RC || peek() == 0 ){ synerr(); return; }
  e = expr( 1 );
  if( !expect( SM ) ) skipto( SM, RC );
  else { ecomp( e ); return; }
  tfree( e );
  if( peek() == SM ) next();
  return;
  }
 }

/* ---------------------------------------------------------------- */
/* external definitions                                               */

/* data_def: oattributes SM | oattributes init_dcl_list SM | oattributes fdeclarator function_body */
static
data_def(){
 register NODE *t, *d;
 register i, fn;
 int isf;
 struct plist pl;
 struct pdecl *pd;
 NODE *q;

 if( isattr( peek() ) ) t = attributes();
 else {
  /* oattributes: empty */
  t = mkty(INT,0,INT);
  curclass = SNULL;
  }

 if( peek() == SM ){
  next();
  t->in.op = FREE;
  return;
  }

 if( !isdecl( peek() ) ){
  synerr();
  t->in.op = FREE;
  skipto( SM, RC );
  if( peek() != 0 ) next();
  return;
  }

 pl.n = 0; pl.isproto = 0; pl.ellipsis = 0;
 d = declarator( &isf, &pl );
 if( d != NIL && isf && peek() != SM && peek() != CM ){
  /* function definition */
  if( pl.isproto ){
   /* ansi: the parameters of a prototyped definition */
   for( i = 0; i < pl.n; ++i ){
    pd = &pl.p[i];
    if( pd->pname < 0 ) uerror( 135 );  /* parameter name omitted */
    else {
     pd->pname = ftnarg( pd->pname );
     pd->pleaf->tn.rval = pd->pname;
     }
    }
   }
  d = tymerge(t,d);
  defid( d, curclass==STATIC?STATIC:EXTDEF );
  fn = d->tn.rval;
  /* arg_dcl_list */
  blevel = 1;
  if( pl.isproto ){
   for( i = 0; i < pl.n; ++i ){
    pd = &pl.p[i];
    if( pd->pname < 0 ) continue;
    curclass = pd->pclass;
    q = tymerge( pd->ptype, pd->pdcl );
    defid( q, pd->pclass );
    pd->ptype->in.op = FREE;
    pd->pdcl = NIL;
    }
   curclass = SNULL;
   varargfn = pl.ellipsis;
   attachpr( fn, mkproto( &pl, 1 ) );
   pfree( &pl );
   }
  else {
   while( isattr( peek() ) ) declaration();
   if( stab[fn].sproto && dimtab[stab[fn].sproto] != paramno )
    uerror( 134, stab[fn].sname );  /* prototype mismatch */
   }
  if( peek() != LC ){
   synerr();
   skipto( LC, SM );
   }
  /* function_body: compoundstmt */
  if( peek() == LC ) compoundstmt();
  if( blevel )
   cerror( 251 );  /* function level error */
  if( reached ) retstat |= NRETVAL;
  t->in.op = FREE;
  ftnend();
  varargfn = 0;
  return;
  }

 /* init_dcl_list SM */
 init_declarator( t, d, isf, &pl );
 while( peek() == CM ){
  next();
  if( !isdecl( peek() ) ) break;
  pl.n = 0; pl.isproto = 0; pl.ellipsis = 0;
  d = declarator( &isf, &pl );
  init_declarator( t, d, isf, &pl );
  }
 if( !expect( SM ) ){
  skipto( SM, RC );
  if( peek() != 0 ) next();
  }
 t->in.op = FREE;
 }

yyparse(){
 yynerrs = 0;
 ntb = 0;
 errskip = 0;
 ftnend();   /* ext_def_list: empty */
 while( peek() != 0 ){
  data_def();
  /* external_def */
  curclass = SNULL;
  blevel = 0;
  }
 return( yynerrs ? 1 : 0 );
 }
