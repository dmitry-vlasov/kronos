MODULE bmgtest; (* 2026-11-24: the SOFTWARE BMG (module BMGS here) against the original
                   BMG, whose inner loops are the Kronos 2.6 graphics microcode -- run
                   in the VM, which has that microcode. The same operations go into two
                   4-plane bitmaps, then the planes are compared word for word. *)

IMPORT  SYSTEM;
IMPORT  defBMG;
IMPORT  BMG;                    (* the original *)
IMPORT  BMGS;                   (* the software one, the same interface *)
IMPORT  fnt: Fonts;
IMPORT  tty: Terminal;

CONST W = 480;  H = 96;  WPL = 16;  PW = WPL*H;             (* words per plane *)

TYPE  PLANE = ARRAY [0..PW-1] OF SYSTEM.WORD;

VAR pa, pb: ARRAY [0..3] OF PLANE;
    da, db: defBMG.BMD;
    a, b  : defBMG.BITMAP;
    tool  : BMG.TOOL;
    blk   : BMG.BLOCK;
    r1, r2: SYSTEM.WORD;
    f     : fnt.FONT;
    fails, tests, info: INTEGER;

PROCEDURE setup(VAR d: defBMG.BMD; VAR p: ARRAY OF PLANE; VAR bm: defBMG.BITMAP);
  VAR i: INTEGER;
BEGIN
  d.W:=W; d.H:=H; d.WPL:=WPL; d.BASE:=NIL; d.PATTERN:={0..31}; d.mask:={0..3};
  FOR i:=0 TO 7 DO
    IF i<4 THEN d.layers[i]:=SYSTEM.ADR(p[i]) ELSE d.layers[i]:=NIL END
  END;
  bm:=SYSTEM.ADR(d)
END setup;

PROCEDURE differ(VAR n,first: INTEGER);
  VAR l,i: INTEGER;
BEGIN
  n:=0; first:=-1;
  FOR l:=0 TO 3 DO
    FOR i:=0 TO PW-1 DO
      IF INTEGER(pa[l][i])#INTEGER(pb[l][i]) THEN
        INC(n); IF first<0 THEN first:=l*10000h+i END
      END
    END
  END
END differ;

PROCEDURE check(what: ARRAY OF CHAR);
  VAR n,first,l,row,i: INTEGER;
BEGIN
  differ(n,first);
  INC(tests);
  IF n=0 THEN tty.print('ok    %s\n', what)
  ELSE
    INC(fails);
    l:=first DIV 10000h;  row:=(first MOD 10000h) DIV WPL;
    tty.print('DIFF  %s: %d words differ, first at layer %d row %d (y=%d):\n', what, n, l, row, H-1-row);
    tty.print('      BMG  ');  FOR i:=0 TO WPL-1 DO tty.print('%$8h ', pa[l][row*WPL+i]) END;  tty.print('\n');
    tty.print('      BMGS ');  FOR i:=0 TO WPL-1 DO tty.print('%$8h ', pb[l][row*WPL+i]) END;  tty.print('\n')
  END;
  (* resync so one difference does not shadow the next test *)
  BMG.erase(a); BMGS.erase(b)
END check;

PROCEDURE note(what: ARRAY OF CHAR);          (* expected to differ: the VM lacks the feature *)
  VAR n,first: INTEGER;
BEGIN
  differ(n,first); INC(info);
  tty.print('info  %s: %d words differ (expected: the VM has no %s)\n', what, n, what);
  BMG.erase(a); BMGS.erase(b)
END note;

PROCEDURE tl(m: INTEGER; c: BITSET);           (* tool mode and colour *)
BEGIN tool.mode:=m; tool.color:=c END tl;

PROCEDURE both_rect(x0,y0,x1,y1: INTEGER);
BEGIN BMG.rect(a,tool,x0,y0,x1,y1); BMGS.rect(b,tool,x0,y0,x1,y1) END both_rect;

PROCEDURE both_line(x0,y0,x1,y1: INTEGER);
BEGIN BMG.line(a,tool,x0,y0,x1,y1); BMGS.line(b,tool,x0,y0,x1,y1) END both_line;

PROCEDURE both_dot(x,y: INTEGER);
BEGIN BMG.dot(a,tool,x,y); BMGS.dot(b,tool,x,y) END both_dot;

