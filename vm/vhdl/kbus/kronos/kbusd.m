MODULE kbusd; (* the interprocessor bus as two Excelsior devices -- 2026-10-25 *)

(* Start once per boot (as NETslip):   kbusd
   It registers two special devices with the file system and takes interrupt
   line 3 (vector 13h) from the bus node of the WITH_KBUS host (doc/BUS.md 8):

     kbo0  WRITE:  word 0 = address, words 1.. = payload. Up to 255 payload
           words make one packet; a longer write is split into 255-word
           packets to the same address with consecutive SEQs (bulk: one call
           for a whole frame). A packet that fails all its tries ends the
           write: len = the bytes really sent (address word included).
           CONTROL 1 (bio.doio, op = 7 + 1*256) copies the driver's counters
           into buf: sent, retries, given up, received, duplicates dropped,
           ring-full events (6 words).
             address bits  3..0  destination node
                     bits 15..8  channel (16..255 are for programs)
                     bit  31     "use my SEQ": bits 27..24 are the sequence
                                 number to send (tests); otherwise the driver
                                 numbers the messages to each destination
           the request length must be a multiple of 4 and at least 4.
     kbi0  READ waits for the next message and returns word 0 = the header as
           received (bits 3..0 source, 7..4 destination, 15..8 channel,
           23..16 payload words, 27..24 sequence) and its payload words;
           a buffer shorter than the message gets as many words as fit.
           READY = bytes of the next message (0 = none); WAIT = until one.
     kbi1  the same for channel CONCH = 5 alone, the console (SIOkbus/TT2KB on
           the far side, kterm on this one; 2026-11-24): its own ring, which
           DROPS when full instead of refusing, so a terminal nobody reads can
           never stall the bus. CONTROL 5 on kbo0 = the drops (1 word).
     the clock (channel TIMECH = 6, inside kbusd, 2026-11-24): a card has no
           RTC, so at start it asks node 0 -- payload (0, 0) -- up to TTRIES
           times, TWAIT s apart, until a reply (1, time) comes; the host
           answers every request with its own Time.time(); the card sets its
           clock with Time.set_time and says so. The host's clock comes from
           its DS3231 through io2 gettime (XD.doio re-reads it on every disk
           access), so the cards follow the host, right or wrong. XD.doio does
           the same on a card, so set_time alone lasts until the next disk
           access: a card with the SOFT CLOCK (I/O 30h-36h, 36h reads 5Ch;
           tang_nano_20k/src/soft_clock.vhdl) gets the six fields written and
           committed too, and its gettime runs on from the host's time.
     the palette (channel PALCH = 7, inside kbusd, 2026-11-24, GPU.md 14): the
           IGD480's 16 PALET words live in the card's igd_regs (memory
           1F0010h..), but the palette RAM that colours the card's pixels is
           the host's (video_in, I/O 040h/041h). On a card kbusd polls PALSTAT
           (1F0021h) every tick; when a word was written it clears the flag,
           reads the 16 words and sends them to node 0. On the host kbusd
           decodes each word's three nibbles through the driver's `ptrans`
           (complement + bit reverse, an involution), widens 4 to 6 bits and
           writes entries 0..15 of the palette RAM. -p turns the poll off (a
           card whose bitstream has no igd_regs). CONTROL 6 = sent, failed,
           received (3 words); `kbusd stat` prints them.
           The 256-colour palette (2026-11-27, DOOM): a card program writes
           the MAILBOX at PALBOX = 1B7F00h (the top of the spare GPU region,
           uncached): +2..+193 the 768 bytes R,G,B of entries 0..255 (8 bits
           each, byte 0 = bits 7..0 of a word, pcc's order), then +1 a new
           sequence number, then +0 PALMAGIC. The card's kbusd reads +0/+1
           every tick (the CPU reads that region only with GPU_WIN open --
           the program opens it; closed, the box reads 0 = nothing) and on a
           new sequence sends the 192 words as ONE packet; the host loads all
           256 entries with the top 6 bits of each byte. The payload length
           tells the two kinds apart (16 or 192 words).

   Two names because the file system holds a device's lock for the whole of a
   request: a reader waiting on kbi0 must not block a writer on kbo0.

   Receive: the interrupt copies each packet from the window into a ring of
   NSLOT messages and frees the node's buffer (that also drops the level
   interrupt). A full ring switches the receive interrupt off and leaves the
   packet in the node; the bus then refuses senders until a reader makes room
   (flow control -- nothing is lost). A retried packet (header bit 28, the
   RETRY flag, set by `packet` on every try but the first) that repeats the
   last SEQ seen from its source is a copy whose acknowledge was lost, and is
   dropped. The flag matters: a packet the sender gave up on still consumed
   its SEQ, so after 16n lost packets in a row the next good one carries the
   dropped one's number -- without the flag it was dropped as a duplicate too
   (2026-11-24: 47 refused console packets, then one gpud reply lost).
   Send: in the writer's process. This node transmits unbuffered and the bus
   waits only 64 BCLK (~5 us) for each word, so the payload goes into the
   window with ONE block move, with interrupts off for that move -- straight
   from the caller's buffer since 2026-11-23 (it used to be copied into tbuf
   first: at ~1 us a word for either move on this machine, that copy was
   half of a frame's cost on the bus; GPU.md 7). On a host with the DMA fill
   (kbus_txfill: TXDMA reads back DAh in its top byte) a payload that lies in
   the STAGING WINDOW (word addresses from 7F0000h: the SDRAM above RAM_TOP,
   uncached, opened by this driver at start) is not moved at all: TXHDR, then
   TXDMA = length and source, and the node fetches the words itself while the
   CPU is free. Anything below RAM_TOP may sit dirty in the write-back cache,
   so it still goes through the CPU's move. -m forces the move for everything.

   A refusal (the receiver's ring is full) is flow control, not an error: it
   is retried for up to BUSY tries (~1 s) before the TRIES budget is touched.
   Device nodes: kbusd makes /dev/kbo0 and /dev/kbi0 itself when they are
   missing (that needs the superuser once per system disk; by hand:
   `mknode /dev/kbo0 kbo0`, `mknode /dev/kbi0 kbi0`). Use the nodes: the
   ":kbo0" form fails (2026-10-25: 87h on every write, garbage from CONTROL).
   `kbusd stat [KBO0]` prints the node's registers and the driver's counters
   (KBO0 = a path to the kbo0 node, default /dev/kbo0): sent, retries, given
   up, received, duplicates, ring full, and the failed tries by reason.
   Options for measurements: -n leaves interrupts on during a send, -c skips
   the warm-up before each header (see `packet`).

   IP (2026-10-25): kbusd is also the netdrv link driver "kb0", so the kernel's
   ip binds to the bus as it binds to NETslip's sl0 (`kbnet` does the binding).
   An IP frame (<= MTU 576 bytes, ip's receive buffer size) travels as ONE
   packet on channel IPCH = 1; its length comes from the IP header. Bus node N
   is 10.0.0.(N+1); a frame for any other address goes to node 0, the host.
   Receive follows NETslip: the interrupt copies the frame into a ring of NIPB
   and ends with nos.switch (a tail call -- it never returns), a realtime
   process hands it to ip's alloc, an ordinary process calls input. A full IP
   ring DROPS the frame (IP tolerates loss) instead of refusing, so a kbi0
   reader that is not reading can never block IP, nor IP block kbi0. Transmit
   runs in the caller's process; `txlock` keeps it and kbo0 writes apart.  *)

IMPORT  SYSTEM;
IMPORT  cod: defCodes;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  os : osKernel;
IMPORT  fs : osFiles;
IMPORT  env: tskEnv;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;
IMPORT  low: lowLevel;
IMPORT  bio: BIO;
IMPORT  nos: netKernel;
IMPORT  drv: netdrv;
IMPORT  tim: Time;

TYPE ADDRESS = SYSTEM.ADDRESS;
     PAL = ARRAY [0..15] OF INTEGER;             (* the IGD480's 16 PALET words *)

CONST ID = 0E0h; STAT = 0E1h; CTL = 0E2h; ACK = 0E3h; CHMASK = 0E4h;
      TXHDR = 0E6h; RXHDR = 0E7h; ERRCNT = 0E8h; TXABT = 0E9h;  (* TXABT: ID version >= 2 *)
      TXDMA = 0EAh; STGWIN = 0EBh;             (* kbus_txfill on the host: the DMA fill, the staging window *)
      STG = 7F0000h;                           (* a source at/above it is in the window: uncached, DMA-able *)
      IE_RX = 2; ARM = 8;                      (* CTL bits *)
      VECTOR = 13h * 2;                        (* interrupt line 3 -> Ipt 13h *)
      NSLOT = 8;
      IPCH = 1;                                (* the channel IP rides on *)
      CONCH = 5;                               (* the console: its own ring, kbi1 *)
      TIMECH = 6;                              (* the clock: a card asks, the host answers *)
      PALCH  = 7;                              (* the palette: a card sends its 16 PALET words, the host loads them *)
      IGDPAL = 1F0010h;                        (* the card's igd_regs: the 16 PALET words ... *)
      IGDSTAT = 1F0021h;                       (* ... and PALSTAT: bit 0 = written since the last clear *)
      PALBOX = 1B7F00h;                        (* the 256-colour mailbox: magic, sequence, 192 words of RGB bytes *)
      PALMAGIC = 50414C38h;                    (* "PAL8" *)
      PALW = 192;                              (* 256 x 3 bytes *)
      PALA = 40h; PALD = 41h; VSTATUS = 42h;   (* the host's video_in: PAL_ADDR, PAL_DATA (R 17..12, G 11..6, B 5..0), bit 16 of VSTATUS = present *)
      ptrans = ARRAY OF INTEGER                (* the IGD480 driver's nibble code: complemented and bit-reversed *)
               { 0Fh,07h,0Bh,03h,0Dh,05h,09h,01h,0Eh,06h,0Ah,02h,0Ch,04h,08h,00h };
      TTRIES = 6;                              (* a card's requests (a minute: the host may still be booting) ... *)
      TWAIT  = 10;                             (* ... this many seconds apart *)
      SCLK = 30h;                              (* the soft clock: year month day hour min sec, 36h commit / marker *)
      MTU  = 576;                              (* = ip's receive buffers *)
      NIPB = 4;                                (* IP frames between interrupt and input *)
      TRIES = 8;
      BUSY = 1000;                             (* refusals waited out, ~1 ms each *)

VAR win  : ADDRESS;                            (* the data window, 7F4000h *)
    me   : INTEGER;                            (* this node's number *)
    ring : ARRAY [0..NSLOT-1] OF ARRAY [0..255] OF INTEGER;
    rlen : ARRAY [0..NSLOT-1] OF INTEGER;      (* words, header included *)
    head, tail, count: INTEGER;                (* count: written with interrupts off *)
    rxoff: BOOLEAN;                            (* the ring was full: IE_RX is off *)
    cring: ARRAY [0..NSLOT-1] OF ARRAY [0..255] OF INTEGER;   (* channel CONCH: kbi1 *)
    clen : ARRAY [0..NSLOT-1] OF INTEGER;
    chead, ctail, ccount, cdrop: INTEGER;
    crdy : os.signal_rec;
    tmsg : ARRAY [0..1] OF INTEGER;            (* a TIMECH payload: kind, time *)
    treq : INTEGER;                            (* the node that asked for the time, -1 none *)
    tgot : INTEGER;                            (* the time a reply brought, -1 none *)
    tsig : os.signal_rec;                      (* wakes timeproc *)
    tp   : os.process;
    tsynced: BOOLEAN;
    pmsg : ARRAY [0..PALW-1] OF INTEGER;       (* a PALCH payload: 16 PALET words or 192 words of RGB bytes ... *)
    plen : INTEGER;                            (* ... this many *)
    pbuf : ARRAY [0..PALW-1] OF INTEGER;       (* palproc's copy (global: its stack is 512 words) *)
    boxseq: INTEGER;                           (* the mailbox sequence last sent *)
    pgot : BOOLEAN;                            (* one arrived (the interrupt sets it, palproc takes it) *)
    psig : os.signal_rec;                      (* wakes palproc *)
    pp   : os.process;
    nopal: BOOLEAN;                            (* -p: no PALSTAT poll on this card *)
    hasvid: BOOLEAN;                           (* the host's video_in is here (VSTATUS bit 16) *)
    palsent, palfail, palgot: INTEGER;         (* CONTROL 6 *)
    rdy  : os.signal_rec;                      (* one send per queued message *)
    lastseq: ARRAY [0..15] OF INTEGER;         (* duplicate filter, per source *)
    txseq  : ARRAY [0..15] OF INTEGER;         (* next SEQ, per destination *)
    txn, txretry, txfail, rxn, rxdup, rxfull: INTEGER;   (* the CONTROL 1 order *)
    abt: ARRAY [0..4] OF INTEGER;     (* aborted tries by TXABT: 0 no word from the CPU,
                                         1 receiver held RDY#, 2 grant withdrawn,
                                         3 cancelled; 4 of them before the first word *)
    hasabt: BOOLEAN;                  (* the bitstream has TXABT *)
    hasdma, nodma: BOOLEAN;           (* the bitstream has the DMA fill; -m: do not use it *)
    why: ARRAY [0..4] OF INTEGER;     (* failed tries: 0 no TX_DONE, 1 refused,
                                         2 not acknowledged, 3 aborted, 4 TX_BUSY stuck *)
    driver, ipted: ADDRESS;                    (* the interrupt coroutine *)
    wsp  : ARRAY [0..255] OF INTEGER;
    oldv0, oldv1: SYSTEM.WORD;                 (* the vector we replaced *)
    park : os.signal_rec;
    nodi : BOOLEAN;                            (* -n: leave interrupts on during the move *)
    cold : BOOLEAN;                            (* -c: do NOT warm the move up (for comparison) *)
    scratch: INTEGER;
    txlock : os.signal_rec;                    (* one sender at a time: kbo0 or IP *)

    (* IP: the netdrv side, after NETslip *)
    iprot  : ARRAY [0..255] OF RECORD          (* what ip installed, by protocol *)
               used   : BOOLEAN;
               alloc  : drv.allocproc;
               input  : drv.inputproc;
               move   : drv.moveproc;
               next   : drv.nextproc;
               ready  : drv.readyproc;
               channel: SYSTEM.WORD
             END;
    refdrv : drv.REFDOIO;
    ipring : ARRAY [0..NIPB-1] OF ARRAY [0..MTU-1] OF CHAR;
    iplen  : ARRAY [0..NIPB-1] OF INTEGER;     (* words received; -1 = free *)
    ipin, ipout: INTEGER;
    im     : nos.process;                      (* realtime: frame -> drv.BUFFER *)
    idsg   : os.signal_rec;                    (* wakes `indone` *)
    ind    : os.process;
    alist  : drv.BUFFER;                       (* buffers waiting for input() *)
    ipbuf  : ARRAY [0..MTU-1] OF CHAR;         (* the frame being sent *)
    ipc    : ARRAY [0..4] OF INTEGER;          (* in, dropped (ring full), bad, out, failed *)
    ipup   : BOOLEAN;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);        CODE 91h END out;
PROCEDURE di(): BITSET;  CODE cod.getm cod.copt 3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;
PROCEDURE transfer(VAR f,t: ADDRESS); CODE cod.tra END transfer;

PROCEDURE bit(x,i: INTEGER): BOOLEAN;
BEGIN RETURN i IN BITSET(x) END bit;

PROCEDURE field(x,lo,width: INTEGER): INTEGER;
  VAR s: BITSET;
BEGIN
  s := BITSET(x)>>lo;
  IF    width = 4 THEN s := s * {0..3}
  ELSE                 s := s * {0..7}
  END;
  RETURN INTEGER(s)
END field;

(* ---------------------------------------------------------------- receive *)

PROCEDURE interrupt;
  VAR st,h,n,src,seq: INTEGER;
BEGIN
  LOOP
    st := inp(STAT);
    IF bit(st,4) THEN                                   (* RX_PKT *)
      h := inp(RXHDR); n := field(h,16,8);
      IF (field(h,8,8) = IPCH) & ipup THEN              (* IP: never refused *)
        src := field(h,0,4); seq := field(h,24,4);
        IF (lastseq[src] = seq) & bit(h,28) THEN
          INC(rxdup); out(ACK, 2)
        ELSE
          lastseq[src] := seq;
          IF (iplen[ipin] < 0) & (n > 4) & (n <= MTU DIV 4) THEN
            low.move(SYSTEM.ADR(ipring[ipin]), win, n);
            iplen[ipin] := n; ipin := (ipin + 1) MOD NIPB; INC(ipc[0]);
            out(ACK, 2);
            nos.switch(im, ipted)                       (* a tail call: never returns *)
          ELSE
            INC(ipc[1]); out(ACK, 2)                    (* ring full or not a frame *)
          END
        END
      ELSIF field(h,8,8) = CONCH THEN                     (* the console: dropped when full *)
        src := field(h,0,4); seq := field(h,24,4);
        IF (lastseq[src] = seq) & bit(h,28) THEN
          INC(rxdup)
        ELSE
          lastseq[src] := seq;
          IF ccount < NSLOT THEN
            cring[ctail][0] := h;
            IF n > 0 THEN low.move(SYSTEM.ADR(cring[ctail][1]), win, n) END;
            clen[ctail] := n + 1;
            ctail := (ctail + 1) MOD NSLOT; INC(ccount); INC(rxn);
            os.send(crdy)
          ELSE INC(cdrop)
          END
        END;
        out(ACK, 2)
      ELSIF field(h,8,8) = TIMECH THEN                    (* the clock: handled here *)
        src := field(h,0,4); lastseq[src] := field(h,24,4);
        IF n >= 2 THEN
          low.move(SYSTEM.ADR(tmsg), win, 2);
          IF tmsg[0] = 0 THEN treq := src
          ELSIF (tmsg[0] = 1) & (tmsg[1] >= 0) THEN tgot := tmsg[1] END
        END;
        out(ACK, 2);
        os.send(tsig)
      ELSIF field(h,8,8) = PALCH THEN                     (* the palette: handled here *)
        src := field(h,0,4); lastseq[src] := field(h,24,4);
        IF n = PALW THEN low.move(SYSTEM.ADR(pmsg), win, PALW); plen := PALW; pgot := TRUE
        ELSIF n >= 16 THEN low.move(SYSTEM.ADR(pmsg), win, 16); plen := 16; pgot := TRUE
        END;
        out(ACK, 2);
        os.send(psig)
      ELSIF count < NSLOT THEN
        src := field(h,0,4); seq := field(h,24,4);
        IF (lastseq[src] = seq) & bit(h,28) THEN
          INC(rxdup)                                    (* a retry we already have *)
        ELSE
          lastseq[src] := seq;
          ring[tail][0] := h;
          IF n > 0 THEN low.move(SYSTEM.ADR(ring[tail][1]), win, n) END;
          rlen[tail] := n + 1;
          tail := (tail + 1) MOD NSLOT; INC(count); INC(rxn);
          os.send(rdy)
        END;
        out(ACK, 2)                                     (* free the node: irq drops *)
      ELSE
        out(CTL, ARM); rxoff := TRUE; INC(rxfull)      (* full: refuse until read *)
      END
    END;
    transfer(driver, ipted)
  END
END interrupt;

PROCEDURE take(VAR r: req.REQUEST);
  VAR m: BITSET; w,n: INTEGER;
BEGIN
  IF (r.pos MOD 4 # 0) OR (r.len < 4) THEN r.res := err.bad_parm; RETURN END;
  IF os.wait_del(-1, rdy) # 0 THEN r.res := err.ipted_op; RETURN END;
  w := rlen[head]; n := r.len DIV 4;
  IF n > w THEN n := w END;
  low.move(r.buf + r.pos DIV 4, SYSTEM.ADR(ring[head]), n);
  r.len := n * 4;
  m := di();
    head := (head + 1) MOD NSLOT; DEC(count);
    IF rxoff THEN rxoff := FALSE; out(CTL, IE_RX + ARM) END;
  ei(m)
END take;

PROCEDURE in_doio(VAR r: req.REQUEST);
BEGIN
  r.res := err.ok;
  CASE r.op MOD 256 OF
  |req.NOP:
  |req.READ:  take(r)
  |req.READY: IF count > 0 THEN r.len := rlen[head] * 4 ELSE r.len := 0 END
  |req.WAIT:  IF os.wait_del(-1, rdy) = 0 THEN os.send(rdy) ELSE r.res := err.ipted_op END
  ELSE        r.res := err.inv_op
  END
END in_doio;

PROCEDURE ctake(VAR r: req.REQUEST);           (* kbi1: the console ring *)
  VAR m: BITSET; w,n: INTEGER;
BEGIN
  IF (r.pos MOD 4 # 0) OR (r.len < 4) THEN r.res := err.bad_parm; RETURN END;
  IF os.wait_del(-1, crdy) # 0 THEN r.res := err.ipted_op; RETURN END;
  w := clen[chead]; n := r.len DIV 4;
  IF n > w THEN n := w END;
  low.move(r.buf + r.pos DIV 4, SYSTEM.ADR(cring[chead]), n);
  r.len := n * 4;
  m := di();
    chead := (chead + 1) MOD NSLOT; DEC(ccount);
  ei(m)
END ctake;

PROCEDURE con_doio(VAR r: req.REQUEST);
BEGIN
  r.res := err.ok;
  CASE r.op MOD 256 OF
  |req.NOP:
  |req.READ:  ctake(r)
  |req.READY: IF ccount > 0 THEN r.len := clen[chead] * 4 ELSE r.len := 0 END
  |req.WAIT:  IF os.wait_del(-1, crdy) = 0 THEN os.send(crdy) ELSE r.res := err.ipted_op END
  ELSE        r.res := err.inv_op
  END
END con_doio;

(* ---------------------------------------------------------------- transmit *)

(* one packet of n words from src (word-aligned, unchanged until it returns:
   a retry sends it again); TRUE when acknowledged *)
PROCEDURE packet(hdr,n: INTEGER; src: ADDRESS): BOOLEAN;
  VAR try,busy,st,ab,guard,res: INTEGER; m: BITSET;
BEGIN
  try := 1; busy := 0;
  WHILE try <= TRIES DO
    guard := 0;
    WHILE bit(inp(STAT),0) & (guard < 100000) DO INC(guard) END;   (* TX_BUSY *)
    IF guard >= 100000 THEN INC(why[4]) END;
    (* Warm the move up. The bus starts sending the moment the header is written
       and then waits only 64 BCLK (~128 CPU cycles) for the first payload word;
       a send reached through BIO and the file system finds lowLevel.move's code
       out of the caches, and fetching it took longer than that: 106 of 1000
       packets aborted. Moving one word to a scratch variable first brings the
       code (and the payload's first line) in: 2 of 1000. Measured on the
       board 2026-10-25. *)
    IF hasdma & NOT nodma & (n > 0) & (INTEGER(src) >= STG) THEN
      out(TXHDR, hdr);                                        (* the node fetches the words itself *)
      out(TXDMA, INTEGER(BITSET(n)<<23) + INTEGER(src))
    ELSE
      IF NOT cold THEN low.move(SYSTEM.ADR(scratch), src, 1) END;
      IF nodi THEN
        out(TXHDR, hdr);
        IF n > 0 THEN low.move(win, src, n) END
      ELSE
        m := di();
          out(TXHDR, hdr);
          IF n > 0 THEN low.move(win, src, n) END;
        ei(m)
      END
    END;
    guard := 0;
    LOOP
      st := inp(STAT);
      IF bit(st,1) OR (guard >= 100000) THEN EXIT END;           (* TX_DONE *)
      INC(guard)
    END;
    res := field(st,2,4) MOD 4;
    out(ACK, 1);
    IF bit(st,1) & (res = 0) THEN INC(txn); RETURN TRUE END;
    IF NOT bit(st,1) THEN INC(why[0]) ELSE INC(why[res]) END;
    IF bit(st,1) & (res = 3) & hasabt THEN       (* ABORTED: ask the node why *)
      ab := inp(TXABT);
      FOR guard := 0 TO 3 DO IF bit(ab,guard) THEN INC(abt[guard]) END END;
      IF field(ab,8,8) = n THEN INC(abt[4]) END
    END;
    INC(txretry);
    hdr := INTEGER(BITSET(hdr) + {28});                          (* RETRY: the next try is a copy *)
    IF bit(st,1) & (res = 1) & (busy < BUSY) THEN
      (* refused: the receiver's ring is full -- wait for its reader *)
      INC(busy); guard := 0; WHILE guard < 2000 DO INC(guard) END
    ELSE
      guard := 0; WHILE guard < 200 * try DO INC(guard) END;     (* back off *)
      INC(try)
    END
  END;
  INC(txfail);
  RETURN FALSE
END packet;

PROCEDURE send(VAR r: req.REQUEST);
  VAR a: ADDRESS; adr,dst,chan,seq,left,n,hdr,done: INTEGER; own: BOOLEAN;
BEGIN
  IF (r.pos MOD 4 # 0) OR (r.len MOD 4 # 0) OR (r.len < 4) THEN
    r.res := err.bad_parm; RETURN
  END;
  a := r.buf + r.pos DIV 4;
  adr := INTEGER(a^); a := a + 1;
  left := r.len DIV 4 - 1;
  dst := field(adr,0,4); chan := field(adr,8,8);
  own := bit(adr,31); seq := field(adr,24,4);
  done := 4;
  IF os.wait_del(-1, txlock) # 0 THEN r.res := err.ipted_op; RETURN END;
  LOOP
    n := left; IF n > 255 THEN n := 255 END;
    IF NOT own THEN seq := txseq[dst]; txseq[dst] := (seq + 1) MOD 16 END;
    hdr := INTEGER( ((BITSET(seq)<<24) * {24..27}) + ((BITSET(n)<<16) * {16..23})
                  + ((BITSET(chan)<<8) * {8..15}) + ((BITSET(dst)<<4) * {4..7})
                  + (BITSET(me) * {0..3}) );
    IF NOT packet(hdr, n, a) THEN                 (* straight from the caller's words *)
      r.len := done; r.res := err.time_out; os.send(txlock); RETURN
    END;
    INC(done, n * 4); a := a + n; DEC(left, n);
    IF own THEN seq := (seq + 1) MOD 16 END;
    IF left <= 0 THEN EXIT END
  END;
  os.send(txlock);
  r.len := done
END send;

(* ---------------------------------------------------------------- the clock *)

(* one packet of n words to dst on chan, numbered like any other; from a process *)
PROCEDURE sendw(dst,chan: INTEGER; VAR w: ARRAY OF INTEGER; n: INTEGER): BOOLEAN;
  VAR seq,hdr: INTEGER; ok: BOOLEAN;
BEGIN
  IF os.wait_del(-1, txlock) # 0 THEN RETURN FALSE END;
    seq := txseq[dst]; txseq[dst] := (seq + 1) MOD 16;
    hdr := INTEGER( ((BITSET(seq)<<24) * {24..27}) + ((BITSET(n)<<16) * {16..23})
                  + ((BITSET(chan)<<8) * {8..15}) + ((BITSET(dst)<<4) * {4..7})
                  + (BITSET(me) * {0..3}) );
    ok := packet(hdr, n, SYSTEM.ADR(w));
  os.send(txlock);
  RETURN ok
END sendw;

PROCEDURE setclock(t: INTEGER);              (* the OS clock, and the hardware's if it is settable *)
  VAR y,mo,d,h,mi,s: INTEGER;
BEGIN
  tim.set_time(t);
  IF inp(SCLK+6) MOD 256 = 5Ch THEN
    tim.unpack(t, y,mo,d,h,mi,s);
    out(SCLK,y); out(SCLK+1,mo); out(SCLK+2,d); out(SCLK+3,h); out(SCLK+4,mi); out(SCLK+5,s);
    out(SCLK+6,1);
    std.print('kbusd: the clock is set from node 0 (%d-%02d-%02d %02d:%02d.%02d, into the soft clock)\n', y,mo,d,h,mi,s)
  ELSE
    std.print('kbusd: the clock is set from node 0 (the OS clock only: no soft clock here)\n')
  END
END setclock;

PROCEDURE timeproc;
  VAR m: BITSET; msg: ARRAY [0..1] OF INTEGER; dst,t,tries,i: INTEGER;
BEGIN
  tries := 0;
  LOOP
    IF (me # 0) & NOT tsynced & (tries < TTRIES) THEN
      msg[0] := 0; msg[1] := 0;                           (* ask the host *)
      IF NOT sendw(0, TIMECH, msg, 2) THEN END;
      INC(tries);
      i := os.wait_del(tim.eval(tim.sec, TWAIT, tim.tick), tsig)
    ELSE
      os.wait(tsig)
    END;
    m := di(); dst := treq; treq := -1; t := tgot; tgot := -1; ei(m);
    IF dst >= 0 THEN
      msg[0] := 1; msg[1] := tim.time();                  (* answer *)
      IF NOT sendw(dst, TIMECH, msg, 2) THEN END
    END;
    IF (t >= 0) & NOT tsynced THEN
      setclock(t); tsynced := TRUE
    END
  END
END timeproc;

(* The palette: on a card, poll PALSTAT every tick and send the 16 words when
   one was written (clear the flag FIRST: a write after that re-arms it, so
   nothing is lost, at worst a palette is sent twice); on the host, take what
   the interrupt stored and load the palette RAM, entries 0..15. The same for
   the 256-colour mailbox: its sequence word plays PALSTAT's part (read it
   before the bytes: a palette written meanwhile changes it again, so the
   last one is always sent), and the host loads entries 0..255. *)
PROCEDURE rgbbyte(k: INTEGER): INTEGER;                  (* byte k of pbuf, byte 0 = bits 7..0 *)
BEGIN RETURN field(pbuf[k DIV 4], (k MOD 4) * 8, 8) END rgbbyte;

PROCEDURE palproc;
  VAR m: BITSET; got: BOOLEAN; i,c,r,g,b,n,s: INTEGER; a: ADDRESS;
BEGIN
  boxseq := 0;
  LOOP
    IF (me # 0) & NOT nopal THEN
      i := os.wait_del(1, psig);                         (* a tick *)
      a := SYSTEM.ADDRESS(IGDSTAT);
      IF INTEGER(a^) MOD 2 = 1 THEN
        a^ := 0;
        low.move(SYSTEM.ADR(pbuf), SYSTEM.ADDRESS(IGDPAL), 16);
        IF sendw(0, PALCH, pbuf, 16) THEN INC(palsent) ELSE INC(palfail) END
      END;
      a := SYSTEM.ADDRESS(PALBOX);
      IF INTEGER(a^) = PALMAGIC THEN
        a := a + 1; s := INTEGER(a^);
        IF s # boxseq THEN
          boxseq := s;
          low.move(SYSTEM.ADR(pbuf), SYSTEM.ADDRESS(PALBOX + 2), PALW);
          IF sendw(0, PALCH, pbuf, PALW) THEN INC(palsent) ELSE INC(palfail) END
        END
      END
    ELSE
      os.wait(psig)
    END;
    m := di(); got := pgot; pgot := FALSE; n := plen;
      IF got THEN low.move(SYSTEM.ADR(pbuf), SYSTEM.ADR(pmsg), n) END;
    ei(m);
    IF got THEN
      INC(palgot);
      IF hasvid THEN
        out(PALA, 0);                                     (* PAL_DATA auto-increments *)
        IF n = PALW THEN
          FOR i := 0 TO 255 DO
            r := rgbbyte(3*i); g := rgbbyte(3*i + 1); b := rgbbyte(3*i + 2);
            out(PALD, (r DIV 4)*1000h + (g DIV 4)*40h + b DIV 4)
          END
        ELSE
          FOR i := 0 TO 15 DO
            c := pbuf[i];
            r := ptrans[c MOD 16]; g := ptrans[(c DIV 16) MOD 16]; b := ptrans[(c DIV 256) MOD 16];
            out(PALD, (r*4 + r DIV 4)*1000h + (g*4 + g DIV 4)*40h + (b*4 + b DIV 4))
          END
        END
      END
    END
  END
END palproc;

(* ---------------------------------------------------------------- IP: kb0 *)

(* A well-formed IPv4 header of total length l: version 4, IHL >= 5 and
   inside l, header sum = FFFFh. ip.input drops bad ones silently; checking
   here first is what lets them be counted. *)
PROCEDURE ipok(VAR f: ARRAY OF CHAR; l: INTEGER): BOOLEAN;
  VAR s,i,h: INTEGER;
BEGIN
  IF ORD(f[0]) DIV 16 # 4 THEN RETURN FALSE END;
  h := (ORD(f[0]) MOD 16) * 4;
  IF (h < 20) OR (h > l) THEN RETURN FALSE END;
  s := 0; i := 0;
  WHILE i < h DO s := s + ORD(f[i]) * 256 + ORD(f[i+1]); INC(i,2) END;
  WHILE s > 0FFFFh DO s := (s MOD 10000h) + (s DIV 10000h) END;
  RETURN s = 0FFFFh
END ipok;

PROCEDURE startproc;
BEGIN
  nos.switch(im, nos.self())
END startproc;

(* Woken from the interrupt: each frame becomes a drv.BUFFER through ip's own
   allocator and is queued for `indone`; alloc and input may not run at
   interrupt level. *)
PROCEDURE rxwork;
  VAR b: drv.BUFFER; m: BITSET; l: INTEGER;
BEGIN
  LOOP
    m := di();
      WHILE iplen[ipout] < 0 DO nos.wait END;
    ei(m);
    l := ORD(ipring[ipout][2]) * 256 + ORD(ipring[ipout][3]);   (* IP total length *)
    b := NIL;
    IF (l < 20) OR (l > iplen[ipout] * 4) OR NOT ipok(ipring[ipout], l) THEN
      INC(ipc[2])
    ELSIF iprot[drv.IP].used THEN
      WITH iprot[drv.IP] DO alloc(channel, b, startproc, SYSTEM.ADR(ipring[ipout]), 0, l) END
    END;
    m := di();
      iplen[ipout] := -1;                       (* alloc has taken a copy *)
      ipout := (ipout + 1) MOD NIPB;
      IF b # NIL THEN
        b^.pro := drv.IP; b^.f := NIL;
        IF alist = NIL THEN
          alist := b; alist^.b := b;
          IF idsg.queue # os.null THEN os.send(idsg) END
        ELSE
          alist^.b^.f := b; alist^.b := b
        END
      END;
    ei(m)
  END
END rxwork;

PROCEDURE indone;
  VAR m: BITSET; b: drv.BUFFER;
BEGIN
  LOOP
    m := di();
      WHILE alist = NIL DO os.wait(idsg) END;
      b := alist; alist := alist^.f;
      IF alist # NIL THEN alist^.b := b^.b END;
    ei(m);
    IF iprot[b^.pro].used THEN
      WITH iprot[b^.pro] DO input(channel, b) END
    END
  END
END indone;

(* Sent in the caller's process. The bus node comes from the IP destination
   (bytes 16..19): 10.0.0.z is node z-1, anything else goes to the host. *)
PROCEDURE iptransmit(n: drv.NODE): INTEGER;
  VAR l,w,dst,hdr,seq,res: INTEGER; last: BOOLEAN;
BEGIN
  IF NOT iprot[n^.prot].used THEN RETURN err.no_entry END;
  res := err.ok;
  REPEAT
    l := MTU;
    WITH iprot[n^.prot] DO
      next(channel, n, last, l);
      IF (l <= 0) OR (l > MTU) THEN RETURN err.bad_parm END;
      move(channel, SYSTEM.ADR(ipbuf), 0)
    END;
    IF ORD(ipbuf[16]) = 10 THEN dst := (ORD(ipbuf[19]) - 1) MOD 16 ELSE dst := 0 END;
    IF dst = me THEN RETURN err.bad_parm END;
    w := (l + 3) DIV 4;
    IF os.wait_del(-1, txlock) # 0 THEN RETURN err.ipted_op END;
      seq := txseq[dst]; txseq[dst] := (seq + 1) MOD 16;
      hdr := INTEGER( ((BITSET(seq)<<24) * {24..27}) + ((BITSET(w)<<16) * {16..23})
                    + ((BITSET(IPCH)<<8) * {8..15}) + ((BITSET(dst)<<4) * {4..7})
                    + (BITSET(me) * {0..3}) );
      IF packet(hdr, w, SYSTEM.ADR(ipbuf)) THEN INC(ipc[3]) ELSE INC(ipc[4]); res := err.time_out END;
    os.send(txlock)
  UNTIL last;
  RETURN res
END iptransmit;

PROCEDURE ipdoio(VAR r: drv.request): INTEGER;
  VAR n: drv.NODE;
BEGIN
  IF (r.prot > 255) OR (r.prot < 0) THEN r.res := err.bad_parm; RETURN r.res END;
  r.res := err.ok;
  IF r.op = drv._transmit THEN
    n := r.node; n^.stat := 0;
    r.res := iptransmit(n);
    IF iprot[n^.prot].used THEN
      WITH iprot[n^.prot] DO ready(channel, n, r.res) END
    END
  ELSIF r.op = drv._install THEN
    IF iprot[r.prot].used THEN r.res := err.duplicate
    ELSE
      WITH iprot[r.prot] DO
        alloc := r.alloc; input := r.input; move := r.move;
        next := r.next; ready := r.ready; channel := r.channel; used := TRUE
      END
    END
  ELSE
    r.res := err.inv_op
  END;
  RETURN r.res
END ipdoio;

PROCEDURE ipcount(VAR r: req.REQUEST);          (* CONTROL 4: the 5 ipc[] counters *)
  VAR a: ADDRESS; i: INTEGER;
BEGIN
  IF (r.len < 20) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  FOR i := 0 TO 4 DO a^ := ipc[i]; a := a + 1 END;
  r.len := 20
END ipcount;

PROCEDURE counters(VAR r: req.REQUEST);
  VAR a: ADDRESS;
BEGIN
  IF (r.len < 24) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  a^ := txn; a := a + 1; a^ := txretry; a := a + 1; a^ := txfail; a := a + 1;
  a^ := rxn; a := a + 1; a^ := rxdup;   a := a + 1; a^ := rxfull;
  r.len := 24
END counters;

PROCEDURE aborts(VAR r: req.REQUEST);          (* CONTROL 3: the 5 abt[] counters *)
  VAR a: ADDRESS; i: INTEGER;
BEGIN
  IF (r.len < 20) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  FOR i := 0 TO 4 DO a^ := abt[i]; a := a + 1 END;
  r.len := 20
END aborts;

PROCEDURE reasons(VAR r: req.REQUEST);         (* CONTROL 2: the 5 why[] counters *)
  VAR a: ADDRESS; i: INTEGER;
BEGIN
  IF (r.len < 20) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  FOR i := 0 TO 4 DO a^ := why[i]; a := a + 1 END;
  r.len := 20
END reasons;

PROCEDURE condrops(VAR r: req.REQUEST);        (* CONTROL 5: console packets dropped *)
  VAR a: ADDRESS;
BEGIN
  IF (r.len < 4) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  a^ := cdrop;
  r.len := 4
END condrops;

PROCEDURE palcount(VAR r: req.REQUEST);        (* CONTROL 6: palettes sent, failed, received *)
  VAR a: ADDRESS;
BEGIN
  IF (r.len < 12) OR (r.pos MOD 4 # 0) THEN r.res := err.bad_parm; RETURN END;
  a := r.buf + r.pos DIV 4;
  a^ := palsent; a := a + 1; a^ := palfail; a := a + 1; a^ := palgot;
  r.len := 12
END palcount;

PROCEDURE out_doio(VAR r: req.REQUEST);
BEGIN
  r.res := err.ok;
  CASE r.op MOD 256 OF
  |req.NOP:
  |req.WRITE: send(r)
  |req.CONTROL: IF    r.op DIV 256 = 1 THEN counters(r)
                ELSIF r.op DIV 256 = 2 THEN reasons(r)
                ELSIF r.op DIV 256 = 3 THEN aborts(r)
                ELSIF r.op DIV 256 = 4 THEN ipcount(r)
                ELSIF r.op DIV 256 = 5 THEN condrops(r)
                ELSIF r.op DIV 256 = 6 THEN palcount(r)
                ELSE  r.res := err.inv_op END
  ELSE        r.res := err.inv_op
  END
END out_doio;

(* ---------------------------------------------------------------- life *)

PROCEDURE stop;                                 (* when the task ends *)
  VAR m: BITSET; a: ADDRESS; i: INTEGER;
BEGIN
  m := di();
    out(CTL, 0);
    a := VECTOR; a^ := oldv0; a := a + 1; a^ := oldv1;
  ei(m);
  (* ip may still hold kb0: removedriver leaves it a stub that answers
     err.undef instead of code that is about to be freed *)
  IF ipup THEN i := drv.removedriver(refdrv) END
END stop;

PROCEDURE stat;
  VAR f: bio.FILE; r: req.REQUEST; c: ARRAY [0..5] OF INTEGER;
BEGIN
  std.print('kbusd: id %$4h  stat %$8h  errcnt %$8h\n',
            inp(ID) MOD 10000h, inp(STAT), inp(ERRCNT));
  IF HIGH(arg.words) >= 1 THEN bio.open(f, arg.words[1], "w") ELSE bio.open(f, "/dev/kbo0", "w") END;
  IF NOT bio.done THEN std.print('kbusd: no driver to ask (%s)\n', bio.ename); RETURN END;
  r.op := req.CONTROL + 256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 24;
  bio.doio(f, r);
  IF r.res = err.ok THEN
    std.print('kbusd: sent %d (retries %d, given up %d); received %d (duplicates %d, ring full %d)\n',
              c[0], c[1], c[2], c[3], c[4], c[5])
  ELSE std.print('kbusd: CONTROL failed: %h\n', r.res)
  END;
  r.op := req.CONTROL + 2*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 20;
  bio.doio(f, r);
  IF r.res = err.ok THEN
    std.print('kbusd: failed tries -- no TX_DONE %d, refused %d, not acked %d, aborted %d, busy stuck %d\n',
              c[0], c[1], c[2], c[3], c[4])
  END;
  IF field(inp(TXDMA),24,8) = 0DAh THEN
    std.print('kbusd: transmit DMA fill present; staging window open %d, fill busy %d\n',
              field(inp(STGWIN),0,4) MOD 2, field(inp(TXDMA),0,4) MOD 2)
  ELSE std.print('kbusd: no transmit DMA fill (the CPU moves every word)\n')
  END;
  IF field(inp(ID),8,8) < 2 THEN
    std.print('kbusd: (this bitstream cannot say why a send aborted: no TXABT)\n')
  ELSE
    r.op := req.CONTROL + 3*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 20;
    bio.doio(f, r);
    IF r.res = err.ok THEN
      std.print('kbusd: aborted because -- no word from the CPU %d, receiver busy %d, grant withdrawn %d, cancelled %d; before the first word %d\n',
                c[0], c[1], c[2], c[3], c[4])
    END
  END;
  r.op := req.CONTROL + 4*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 20;
  bio.doio(f, r);
  IF r.res = err.ok THEN
    std.print('kbusd: ip kb0 -- in %d (dropped %d, bad %d), out %d (failed %d)\n',
              c[0], c[1], c[2], c[3], c[4])
  END;
  r.op := req.CONTROL + 5*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 4;
  bio.doio(f, r);
  IF r.res = err.ok THEN std.print('kbusd: console (kbi1, channel 5) packets dropped %d\n', c[0]) END;
  r.op := req.CONTROL + 6*256; r.buf := SYSTEM.ADR(c); r.pos := 0; r.len := 12;
  bio.doio(f, r);
  IF r.res = err.ok THEN
    std.print('kbusd: palette (channel 7) -- sent %d (failed %d), received %d\n', c[0], c[1], c[2])
  END;
  bio.close(f)
END stat;

PROCEDURE node(path,dev: ARRAY OF CHAR);       (* make the device node if missing *)
BEGIN
  bio.check_io(FALSE);
  bio.mknode(path, dev);
  IF NOT bio.done & (bio.error # err.duplicate) THEN
    std.print('kbusd: cannot make %s (error %h) -- mknode %s %s as the superuser\n',
              path, bio.error, path, dev)
  END
END node;

VAR i: INTEGER; m: BITSET; a: ADDRESS;

BEGIN
  win := SYSTEM.ADDRESS(7F4000h);
  IF (HIGH(arg.words) >= 0) & (arg.words[0] = "stat") THEN stat; HALT END;
  IF inp(ID) MOD 10000h = 0 THEN
    std.print('kbusd: no bus node (ID reads 0) -- is the WITH_KBUS bitstream flashed?\n');
    HALT(1)
  END;
  me := field(inp(ID),0,4);
  nodi := arg.flag('-','n');
  cold := arg.flag('-','c');
  FOR i := 0 TO 15 DO lastseq[i] := -1; txseq[i] := 0 END;
  head := 0; tail := 0; count := 0; rxoff := FALSE;
  chead := 0; ctail := 0; ccount := 0; cdrop := 0;
  treq := -1; tgot := -1; tsynced := FALSE;
  pgot := FALSE; palsent := 0; palfail := 0; palgot := 0;
  nopal := arg.flag('-','p');
  hasvid := 16 IN BITSET(inp(VSTATUS));
  txn := 0; txretry := 0; txfail := 0; rxn := 0; rxdup := 0; rxfull := 0;
  FOR i := 0 TO 4 DO why[i] := 0; abt[i] := 0 END;
  hasabt := field(inp(ID),8,8) >= 2;
  hasdma := field(inp(TXDMA),24,8) = 0DAh;
  nodma := arg.flag('-','m');
  IF hasdma THEN out(STGWIN, 1) END;             (* the staging window: open while this driver runs *)
  os.ini_signal(rdy, os.break + os.sendup, 0);
  os.ini_signal(crdy, os.break + os.sendup, 0);
  os.ini_signal(tsig, os.sendup, 0);
  os.ini_signal(psig, os.sendup, 0);
  os.ini_signal(txlock, os.break, 1);
  FOR i := 0 TO 255 DO iprot[i].used := FALSE END;
  FOR i := 0 TO NIPB-1 DO iplen[i] := -1 END;
  FOR i := 0 TO 4 DO ipc[i] := 0 END;
  ipin := 0; ipout := 0; alist := NIL; refdrv := NIL; ipup := FALSE;

  (* register first, then take the interrupt (NETslip's rule) *)
  i := fs.define_driver("kbo0", "", 0, fs.spec, out_doio);
  IF i # err.ok THEN std.print('kbusd: kbo0: error %h (already running?)\n', i); HALT(i) END;
  i := fs.define_driver("kbi0", "", 0, fs.spec, in_doio);
  IF i # err.ok THEN std.print('kbusd: kbi0: error %h\n', i); HALT(i) END;
  i := fs.define_driver("kbi1", "", 0, fs.spec, con_doio);
  IF i # err.ok THEN std.print('kbusd: kbi1: error %h\n', i); HALT(i) END;
  node("/dev/kbo0", "kbo0"); node("/dev/kbi0", "kbi0"); node("/dev/kbi1", "kbi1");
  IF os.make_process(tp, timeproc, 512) # err.ok THEN
    std.print('kbusd: no clock service (cannot create its process)\n')
  ELSE os.start(tp)
  END;
  IF os.make_process(pp, palproc, 512) # err.ok THEN
    std.print('kbusd: no palette service (cannot create its process)\n')
  ELSE os.start(pp)
  END;

  (* the IP link kb0: optional -- without the net kernel the devices still work *)
  IF NOT nos.new(im, rxwork, 256, 31) THEN
    std.print('kbusd: no IP (cannot create the receive process)\n')
  ELSE
    os.ini_signal(idsg, {}, 0);
    IF os.make_process(ind, indone, 512) # err.ok THEN
      std.print('kbusd: no IP (cannot create the input process)\n')
    ELSE
      i := drv.definedriver("kb0", refdrv, ipdoio);
      IF i = err.ok THEN ipup := TRUE; os.start(ind)
      ELSE std.print('kbusd: no IP (definedriver kb0: %h)\n', i)
      END
    END
  END;

  m := di();
    os.new_process(interrupt, SYSTEM.ADR(wsp), SIZE(wsp), driver);
    a := VECTOR; oldv0 := a^; a^ := driver;
    a := a + 1;  oldv1 := a^; a^ := SYSTEM.ADR(ipted);
    out(CHMASK, 0FFFFh);
    out(ACK, 0Fh);
    out(CTL, IE_RX + ARM);
  ei(m);
  env.final(stop);
  std.print('kbusd: node %d, kbo0 (send), kbi0 and kbi1 (receive) up', me);
  IF ipup THEN std.print(', IP link kb0 = 10.0.0.%d', me + 1) END;
  IF nodi THEN std.print(' (-n: interrupts stay on during a send)') END;
  IF cold THEN std.print(' (-c: the move NOT warmed up)') END;
  IF hasdma & NOT nodma THEN std.print(' (DMA fill for the staging window)') END;
  IF hasdma & nodma THEN std.print(' (-m: the CPU moves every word)') END;
  std.print('\n');
  env.become_ipr;
  os.ini_signal(park, {}, 0);
  LOOP os.wait(park) END
END kbusd.
