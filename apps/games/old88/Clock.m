IMPLEMENTATION MODULE Clock; (* 2026-11-25 *)
IMPORT tim: Time;
PROCEDURE miliClock(): INTEGER;   BEGIN RETURN tim.sys_time(tim.milisec) END miliClock;
PROCEDURE SystemClock(): INTEGER; BEGIN RETURN tim.time() END SystemClock;
END Clock.
