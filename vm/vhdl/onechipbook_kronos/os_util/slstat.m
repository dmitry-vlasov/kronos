MODULE slstat; (* SLIP link statistics: NETslip's counters + the FPGA's  --  2026-09-14 *)

(* Two sources, one report:

   1. NETslip's own counters, fetched through the netdrv registry: `sl0` is
      opened like any client does and asked with a private request op
      (NETslip._stats = 2) to copy its counters into a record we own. The
      call runs NETslip's `doio` in OUR task, which is exactly how the
      kernel's ip calls it for a transmit, so no shared memory tricks.

   2. The second UART's receive-FIFO registers in the FPGA (2026-09-14
      bitstream): 0F5h = bytes dropped because the FIFO was full,
      0F6h = deepest fill seen, 0F7h = bytes waiting now. On an older
      bitstream they read 0.

     slstat            -- print everything
     slstat -c         -- ...and then clear both sets of counters

   Reading: `bad sum` frames are SLIP frames whose IP header did not check --
   a byte was lost or garbled on the wire, and `ovr` in the FPGA says how many
   bytes the UART itself had to drop because nobody read them in time (the OS
   keeps interrupts off during disk I/O). `lost` = NETslip's ring was full,
   `too big` = a frame over its MTU (576 = the size of ip's buffers).        *)

IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  drv: netdrv;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST R_OVR = 0F5h;  R_HWM = 0F6h;  R_FILL = 0F7h;
      _stats = 2;   (* NETslip's private doio op; 1 = clear as well *)

(* MUST match NETslip.stats field for field *)
TYPE STATS = POINTER TO stats;
     stats = RECORD
               rxfr  : INTEGER;   (* frames completed by the interrupt      *)
               rxby  : INTEGER;   (* raw bytes received                     *)
               txfr  : INTEGER;   (* frames transmitted                     *)
               badsum: INTEGER;   (* frames with a bad IP header checksum   *)
               short : INTEGER;   (* frames shorter than an IP header       *)
               lost  : INTEGER;   (* frames dropped: ring full              *)
               toobig: INTEGER;   (* frames dropped: longer than MTU        *)
               maxlen: INTEGER;   (* longest frame accepted                 *)
               mtu   : INTEGER;
               nbuf  : INTEGER
             END;

PROCEDURE helpwanted(): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO IF arg.words[i]="help" THEN RETURN TRUE END END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  std.print('slstat [-c]   -- SLIP link counters (NETslip + the UART FIFO)\n');
  std.print('  -c   clear the counters after printing\n')
END usage;

VAR d : drv.REFDOIO;
    r : drv.request;
    st: stats;
    res: INTEGER;
    clr: BOOLEAN;
    ovr,hwm,fill: INTEGER;

BEGIN
  IF helpwanted() THEN usage; HALT END;
  clr:=arg.flag('-','c');
  res:=drv.open("sl0",d);
  IF res#err.ok THEN
    std.print('slstat: open sl0: %d (is NETslip running?)\n',res); HALT(res)
  END;
  r.op  :=_stats;
  r.prot:=drv.IP;
  r.node:=drv.NODE(SYSTEM.ADR(st));
  IF clr THEN r.res:=1 ELSE r.res:=0 END;   (* in: 1 = clear after copying *)
  res:=d^(r);
  IF res#err.ok THEN
    std.print('slstat: NETslip did not answer the stats request: %d (old NETslip?)\n',res); HALT(res)
  END;
  ovr :=inp(R_OVR)  MOD 10000h;
  hwm :=inp(R_HWM)  MOD 10000h;
  fill:=inp(R_FILL) MOD 10000h;
  std.print('sl0: rx %d frames (%d bytes, longest %d)   tx %d frames   mtu %d nbuf %d\n',
            st.rxfr,st.rxby,st.maxlen,st.txfr,st.mtu,st.nbuf);
  std.print('     dropped: bad sum %d   short %d   ring full %d   too big %d\n',
            st.badsum,st.short,st.lost,st.toobig);
  std.print('uart: fifo overrun %d bytes   high-water %d   waiting %d\n',ovr,hwm,fill);
  IF clr THEN out(R_OVR,0); std.print('(counters cleared)\n') END
END slstat.
