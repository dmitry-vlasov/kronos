MODULE stale; (* stale [lo=A] [hi=B] -- a stale-line detector for the 20K's
                 direct-mapped, 1024-word data cache: for every word X of
                 [A,B) read it (a cache hit returns whatever the line holds),
                 evict its line by reading X+1024 and X+2048, read X again
                 (now from memory) and report X when the two reads differ.
                 With the OS's write-through cache nothing but another task's
                 store in between can make them differ. Defaults: lo=0,
                 hi=245760 (the OS area, 0x3C000). ROADMAP direction 4 q. 6. *)

(*$U+*)
IMPORT sys: SYSTEM;
IMPORT std: StdIO;
IMPORT arg: tskArgs;

VAR m: DYNARR OF INTEGER;
    lo, hi, x, a, b, c, n: INTEGER;

BEGIN
  IF NOT arg.number("lo", lo) THEN lo := 0 END;
  IF NOT arg.number("hi", hi) THEN hi := 245760 END;
  m^.ADR := sys.ADDRESS(lo); m^.HIGH := hi - lo + 2048;
  n := 0;
  FOR x := 0 TO hi - lo - 1 DO
    a := m[x];
    b := m[x + 1024];
    b := m[x + 2048];
    c := m[x];
    IF a # c THEN
      INC(n);
      IF n <= 200 THEN std.print("%h %h %h\n", lo + x, a, c) END
    END
  END;
  std.print("stale: %d words differ in %h..%h\n", n, lo, hi)
END stale.
