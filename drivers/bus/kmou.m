MODULE kmou; (* fake mouse words for the bus terminal: test the mouse path without a mouse -- 2026-11-26 *)

(* kmou [laps [node]]   sends MOUSE WORDS (kterm.m: 4Dh top byte, buttons 23:16, dy 15:8,
   dx 7:0, +dy = up) on channel 5 to the node's SIOkbus, which hands them to its busmouse:
   the pointer of ped/bCAD there walks a square, 160 points a side in 20 steps of 8 at
   50 a second, `laps` times (default 2). No buttons. Needs kbusd here and TT2KB there;
   run it with the node's program already in its graphics screen (kterm left with ^Q). *)

IMPORT  SYSTEM;
IMPORT  arg: tskArgs;
IMPORT  nms: Strings;
IMPORT  std: Terminal;
IMPORT  key: Keyboard;
IMPORT  bio: BIO;

CONST CONCH = 5;  MOUSE = 4D000000h;  STEPS = 20;  STEP = 8;

VAR fo: bio.FILE;
    obuf: ARRAY [0..1] OF INTEGER;
    laps, node, l, side, i, dx, dy, sent, pos: INTEGER;
    done: BOOLEAN;

PROCEDURE num(i: INTEGER; VAR v: INTEGER);
BEGIN
  IF HIGH(arg.words) >= i THEN
    pos := 0; done := TRUE; nms.iscan(v, arg.words[i], pos, done);
    IF NOT done THEN std.print('kmou [laps [node]]\n'); HALT END
  END
END num;

BEGIN
  laps := 2; node := 1; num(0, laps); num(1, node);
  bio.check_io(FALSE);
  bio.open(fo, "/dev/kbo0", "w");
  IF NOT bio.done THEN std.print('kmou: cannot open /dev/kbo0 (%h) -- is kbusd running?\n', bio.error); HALT(1) END;
  obuf[0] := node MOD 16 + CONCH*256;
  sent := 0;
  FOR l := 1 TO laps DO
    FOR side := 0 TO 3 DO
      CASE side OF
      |0: dx :=  STEP; dy := 0
      |1: dx := 0;     dy := -STEP
      |2: dx := -STEP; dy := 0
      |3: dx := 0;     dy :=  STEP
      END;
      FOR i := 1 TO STEPS DO
        obuf[1] := MOUSE + (dy MOD 256)*256 + dx MOD 256;
        bio.write(fo, SYSTEM.ADR(obuf), 8);
        IF bio.done THEN INC(sent) END;
        key.wait(20)
      END
    END
  END;
  std.print('kmou: %d mouse words sent to node %d\n', sent, node)
END kmou.
