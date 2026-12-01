MODULE snd; (* $N+ *)
(* Sound through the video stream (doc/GPU.md 8, step 2e). The card (the 20K)
   puts one stereo sample into every horizontal sync pulse of the picture it
   sends the OneChipBook -- 48,363 a second -- and the OneChipBook plays them
   on its own 6-bit DACs into the laptop's amplifier and speakers.

   One program for both machines: it looks at the card's line counter (I/O
   125h, moving 48,363 times a second on the card, reading 0 on the host).

   On the OneChipBook (registers 046h ACTL, 047h ASTAT, audio_in.vhdl):
     snd                    the source, the samples received / rejected, the rate
     snd beep [l] [r] [s=2] the host's own test tone (~440 Hz square, 1/8 scale)
                            for s seconds -- no card needed; then back to the card
     snd card | snd off     play the card's sound (the power-on choice) | silence
     snd clear              zero the received / rejected counters
     snd watch [s=10]       clear, then a line a second: samples received in exactly
                            60 frames (48,360 = all), rejected so far

   On the card (registers 120h-12Dh, gpu_aud.vhdl):
     snd                    the source, the FIFO, the underruns, the voices, the line rate
     snd sine [f=440] [l] [r] [s=2]   a sine (1/4 scale) for s seconds
     snd play NAME [wad=/usr1/doom/doom1.wad] [v=128]
                            a DOOM sound lump (DSPISTOL, DSSHOTGN ...: 8-bit PCM
                            at its own rate) through the stream FIFO, volume v/256
     snd mix NAME... [loop] [v=128] [d=0] [s=2] [wad=/usr1/doom/doom1.wad]
                            up to eight lumps on the MIXER's voices at once (step
                            2e (2)): each read into memory, the cache cleaned (the
                            voices read the SDRAM), voice n started d ms after
                            voice n-1; until all have ended -- or, with loop, for
                            s seconds; then the late mixes (0 = every line in time)
     snd off                no audio in the sync pulse
   Without l or r, both channels.                                             *)
