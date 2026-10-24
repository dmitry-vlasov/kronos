MODULE kbtest; (* the interprocessor bus from the Kronos -- 2026-10-24 *)

(* Talks to the bus node of the OneChipBook bitstream built with WITH_KBUS
   (doc/BUS.md section 8): nine registers in the I/O page at 0E0h..0E8h and a
   data window at 7F4000h, where every write sends the next payload word and
   every read takes the next received one. The partner is the 20K's bench
   exerciser (node 1): it checks every packet we send against kbus_pattern and
   sends us its own, which we check the same way.

     kbtest            send 1000 packets to node 1, receive what node 1 sends
     kbtest n=20000    more
     kbtest rx         receive only (and count), for about ten seconds
     kbtest regs       print the registers and stop
     kbtest pat        print four pattern words (to compare with kbus_pattern)

   Transmit is unbuffered on this node: each write to the window is held until
   the bus has taken the word -- and the bus waits only 64 bus clocks (~5 us)
   for the next one before it aborts the packet. So the payload is computed
   into buf FIRST and then moved to the window with one block move; computing
   each word just before writing it (the first version) aborted every packet
   with data. A packet the other side refuses is retried, up to eight times. *)

IMPORT  sys: SYSTEM;
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
IMPORT  low: lowLevel;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;

CONST ID = 0E0h; STAT = 0E1h; CTL = 0E2h; ACK = 0E3h; CHMASK = 0E4h;
      KNOCK = 0E5h; TXHDR = 0E6h; RXHDR = 0E7h; ERRCNT = 0E8h;
      ME = 0;  PEER = 1;

TYPE  WORDP = POINTER TO INTEGER;

VAR   win: WORDP;
      n, sent, sfail, retries, got, bad, wrong, dup, guard: INTEGER;
      lastseq: ARRAY [0..15] OF INTEGER;
      buf: ARRAY [0..255] OF INTEGER;                   (* the payload being sent *)

PROCEDURE bit(x,i: INTEGER): BOOLEAN;
BEGIN RETURN i IN BITSET(x) END bit;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;    (* bits lo..lo+width-1 of x *)
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF    width = 2 THEN s := s * {0..1}
  ELSIF width = 4 THEN s := s * {0..3}
  ELSE                 s := s * {0..7}
  END;
  RETURN INTEGER(s)
END field;

PROCEDURE xorshift(s: BITSET): BITSET;           (* v^=v<<13; v^=v>>17; v^=v<<5 *)
BEGIN                                            (* (BITSET shifts rotate: mask) *)
  s := s / ((s<<13) * {13..31});
  s := s / ((s>>17) * {0..14});
  s := s / ((s<<5)  * {5..31});
  RETURN s
END xorshift;

(* THE test pattern, identical to kbus_pattern in vm/vhdl/kbus/rtl/kbus_pkg.vhdl:
   seed = SRC & SEQ & CHAN & IDX xor A5C3961Eh (1 if that is 0), xorshift twice *)
