DEFINITION MODULE oStdIO; (* 2026-11-25: the 1987-88 StdIO stream calls the old games use
   (cave, udav, r2, robot), rebuilt on BIO from their call sites -- the original is lost.
   A Stream is a small handle; LookUp/Create return <0 on failure. GetS reads one text
   line (up to the Kronos line separator 36c, or 12c) and returns its length, 0 at the
   end of the file. *)
IMPORT SYSTEM;
TYPE Stream = INTEGER;
PROCEDURE LookUp(name: ARRAY OF CHAR): Stream;
PROCEDURE Create(name: ARRAY OF CHAR): Stream;
PROCEDURE Close (s: Stream): INTEGER;
PROCEDURE GetS  (s: Stream; VAR str: ARRAY OF CHAR): INTEGER;
PROCEDURE sRead (s: Stream; adr: SYSTEM.ADDRESS; bytes: INTEGER): INTEGER;
PROCEDURE sWrite(s: Stream; adr: SYSTEM.ADDRESS; bytes: INTEGER): INTEGER;
PROCEDURE Seek  (s: Stream; pos,whence: INTEGER): INTEGER;
PROCEDURE EOF   (s: Stream): BOOLEAN;
PROCEDURE Query (prompt: ARRAY OF CHAR): BOOLEAN;     (* y/n on the terminal *)
END oStdIO.