IMPORT  sys: SYSTEM;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
IMPORT  bio: BIO;
IMPORT  str: Strings;
IMPORT  tim: Time;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST (* the host *)
      ACTL = 046h; ASTAT = 047h; VSTATUS = 042h;
      (* the card *)
      CACTL = 120h; TONE = 121h; SPUSH = 122h; SSTAT = 123h; SSTEP = 124h; LINES = 125h;
      MSTAT = 126h; VSEL = 128h; VSTART = 129h; VEND = 12Ah; VSTEP = 12Bh; VVOL = 12Ch; VCTL = 12Dh;
      CLEAN = 058h;                         (* a store here: the data cache's dirty words to the SDRAM *)
      SBUFB = 524288;                       (* the mixer's lumps, all of them *)
      RATE = 48363;                         (* lines = samples a second *)
      BUFB = 65536;                         (* the largest sound lump we take *)

VAR buf: ARRAY [0..BUFB-1] OF CHAR;
    sbuf: ARRAY [0..SBUFB-1] OF CHAR;

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  FOR i := 0 TO HIGH(arg.words) DO IF arg.words[i] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

PROCEDURE oncard(): BOOLEAN;
  VAR a, i: INTEGER;
BEGIN
  a := inp(LINES);
  FOR i := 0 TO 20000 DO IF inp(LINES) # a THEN RETURN TRUE END END;
  RETURN FALSE
END oncard;

PROCEDURE chans(): INTEGER;                 (* bit 2 left, bit 3 right *)
  VAR m: INTEGER;
BEGIN
  m := 0;
  IF word("l") THEN INC(m, 4) END;
  IF word("r") THEN INC(m, 8) END;
  IF m = 0 THEN m := 12 END;
  RETURN m
END chans;

PROCEDURE seconds(): INTEGER;
  VAR s: INTEGER;
BEGIN
  IF NOT arg.number("s", s) OR (s < 0) THEN s := 2 END;
  RETURN s
END seconds;

(* ---------------------------------------------------------------- the host *)

PROCEDURE frames(n: INTEGER);               (* n frames of the card's video, 60 a second *)
  VAR f, g: INTEGER;
BEGIN
  f := (inp(VSTATUS) DIV 256) MOD 256;
  WHILE n > 0 DO
    REPEAT g := (inp(VSTATUS) DIV 256) MOD 256 UNTIL g # f;
    f := g; DEC(n)
  END
END frames;

PROCEDURE second; FORWARD;

PROCEDURE hstatus;
  VAR a, s0, s1, g: INTEGER;
BEGIN
  a := inp(ACTL);
  std.print('host audio: source %d (', a MOD 4);
  CASE a MOD 4 OF
    0: std.print('silence')
   |1: std.print('test tone');
       IF (a DIV 4) MOD 2 = 1 THEN std.print(' left') END;
       IF (a DIV 8) MOD 2 = 1 THEN std.print(' right') END
   |2: std.print('the card')
  ELSE std.print('?')
  END;
  std.print(')\n');
  IF inp(VSTATUS) MOD 2 = 0 THEN std.print('no video card: no audio either\n'); RETURN END;
  second
END hstatus;

PROCEDURE second;                           (* one second from a frame edge: 60 x 806 lines *)
  VAR s0, s1, g: INTEGER;
BEGIN
  frames(1);                                (* start ON a frame edge: exactly 60 frames below *)
  s0 := inp(ASTAT); frames(60); s1 := inp(ASTAT);
  g := s1 MOD 10000h - s0 MOD 10000h;
  IF g < 0 THEN INC(g, 10000h) END;
  std.print('received %d of 48360 samples in 60 frames, rejected %d so far\n',
            g, (s1 DIV 10000h) MOD 100h)
END second;

PROCEDURE watch;                            (* snd watch [s=10]: a line a second *)
  VAR n: INTEGER;
BEGIN
  IF inp(VSTATUS) MOD 2 = 0 THEN std.print('no video card: no audio either\n'); RETURN END;
  IF NOT arg.number("s", n) OR (n <= 0) THEN n := 10 END;
  out(ASTAT, 0);
  WHILE n > 0 DO second; DEC(n) END
END watch;

(* ---------------------------------------------------------------- the card *)

PROCEDURE nap(ms: INTEGER);                 (* SLEEP: the waits must leave the CPU to others (DOOM) *)
BEGIN
  IF ms > 0 THEN tim.delay(ms, tim.milisec) END
END nap;

PROCEDURE lines(n: INTEGER);                (* n raster lines, SPINNING: only for exact short waits *)
  VAR a: INTEGER;
BEGIN
  a := inp(LINES);
  WHILE inp(LINES) - a < n DO END
END lines;

PROCEDURE cstatus;
  VAR a, s, l0, l1: INTEGER;
BEGIN
  a := inp(CACTL); s := inp(SSTAT);
  std.print('card audio: source %d (', a MOD 4);
  CASE a MOD 4 OF
    0: std.print('off')
   |1: std.print('sine, step %d', inp(TONE))
   |2: std.print('stream, step %h', inp(SSTEP))
   |3: std.print('mixer, voices on %h, late mixes %d', inp(MSTAT) MOD 256, (inp(MSTAT) DIV 10000h) MOD 10000h)
  END;
  std.print('), FIFO %d of 512, underruns %d\n', s MOD 1024, (s DIV 10000h) MOD 10000h);
  l0 := inp(LINES); lines(RATE); l1 := inp(LINES);
  std.print('lines %d in a second (by the counter itself; %d expected)\n', l1 - l0, RATE)
END cstatus;

PROCEDURE sine;
  VAR f: INTEGER;
BEGIN
  IF NOT arg.number("f", f) OR (f <= 0) OR (f > RATE DIV 2) THEN f := 440 END;
  out(TONE, (f * 65536 + RATE DIV 2) DIV RATE);
  out(CACTL, 1 + chans());
  std.print('sine %d Hz (step %d) for %d s\n', f, inp(TONE), seconds());
  nap(seconds() * 1000);
  out(CACTL, 0)
END sine;

PROCEDURE up(c: CHAR): CHAR;               (* CAP turns digits into control codes *)
BEGIN
  IF (c >= 'a') & (c <= 'z') THEN RETURN CHR(ORD(c) - 32) END;
  RETURN c
END up;

PROCEDURE le(i, n: INTEGER): INTEGER;       (* a little-endian number of n bytes at buf[i] *)
  VAR v: INTEGER;
BEGIN
  v := 0;
  WHILE n > 0 DO DEC(n); v := v * 256 + ORD(buf[i + n]) END;
  RETURN v
END le;

PROCEDURE play;
  VAR f: bio.FILE; ws: STRING;
      wad, name: ARRAY [0..63] OF CHAR;
      nl, dofs, i, j, pos, size, rate, ns, v, s, w, und0: INTEGER;
      found: BOOLEAN;
BEGIN
  IF HIGH(arg.words) < 1 THEN std.print('snd play NAME (DSPISTOL ...)\n'); RETURN END;
  FOR j := 0 TO HIGH(name) DO name[j] := 0C END;
  str.copy(name, arg.words[1]);
  IF arg.string("wad", ws) THEN str.copy(wad, ws) ELSE str.copy(wad, "/usr1/doom/doom1.wad") END;
  IF NOT arg.number("v", v) THEN v := 128 END;
  bio.open(f, wad, "r");
  IF NOT bio.done THEN std.print('snd: cannot open %s (%h)\n', wad, bio.error); RETURN END;
  bio.fread(f, sys.ADR(buf), 0, 12);
  nl := le(4, 4); dofs := le(8, 4);
  IF (nl <= 0) OR (nl * 16 > BUFB) THEN std.print('snd: %s: not a WAD I can read\n', wad); bio.close(f); RETURN END;
  (* the directory, in one read: 16 bytes a lump -- position, size, eight characters of name
     (fread's third argument is the offset in the BUFFER: seek to the file position first) *)
  bio.seek(f, dofs, 0);
  bio.fread(f, sys.ADR(buf), 0, nl * 16);
  IF NOT bio.done THEN std.print('snd: %s: directory read error %h\n', wad, bio.error); bio.close(f); RETURN END;
  found := FALSE; i := 0;
  WHILE (i < nl) & NOT found DO
    found := TRUE; j := 0;
    WHILE found & (j < 8) DO
      IF (j <= HIGH(name)) & (name[j] # 0C) THEN
        found := up(name[j]) = buf[i * 16 + 8 + j]
      ELSE
        found := buf[i * 16 + 8 + j] = 0C
      END;
      INC(j)
    END;
    INC(i)
  END;
  IF NOT found THEN std.print('snd: no lump %s in %s\n', name, wad); bio.close(f); RETURN END;
  DEC(i);
  pos := le(i * 16, 4); size := le(i * 16 + 4, 4);
  IF size > BUFB THEN size := BUFB END;
  bio.seek(f, pos, 0);
  bio.fread(f, sys.ADR(buf), 0, size);
  bio.close(f);
  (* DMX sound: format 3, rate, sample count, then 8-bit unsigned samples *)
  IF le(0, 2) # 3 THEN std.print('snd: %s is not a sound lump\n', name); RETURN END;
  rate := le(2, 2); ns := le(4, 4);
  IF ns > size - 8 THEN ns := size - 8 END;
  std.print('%s: %d samples at %d Hz (%d ms)\n', name, ns, rate, ns * 1000 DIV rate);
  out(SSTEP, (rate * 65536 + RATE DIV 2) DIV RATE);
  und0 := (inp(SSTAT) DIV 10000h) MOD 10000h;
  out(CACTL, 2);
  i := 0;
  WHILE i < ns DO
    WHILE inp(SSTAT) MOD 1024 >= 512 DO nap(10) END;   (* 512 samples = 46 ms at 11,025 Hz *)
    s := (ORD(buf[8 + i]) - 128) * v;                  (* signed, at most 32767 *)
    w := INTEGER(BITSET(s) * {0..15});
    out(SPUSH, INTEGER(BITSET(w) + BITSET(w << 16)));
    INC(i)
  END;
  WHILE inp(SSTAT) MOD 1024 > 0 DO nap(10) END;
  (* counted BEFORE the tail: the empty FIFO keeps counting (a request every
     RATE/rate lines) while the last sample plays out *)
  und0 := (inp(SSTAT) DIV 10000h) MOD 10000h - und0;
  lines(100);
  std.print('underruns while playing: %d\n', und0);
  out(CACTL, 0)
END play;

PROCEDURE sle(i, n: INTEGER): INTEGER;      (* the same in sbuf *)
  VAR v: INTEGER;
BEGIN
  v := 0;
  WHILE n > 0 DO DEC(n); v := v * 256 + ORD(sbuf[i + n]) END;
  RETURN v
END sle;

PROCEDURE mix;
  VAR f: bio.FILE; ws: STRING;
      wad, name: ARRAY [0..63] OF CHAR;
      nl, dofs, i, j, k, nv, off, pos, size, rate, ns, v, d, base, n: INTEGER;
      found, lp: BOOLEAN;
BEGIN
  IF HIGH(arg.words) < 1 THEN std.print('snd mix NAME... (DSPISTOL DSSHOTGN ...)\n'); RETURN END;
  IF arg.string("wad", ws) THEN str.copy(wad, ws) ELSE str.copy(wad, "/usr1/doom/doom1.wad") END;
  IF NOT arg.number("v", v) OR (v < 0) OR (v > 255) THEN v := 128 END;
  IF NOT arg.number("d", d) OR (d < 0) THEN d := 0 END;
  lp := word("loop");
  bio.open(f, wad, "r");
  IF NOT bio.done THEN std.print('snd: cannot open %s (%h)\n', wad, bio.error); RETURN END;
  bio.fread(f, sys.ADR(buf), 0, 12);
  nl := le(4, 4); dofs := le(8, 4);
  IF (nl <= 0) OR (nl * 16 > BUFB) THEN std.print('snd: %s: not a WAD I can read\n', wad); bio.close(f); RETURN END;
  bio.seek(f, dofs, 0);
  bio.fread(f, sys.ADR(buf), 0, nl * 16);
  IF NOT bio.done THEN std.print('snd: %s: directory read error %h\n', wad, bio.error); bio.close(f); RETURN END;
  base := INTEGER(sys.ADR(sbuf)) * 4;       (* the voices take BYTE addresses *)
  off := 0; nv := 0;
  FOR k := 1 TO HIGH(arg.words) DO
    IF (arg.words[k] # "loop") & (nv < 8) THEN
      FOR j := 0 TO HIGH(name) DO name[j] := 0C END;      (* str.copy leaves the old tail *)
      str.copy(name, arg.words[k]);
      found := FALSE; i := 0;
      WHILE (i < nl) & NOT found DO
        found := TRUE; j := 0;
        WHILE found & (j < 8) DO
          IF (j <= HIGH(name)) & (name[j] # 0C) THEN found := up(name[j]) = buf[i * 16 + 8 + j]
          ELSE found := buf[i * 16 + 8 + j] = 0C
          END;
          INC(j)
        END;
        INC(i)
      END;
      DEC(i);
      IF NOT found THEN std.print('snd: no lump %s\n', name)
      ELSE
        pos := le(i * 16, 4); size := le(i * 16 + 4, 4);
        IF off + size > SBUFB THEN std.print('snd: %s: no room\n', name)
        ELSE
          bio.seek(f, pos, 0);
          bio.fread(f, sys.ADR(sbuf), off, size);     (* here the buffer offset IS what we want *)
          IF sle(off, 2) # 3 THEN std.print('snd: %s is not a sound lump\n', name)
          ELSE
            rate := sle(off + 2, 2); ns := sle(off + 4, 4);
            IF ns > size - 8 THEN ns := size - 8 END;
            out(VSEL, nv); out(VCTL, 0);
            out(VSTART, base + off + 8); out(VEND, base + off + 8 + ns);
            out(VSTEP, (rate * 65536 + RATE DIV 2) DIV RATE); out(VVOL, v + v * 256);
            std.print('voice %d: %s, %d samples at %d Hz (%d ms)\n', nv, name, ns, rate, ns * 1000 DIV rate);
            INC(nv); off := (off + size + 3) DIV 4 * 4
          END
        END
      END
    END
  END;
  bio.close(f);
  IF nv = 0 THEN RETURN END;
  out(CLEAN, 0);                            (* the voices read the SDRAM, not the cache *)
  out(MSTAT, 0);
  out(CACTL, 3);
  FOR k := 0 TO nv - 1 DO
    out(VSEL, k);
    IF lp THEN out(VCTL, 3) ELSE out(VCTL, 1) END;
    nap(d)
  END;
  IF lp THEN
    nap(seconds() * 1000);
    FOR k := 0 TO nv - 1 DO out(VSEL, k); out(VCTL, 0) END
  ELSE
    n := 0;
    WHILE (inp(MSTAT) MOD 256 # 0) & (n < 600) DO nap(100); INC(n) END;
    IF n >= 600 THEN std.print('snd: voices still on after 60 s: %h\n', inp(MSTAT) MOD 256) END
  END;
  lines(100);
  std.print('late mixes: %d\n', (inp(MSTAT) DIV 10000h) MOD 10000h);
  out(CACTL, 0)
END mix;

BEGIN
  IF arg.flag('-','-') OR word("help") THEN
    std.print('snd [beep [l] [r] [s=2] | card | off | clear | watch [s=10]]   on the OneChipBook\n');
    std.print('snd [sine [f=440] [l] [r] [s=2] | play NAME [wad=] [v=128] | off]   on the card\n');
    std.print('snd mix NAME... [loop] [v=128] [d=0] [s=2] [wad=]                   on the card: the voices\n');
    HALT
  END;
  IF oncard() THEN
    IF HIGH(arg.words) < 0 THEN cstatus
    ELSIF arg.words[0] = "sine" THEN sine
    ELSIF arg.words[0] = "play" THEN play
    ELSIF arg.words[0] = "mix" THEN mix
    ELSIF arg.words[0] = "off" THEN out(CACTL, 0)
    ELSE std.print('snd: on the card: sine, play, mix, off (snd help)\n')
    END
  ELSE
    IF HIGH(arg.words) < 0 THEN hstatus
    ELSIF arg.words[0] = "beep" THEN
      out(ACTL, 1 + chans());
      std.print('host test tone for %d s\n', seconds());
      IF inp(VSTATUS) MOD 2 = 0 THEN
        std.print('snd: no video card -- and the DACs run on its pixel clock: no sound\n')
      ELSE
        frames(seconds() * 60)
      END;
      out(ACTL, 2)
    ELSIF arg.words[0] = "card" THEN out(ACTL, 2)
    ELSIF arg.words[0] = "off" THEN out(ACTL, 0)
    ELSIF arg.words[0] = "clear" THEN out(ASTAT, 0)
    ELSIF arg.words[0] = "watch" THEN watch
    ELSE std.print('snd: on the OneChipBook: beep, card, off, clear (snd help)\n')
    END
  END
END snd.
