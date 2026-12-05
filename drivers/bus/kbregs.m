MODULE kbregs; (* dump the bus node's registers -- 2026-11-24 *)
(* kbregs [knock]   prints ID STAT CTL ACK CHMASK KNOCK TXHDR RXHDR ERRCNT TXABT TXDMA
   STGWIN (I/O 0E0h..0EBh) as the CPU reads them; reading changes nothing.
   knock: first clears the sticky KNOCK flag (ACK bit 2), so that a later dump
   shows whether this node has refused a header since. *)
IMPORT  std: Terminal;
IMPORT  arg: tskArgs;
PROCEDURE inp(reg: INTEGER): INTEGER; CODE 90h END inp;
PROCEDURE out(reg,val: INTEGER);      CODE 91h END out;
VAR i: INTEGER;
    names: ARRAY [0..11] OF ARRAY [0..6] OF CHAR;
BEGIN
  names[0]:="ID";    names[1]:="STAT";  names[2]:="CTL";    names[3]:="ACK";
  names[4]:="CHMASK"; names[5]:="KNOCK"; names[6]:="TXHDR"; names[7]:="RXHDR";
  names[8]:="ERRCNT"; names[9]:="TXABT"; names[10]:="TXDMA"; names[11]:="STGWIN";
  IF (HIGH(arg.words) >= 0) & (arg.words[0] = "knock") THEN out(0E3h, 4); std.print('KNOCK cleared\n') END;
  FOR i := 0 TO 11 DO
    std.print('%$2h %-7s %$8h\n', 0E0h + i, names[i], inp(0E0h + i))
  END
END kbregs.
