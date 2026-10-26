MODULE memsnap; (* memsnap [lo=A] [hi=B] [blk=N] -- one line per block of N
                   words of RAM from word address A to B: "addr xor sum_lo
                   sum_hi" (xor of the words; sums of their low 16 bits and of
                   bits 16..30, each MOD 65521). Run it before and after a
                   suspect operation and diff the two: which blocks changed
                   (for the 20K's memory damage after a disk write, ROADMAP
                   direction 4 q. 6). Defaults: lo=0, hi=2031616 (7.75 MB of
                   words), blk=1024 (4 KB). Decimal arguments. *)

(*$U+*)
IMPORT sys: SYSTEM;
IMPORT std: StdIO;
IMPORT arg: tskArgs;

VAR m: DYNARR OF INTEGER;
    lo, hi, blk, a, i, w, x, s1, s2: INTEGER;

BEGIN
  IF NOT arg.number("lo", lo) THEN lo := 0 END;
  IF NOT arg.number("hi", hi) THEN hi := 2031616 END;
  IF NOT arg.number("blk", blk) THEN blk := 1024 END;
  a := lo;
  WHILE a < hi DO
    m^.ADR := sys.ADDRESS(a); m^.HIGH := blk - 1;
    x := 0; s1 := 0; s2 := 0;
    FOR i := 0 TO blk - 1 DO
      w := m[i];
      x := INTEGER(BITSET(x) / BITSET(w));
      s1 := (s1 + INTEGER(BITSET(w) * BITSET(0FFFFh))) MOD 65521;
      s2 := (s2 + INTEGER(BITSET(w) * BITSET(7FFF0000h)) DIV 65536) MOD 65521
    END;
    std.print("%h %h %d %d\n", a, x, s1, s2);
    a := a + blk
  END
END memsnap.
