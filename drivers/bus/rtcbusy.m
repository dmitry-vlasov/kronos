MODULE rtcbusy; (* diagnostics: the RTC set block's busy flag (I/O 36h) and the io2 gettime words -- 2026-11-24 *)
IMPORT  std: Terminal;
IMPORT  tim: Time;
PROCEDURE inp(reg: INTEGER): INTEGER; CODE 90h END inp;
VAR i: INTEGER;
BEGIN
  FOR i := 0 TO 5 DO
    std.print('rtcbusy: reg 36h = %$8h  (%d ms)\n', inp(36h), i*500);
    tim.delay(500, tim.milisec)
  END
END rtcbusy.
