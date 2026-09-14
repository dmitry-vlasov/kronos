MODULE slping; (* SLIP ICMP echo over the ESP link UART -- proves the link *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;

(* The Kronos generic I/O ops, as sleeptime/rtcset use them. The FPGA decodes
   0x0F0-0x0F3 as a SECOND dl11_console (OneChipBook.vhdl), wired to the ESP-01S
   in the board's factory socket at 115200 8N1:
     +0 RCSR  bit7 = a byte is waiting, bit6 = rx interrupt enable
     +1 RBUF  the byte; reading it clears bit7
     +2 XCSR  bit7 = transmitter ready
     +3 XBUF  byte to transmit
   This program POLLS. That is fine for a ping and NOT fine for the eventual
   driver: at 115200 a byte lands every 87us, so NETslip must use the receive
   interrupt (wired to CPU ireq 2) or it will drop bytes. *)
PROCEDURE out(reg,val: INTEGER); CODE 91h END out;
PROCEDURE inp(reg: INTEGER): INTEGER; CODE 90h END inp;

CONST
  RCSR = 0F0h;  RBUF = 0F1h;  XCSR = 0F2h;  XBUF = 0F3h;

  END_   = 0C0h;   (* SLIP, RFC 1055 *)
  ESC    = 0DBh;
  ESC_END= 0DCh;
  ESC_ESC= 0DDh;

  (* the link subnet esp_slip_router serves; the same pair tools/esptest.py uses *)
  SRC0=192; SRC1=168; SRC2=240; SRC3=2;    (* Kronos *)
  DST0=192; DST1=168; DST2=240; DST3=1;    (* the ESP, unless overridden *)


(* ---- standard dotted address parser, added 2026-09-14 ---------------------
   parseaddr("1.2.3.4" or "1.2.3.4:port") gives the 32-bit address and, when
   present, the port (else port=-1). Replaces the old a= b= c= d= p= form.    *)
PROCEDURE parseaddr(VAL w: ARRAY OF CHAR; VAR addr,port: INTEGER): BOOLEAN;
  VAR i,oct,val,nd: INTEGER; bb: ARRAY [0..3] OF INTEGER;
BEGIN
  port:=-1; i:=0;
  FOR oct:=0 TO 3 DO
    val:=0; nd:=0;
    WHILE (ORD(w[i])>=30h) & (ORD(w[i])<=39h) DO
      val:=val*10+(ORD(w[i])-30h); INC(nd); INC(i);
      IF val>255 THEN RETURN FALSE END
    END;
    IF nd=0 THEN RETURN FALSE END;
    bb[oct]:=val;
    IF oct<3 THEN IF ORD(w[i])#2Eh THEN RETURN FALSE END; INC(i) END
  END;
  IF ORD(w[i])=3Ah THEN                            (* ':' port *)
    INC(i); val:=0; nd:=0;
    WHILE (ORD(w[i])>=30h) & (ORD(w[i])<=39h) DO
      val:=val*10+(ORD(w[i])-30h); INC(nd); INC(i);
      IF val>0FFFFh THEN RETURN FALSE END
    END;
    IF nd=0 THEN RETURN FALSE END;
    port:=val
  END;
  IF ORD(w[i])#0 THEN RETURN FALSE END;
  addr:=INTEGER((BITSET(bb[0])<<24)+(BITSET(bb[1])<<16)+(BITSET(bb[2])<<8)+BITSET(bb[3]));
  RETURN TRUE
END parseaddr;

PROCEDURE ipbyte(x,i: INTEGER): INTEGER;
BEGIN RETURN INTEGER( (BITSET(x)>>(8*i)) * {0..7} ) END ipbyte;

PROCEDURE helpwanted(): BOOLEAN;
  VAR i: INTEGER;
BEGIN
  IF arg.flag('-','-') THEN RETURN TRUE END;
  FOR i:=0 TO HIGH(arg.words) DO IF arg.words[i]="help" THEN RETURN TRUE END END;
  RETURN FALSE
END helpwanted;

PROCEDURE usage;
BEGIN
  std.print('slping [<ip>] [n=COUNT]   -- ICMP echo POLLED over the ESP UART\n');
  std.print('  <ip>  dotted (default 192.168.240.1, the ESP); 8.8.8.8 goes via NAT\n');
  std.print('  n=    how many (default 4)\n');
  std.print('Diagnostic: bypasses NETslip and the IP layer (no `net` needed), so it\n');
  std.print('works beside a NETslip ghost or with the rx interrupt off (slien 0).\n')
END usage;

VAR dst: ARRAY [0..3] OF INTEGER;     (* destination, default = the ESP *)
    pkt: ARRAY [0..127] OF INTEGER;   (* one byte per element, 0..255 *)
    plen: INTEGER;
    rx  : ARRAY [0..255] OF INTEGER;
    plen0: INTEGER;

PROCEDURE putb(b: INTEGER);
  VAR guard: INTEGER;
BEGIN
  guard:=0;
  WHILE (INTEGER(BITSET(inp(XCSR))*{7})=0) & (guard<1000000) DO INC(guard) END;
  out(XBUF,b MOD 256)
END putb;

(* one SLIP-escaped byte *)
PROCEDURE putesc(b: INTEGER);
BEGIN
  IF    b=END_ THEN putb(ESC); putb(ESC_END)
  ELSIF b=ESC  THEN putb(ESC); putb(ESC_ESC)
  ELSE               putb(b)
  END
END putesc;

(* the one's-complement sum RFC 791 wants, over pkt[from..to] *)
PROCEDURE csum(from,to: INTEGER): INTEGER;
  VAR i,s: INTEGER;
BEGIN
  s:=0; i:=from;
  WHILE i<to DO
    s:=s + pkt[i]*256 + pkt[i+1];
    INC(i,2)
  END;
  IF i=to THEN s:=s + pkt[i]*256 END;
  WHILE s>0FFFFh DO s:=(s MOD 10000h) + s DIV 10000h END;
  RETURN INTEGER(BITSET(-s-1)*{0..15})
END csum;

PROCEDURE build(seq: INTEGER);
  VAR i,c: INTEGER;
BEGIN
  (* ---- IP header, 20 bytes *)
  pkt[0]:=45h; pkt[1]:=0;                       (* v4, IHL 5, TOS 0 *)
  pkt[2]:=0;   pkt[3]:=0;                       (* total length, filled below *)
  pkt[4]:=0ABh; pkt[5]:=0CDh;                   (* id *)
  pkt[6]:=0;   pkt[7]:=0;                       (* no flags, no fragment *)
  pkt[8]:=64;  pkt[9]:=1;                       (* TTL, protocol ICMP *)
  pkt[10]:=0;  pkt[11]:=0;                      (* header checksum *)
  pkt[12]:=SRC0; pkt[13]:=SRC1; pkt[14]:=SRC2; pkt[15]:=SRC3;
  pkt[16]:=dst[0]; pkt[17]:=dst[1]; pkt[18]:=dst[2]; pkt[19]:=dst[3];
  (* ---- ICMP echo request, 8 header + 8 payload *)
  pkt[20]:=8;  pkt[21]:=0;                      (* type 8, code 0 *)
  pkt[22]:=0;  pkt[23]:=0;                      (* checksum *)
  pkt[24]:=12h; pkt[25]:=34h;                   (* identifier *)
  pkt[26]:=seq DIV 256; pkt[27]:=seq MOD 256;
  FOR i:=0 TO 7 DO pkt[28+i]:=ORD("K")+i END;   (* payload *)
  plen:=36;
  pkt[2]:=plen DIV 256; pkt[3]:=plen MOD 256;
  c:=csum(0,19);  pkt[10]:=c DIV 256; pkt[11]:=c MOD 256;
  c:=csum(20,plen-1); pkt[22]:=c DIV 256; pkt[23]:=c MOD 256
END build;

PROCEDURE send;
  VAR i: INTEGER;
BEGIN
  putb(END_);                                   (* leading END flushes noise *)
  FOR i:=0 TO plen-1 DO putesc(pkt[i]) END;
  putb(END_)
END send;

(* Read one SLIP frame. Returns its length, or -1 on timeout. *)
PROCEDURE recv(tmo: INTEGER): INTEGER;
  VAR n,b,guard: INTEGER; esc,started: BOOLEAN;
BEGIN
  n:=0; esc:=FALSE; started:=FALSE; guard:=0;
  LOOP
    IF INTEGER(BITSET(inp(RCSR))*{7})#0 THEN
      b:=inp(RBUF) MOD 256; guard:=0;
      IF b=END_ THEN
        IF started & (n>0) THEN RETURN n END;
        started:=TRUE; n:=0
      ELSIF esc THEN
        IF    b=ESC_END THEN b:=END_ ELSIF b=ESC_ESC THEN b:=ESC END;
        IF n<=HIGH(rx) THEN rx[n]:=b; INC(n) END;
        esc:=FALSE
      ELSIF b=ESC THEN esc:=TRUE
      ELSE
        started:=TRUE;
        IF n<=HIGH(rx) THEN rx[n]:=b; INC(n) END
      END
    ELSE
      INC(guard);
      IF guard>tmo THEN RETURN -1 END
    END
  END
END recv;

VAR i,n,seq,got,addr,pport: INTEGER;
BEGIN
  IF helpwanted() THEN usage; HALT END;
  dst[0]:=DST0; dst[1]:=DST1; dst[2]:=DST2; dst[3]:=DST3;
  IF NOT arg.number("n",n) THEN n:=4 END;
  (* a dotted address overrides the destination, so the ESP's NAT can be
     exercised: `slping 8.8.8.8` leaves the link subnet entirely. *)
  IF HIGH(arg.words)>=0 THEN
    IF NOT parseaddr(arg.words[0],addr,pport) THEN
      std.print('slping: "%s" is not a dotted IP address (try --help)\n',arg.words[0]); HALT(1)
    END;
    FOR i:=0 TO 3 DO dst[i]:=ipbyte(addr,3-i) END
  END;
  std.print('SLIP ping %d.%d.%d.%d -> %d.%d.%d.%d on the ESP link UART\n',
            SRC0,SRC1,SRC2,SRC3,dst[0],dst[1],dst[2],dst[3]);
  got:=0;
  FOR seq:=1 TO n DO
    build(seq);
    send;
    i:=recv(4000000);
    IF i<0 THEN
      std.print('  seq %d: no reply\n',seq)
    ELSE
      (* an echo REPLY is ICMP type 0 at offset 20 of the IP datagram *)
      IF (i>=28) & (rx[20]=0) THEN
        std.print('  seq %d: reply from %d.%d.%d.%d, %d bytes\n',
                  seq,rx[12],rx[13],rx[14],rx[15],i);
        INC(got)
      ELSE
        std.print('  seq %d: %d bytes, first=%02X icmp_type=%02X\n',
                  seq,i,rx[0],rx[20])
      END
    END
  END;
  std.print('%d/%d replies\n',got,n);
  IF got=0 THEN
    std.print('Nothing came back. Check: the bitstream has the second UART,\n');
    std.print('the ESP is in P15, and its firmware is esp_slip_router.\n');
    HALT(1)
  END
END slping.
