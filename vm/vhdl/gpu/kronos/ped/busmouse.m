MODULE busmouse; (* 2026-11-24: the card's mouse device "mou0", so that CPD attaches and the
                    programs that need a mouse (ped, the window library) can start. TODAY IT
                    REPORTS NO EVENTS -- READ waits for ever, READY says 0, WAIT times out --
                    the hardware mouse is on the host; GPU.md 14 step 6 feeds this driver
                    over the bus. The protocol is MOUSEqq's (sys/drvvm/MOUSEqq.m):
                    READ len=-1 -> {x,y: INTEGER; st: BITSET}, CONTROL _info/_reset/_restore
                    (CPD's bioctl passes r.len = the number of argument WORDS: a byte-count
                    check here rejected _info, the attach failed, and ped died of the HALT
                    in its mouse process -- shown by the shell as #BREAK, 2026-11-24).
                    Install: busmouse  then  mknode /dev/mou0 mou0 *)

IMPORT  sys: SYSTEM;
IMPORT  os : osKernel;
IMPORT  fs : osFiles;
IMPORT  def: defCPD;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  env: tskEnv;
IMPORT  std: Terminal;

VAR rdy  : os.signal_rec;                    (* an event: nobody sends it yet *)
    state: def.STATE;

PROCEDURE control(no: INTEGER; VAR r: req.REQUEST): INTEGER;
  VAR pps: POINTER TO POINTER TO def.STATE; a: sys.ADDRESS;
BEGIN
  CASE no OF
  |def._info   : IF r.len<1 THEN RETURN err.bad_parm END;      (* CPD counts the arguments in WORDS *)
                 a:=r.buf; pps:=a; pps^:=sys.ADR(state)
  |def._reset  :
  |def._restore:
  ELSE RETURN err.inv_op
  END;
  RETURN err.ok
END control;

PROCEDURE doio(VAR r: req.REQUEST);
  VAR i: INTEGER;
BEGIN
  r.res:=err.ok;
  CASE r.op MOD 256 OF
  |req.NOP    :
  |req.READY  : r.len:=0
  |req.READ   : IF (r.len#-1) OR (r.pos#0) OR (r.ofs#0) THEN r.res:=err.bad_parm; RETURN END;
                i:=os.wait_del(-1,rdy);                   (* for ever: no events yet *)
                IF i#0 THEN r.res:=err.ipted_op END
  |req.WAIT   : i:=(r.len+19) DIV 20;
                i:=os.wait_del(i,rdy);
                IF    i=1 THEN r.res:=err.ipted_op
                ELSIF i<0 THEN r.res:=err.time_out
                ELSE  os.send(rdy)
                END
  |req.CONTROL: r.res:=control(r.op DIV 256,r)
  ELSE          r.res:=err.inv_op
  END
END doio;

VAR r: INTEGER;

BEGIN
  WITH state DO type:=1; nokeys:=2; x_max:=0; y_max:=0; rel:=TRUE; x:=0; y:=0; keys:={} END;
  os.ini_signal(rdy,{},0);
  r:=fs.define_driver("mou0","",0,fs.spec,doio);
  IF r#err.ok THEN std.print('busmouse: cannot define mou0 (error %h)\n', r); HALT(r) END;
  std.print('busmouse: mou0 up (no events yet); mknode /dev/mou0 mou0 if the node is missing\n');
  env.become_ipr;
  os.suspend(os.active(),-1)
END busmouse.