PROCEDURE lines(what: ARRAY OF CHAR);          (* a star of lines in all directions, some clipped *)
  VAR i: INTEGER; s: ARRAY [0..63] OF CHAR;
  PROCEDURE sub(part: ARRAY OF CHAR);
    VAR i,j: INTEGER;
  BEGIN
    i:=0; WHILE (i<=HIGH(what)) & (what[i]#0c) & (i<40) DO s[i]:=what[i]; INC(i) END;
    s[i]:=' '; INC(i); j:=0;
    WHILE (j<=HIGH(part)) & (part[j]#0c) & (i<63) DO s[i]:=part[j]; INC(i); INC(j) END;
    s[i]:=0c;
    check(s)
  END sub;
BEGIN
  both_line(0,0,479,0);  both_line(0,95,479,95);  both_line(0,0,0,95);  both_line(479,0,479,95);
  both_line(5,90,470,90);  both_line(33,3,64,3);  both_line(31,50,31,70);  both_line(10,10,10,10);
  sub("h/v lines");
  FOR i:=0 TO 11 DO
    both_line(240,48, 240+(i-6)*30, 48+(i MOD 5-2)*20);
    both_line(240+(i-6)*30, 48+(i MOD 5-2)*20, 240,48)
  END;
  sub("diagonals inside");
  FOR i:=0 TO 11 DO
    both_line(240,48, 240+(i-6)*60, 48+(i MOD 5-2)*40);
    both_line(240+(i-6)*60, 48+(i MOD 5-2)*40, 240,48)
  END;
  both_line(-50,-20,600,150);  both_line(600,150,-50,-20);
  both_line(-50,120,600,-30);
  sub("diagonals clipped")
END lines;

PROCEDURE shapes(what: ARRAY OF CHAR);
  VAR s: ARRAY [0..63] OF CHAR;
  PROCEDURE sub(part: ARRAY OF CHAR);
    VAR i,j: INTEGER;
  BEGIN
    i:=0; WHILE (i<=HIGH(what)) & (what[i]#0c) & (i<40) DO s[i]:=what[i]; INC(i) END;
    s[i]:=' '; INC(i); j:=0;
    WHILE (j<=HIGH(part)) & (part[j]#0c) & (i<63) DO s[i]:=part[j]; INC(i); INC(j) END;
    s[i]:=0c;
    check(s)
  END sub;
BEGIN
  BMG.circle(a,tool,100,48,30);   BMGS.circle(b,tool,100,48,30);  sub("circle inside");
  BMG.circle(a,tool,10,10,25);    BMGS.circle(b,tool,10,10,25);   sub("circle crossing the edge");
  BMG.circle(a,tool,200,48,0);    BMGS.circle(b,tool,200,48,0);   sub("circle r=0");
  BMG.circlef(a,tool,300,48,28);  BMGS.circlef(b,tool,300,48,28); sub("circlef inside");
  BMG.circlef(a,tool,470,90,20);  BMGS.circlef(b,tool,470,90,20); sub("circlef crossing");
  BMG.ring(a,tool,400,48,12,30);  BMGS.ring(b,tool,400,48,12,30); sub("ring");
  BMG.ellipse0(a,tool,150,48,70,30);  BMGS.ellipse0(b,tool,150,48,70,30);   sub("ellipse0");
  BMG.ellipse0f(a,tool,350,60,40,20); BMGS.ellipse0f(b,tool,350,60,40,20);  sub("ellipse0f");
  BMG.trif(a,tool,20,20,120,90,200,30);   BMGS.trif(b,tool,20,20,120,90,200,30);   sub("trif inside");
  BMG.trif(a,tool,300,10,260,80,340,60);  BMGS.trif(b,tool,300,10,260,80,340,60);  sub("trif inside 2");
  BMG.trif(a,tool,-20,50,100,-10,60,120); BMGS.trif(b,tool,-20,50,100,-10,60,120); sub("trif crossing");
  BMG.polyline0(a,tool,10,10,50,80,90,10,130,80,170,10);
  BMGS.polyline0(b,tool,10,10,50,80,90,10,130,80,170,10);              sub("polyline");
  BMG.frame(a,tool,5,5,474,90);  BMGS.frame(b,tool,5,5,474,90);      sub("frame");
  BMG.arc3(a,tool,10,60,60,95,120,60);  BMGS.arc3(b,tool,10,60,60,95,120,60);  sub("arc3 crossing the edge")
END shapes;

PROCEDURE picture;                              (* something to copy and scroll *)
BEGIN
  tl(BMG.rep,{0..3}); both_rect(10,10,100,50);  tl(BMG.rep,{1,3}); both_rect(60,30,140,70);
  tl(BMG.rep,{0..3}); both_line(0,0,479,95); both_line(0,95,479,0)
END picture;

PROCEDURE blocks(what: ARRAY OF CHAR);
  VAR s: ARRAY [0..63] OF CHAR;
  PROCEDURE sub(part: ARRAY OF CHAR);
    VAR i,j: INTEGER;
  BEGIN
    i:=0; WHILE (i<=HIGH(what)) & (what[i]#0c) & (i<40) DO s[i]:=what[i]; INC(i) END;
    s[i]:=' '; INC(i); j:=0;
    WHILE (j<=HIGH(part)) & (part[j]#0c) & (i<63) DO s[i]:=part[j]; INC(i); INC(j) END;
    s[i]:=0c;
    check(s)
  END sub;
BEGIN
  picture; blk.x:=20; blk.y:=20; blk.w:=70; blk.h:=40;
  BMG.bblt(a,tool,200,30,a,tool,blk);  BMGS.bblt(b,tool,200,30,b,tool,blk);  sub("bblt rep apart");
  picture; BMG.bblt(a,tool,23,25,a,tool,blk);   BMGS.bblt(b,tool,23,25,b,tool,blk);  sub("bblt rep overlapping +");
  picture; blk.x:=20; blk.y:=20; blk.w:=90; blk.h:=50;
  BMG.bblt(a,tool,17,17,a,tool,blk);  BMGS.bblt(b,tool,17,17,b,tool,blk);  sub("bblt rep overlapping -");
  picture; tl(BMG.xor,{0..3});
  BMG.bblt(a,tool,300,10,a,tool,blk);  BMGS.bblt(b,tool,300,10,b,tool,blk);  sub("bblt xor");
  picture; tl(BMG.or,{0,2});
  BMG.bblt(a,tool,330,20,a,tool,blk);  BMGS.bblt(b,tool,330,20,b,tool,blk);  sub("bblt or");
  picture; tl(BMG.bic,{0..3});
  BMG.bblt(a,tool,360,30,a,tool,blk);  BMGS.bblt(b,tool,360,30,b,tool,blk);  sub("bblt bic");
  picture; tl(BMG.rep,{0..3});
  BMG.scroll(a,tool,5,3);    BMGS.scroll(b,tool,5,3);    sub("scroll +5+3");
  picture; BMG.scroll(a,tool,-7,-2);  BMGS.scroll(b,tool,-7,-2);  sub("scroll -7-2");
  blk.x:=30; blk.y:=10; blk.w:=400; blk.h:=70;
  BMG.grid(a,tool,blk,7,5);  BMGS.grid(b,tool,blk,7,5);  sub("grid rep");
  tl(BMG.xor,{0,1}); BMG.grid(a,tool,blk,7,5);  BMGS.grid(b,tool,blk,7,5);  sub("grid xor");
  tl(BMG.xor,{0,1});
  BMG.fill(a,tool,blk,8,0AAh,055h);  BMGS.fill(b,tool,blk,8,0AAh,055h);  sub("fill xor 8-wide");
  tl(BMG.rep,{2});
  BMG.fill(a,tool,blk,13,1F0Fh,00F1h,0707h);  BMGS.fill(b,tool,blk,13,1F0Fh,00F1h,0707h);  sub("fill rep 13-wide");
  tl(BMG.rep,{0..3});
  BMG.fill(a,tool,blk,32,0F0F0F0Fh,33333333h);  BMGS.fill(b,tool,blk,32,0F0F0F0Fh,33333333h);  sub("fill rep 32-wide")
END blocks;

PROCEDURE text(what: ARRAY OF CHAR; f: fnt.FONT);
  VAR s: ARRAY [0..63] OF CHAR;
  PROCEDURE sub(part: ARRAY OF CHAR);
    VAR i,j: INTEGER;
  BEGIN
    i:=0; WHILE (i<=HIGH(what)) & (what[i]#0c) & (i<40) DO s[i]:=what[i]; INC(i) END;
    s[i]:=' '; INC(i); j:=0;
    WHILE (j<=HIGH(part)) & (part[j]#0c) & (i<63) DO s[i]:=part[j]; INC(i); INC(j) END;
    s[i]:=0c;
    check(s)
  END sub;
BEGIN
  tl(BMG.rep,{0..3}); tool.back:={};
  BMG.write(a,tool,20,70,f,"Kronos Excelsior 2026",0,21);  BMGS.write(b,tool,20,70,f,"Kronos Excelsior 2026",0,21);
  sub("rep, no back");
  tool.back:={1};
  BMG.write(a,tool,23,40,f,"IGD480 on the Tang Nano 20K",0,27);  BMGS.write(b,tool,23,40,f,"IGD480 on the Tang Nano 20K",0,27);
  sub("rep, back");
  tl(BMG.xor,{0..3}); tool.back:={};
  BMG.write(a,tool,-7,10,f,"clipped left",0,12);  BMGS.write(b,tool,-7,10,f,"clipped left",0,12);
  BMG.write(a,tool,440,10,f,"clipped right",0,13);  BMGS.write(b,tool,440,10,f,"clipped right",0,13);
  sub("xor, clipped left/right");
  BMG.write(a,tool,100,-5,f,"clipped below",0,13);  BMGS.write(b,tool,100,-5,f,"clipped below",0,13);
  BMG.write(a,tool,100,90,f,"clipped above",0,13);  BMGS.write(b,tool,100,90,f,"clipped above",0,13);
  sub("xor, clipped below/above");
  tl(BMG.or,{1,2}); tool.back:={0};
  BMG.writech(a,tool,200,20,f,"W");  BMGS.writech(b,tool,200,20,f,"W");
  sub("or, writech with back")
END text;

BEGIN
  fails:=0; tests:=0; info:=0;
  setup(da,pa,a);  setup(db,pb,b);
  WITH tool DO
    zX:=0; zY:=0; clip.x:=0; clip.y:=0; clip.w:=W; clip.h:=H;
    mode:=BMG.rep; mask:={0..3}; color:={0..3}; back:={}
  END;
  BMG.erase(a); BMGS.erase(b); check("erase");

  tl(BMG.rep,{0,2}); both_rect(10,10,100,50); both_rect(33,5,40,20); both_rect(-20,80,30,200);
  both_rect(64,0,95,95); both_rect(100,30,101,31); check("rect rep");
  tl(BMG.rep,{0..3}); both_rect(0,0,479,95); tl(BMG.rep,{}); both_rect(50,20,200,60); check("rect rep clear on full");
  tl(BMG.rep,{0..3}); both_rect(0,0,300,95); tl(BMG.xor,{0,3}); both_rect(50,20,350,60);
  tl(BMG.or,{1}); both_rect(100,10,120,90); tl(BMG.bic,{0..3}); both_rect(200,40,260,50); check("rect xor/or/bic");

  tl(BMG.rep,{0..3}); lines("lines rep");
  tl(BMG.xor,{0..3}); lines("lines xor");
  tl(BMG.or,{0,2});   lines("lines or");
  tl(BMG.rep,{0..3}); both_rect(0,0,479,95); tl(BMG.bic,{0..3}); lines("lines bic on full");
  tl(BMG.rep,{1});    lines("lines rep one layer");

  tl(BMG.rep,{0..3});
  both_dot(0,0); both_dot(479,95); both_dot(480,10); both_dot(-1,10); both_dot(10,96); both_dot(31,31); both_dot(32,32);
  tl(BMG.xor,{0..3}); both_dot(32,32); both_dot(33,33); check("dots");

  tl(BMG.rep,{0..3}); shapes("shapes rep");
  tl(BMG.xor,{0..3}); shapes("shapes xor");
  tl(BMG.or,{0,1});   shapes("shapes or");

  blocks("blocks");

  (* a smaller clip and an origin shift *)
  WITH tool DO zX:=7; zY:=3; clip.x:=40; clip.y:=10; clip.w:=380; clip.h:=70 END;
  tl(BMG.rep,{0..3}); lines("lines, shifted origin and clip");
  tl(BMG.xor,{0..3}); shapes("shapes, shifted origin and clip");
  tl(BMG.rep,{0,2}); both_rect(-10,-10,600,200); both_rect(30,5,60,30); check("rects, shifted origin and clip");
  blocks("blocks, shifted origin and clip");
  WITH tool DO zX:=0; zY:=0; clip.x:=0; clip.y:=0; clip.w:=W; clip.h:=H END;

  text("text, the default font", fnt.font);
  fnt.read(f,"/fnt/Px11.fnt");
  IF fnt.done THEN
    text("text, Px11.fnt as read", f);
    fnt.unpack(f); text("text, Px11.fnt unpacked (dch)", f);
    fnt.pack(f);   text("text, Px11.fnt packed", f)
  ELSE tty.print('(no /fnt/Px11.fnt here: %$8h)\n', fnt.error)
  END;

  (* what the VM cannot do: dashed lines (it ignores the pattern) and the microcode arc *)
  tl(BMG.rep,{0..3}); r1:=SYSTEM.WORD(BITSET{0,1,4,5,8,9,12,13,16,17,20,21,24,25,28,29}); r2:=r1;
  BMG.dline(a,tool,0,0,300,90,r1); BMGS.dline(b,tool,0,0,300,90,r2);
  note("dashed line pattern");
  BMG.arc(a,tool,240,48,270,48,240,78,30); BMGS.arc(b,tool,240,48,270,48,240,78,30);
  note("arc inside the clip (microcode arc)");

  tty.print('bmgtest: %d tests, %d DIFFER, %d informational\n', tests, fails, info);
  IF fails=0 THEN tty.print('*** PASS: the software BMG draws what the microcode draws\n') END
END bmgtest.