PROCEDURE pattern(src,seq,chan,idx: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := ((BITSET(src)<<28) * {28..31}) + ((BITSET(seq)<<24) * {24..27})
     + ((BITSET(chan)<<16) * {16..23}) + (BITSET(idx) * {0..15});
  s := s / ((BITSET(0A5C3h)<<16) + BITSET(961Eh));
  IF s = {} THEN s := {0} END;
  RETURN INTEGER(xorshift(xorshift(s)))
END pattern;

PROCEDURE header(dst,chan,len,seq: INTEGER): INTEGER;
BEGIN
  RETURN INTEGER( ((BITSET(seq)<<24) * {24..27}) + ((BITSET(len)<<16) * {16..23})
                + ((BITSET(chan)<<8) * {8..15}) + ((BITSET(dst)<<4) * {4..7})
                + (BITSET(ME) * {0..3}) )
END header;

(* one received packet, if there is one: read it, check it, free the buffer *)
PROCEDURE rx(): BOOLEAN;
  VAR st,h,src,dst,chan,len,seq,i,w: INTEGER; ok: BOOLEAN;
BEGIN
  st := inp(STAT);
  IF NOT bit(st,4) THEN RETURN FALSE END;               (* RX_PKT *)
  h := inp(RXHDR);
  src := field(h,0,4); dst := field(h,4,4); chan := field(h,8,8);
  len := field(h,16,8); seq := field(h,24,4);
  ok := bit(st,7) & (dst = ME);                         (* RX_OK, and really for us *)
  FOR i := 0 TO len-1 DO
    w := win^;
    IF w # pattern(src,seq,chan,i) THEN ok := FALSE END
  END;
  out(ACK, 2);                                          (* free the receive buffer *)
  IF NOT bit(st,7) THEN INC(bad)
  ELSIF NOT ok THEN INC(wrong)
  ELSIF lastseq[src] = seq THEN INC(dup)
  ELSE INC(got); lastseq[src] := seq
  END;
  RETURN TRUE
END rx;

PROCEDURE pause(k: INTEGER);                            (* and keep receiving *)
  VAR i: INTEGER;
BEGIN
  FOR i := 1 TO k DO IF rx() THEN END END
END pause;

(* one packet to node PEER; TRUE when acknowledged *)
PROCEDURE send(chan,len,seq: INTEGER): BOOLEAN;
  VAR st,i,try,res: INTEGER;
BEGIN
  FOR i := 0 TO len-1 DO buf[i] := pattern(ME,seq,chan,i) END;
  FOR try := 1 TO 8 DO
    guard := 0;
    WHILE bit(inp(STAT),0) & (guard < 100000) DO IF rx() THEN END; INC(guard) END;
    out(TXHDR, header(PEER,chan,len,seq));
    IF len > 0 THEN low.move(win, sys.ADR(buf), len) END;    (* one block move *)
    guard := 0;
    LOOP
      st := inp(STAT);
      IF bit(st,1) OR (guard >= 100000) THEN EXIT END;   (* TX_DONE *)
      IF rx() THEN END; INC(guard)
    END;
    res := field(st,2,2);
    out(ACK, 1);
    IF bit(st,1) & (res = 0) THEN RETURN TRUE END;
    INC(retries);
    pause(50*try)
  END;
  RETURN FALSE
END send;

PROCEDURE regs;
BEGIN
  std.print('ID %$4h  STAT %$8h  CTL %$2h  CHMASK %$4h  KNOCK %$8h  RXHDR %$8h  ERRCNT %$8h\n',
            inp(ID) MOD 10000h, inp(STAT), inp(CTL) MOD 100h, inp(CHMASK) MOD 10000h,
            inp(KNOCK), inp(RXHDR), inp(ERRCNT))
END regs;

PROCEDURE word(w: ARRAY OF CHAR): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  FOR i := 0 TO HIGH(arg.words) DO IF arg.words[i] = w THEN RETURN TRUE END END;
  RETURN FALSE
END word;

VAR i: INTEGER;

BEGIN
  win := sys.ADDRESS(7F4000h);
  IF arg.flag('-','-') OR word("help") THEN
    std.print('kbtest [n=COUNT] | rx | regs   -- the interprocessor bus, node 0 -> node 1\n');
    HALT
  END;
  IF word("pat") THEN                                    (* the pattern, for checking *)
    std.print('pat %$8h %$8h %$8h %$8h\n', pattern(0,0,16,0), pattern(1,9,31,1),
              pattern(15,15,255,65535), pattern(0,5,20,63));
    HALT
  END;
  IF inp(ID) MOD 10000h # 0160h THEN
    std.print('kbtest: ID register reads %$4h, expected 0160 (node 0, rx buffered, master)\n',
              inp(ID) MOD 10000h);
    std.print('        -- is the WITH_KBUS bitstream flashed?\n');
    HALT(1)
  END;
  IF word("regs") THEN regs; HALT END;
  FOR i := 0 TO 15 DO lastseq[i] := -1 END;
  sent := 0; sfail := 0; retries := 0; got := 0; bad := 0; wrong := 0; dup := 0;
  out(CHMASK, 0FFFFh);                                   (* every channel open *)
  out(ACK, 0Fh);                                         (* clear old flags *)
  out(CTL, 8);                                           (* ARM, no interrupts *)
  IF word("rx") THEN
    pause(2000000)
  ELSE
    IF NOT arg.number("n",n) THEN n := 1000 END;
    FOR i := 0 TO n-1 DO
      IF send(16 + i MOD 16, i MOD 64, i MOD 16) THEN INC(sent) ELSE INC(sfail) END
    END;
    pause(20000)
  END;
  std.print('sent %d ok, %d given up (%d retries); received %d good, %d bad, %d wrong, %d dup\n',
            sent, sfail, retries, got, bad, wrong, dup);
  regs
END kbtest.
