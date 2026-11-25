DEFINITION MODULE Dbg; (* 2026-11-25: a debugging log on the card's serial console (/dev/tty0) *)
IMPORT SYSTEM;
VAR n: ARRAY [0..15] OF INTEGER;      (* counters for the caller *)
PROCEDURE log(fmt: ARRAY OF CHAR; SEQ args: SYSTEM.WORD);
END Dbg.
