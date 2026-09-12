MODULE rtcset; (* set the DS3231 real-time clock from Kronos itself *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;
IMPORT str: Strings;

(* out(reg,val): mem[iopage + (reg & 0xFFF)] = val -- the Kronos io1 op (91h),
   the same generic I/O write sleeptime uses. The FPGA decodes 0x7FF030..035 as
   the six date fields and 0x7FF036 as the commit strobe; i2c_rtc then performs
   the I2C write at its next poll boundary and reads the chip straight back.

   The fields are BCD BYTES, as the DS3231 stores them, and the year is the two
   digit one. Converting in fabric instead cost 924 logic elements and 14ns of
   setup slack -- six dividers -- so it is done here, where it is three
   instructions. *)
PROCEDURE out(reg,val: INTEGER); CODE 91h END out;

(* NB: this cannot be exercised in the reference VM. Its io1 looks the address
   up in a table of emulated serial devices and traps (TRAP 3h, "memory
   violation") when there is no match -- which is every register the FPGA adds,
   the sleep timeout included. Compiling and the argument checks CAN be tested
   there; the write itself only works on the board. *)

CONST
  R_YEAR = 30h;  R_MON = 31h;  R_DAY = 32h;
  R_HOUR = 33h;  R_MIN = 34h;  R_SEC = 35h;  R_GO  = 36h;

  (* The OS's own limit.  The Feb-2001 world's Time held leap years in a
     32-bit BITSET (LAST_YEAR = 1986+31 = 2017) and a later year made
     tim.pack() return -1, which XD.doio planted as the 1986 epoch on every
     disk access -- hence the ten-years-behind RTC of 2026-09.  The
     December-2025 world's Time (LAST_YEAR = 2053, real leap arithmetic) is
     what this build runs on; i2c_rtc.vhdl's YEAR_MAX must agree. *)
  FIRST_YEAR = 1986;
  LAST_YEAR  = 2053;

VAR v: ARRAY [0..5] OF INTEGER;
    i, pos: INTEGER;
    ok: BOOLEAN;

PROCEDURE bcd(n: INTEGER): INTEGER;
BEGIN RETURN (n DIV 10) * 16 + n MOD 10 END bcd;

PROCEDURE usage;
BEGIN
  std.print('usage: rtcset <year> <month> <day> <hour> <min> <sec>\n');
  std.print('   eg: rtcset 2026 9 12 14 30 00\n');
  std.print('Years %d..%d; the FPGA (i2c_rtc YEAR_MAX) must accept the same range.\n',
            FIRST_YEAR, LAST_YEAR);
  HALT
END usage;

BEGIN
  IF HIGH(arg.words)#5 THEN usage END;
  FOR i:=0 TO 5 DO
    pos:=0;
    str.iscan(v[i],arg.words[i],pos,ok);
    IF NOT ok THEN
      std.print('rtcset: "%s" is not a number\n',arg.words[i]); HALT(1)
    END
  END;

  (* Refuse anything the machine cannot then read back. i2c_rtc drops `valid`
     for a year outside its range and the OS would silently keep the old date,
     which looks like the set was ignored rather than rejected. *)
  IF (v[0]<FIRST_YEAR) OR (v[0]>LAST_YEAR) THEN
    std.print('rtcset: year %d is outside %d..%d -- this OS build would\n',
              v[0],FIRST_YEAR,LAST_YEAR);
    std.print('        reject it and fall back to the 1986 epoch.\n');
    HALT(1)
  END;
  IF (v[0]<2000) THEN
    std.print('rtcset: the DS3231 stores two digits and the reader assumes\n');
    std.print('        20xx, so the year must be 2000..%d.\n',LAST_YEAR);
    HALT(1)
  END;
  IF (v[1]<1) OR (v[1]>12) OR (v[2]<1) OR (v[2]>31)
     OR (v[3]>23) OR (v[4]>59) OR (v[5]>59) THEN
    std.print('rtcset: not a valid date/time\n'); HALT(1)
  END;

  out(R_YEAR,bcd(v[0]-2000));  (* register 6 holds two digits *)
  out(R_MON, bcd(v[1]));  out(R_DAY,bcd(v[2]));
  out(R_HOUR,bcd(v[3]));  out(R_MIN,bcd(v[4]));  out(R_SEC,bcd(v[5]));
  out(R_GO,1);

  std.print('RTC set to %d-%02d-%02d %02d:%02d.%02d\n',
            v[0],v[1],v[2],v[3],v[4],v[5]);
  std.print('The chip is written within a second. NOTE the OS clock only\n');
  std.print('re-reads it on a DISK ACCESS (XD.doio calls gettime), so "dt"\n');
  std.print('can still show the old time until something touches the disk.\n')
END rtcset.
