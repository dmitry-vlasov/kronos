MODULE rx2;  (* rx2 <file>: HEX receiver -- binary-safe file push over UART.
                Protocol: decimal byte-count N, LF, then 2*N hex digits
                (whitespace between pairs ignored). Buffers ALL input in RAM
                (only key.read during receive -- the board drops serial input
                during its own I/O), then ONE bio.write.
                Prints "rx2: N bytes sum S" (S = sum MOD 65521) when done. *)

IMPORT sys: SYSTEM;
IMPORT bio: BIO;
IMPORT std: StdIO;
IMPORT key: Keyboard;
IMPORT arg: tskArgs;

VAR f: bio.FILE;  ch: CHAR;  n, i, sum, hi, lo: INTEGER;
    mem: ARRAY [0..40000] OF CHAR;

PROCEDURE hex(c: CHAR): INTEGER;
BEGIN
  IF (c >= '0') & (c <= '9') THEN RETURN ORD(c) - ORD('0') END;
  IF (c >= 'a') & (c <= 'f') THEN RETURN ORD(c) - ORD('a') + 10 END;
  IF (c >= 'A') & (c <= 'F') THEN RETURN ORD(c) - ORD('A') + 10 END;
  RETURN -1
END hex;

BEGIN
  IF HIGH(arg.words) < 0 THEN
    std.print("rx2: no arg\n");
  ELSE
    bio.create(f, arg.words[0], 'w', 0);
    IF NOT bio.done THEN
      std.print("rx2: create failed\n");
    ELSE
      std.print("rx2: ready\n");
      REPEAT key.read(ch) UNTIL (ch >= '0') & (ch <= '9');
      n := 0;
      WHILE (ch >= '0') & (ch <= '9') DO
        n := n*10 + (ORD(ch) - ORD('0'));  key.read(ch)
      END;
      i := 0;  sum := 0;
      WHILE i < n DO                       (* only key.read in this loop *)
        REPEAT key.read(ch); hi := hex(ch) UNTIL hi >= 0;
        REPEAT key.read(ch); lo := hex(ch) UNTIL lo >= 0;
        mem[i] := CHR(hi*16 + lo);
        sum := (sum + hi*16 + lo) MOD 65521;  INC(i)
      END;
      bio.write(f, sys.ADR(mem), n);
      bio.close(f);
      std.print("rx2: %d bytes sum %d\n", n, sum);
    END;
  END;
END rx2.
