MODULE scrunlock; (* 2026-11-25: release the screen driver's lock (req.UNLOCK on $SCR).
                     The IGD480 driver lets one program at a time LOCK the screen (Screen.m
                     does it on first use, its finaliser unlocks); a ped that cannot finish
                     -- its mouse process waits in busmouse for ever -- keeps the lock, and
                     every later ped HALTs with 82h "busy". *)

IMPORT  bio: BIO;
IMPORT  req: defRequest;
IMPORT  env: tskEnv;
IMPORT  tty: Terminal;

VAR f: bio.FILE; r: req.REQUEST; s: STRING;

BEGIN
  env.get_str(env.screen,s);
  IF NOT env.done THEN tty.print('scrunlock: no $SCR (error %$8h)\n', env.error); HALT(1) END;
  bio.open(f,s,'rw');
  IF NOT bio.done THEN tty.print('scrunlock: cannot open %s (error %$8h)\n', s, bio.error); HALT(1) END;
  r.op:=req.UNLOCK; r.buf:=NIL; r.len:=0; r.pos:=0; r.ofs:=0;
  bio.doio(f,r);
  IF bio.done THEN tty.print('scrunlock: %s unlocked\n', s)
  ELSE tty.print('scrunlock: UNLOCK failed (error %$8h)\n', bio.error) END;
  bio.close(f)
END scrunlock.
