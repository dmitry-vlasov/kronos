MODULE esprst; (* reboot the ESP-01S WiFi module from the Kronos  --  2026-09-14 *)

(* One write to I/O register 0F4h makes the FPGA (src/esp_reset.vhdl) pull the
   module's RST pin low for 20 ms, open drain. The RST wire is soldered to the
   rear 2# DB9, contact 3, but WHICH FPGA pin that contact is was a ribbon
   convention, and the first pulse on FPGA 14 woke nothing -- so the register
   takes a MASK over the connector's five spare lines and the wire is found
   from here:

     bit 0 = FPGA 14    bit 1 = FPGA 12    bit 2 = FPGA 13
     bit 3 = FPGA 15    bit 4 = FPGA 16          (bit 8 = hold, see -h)

     esprst            -- pulse FPGA 12 (mask 2): the RST wire, found 2026-09-14
                          by bisecting `esprst all` (only FPGA 12 rebooted the
                          module), wait for the pulse to end
     esprst all        -- pulse all five lines
     esprst 1          -- pulse the line(s) of a given mask (bit0 = FPGA 14 ...)
     esprst all -h     -- HOLD the lines low until `esprst -r` (meter: 0 V on
                          the DB9 contact / the module's RST pin)
     esprst -r         -- release

   How to see a reboot: `slien 0` (the interrupt off, so nothing eats bytes),
   `slstat -c`, `esprst <mask>`, `slstat` -- the module's boot banner (74880
   baud read at 115200) lands as a dozen junk bytes: FIFO high-water > 0 and
   probably an overrun count. Then `slping n=3` answers again ~3 s later and
   `slien 1` re-arms NETslip. A rebooted module rejoins WiFi in a few seconds.

   Needs the 2026-09-14 bitstream; on an older one the register reads 0 and
   the write is ignored, which this reports as "no pulse seen".            *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;
IMPORT str: Strings;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST R_RST = 0F4h;
      HOLD  = 100h;

PROCEDURE helpwanted(): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO IF arg.words[i]="help" THEN RETURN TRUE END END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  std.print('esprst [MASK|all] [-h] [-r]   -- reboot the ESP-01S over its RST wire\n');
  std.print('  (no arg)  pulse FPGA 12 (the RST wire) low 20 ms -> the module reboots\n');
  std.print('  all       pulse all five spare 2# DB9 lines (bit0 FPGA14,1=12,2=13,3=15,4=16)\n');
  std.print('  MASK      pulse a chosen 1..31 mask (for finding the wire again)\n');
  std.print('  -h        HOLD the lines low until `esprst -r` (for a meter)\n');
  std.print('  -r        release a hold\n');
  std.print('Use it when the link goes silent (8.8.8.8 stops, the module still\n');
  std.print('pings its own 192.168.240.1); it re-associates in ~40 s.\n')
END usage;

VAR i,mask,pos,v: INTEGER; seen,ok: BOOLEAN;

PROCEDURE pins(m: INTEGER);
  VAR k: INTEGER;
  CONST names = "14 12 13 15 16";
BEGIN
  FOR k:=0 TO 4 DO
    IF (m DIV (1<<k)) MOD 2 = 1 THEN std.print(' FPGA %c%c', names[k*3], names[k*3+1]) END
  END
END pins;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  IF arg.flag('-','r') THEN
    out(R_RST,0); std.print('esprst: released\n'); HALT
  END;
  mask:=2;                             (* FPGA 12: the measured RST wire *)
  IF HIGH(arg.words)>=0 THEN
    IF arg.words[0]="all" THEN mask:=1Fh
    ELSE
      pos:=0; str.iscan(v,arg.words[0],pos,ok);
      IF NOT ok OR (v<1) OR (v>1Fh) THEN
        std.print('esprst: mask must be 1..31 or "all" (bit0 FPGA14, 1=12, 2=13, 3=15, 4=16)\n');
        HALT(1)
      END;
      mask:=v
    END
  END;
  IF arg.flag('-','h') THEN
    out(R_RST,mask+HOLD);
    std.print('esprst: HOLDING low:'); pins(mask);
    std.print('  (register %$4h) -- `esprst -r` releases\n', inp(R_RST) MOD 10000h);
    HALT
  END;
  out(R_RST,mask);
  seen:=FALSE; i:=0;
  (* 20 ms of pulse; one inp+test is a few microseconds, so 200000 polls
     comfortably outlast it and a stuck bit is reported, not waited on *)
  WHILE (i<200000) & (inp(R_RST) MOD 2 = 1) DO seen:=TRUE; INC(i) END;
  IF NOT seen THEN
    std.print('esprst: no pulse seen at 0F4h -- is the 2026-09-14 bitstream flashed?\n');
    HALT(1)
  END;
  IF inp(R_RST) MOD 2 = 1 THEN
    std.print('esprst: still low after the wait -- esp_reset stuck?\n'); HALT(1)
  END;
  std.print('esprst: 20 ms low pulse on'); pins(mask);
  std.print(', released. A rebooted module rejoins WiFi in a few seconds.\n')
END esprst.
