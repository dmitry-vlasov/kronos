MODULE memtest; (* a memory test for a card at a clock under test -- 2026-11-29 *)
(* memtest [file=F] [secs=S] [kw=K] [inject=OFF] [once=FLAG]
   For S seconds (default 360), pass after pass: fill a buffer of K kilowords (default 1024 =
   4 MB, halved until it can be allocated) with a pattern that depends on the word's offset and
   on the pass (every bit is written both ways on alternate passes), read it all back, copy the
   first half over the second with the block move (MOVE) and check the copy, then check the
   first half again. The buffer is far larger than the data cache, so every pass goes through
   the SDRAM. Appends to F (default /usr1/memtest.txt): a start line, a summary every 5 s
   (passes, kilowords checked, errors, the last pass's time), up to 8 errors of every pass that
   has some (phase, word offset, wanted, got, xor), and an end line. Each append opens, writes
   and closes F, so whatever was written survives a crash: the last line dates the death.
   From a boot hook, F must exist already (bio.create lands on the current directory's volume,
   which is / after rc's `cd /`). inject=OFF flips bit 5 of word OFF after the fill of pass 1:
   the self-test, which must report that word in phase write (and in move/again if OFF < K*512).
   once=FLAG: run only if the file FLAG exists, and delete it first -- a boot hook that runs on the
   one boot it was armed for (the next boot finds no flag and goes straight on). *)
IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  bio: BIO;
IMPORT  arg: tskArgs;
IMPORT  str: Strings;
IMPORT  tim: Time;
IMPORT  env: tskEnv;
IMPORT  low: lowLevel;

VAR buf: ARRAY [0..2047] OF CHAR;
    fname: ARRAY [0..63] OF CHAR;
    fs, fl: STRING;
    probe: bio.FILE;
    base: SYSTEM.ADDRESS;
    words, half, secs, kw, pass, perr, nerr, kchk, t0, tlast, tpass, now, inj: INTEGER;
    y, mo, d, h, mi, s: INTEGER;

PROCEDURE save;
  VAR f: bio.FILE;
BEGIN
  bio.open(f, fname, "w");
  IF NOT bio.done & (bio.error = err.no_entry) THEN
    bio.create(f, "", "w", 1);
    IF bio.done THEN bio.link(f, fname, "") END
  END;
  IF NOT bio.done THEN RETURN END;
  bio.seek(f, 0, 2);
  bio.write(f, SYSTEM.ADR(buf), str.len(buf));
  bio.close(f);
  buf[0] := 0c
END save;

PROCEDURE pat(i, p: INTEGER): INTEGER;
  VAR b: BITSET;
BEGIN
  b := BITSET(i) / (BITSET(i) << 11) / (BITSET(i) << 23) / (BITSET(p * 7 + 1) << (p MOD 32));
  IF ODD(p) THEN b := b / {0..31} END;
  RETURN INTEGER(b)
END pat;

PROCEDURE bad(VAL phase: ARRAY OF CHAR; off, want, got: INTEGER);
BEGIN
  INC(perr); INC(nerr);
  IF perr <= 8 THEN
    str.append(buf, 'E pass %d %s off %$6h want %$8h got %$8h xor %$8h\n',
               pass, phase, off, want, got, INTEGER(BITSET(want) / BITSET(got)))
  END
END bad;

PROCEDURE check(VAL phase: ARRAY OF CHAR; from, n, poff: INTEGER);   (* words from..from+n-1 hold pat(i - poff) *)
  VAR i, w, g: INTEGER; a: SYSTEM.ADDRESS;
BEGIN
  a := base + from;
  FOR i := from TO from + n - 1 DO
    w := pat(i - poff, pass); g := INTEGER(a^);
    IF g # w THEN bad(phase, i, w, g) END;
    a := a + 1
  END;
  INC(kchk, n DIV 1024)
END check;

PROCEDURE onepass;
  VAR i: INTEGER; a: SYSTEM.ADDRESS;
BEGIN
  perr := 0;
  a := base;
  FOR i := 0 TO words - 1 DO a^ := pat(i, pass); a := a + 1 END;
  IF (inj > 0) & (pass = 1) THEN a := base + inj; a^ := INTEGER(BITSET(a^) / {5}) END;  (* the self-test *)
  check('write', 0, words, 0);
  low.move(base + half, base, half);
  check('move', half, half, half);
  check('again', 0, half, 0);
  IF perr > 8 THEN str.append(buf, 'E pass %d: %d errors in all\n', pass, perr) END;
  IF perr > 0 THEN save END
END onepass;

PROCEDURE run;
BEGIN
  bio.check_io(FALSE);
  IF arg.string("file", fs) THEN str.copy(fname, fs) ELSE str.copy(fname, "/usr1/memtest.txt") END;
  IF NOT arg.number("secs", secs) THEN secs := 360 END;
  IF NOT arg.number("kw", kw) THEN kw := 1024 END;
  IF NOT arg.number("inject", inj) THEN inj := 0 END;
  IF arg.string("once", fl) THEN
    bio.open(probe, fl, "r");
    IF NOT bio.done THEN RETURN END;               (* not armed: nothing to do *)
    bio.close(probe); bio.unlink(fl)
  END;
  words := kw * 1024;
  LOOP
    env.allocate(base, words);
    IF env.done OR (words <= 65536) THEN EXIT END;
    words := words DIV 2
  END;
  buf[0] := 0c;
  tim.unpack(tim.time(), y, mo, d, h, mi, s);
  IF NOT env.done THEN
    str.print(buf, '=== memtest: cannot allocate %d words\n', words); save; RETURN
  END;
  half := words DIV 2;
  str.print(buf, '=== memtest start  clock %d-%02d-%02d %02d:%02d.%02d  uptime %d s  %d words at %$8h for %d s\n',
            y, mo, d, h, mi, s, tim.sys_time(tim.sec), words, INTEGER(base), secs);
  save;
  t0 := tim.sys_time(tim.milisec); tlast := t0;
  pass := 0; nerr := 0; kchk := 0;
  LOOP
    now := tim.sys_time(tim.milisec);
    onepass;
    tpass := tim.sys_time(tim.milisec) - now;
    INC(pass);
    now := tim.sys_time(tim.milisec);
    IF now - tlast >= 5000 THEN
      str.append(buf, 'S uptime %d s  passes %d  kw checked %d  errors %d  pass %d ms\n',
                 tim.sys_time(tim.sec), pass, kchk, nerr, tpass);
      save; tlast := now
    END;
    IF now - t0 >= secs * 1000 THEN EXIT END
  END;
  str.append(buf, '=== memtest end  uptime %d s  passes %d  kw checked %d  errors %d\n',
             tim.sys_time(tim.sec), pass, kchk, nerr);
  save
END run;

BEGIN
  run
END memtest.
