IMPLEMENTATION MODULE oStdIO; (* 2026-11-25, see the definition *)
IMPORT SYSTEM;
IMPORT bio: BIO;
IMPORT key: Keyboard;
IMPORT tty: Terminal;

CONST N = 8;
VAR files: ARRAY [0..N-1] OF bio.FILE;
    used : ARRAY [0..N-1] OF BOOLEAN;

PROCEDURE slot(): INTEGER;
  VAR i: INTEGER;
BEGIN
  FOR i:=0 TO N-1 DO IF NOT used[i] THEN RETURN i END END;
  RETURN -1
END slot;

PROCEDURE ok(s: Stream): BOOLEAN;
BEGIN RETURN (s>=0) & (s<N) & used[s] END ok;

PROCEDURE LookUp(name: ARRAY OF CHAR): Stream;
  VAR s: INTEGER;
BEGIN
  s:=slot(); IF s<0 THEN RETURN -1 END;
  bio.open(files[s],name,'rw');
  IF NOT bio.done THEN bio.open(files[s],name,'r') END;
  IF NOT bio.done THEN RETURN -1 END;
  used[s]:=TRUE; RETURN s
END LookUp;

PROCEDURE Create(name: ARRAY OF CHAR): Stream;
  VAR s: INTEGER;
BEGIN
  s:=slot(); IF s<0 THEN RETURN -1 END;
  bio.create(files[s],name,'rw',0);
  IF NOT bio.done THEN RETURN -1 END;
  used[s]:=TRUE; RETURN s
END Create;

PROCEDURE Close(s: Stream): INTEGER;
BEGIN
  IF NOT ok(s) THEN RETURN -1 END;
  bio.close(files[s]); used[s]:=FALSE;
  IF bio.done THEN RETURN 0 ELSE RETURN -1 END
END Close;

PROCEDURE EOF(s: Stream): BOOLEAN;
BEGIN
  IF NOT ok(s) THEN RETURN TRUE END;
  RETURN bio.pos(files[s])>=bio.eof(files[s])
END EOF;

PROCEDURE GetS(s: Stream; VAR str: ARRAY OF CHAR): INTEGER;
  VAR n: INTEGER; ch: CHAR;
BEGIN
  n:=0;
  IF ok(s) THEN
    LOOP
      IF bio.pos(files[s])>=bio.eof(files[s]) THEN EXIT END;
      bio.getch(files[s],ch);
      IF NOT bio.done OR (ch=36c) OR (ch=12c) THEN EXIT END;
      IF (ch#15c) & (n<HIGH(str)) THEN str[n]:=ch; INC(n) END
    END
  END;
  IF n<=HIGH(str) THEN str[n]:=0c END;
  RETURN n
END GetS;

PROCEDURE sRead(s: Stream; adr: SYSTEM.ADDRESS; bytes: INTEGER): INTEGER;
BEGIN
  IF NOT ok(s) THEN RETURN -1 END;
  bio.read(files[s],adr,bytes);
  RETURN bio.iolen
END sRead;

PROCEDURE sWrite(s: Stream; adr: SYSTEM.ADDRESS; bytes: INTEGER): INTEGER;
BEGIN
  IF NOT ok(s) THEN RETURN -1 END;
  bio.write(files[s],adr,bytes);
  RETURN bio.iolen
END sWrite;

PROCEDURE Seek(s: Stream; pos,whence: INTEGER): INTEGER;
BEGIN
  IF NOT ok(s) THEN RETURN -1 END;
  bio.seek(files[s],pos,whence);
  RETURN bio.pos(files[s])
END Seek;

PROCEDURE Query(prompt: ARRAY OF CHAR): BOOLEAN;
  VAR ch: CHAR;
BEGIN
  tty.print('%s (y/n) ', prompt);
  REPEAT key.read(ch) UNTIL (ch='y') OR (ch='Y') OR (ch='n') OR (ch='N') OR (ch=15c);
  tty.print('%c\n', ch);
  RETURN (ch='y') OR (ch='Y') OR (ch=15c)
END Query;

VAR i: INTEGER;
BEGIN
  bio.check_io(FALSE);
  FOR i:=0 TO N-1 DO used[i]:=FALSE END
END oStdIO.
