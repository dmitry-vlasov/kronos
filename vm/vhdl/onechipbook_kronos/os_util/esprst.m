MODULE esprst; (* reboot the ESP-01S WiFi module from the Kronos  --  2026-09-14 *)

(* One write to I/O register 0F4h makes the FPGA (src/esp_reset.vhdl) pull the
   module's RST pin low for 20 ms, open drain, on FPGA 14 -- the wire soldered
   to contact 3 of the rear 2# DB9. Reading 0F4h bit 0 says whether the pulse
   is still running, so this waits for it to end and reports.

   After the pulse the module boots (~300 ms), re-joins the WiFi it has in its
   flash (a few seconds) and the SLIP link is back with no change on our side:
   SLIP has no state, NETslip keeps running, slnet's binding stands. Use it
   when the link has died to learn WHICH side died -- if `ipping` works again
   afterwards the module was at fault, if not the loss is on the Kronos side.

     esprst          -- pulse RST, wait for the pulse to end
     esprst -q       -- pulse only, no waiting

   Needs the 2026-09-14 bitstream; on an older one the register reads 0 and
   the write is ignored, which this reports as "no pulse seen".            *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST R_RST = 0F4h;

VAR i: INTEGER; seen: BOOLEAN;

BEGIN
  out(R_RST,1);
  IF arg.flag('-','q') THEN
    std.print('esprst: RST pulse requested\n'); HALT
  END;
  seen:=FALSE; i:=0;
  (* 20 ms of pulse; one inp+test is a few microseconds, so 200000 polls
     comfortably outlast it and a stuck bit is reported, not waited on *)
  WHILE (i<200000) & (inp(R_RST) MOD 2 = 1) DO seen:=TRUE; INC(i) END;
  IF NOT seen THEN
    std.print('esprst: no pulse seen at 0F4h -- is the 2026-09-14 bitstream flashed?\n');
    HALT(1)
  END;
  IF inp(R_RST) MOD 2 = 1 THEN
    std.print('esprst: RST still low after the wait -- esp_reset stuck?\n'); HALT(1)
  END;
  std.print('esprst: ESP-01S reset (RST low 20 ms, released). It rejoins WiFi in a few seconds.\n')
END esprst.
