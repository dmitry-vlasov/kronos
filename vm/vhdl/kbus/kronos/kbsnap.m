MODULE kbsnap; (* snapshots of the bus node for a card whose bus does not answer -- 2026-11-29 *)
(* kbsnap [file=F] [n=N] [secs=S]   N times (default 6): wait S seconds (default 10), then APPEND
   to F (default /usr1/kbsnap.txt) the time, a CPU-speed probe, the node's registers
   (I/O 0E0h..0EBh, as kbregs prints them; reading changes nothing) and kbusd's counters
   (the CONTROLs behind `kbusd stat`). The file is opened, written and closed per snapshot,
   so whatever was written survives a reload. Run in the foreground at the end of rc.@, it
   shows what a card that refuses every bus packet saw, read back later from a boot that works.
   ID reads 0 while the node is held in reset (kbus_alive: no BCLK). *)
IMPORT  SYSTEM;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  bio: BIO;
IMPORT  arg: tskArgs;
IMPORT  str: Strings;
IMPORT  tim: Time;

PROCEDURE inp(reg: INTEGER): INTEGER; CODE 90h END inp;

VAR buf: ARRAY [0..4095] OF CHAR;
    names: ARRAY [0..11] OF ARRAY [0..6] OF CHAR;
    fname: ARRAY [0..63] OF CHAR;
    fs: STRING;
    n, secs, t0, t1, y, mo, d, h, mi, s: INTEGER;
    f: bio.FILE;

PROCEDURE ctl(op, len: INTEGER; VAL what: ARRAY OF CHAR);
  VAR k: bio.FILE; r: req.REQUEST; c: ARRAY [0..5] OF INTEGER; j: INTEGER;
BEGIN
  bio.open(k, "/dev/kbo0", "w");
  IF NOT bio.done THEN str.append(buf, '%s: no driver (%s)\n', what, bio.ename); RETURN END;
  FOR j := 0 TO 5 DO c[j] := -1 END;
  r.op := req.CONTROL + op*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := len;
  bio.doio(k, r);
  IF r.res = err.ok THEN
    str.append(buf, '%s: %d %d %d %d %d %d\n', what, c[0], c[1], c[2], c[3], c[4], c[5])
  ELSE str.append(buf, '%s: CONTROL failed %h\n', what, r.res)
  END;
  bio.close(k)
END ctl;

PROCEDURE save;
BEGIN
  bio.open(f, fname, "w");
  IF NOT bio.done & (bio.error = err.no_entry) THEN
    bio.create(f, "", "w", 1);
    IF bio.done THEN bio.link(f, fname, "") END
  END;
  IF NOT bio.done THEN RETURN END;
  bio.seek(f, 0, 2);
  bio.write(f, SYSTEM.ADR(buf), str.len(buf));
  bio.close(f)
END save;

PROCEDURE loop;
  VAR round, i: INTEGER;
BEGIN
  FOR round := 1 TO n DO
    tim.delay(secs, tim.sec);
    tim.unpack(tim.time(), y, mo, d, h, mi, s);
    t0 := tim.sys_time(tim.milisec);
    FOR i := 1 TO 1000000 DO t1 := i END;            (* the speed probe: ms for a million rounds *)
    t1 := tim.sys_time(tim.milisec) - t0;
    str.print(buf, '=== kbsnap %d/%d  clock %d-%02d-%02d %02d:%02d.%02d  uptime %d s  probe %d ms\n',
              round, n, y, mo, d, h, mi, s, tim.sys_time(tim.sec), t1);
    FOR i := 0 TO 11 DO
      str.append(buf, '%$2h %-7s %$8h\n', 0E0h + i, names[i], inp(0E0h + i))
    END;
    ctl(1, 24, 'sent retries givenup received dups ringfull');
    ctl(2, 20, 'failed: noTXDONE refused notacked aborted busystuck');
    ctl(3, 20, 'aborts: noword rxbusy gntwd cancelled first');
    ctl(4, 20, 'ip: in dropped bad out failed');
    ctl(5, 4,  'console drops');
    ctl(6, 12, 'palette: sent failed received');
    save
  END
END loop;

BEGIN
  bio.check_io(FALSE);
  names[0]:="ID";    names[1]:="STAT";  names[2]:="CTL";    names[3]:="ACK";
  names[4]:="CHMASK"; names[5]:="KNOCK"; names[6]:="TXHDR"; names[7]:="RXHDR";
  names[8]:="ERRCNT"; names[9]:="TXABT"; names[10]:="TXDMA"; names[11]:="STGWIN";
  IF arg.string("file", fs) THEN str.copy(fname, fs) ELSE str.copy(fname, "/usr1/kbsnap.txt") END;
  IF NOT arg.number("n", n) THEN n := 6 END;
  IF NOT arg.number("secs", secs) THEN secs := 10 END;
  (* runs in the caller's process: a task started with & from the boot profile dies with
     the profile's shell, and a resident task's own process could not write the file
     (tried 2026-11-29) -- so rc.@ runs it in the foreground, last *)
  loop
END kbsnap.
