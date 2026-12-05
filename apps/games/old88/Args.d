DEFINITION MODULE Args; (* 2026-11-25: rebuilt for the old games -- the 1987-88 original is lost *)
PROCEDURE Num?(VAR n: INTEGER): BOOLEAN;
(* the first numeric word of the command line into n; TRUE when there is NONE
   (the games write IF Args.Num?(level) THEN level:=0 END) *)
END Args.
