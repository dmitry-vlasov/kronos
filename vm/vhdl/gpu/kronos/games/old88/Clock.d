DEFINITION MODULE Clock; (* 2026-11-25: rebuilt for the old games -- the 1987-88 original is lost *)
PROCEDURE miliClock(): INTEGER;           (* milliseconds, monotonic *)
PROCEDURE SystemClock(): INTEGER;         (* the time of day, as Time.time() *)
END Clock.
