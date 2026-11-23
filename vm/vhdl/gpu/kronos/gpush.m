MODULE gpush; (* $N+ *)
(* The host drives the 20K's GPU over the interprocessor bus -- doc/GPU.md 7,
   step 2d second half. Needs kbusd here and `gpud &` on the 20K (node 1).

     gpush status          the 20K's scanout registers and gpud's counters
     gpush doom [n=10] [chunk=254]   push n DOOM frames (320x200, two test pictures)
                           into the 20K's two DOOM buffers, a flip after each; the rate;
                           chunk = data words per packet (a measurement knob: the
                           host's cost per packet against its cost per word)
     gpush stream [n=10]   the same frames through the DMA stream: a SETADR packet
                           (channel 2, the address alone -- set by the node's hardware,
                           so it cannot overtake the data), then ONE write of 16000
                           words on channel 4 (kbusd splits it into 63 packets that
                           the node writes into the SDRAM itself), then FLIP
     gpush full            push the 1024x768 test picture and show it
     gpush fill [c=224]    FILL the full frame with colour c (gpud's software fill)
     gpush scroll [n=10]   n COPYs, each scrolling the full frame up 16 rows
     gpush text            back to the console (mode 0)

   Every time comes from the GPU's frame counter (16.7 ms a frame), read
   through a STATUS request before and after.
   Channel 2 = memory write: payload word 0 the SDRAM word address, then up to
   254 data words. Channel 3 = commands, see gpud.m. Channel 4 = the DMA
   stream: data only, at the address set by SETADR, advancing.               *)

IMPORT  sys: SYSTEM;
IMPORT  bio: BIO;
IMPORT  req: defRequest;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
IMPORT  low: lowLevel;

CONST NODE = 1;                                  (* the 20K *)
      MEMWR = 2; GPUCMD = 3; STRM = 4;
      cSTATUS = 0; cMODE = 1; cFLIP = 2; cFILL = 3; cCOPY = 4; cSETADR = 5; cTEXT = 6;
      TXDMA = 0EAh; STGWIN = 0EBh;                 (* the host's DMA fill and its staging window (kbus_txfill) *)
      STG0 = 7F5000h; STG1 = 7FB000h;              (* the two pictures in the window (the bus window sits at 7F4000h) *)
      REPLY = 100h;
      MAXCHUNK = 254;                            (* data words per packet, at most *)
      DOOM0 = 1B8000h; DOOM1 = 1BC000h; FULL = 1C0000h;
      RED = 0E0h; YELLOW = 0FCh; GREEN = 1Ch; CYAN = 1Fh; BLUE = 03h;
      MAGENTA = 0E3h; WHITE = 0FFh; GREY = 49h;

TYPE  PIC = ARRAY [0..16000] OF INTEGER;       (* a DOOM picture at 1..16000; word 0 = the stream's address word *)
VAR   fi, fo: bio.FILE;
      obuf: ARRAY [0..255] OF INTEGER;           (* address word, GPU address, data *)
      ibuf: ARRAY [0..255] OF INTEGER;
      lp0, lp1: PIC;                             (* the pictures when there is no staging window *)
      pic0, pic1: POINTER TO PIC;                (* -> the staging window (the node fetches them itself) or lp0/lp1 *)
      staged: BOOLEAN;
      bars: ARRAY [0..7] OF INTEGER;
      rq: req.REQUEST;
      npk, nfail, nwords: INTEGER;
      chunk: INTEGER;                            (* data words per channel-2 packet *)

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  FOR i := 0 TO HIGH(arg.words) DO IF arg.words[i] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF width = 4 THEN s := s * {0..3} ELSIF width = 8 THEN s := s * {0..7} ELSE s := s * {0..15} END;
  RETURN INTEGER(s)
END field;

PROCEDURE pack(p0,p1,p2,p3: INTEGER): INTEGER;   (* four pixels, byte 0 = leftmost *)
BEGIN
  RETURN INTEGER(BITSET(p0) + (BITSET(p1)<<8) + (BITSET(p2)<<16) + (BITSET(p3)<<24))
END pack;

(* ------------------------------------------------------------ the bus side *)

(* one command: obuf[1..n] *)
PROCEDURE cmd(n: INTEGER);
BEGIN
  obuf[0] := INTEGER(BITSET(NODE) + (BITSET(GPUCMD)<<8));
  bio.write(fo, sys.ADR(obuf), (n + 1) * 4);
  IF NOT bio.done THEN INC(nfail) END
END cmd;

PROCEDURE ready(): INTEGER;                      (* bytes of the next message *)
BEGIN
  rq.op := req.READY; rq.len := 0;
  bio.doio(fi, rq);
  RETURN rq.len
END ready;

(* STATUS request; TRUE with the reply in ibuf[1..16] *)
VAR replyw: INTEGER;                              (* words in the last STATUS reply *)

PROCEDURE status(): BOOLEAN;
  VAR guard: INTEGER;
BEGIN
  obuf[1] := cSTATUS; cmd(1);
  LOOP
    guard := 0;
    WHILE (ready() = 0) & (guard < 50000) DO INC(guard) END;
    IF ready() = 0 THEN
      std.print('gpush: no answer from gpud on node %d -- is it running there?\n', NODE);
      RETURN FALSE
    END;
    bio.fread(fi, sys.ADR(ibuf), 0, 1024);
    IF NOT bio.done THEN std.print('gpush: read error %h\n', bio.error); RETURN FALSE END;
    IF (bio.iolen >= 20*4) & (field(ibuf[0],8,8) = GPUCMD) & (ibuf[1] = REPLY + cSTATUS) THEN
      replyw := bio.iolen DIV 4;
      RETURN TRUE
    END
  END
END status;

PROCEDURE frames(): INTEGER;                     (* from the last STATUS reply *)
BEGIN RETURN field(ibuf[8], 16, 16) END frames;

PROCEDURE show;
BEGIN
  std.print('20K: VMODE %d  FB_BASE %$6h  FB_NEXT %$6h  STRIDE %d  SRC %dx%d  WIN %d  IRQ %d\n',
            ibuf[2], ibuf[3], ibuf[4], ibuf[5], ibuf[6], ibuf[7], ibuf[10], ibuf[9]);
  std.print('     STATUS %$8h: frames %d, vblank %d, flip pending %d, underrun %d\n',
            ibuf[8], frames(), field(ibuf[8],0,4) MOD 2, field(ibuf[8],1,4) MOD 2, field(ibuf[8],2,4) MOD 2);
  std.print('gpud: %d memory-write packets (%d words), %d commands, %d errors, last fill/copy %d frames, %d other messages\n',
            ibuf[11], ibuf[12], ibuf[13], ibuf[14], ibuf[15], ibuf[16]);
  std.print('DMA:  ADR %$6h  packets %d  dropped %d  duplicates %d  words %d\n',
            ibuf[17], field(ibuf[18],0,16), field(ibuf[18],16,8), field(ibuf[18],24,8), ibuf[19]);
  IF replyw >= 21 THEN
    std.print('BLT:  operations %d  busy %d  rejected %d  the last about %d us\n',
              INTEGER(BITSET(ibuf[20]) * {0..15}), ORD(31 IN BITSET(ibuf[20])), ORD(30 IN BITSET(ibuf[20])),
              INTEGER((BITSET(ibuf[20])>>16) * {0..13}) * 33)
  END
END show;

PROCEDURE dmapk(): INTEGER;                      (* from the last STATUS reply *)
BEGIN RETURN field(ibuf[18], 0, 16) END dmapk;

(* words src[from .. from+n-1] to the 20K's SDRAM at adr, in CHUNK-word packets *)
PROCEDURE push(adr: INTEGER; VAR src: ARRAY OF INTEGER; from, n: INTEGER);
  VAR k: INTEGER;
BEGIN
  WHILE n > 0 DO
    k := n; IF k > chunk THEN k := chunk END;
    obuf[0] := INTEGER(BITSET(NODE) + (BITSET(MEMWR)<<8));
    obuf[1] := adr;
    low.move(sys.ADR(obuf[2]), sys.ADR(src[from]), k);
    bio.write(fo, sys.ADR(obuf), (k + 2) * 4);
    IF bio.done THEN INC(npk); INC(nwords, k) ELSE INC(nfail) END;
    INC(adr, k); INC(from, k); DEC(n, k)
  END
END push;

PROCEDURE mode(vmode,base,stride,w,h: INTEGER);
BEGIN
  obuf[1] := cMODE; obuf[2] := vmode; obuf[3] := base; obuf[4] := stride; obuf[5] := w; obuf[6] := h;
  cmd(6)
END mode;

PROCEDURE flip(next: INTEGER);
BEGIN obuf[1] := cFLIP; obuf[2] := next; cmd(2) END flip;

(* ------------------------------------------------------------ the pictures *)

(* pixel (x, y) of DOOM picture k, as gputest draws it: the byte-order band,
   eight colour bars (reversed for k = 1), a white border, both diagonals *)
PROCEDURE dpix(k,x,y: INTEGER): INTEGER;
  VAR c: INTEGER;
BEGIN
  IF y < 16 THEN
    CASE x MOD 4 OF 0: RETURN RED | 1: RETURN GREEN | 2: RETURN BLUE ELSE RETURN WHITE END
  END;
  IF (x < 2) OR (x >= 318) OR (y >= 198) THEN RETURN WHITE END;
  IF (x * 200 DIV 320 = y) OR ((319 - x) * 200 DIV 320 = y) THEN RETURN WHITE END;
  c := x DIV 40;
  IF k = 1 THEN c := 7 - c END;
  RETURN bars[c]
END dpix;

PROCEDURE picture(k: INTEGER; VAR p: ARRAY OF INTEGER);   (* into p[1..16000] *)
  VAR x4, y: INTEGER;
BEGIN
  p[0] := INTEGER(BITSET(NODE) + (BITSET(STRM)<<8));
  FOR y := 0 TO 199 DO
    FOR x4 := 0 TO 79 DO
      p[1 + y*80 + x4] := pack(dpix(k,4*x4,y), dpix(k,4*x4+1,y), dpix(k,4*x4+2,y), dpix(k,4*x4+3,y))
    END
  END
END picture;

PROCEDURE fpix(x,y: INTEGER): INTEGER;           (* the 1024x768 gradient, grid, border *)
BEGIN
  IF (x < 2) OR (x >= 1022) OR (y < 2) OR (y >= 766) THEN RETURN WHITE END;
  IF (x MOD 64 = 0) OR (y MOD 64 = 0) THEN RETURN WHITE END;
  RETURN (x DIV 4 + y DIV 3) MOD 256
END fpix;

(* ------------------------------------------------------------ the commands *)

PROCEDURE doom(n: INTEGER);
  VAR i, f0, f, p0: INTEGER;
BEGIN
  std.print('gpush: drawing the two pictures...'); picture(0, pic0^); picture(1, pic1^); std.print(' done\n');
  IF staged THEN std.print('gpush: the pictures sit in the staging window: the node fetches them itself\n') END;
  push(DOOM0, pic0^, 1, 16000);
  mode(1, DOOM0, 80, 320, 200);
  IF NOT status() THEN RETURN END;
  f0 := frames(); npk := 0; nwords := 0; nfail := 0; p0 := dmapk();
  FOR i := 1 TO n DO
    IF ODD(i) THEN push(DOOM1, pic1^, 1, 16000); flip(DOOM1)
    ELSE           push(DOOM0, pic0^, 1, 16000); flip(DOOM0)
    END
  END;
  IF NOT status() THEN RETURN END;
  f := (frames() - f0) MOD 10000h; IF f = 0 THEN f := 1 END;
  std.print('gpush: %d DOOM frames = %d packets, %d words in %d GPU frames: %d ms a frame, %d words/s, %d failed writes; the DMA took %d packets\n',
            n, npk, nwords, f, f * 1000 DIV 60 DIV n, nwords * 60 DIV f, nfail, (dmapk() - p0) MOD 10000h)
END doom;

(* the same frames as ONE write each on the stream channel: the node's DMA *)
PROCEDURE stream(n: INTEGER);
  VAR i, f0, f, p0, w0, sent: INTEGER;
BEGIN
  std.print('gpush: drawing the two pictures...'); picture(0, pic0^); picture(1, pic1^); std.print(' done\n');
  IF staged THEN std.print('gpush: the pictures sit in the staging window: the node fetches them itself\n') END;
  push(DOOM0, pic0^, 1, 16000);
  mode(1, DOOM0, 80, 320, 200);
  IF NOT status() THEN RETURN END;
  f0 := frames(); p0 := dmapk(); w0 := ibuf[19]; nfail := 0; sent := 0;
  FOR i := 1 TO n DO
    obuf[0] := INTEGER(BITSET(NODE) + (BITSET(MEMWR)<<8));   (* the hardware SETADR: an address-only packet *)
    IF ODD(i) THEN obuf[1] := DOOM1 ELSE obuf[1] := DOOM0 END;
    bio.write(fo, sys.ADR(obuf), 2*4);
    IF NOT bio.done THEN INC(nfail) END;
    IF ODD(i) THEN bio.write(fo, sys.ADR(pic1^), 16001*4) ELSE bio.write(fo, sys.ADR(pic0^), 16001*4) END;
    IF bio.done THEN INC(sent) ELSE INC(nfail);
      IF nfail = 1 THEN std.print('gpush: stream write failed: %h after %d bytes\n', bio.error, bio.iolen) END
    END;
    IF ODD(i) THEN flip(DOOM1) ELSE flip(DOOM0) END
  END;
  IF NOT status() THEN RETURN END;
  f := (frames() - f0) MOD 10000h; IF f = 0 THEN f := 1 END;
  std.print('gpush: %d streamed frames (%d writes ok, %d failed) in %d GPU frames: %d ms a frame, %d words/s; the DMA took %d packets, %d words\n',
            n, sent, nfail, f, f * 1000 DIV 60 DIV n, sent * 16000 * 60 DIV f, (dmapk() - p0) MOD 10000h, ibuf[19] - w0);
  show
END stream;

PROCEDURE full;
  VAR k, j, n, x, y, f0, f: INTEGER;
BEGIN
  IF NOT status() THEN RETURN END;
  f0 := frames(); npk := 0; nwords := 0; nfail := 0;
  k := 0;                                        (* word k = pixels 4k.. of row k DIV 256 *)
  WHILE k < 196608 DO
    n := 196608 - k; IF n > chunk THEN n := chunk END;
    obuf[0] := INTEGER(BITSET(NODE) + (BITSET(MEMWR)<<8));
    obuf[1] := FULL + k;
    FOR j := 0 TO n - 1 DO
      y := (k + j) DIV 256; x := ((k + j) MOD 256) * 4;
      obuf[2 + j] := pack(fpix(x,y), fpix(x+1,y), fpix(x+2,y), fpix(x+3,y))
    END;
    bio.write(fo, sys.ADR(obuf), (n + 2) * 4);
    IF bio.done THEN INC(npk); INC(nwords, n) ELSE INC(nfail) END;
    INC(k, n)
  END;
  mode(1, FULL, 256, 1024, 768);
  IF NOT status() THEN RETURN END;
  f := (frames() - f0) MOD 10000h; IF f = 0 THEN f := 1 END;
  std.print('gpush: the full picture = %d packets, %d words in %d GPU frames (%d words/s, drawn here as it went), %d failed writes\n',
            npk, nwords, f, nwords * 60 DIV f, nfail)
END full;

PROCEDURE fill(c: INTEGER);
BEGIN
  obuf[1] := cFILL; obuf[2] := FULL; obuf[3] := 1024; obuf[4] := 768; obuf[5] := 256; obuf[6] := c;
  cmd(6);
  mode(1, FULL, 256, 1024, 768);
  IF status() THEN std.print('gpush: gpud filled 196608 words in %d frames\n', ibuf[15]); show END
END fill;

PROCEDURE scroll(n: INTEGER);
  VAR i, f0, f: INTEGER;
BEGIN
  mode(1, FULL, 256, 1024, 768);
  IF NOT status() THEN RETURN END;
  f0 := frames();
  FOR i := 1 TO n DO
    obuf[1] := cCOPY; obuf[2] := FULL; obuf[3] := FULL + 16*256; obuf[4] := 1024; obuf[5] := 752;
    obuf[6] := 256; obuf[7] := 256;
    cmd(7)
  END;
  IF NOT status() THEN RETURN END;
  f := (frames() - f0) MOD 10000h;
  std.print('gpush: %d scrolls of 752 rows in %d GPU frames (the last copy alone: %d frames)\n', n, f, ibuf[15])
END scroll;

(* the words after "print" as one line of text, white on blue, at text row 1 of the full screen *)
PROCEDURE print;
  VAR i, j, n, k: INTEGER; s: ARRAY [0..255] OF CHAR;
BEGIN
  n := 0;
  FOR i := 1 TO HIGH(arg.words) DO
    IF (i > 1) & (n < 255) THEN s[n] := ' '; INC(n) END;
    j := 0;
    WHILE (j <= HIGH(arg.words[i])) & (arg.words[i][j] # 0C) & (n < 255) DO s[n] := arg.words[i][j]; INC(n); INC(j) END
  END;
  IF n = 0 THEN std.print('gpush print words...\n'); RETURN END;
  obuf[1] := cTEXT; obuf[2] := FULL + 14*256; obuf[3] := 256; obuf[4] := WHITE + BLUE*256; obuf[5] := n;
  FOR k := 0 TO (n + 3) DIV 4 - 1 DO obuf[6 + k] := 0 END;
  FOR i := 0 TO n-1 DO
    obuf[6 + i DIV 4] := INTEGER(BITSET(obuf[6 + i DIV 4]) + (BITSET(ORD(s[i])) << (8*(i MOD 4))))
  END;
  cmd(5 + (n + 3) DIV 4);
  mode(1, FULL, 256, 1024, 768);
  IF status() THEN std.print('gpush: %d characters drawn by the 20K in %d frames\n', n, ibuf[15]); show END
END print;

(* n lines of 128 characters, one TEXT command each: the text rate over the bus *)
PROCEDURE typing(n: INTEGER);
  VAR l, i, f0, f: INTEGER;
BEGIN
  mode(1, FULL, 256, 1024, 768);
  IF NOT status() THEN RETURN END;
  f0 := frames();
  FOR l := 0 TO n-1 DO
    obuf[1] := cTEXT; obuf[2] := FULL + (l MOD 54)*14*256; obuf[3] := 256; obuf[4] := WHITE + (l MOD 8)*256; obuf[5] := 128;
    FOR i := 0 TO 31 DO
      obuf[6 + i] := pack(32 + (4*i + l) MOD 224, 32 + (4*i + 1 + l) MOD 224, 32 + (4*i + 2 + l) MOD 224, 32 + (4*i + 3 + l) MOD 224)
    END;
    cmd(37)
  END;
  IF NOT status() THEN RETURN END;
  f := (frames() - f0) MOD 10000h;
  IF f = 0 THEN f := 1 END;
  std.print('gpush: %d lines of 128 characters in %d GPU frames: %d characters/s (the last line alone: %d frames)\n',
            n, f, n * 128 * 60 DIV f, ibuf[15])
END typing;

VAR n, c: INTEGER;

BEGIN
  bars[0] := RED; bars[1] := YELLOW; bars[2] := GREEN; bars[3] := CYAN;
  bars[4] := BLUE; bars[5] := MAGENTA; bars[6] := WHITE; bars[7] := GREY;
  IF arg.flag('-','-') OR word("help") OR (HIGH(arg.words) < 0) THEN
    std.print('gpush status | doom [n=10] | stream [n=10] | full | fill [c=224] | scroll [n=10] | print words... | type [n=54] | text   -- the 20K GPU over the bus\n');
    HALT
  END;
  bio.check_io(FALSE);
  bio.open(fo, "/dev/kbo0", "w");
  IF NOT bio.done THEN std.print('gpush: cannot open /dev/kbo0 (%h) -- is kbusd running?\n', bio.error); HALT(1) END;
  bio.open(fi, "/dev/kbi0", "r");
  IF NOT bio.done THEN std.print('gpush: cannot open /dev/kbi0 (%h)\n', bio.error); HALT(1) END;
  npk := 0; nfail := 0; nwords := 0;
  IF NOT arg.number("chunk", chunk) THEN chunk := MAXCHUNK END;
  IF (chunk < 1) OR (chunk > MAXCHUNK) THEN chunk := MAXCHUNK END;
  (* with the DMA fill the pictures go into the staging window: uncached, read by the node itself *)
  staged := (field(inp(TXDMA),24,8) = 0DAh) & (inp(STGWIN) MOD 2 = 1);
  IF staged THEN pic0 := sys.ADDRESS(STG0); pic1 := sys.ADDRESS(STG1)
  ELSE pic0 := sys.ADR(lp0); pic1 := sys.ADR(lp1) END;
  IF arg.words[0] = "print" THEN
    print
  ELSIF word("type") THEN
    IF NOT arg.number("n", n) THEN n := 54 END;
    typing(n)
  ELSIF word("status") THEN
    IF status() THEN show END
  ELSIF word("doom") THEN
    IF NOT arg.number("n", n) THEN n := 10 END;
    doom(n)
  ELSIF word("stream") THEN
    IF NOT arg.number("n", n) THEN n := 10 END;
    stream(n)
  ELSIF word("full") THEN
    full
  ELSIF word("fill") THEN
    IF NOT arg.number("c", c) THEN c := RED END;
    fill(c)
  ELSIF word("scroll") THEN
    IF NOT arg.number("n", n) THEN n := 10 END;
    scroll(n)
  ELSIF word("text") THEN
    mode(0, DOOM0, 80, 320, 200);
    IF status() THEN show END
  ELSE
    std.print('gpush: what? try "gpush help"\n')
  END;
  bio.close(fo); bio.close(fi)
END gpush.
