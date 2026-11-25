DEFINITION MODULE oKeyboard; (* 2026-11-25: the 1987-88 Keyboard names the old games use *)
CONST up = 200c; dw = 201c; right = 202c; left = 203c;
PROCEDURE Pressed?(): BOOLEAN;
PROCEDURE ReadKey(): CHAR;                (* waits for a key: one keypress, one move *)
END oKeyboard.
