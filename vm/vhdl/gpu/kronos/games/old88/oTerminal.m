IMPLEMENTATION MODULE oTerminal; (* 2026-11-25 *)
IMPORT SYSTEM;
IMPORT tty: Terminal;
IMPORT key: Keyboard;
PROCEDURE Home;  BEGIN tty.home END Home;
PROCEDURE Clear; BEGIN tty.home; tty.erase(0) END Clear;
PROCEDURE ClearLine; BEGIN tty.erase_line(0) END ClearLine;
PROCEDURE SetCrs(line,col: INTEGER); BEGIN tty.set_pos(line,col) END SetCrs;
PROCEDURE print(fmt: ARRAY OF CHAR; SEQ args: SYSTEM.WORD); BEGIN tty.print(fmt,args) END print;
PROCEDURE Read(): CHAR; VAR ch: CHAR; BEGIN key.read(ch); RETURN ch END Read;
END oTerminal.
