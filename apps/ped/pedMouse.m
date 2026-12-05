IMPLEMENTATION MODULE pedMouse; (* Sem 09-Oct-88. (c) KRONOS *)

FROM SYSTEM     IMPORT  ADR;

IMPORT  os  : osKernel;
IMPORT  fs  : osFiles;
IMPORT  cod : defCodes;
IMPORT  req : defRequest;
IMPORT  cpd : CPD;
IMPORT  tsk : tskEnv;
IMPORT  std : Terminal;

CONST
  bufsz=32;

TYPE
  item=RECORD dx,dy: INTEGER; ch: CHAR END;

VAR
  keys : BITSET;
  buf  : ARRAY [0..bufsz-1] OF item;
  beg  : INTEGER;
  end  : INTEGER;
  hei  : os.signal_rec;
  last : INTEGER;
  next : INTEGER;
  app  : BOOLEAN;
  prs  : os.process;
  file : fs.FILE;

PROCEDURE di(): BITSET; CODE cod.getm cod.copt cod.li3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;

PROCEDURE put(x,y: INTEGER; c: CHAR);
  VAR m: BITSET;
BEGIN
  m:=di();
  IF hei.queue#os.QUEUE(NIL) THEN os.send(hei) END;
  IF next#beg THEN
    last:=end; end:=next; next:=(next+1) MOD bufsz;
    buf[last].dx:=x; buf[last].dy:=y; buf[last].ch:=c;
    app:=(c=0c)&(last#beg);
  END;
  ei(m);
END put;

PROCEDURE mouse;
  VAR m: BITSET; dx,dy,i: INTEGER; st: BITSET; ch: CHAR;
BEGIN
  LOOP
    cpd.read(dx,dy,st);
    IF NOT cpd.done THEN HALT(cpd.error) END;
    IF (dx#0) OR (dy#0) THEN
      m:=di();
      IF app THEN INC(buf[last].dx,dx); INC(buf[last].dy,dy);
      ELSE put(dx,dy,0c);
      END;
      ei(m);
    END;
    IF st#keys THEN
      FOR i:=0 TO 2 DO
        IF i IN (st/keys) THEN
          IF i IN st THEN
            CASE i OF |0: ch:=266c |1: ch:=266c |2: ch:=266c END;
            INCL(keys,i);
          ELSE
            CASE i OF |0: ch:=267c |1: ch:=267c |2: ch:=267c END;
            EXCL(keys,i);
          END;
          put(0,0,ch);
        END;
      END;
    END;
  END;
END mouse;

PROCEDURE empty?(): BOOLEAN;
BEGIN
  RETURN beg=end;
END empty?;

PROCEDURE first(VAR x,y: INTEGER; VAR ch: CHAR);
BEGIN
  x:=buf[beg].dx;
  y:=buf[beg].dy;
  ch:=buf[beg].ch;
END first;

PROCEDURE drop;
  VAR m: BITSET;
BEGIN
  m:=di();
  ASSERT(beg#end);
  beg:=(beg+1) MOD bufsz;
  IF beg=last THEN app:=FALSE END;
  ei(m);
END drop;

PROCEDURE wait;
  VAR m: BITSET;
BEGIN
  m:=di();
  IF beg=end THEN os.wait(hei) END;
  ei(m);
END wait;

PROCEDURE Read(): CHAR;
  VAR x,y: INTEGER; c: CHAR;
BEGIN
  wait; first(x,y,c); drop; RETURN c;
END Read;

PROCEDURE keyboard;
(* 2026-11-25: the card's console is a serial terminal and there is no mouse yet, so the
   terminal's keys drive the POINTER: arrows move it by the step (16 pixels at start;
   PgUp coarser up to 64, PgDn finer down to 1), Home is the mouse button down, End the
   button up, Ins a click; the same on F1 click, F2 down, F3 up, F4 coarser, F5 finer
   (the OneChipBook's keyboard has no Ins/Home/End/PgUp/PgDn); everything else is a key. 2026-11-25: the key driver
   (TT2KB/TT2ANSI) hands over DECODED keys (200c..211c), not ESC [ A -- both are accepted.
   (ped is mouse-only: a menu highlights the item under the pointer and Enter or a button
   selects it; keys reach a window only while the pointer is inside it.) *)
  VAR ch: CHAR; r: req.REQUEST; res: INTEGER; num,step: INTEGER;

  PROCEDURE get(): CHAR;
    VAR c: CHAR;
  BEGIN
    c:=0c;
    r.op:=req.READ;
    r.buf:=ADR(c);
    r.pos:=0;
    r.len:=1;
    r.ofs:=0;
    res:=fs.doio(file,r);
    IF res#0 THEN std.print('pedMouse: key read failed, error %$8h\n', res); HALT(res) END;
    RETURN c
  END get;

BEGIN
  step:=16;
  LOOP
    ch:=get();
    IF    ch=200c THEN put(0, step,0c)                 (* up = +dy, as a mouse: Windows DEC(mouseY,dy) *)
    ELSIF ch=201c THEN put(0,-step,0c)                 (* up dw right left = 200c..203c         *)
    ELSIF ch=202c THEN put( step,0,0c)
    ELSIF ch=203c THEN put(-step,0,0c)
    ELSIF ch=204c THEN IF step<64 THEN step:=step*4 END   (* PgUp: coarser, 1 -> 4 -> 16 -> 64 *)
    ELSIF ch=205c THEN IF step>1  THEN step:=step DIV 4 END (* PgDn: finer *)
    ELSIF ch=206c THEN put(0,0,266c)                   (* Home: button down *)
    ELSIF ch=207c THEN put(0,0,267c)                   (* End:  button up   *)
    ELSIF ch=211c THEN put(0,0,266c); put(0,0,267c)    (* Ins:  a click     *)
    ELSIF ch=220c THEN put(0,0,266c); put(0,0,267c)    (* F1: a click (the OneChipBook's keyboard has  *)
    ELSIF ch=221c THEN put(0,0,266c)                   (* F2: button down   no Ins/Home/End/PgUp/PgDn) *)
    ELSIF ch=222c THEN put(0,0,267c)                   (* F3: button up     *)
    ELSIF ch=223c THEN IF step<64 THEN step:=step*4 END   (* F4: coarser *)
    ELSIF ch=224c THEN IF step>1  THEN step:=step DIV 4 END (* F5: finer *)
    ELSIF ch=33c THEN                                    (* ESC: a terminal key sequence *)
      ch:=get();
      IF (ch='[') OR (ch='O') THEN
        num:=0; ch:=get();
        WHILE ((ch>='0') & (ch<='9')) OR (ch=';') DO
          IF ch=';' THEN num:=0 ELSE num:=num*10+ORD(ch)-ORD('0') END;
          ch:=get()
        END;
        (* raw ANSI (a terminal in raw mode): arrows by the current step *)
        CASE ch OF
        |'A': put(0, step,0c)
        |'B': put(0,-step,0c)
        |'C': put( step,0,0c)
        |'D': put(-step,0,0c)
        |'H': put(0,0,266c)                           (* Home: button down *)
        |'F': put(0,0,267c)                           (* End:  button up   *)
        |'~': IF (num=1) OR (num=7) THEN put(0,0,266c)
              ELSIF (num=4) OR (num=8) THEN put(0,0,267c)
              END
        ELSE                                          (* an unknown sequence: dropped *)
        END
      ELSE
        put(0,0,33c); put(0,0,ch)                     (* a lone ESC and whatever followed *)
      END
    ELSE
      put(0,0,ch)
    END
  END
END keyboard;

VAR
  r   : INTEGER;
  name: STRING;
  str : ARRAY [0..63] OF CHAR;
  i,j : INTEGER;
  dir : fs.FILE;

BEGIN
  tsk.get_str(tsk.key,name);
  IF NOT tsk.done THEN HALT(tsk.error) END;
  ASSERT(name[0]='/');
  dir:=fs.root(); i:=1;      (* 2026-11-24: osFiles.root is a function in this world *)
  LOOP
    j:=0;
    WHILE (name[i]#'/') & (name[i]#0c) DO str[j]:=name[i]; INC(i); INC(j) END;
    str[j]:=0c;
    r:=fs.open(dir,file,str,{});
    IF r#0 THEN HALT(r) END;
    IF name[i]=0c THEN EXIT END;
    dir:=file; INC(i);
  END;
  beg:=0; end:=0; last:=0; next:=1;
  app:=FALSE; rel:=TRUE; keys:={};
  os.ini_signal(hei,{},0);
  r:=os.make_process(prs,keyboard,300);
  IF r#0 THEN HALT(r) END;
  os.start(prs);
  r:=os.make_process(prs,mouse,300);
  IF r#0 THEN HALT(r) END;
  os.start(prs);
  put(240,180,0c);                                    (* the pointer starts mid-screen, not at a corner *)
END pedMouse.
