MODULE busmouse; (* 2026-11-24: the card's mouse device "mou0", so that CPD attaches and the
                    programs that need a mouse (ped, bCAD, the pm window library) can run.
                    The protocol is MOUSEqq's (sys/drvvm/MOUSEqq.m): READ len=-1 ->
                    {x,y: INTEGER; st: BITSET} relative moves (dy > 0 = up), READY = the
                    number of queued events, WAIT len = ms, CONTROL _info/_reset/_restore
                    (CPD's bioctl passes r.len = the number of argument WORDS: a byte-count
                    check here rejected _info, the attach failed, and ped died of the HALT
                    in its mouse process -- shown by the shell as #BREAK, 2026-11-24).
                    2026-11-25: the events come from the KEYBOARD MOUSE MODE of TT2KB (the
                    kterm terminal driver, F5 toggles it): CONTROL _inject = 10h with three
                    argument words {dx, dy, keys} queues one event; GPU.md 13 step 6 (the
                    host's mouse over the bus) would feed the same request.
                    2026-11-26: INJECT THROUGH READY. osFileSystem.doio holds the
                    device's lock around every request but GET_SPEC and READY, and
                    CPD's READ waits for an event INSIDE it (ped's mouse process does
                    exactly that): a CONTROL inject then waits for the lock, the reader
                    for the inject -- ped froze, and so did the terminal driver that
                    injects (it stopped taking keys). A READY with r.len = MAGIC and
                    r.buf -> {dx, dy, keys} queues the event without the lock; a plain
                    READY (r.len anything else) answers as before. CONTROL _inject stays.
                    Install: busmouse  then  mknode /dev/mou0 mou0 *)

IMPORT  sys: SYSTEM;
IMPORT  os : osKernel;
IMPORT  fs : osFiles;
IMPORT  def: defCPD;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  cod: defCodes;
IMPORT  env: tskEnv;
IMPORT  std: Terminal;

CONST _inject = 10h;
      QN = 256;
      MAGIC = 4D4F5553h;                     (* 'MOUS': a READY that injects *)

VAR rdy  : os.signal_rec;                    (* one send per queued event *)
    state: def.STATE;
    qdx,qdy: ARRAY [0..QN-1] OF INTEGER;
    qst    : ARRAY [0..QN-1] OF BITSET;
    beg,end: INTEGER;

PROCEDURE di(): BITSET; CODE cod.getm cod.copt cod.li3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;

PROCEDURE inject(dx,dy: INTEGER; st: BITSET);
  VAR m: BITSET; i: INTEGER;
BEGIN
  m:=di();
  i:=(end+1) MOD QN;
  IF i#beg THEN
    qdx[end]:=dx; qdy[end]:=dy; qst[end]:=st*{0..2}; end:=i;
    state.keys:=st*{0..2};
    ei(m); os.send(rdy)
  ELSE ei(m)
  END
END inject;

PROCEDURE control(no: INTEGER; VAR r: req.REQUEST): INTEGER;
  VAR pps: POINTER TO POINTER TO def.STATE; a: sys.ADDRESS;
      args: POINTER TO ARRAY [0..2] OF INTEGER;
BEGIN
  CASE no OF
  |def._info   : IF r.len<1 THEN RETURN err.bad_parm END;      (* CPD counts the arguments in WORDS *)
                 (* the first argument WORD is the address of the caller's pointer: write
                    through it, as MOUSEqq does (adr:=x[0]). Writing into the argument array
                    itself left CPD.state garbage -> bCAD's cpd.state^ trapped, 2026-11-25 *)
                 args:=r.buf; a:=sys.ADDRESS(args^[0]); pps:=a; pps^:=sys.ADR(state)
  |def._reset  :
  |def._restore:
  |_inject     : IF r.len<3 THEN RETURN err.bad_parm END;
                 args:=r.buf; inject(args^[0],args^[1],BITSET(args^[2]))
  ELSE RETURN err.inv_op
  END;
  RETURN err.ok
END control;

PROCEDURE read(VAR r: req.REQUEST);
  VAR bf: POINTER TO RECORD x,y: INTEGER; st: BITSET END; m: BITSET; i: INTEGER;
BEGIN
  IF (r.len#-1) OR (r.pos#0) OR (r.ofs#0) THEN r.res:=err.bad_parm; RETURN END;
  i:=os.wait_del(-1,rdy);
  IF i#0 THEN r.res:=err.ipted_op; RETURN END;
  m:=di();
  bf:=r.buf;
  IF beg#end THEN
    bf^.x:=qdx[beg]; bf^.y:=qdy[beg]; bf^.st:=qst[beg]; beg:=(beg+1) MOD QN
  ELSE
    bf^.x:=0; bf^.y:=0; bf^.st:=state.keys
  END;
  ei(m)
END read;

PROCEDURE doio(VAR r: req.REQUEST);
  VAR i: INTEGER; args: POINTER TO ARRAY [0..2] OF INTEGER;
BEGIN
  r.res:=err.ok;
  CASE r.op MOD 256 OF
  |req.NOP    :
  |req.READY  : IF (r.len=MAGIC) & (r.buf#NIL) THEN                 (* an inject, unlocked *)
                  args:=r.buf; inject(args^[0],args^[1],BITSET(args^[2])); r.len:=0
                ELSIF beg<=end THEN r.len:=end-beg ELSE r.len:=QN-(beg-end) END
  |req.READ   : read(r)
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
  beg:=0; end:=0;
  os.ini_signal(rdy,{},0);
  r:=fs.define_driver("mou0","",0,fs.spec,doio);
  IF r#err.ok THEN std.print('busmouse: cannot define mou0 (error %h)\n', r); HALT(r) END;
  std.print('busmouse: mou0 up (events from the keyboard mouse mode: F5 in kterm)\n');
  env.become_ipr;
  os.suspend(os.active(),-1)
END busmouse.
