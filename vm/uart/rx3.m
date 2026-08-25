MODULE rx3;  (* rx3 <file>: BULK receiver for large TEXT files over UART.
                v3: per-chunk checksum + retry + bio.flush.
                Protocol:
                  host <- "rx3: ready"
                  host -> decimal total byte count N, LF
                  per chunk (<=32000 bytes):
                    host <- "go"
                    host -> chunk bytes
                    host <- "cs S"       (chunk sum MOD 65521; -1 = stall)
                    host -> 'k' (keep: write+FLUSH, next chunk)
                         or 'r' (resend the same chunk)
                  host <- "rx3: N bytes sum S"
                The bio.flush after every write forces the PHYSICAL disk
                write into the host-silent window -- asynchronous buffer
                writeback during a later receive was losing ~2KB holes
                (disk I/O masks the console interrupts). *)

IMPORT sys: SYSTEM;
IMPORT bio: BIO;
IMPORT std: StdIO;
IMPORT key: Keyboard;
IMPORT arg: tskArgs;

CONST CHUNK = 32000;

VAR f: bio.FILE;  ch: CHAR;
    total, left, n, i, sum, csum, r: INTEGER;
    stalled: BOOLEAN;
    buf: ARRAY [0..31999] OF CHAR;

BEGIN
  IF HIGH(arg.words) < 0 THEN
    std.print("rx3: no arg\n");
  ELSE
    bio.create(f, arg.words[0], 'w', 0);
    IF NOT bio.done THEN
      std.print("rx3: create failed\n");
    ELSE
      std.print("rx3: ready\n");
      REPEAT key.read(ch) UNTIL (ch >= '0') & (ch <= '9');
      total := 0;
      WHILE (ch >= '0') & (ch <= '9') DO
        total := total*10 + (ORD(ch) - ORD('0'));  key.read(ch)
      END;
      left := total;  sum := 0;
      WHILE left > 0 DO
        n := CHUNK;
        IF left < n THEN n := left END;
        std.print("go\n");                  (* host is silent until this *)
        i := 0;  csum := 0;  stalled := FALSE;
        WHILE (i < n) & NOT stalled DO
          r := key.ready();                 (* bulk-drain: one wait per LULL, *)
          IF r = 0 THEN                     (* not per byte -- key.wait each  *)
            key.wait(8000);                 (* char halved the drain rate     *)
            IF NOT key.done THEN
              stalled := TRUE               (* bytes lost; host will resend *)
            END
          ELSE
            WHILE (r > 0) & (i < n) DO
              key.read(ch);  buf[i] := ch;
              csum := (csum + ORD(ch)) MOD 65521;  INC(i);  DEC(r)
            END
          END
        END;
        IF stalled THEN
          std.print("cs -1\n");
        ELSE
          std.print("cs %d\n", csum);
        END;
        REPEAT key.read(ch) UNTIL (ch = 'k') OR (ch = 'r');
        IF ch = 'k' THEN
          bio.write(f, sys.ADR(buf), n);
          bio.flush(f);                     (* physical write NOW, host silent *)
          sum := (sum + csum) MOD 65521;
          left := left - n
        END                                 (* 'r': loop repeats same chunk *)
      END;
      bio.close(f);
      std.print("rx3: %d bytes sum %d\n", total, sum);
    END;
  END;
END rx3.
