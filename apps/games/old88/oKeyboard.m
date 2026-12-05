IMPLEMENTATION MODULE oKeyboard; (* 2026-11-25 *)
IMPORT key: Keyboard;
PROCEDURE Pressed?(): BOOLEAN; BEGIN RETURN key.ready()>0 END Pressed?;
PROCEDURE ReadKey(): CHAR; VAR ch: CHAR; BEGIN key.read(ch); RETURN ch END ReadKey;
END oKeyboard.
