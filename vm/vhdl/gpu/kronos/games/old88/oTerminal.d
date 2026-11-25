DEFINITION MODULE oTerminal; (* 2026-11-25: the 1987-88 Terminal names the old games use, on today's Terminal *)
IMPORT SYSTEM;
PROCEDURE Home;
PROCEDURE Clear;                          (* the whole screen *)
PROCEDURE ClearLine;                      (* from the cursor to the end of the line *)
PROCEDURE SetCrs(line,col: INTEGER);
PROCEDURE print(fmt: ARRAY OF CHAR; SEQ args: SYSTEM.WORD);
PROCEDURE Read(): CHAR;                   (* waits for a key *)
END oTerminal.
