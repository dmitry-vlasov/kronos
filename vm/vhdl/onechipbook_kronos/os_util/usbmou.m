MODULE usbmou; (* watch the USB mouse on the host's Type-A socket  --  2026-11-26 *)

(* src/usb/usb_mouse.vhdl, I/O 044h..045h:
     044h STATUS  bits 1:0 type (0 none, 1 keyboard, 2 MOUSE, 3 gamepad), bit 4 conerr,
                  bits 15:8 buttons (8 left, 9 right, 10 middle), bits 23:16 reports (wraps)
     045h MOTION  bits 15:0 dx, 31:16 dy: sums since the last read, which clears them
                  (USB: +dy = DOWN)
     usbmou        -- 40 lines, about 4 a second
     usbmou n      -- n lines                                                  *)

IMPORT std: Terminal;
IMPORT arg: tskArgs;

PROCEDURE inp(reg: INTEGER): INTEGER;   CODE 90h END inp;

CONST STATUS = 044h;  MOTION = 045h;

PROCEDURE s16(x: INTEGER): INTEGER;
BEGIN x:=x MOD 10000h; IF x>=8000h THEN x:=x-10000h END; RETURN x END s16;

VAR i,j,n,st,m,dx,dy,x,y: INTEGER;

BEGIN
  n:=40;
  IF HIGH(arg.words)>=0 THEN
    n:=0; j:=0;
    WHILE (j<=HIGH(arg.words[0])) & (arg.words[0][j]>='0') & (arg.words[0][j]<='9') DO
      n:=n*10+ORD(arg.words[0][j])-ORD('0'); INC(j)
    END
  END;
  x:=0; y:=0;
  m:=inp(MOTION);                                     (* start from zero *)
  FOR i:=1 TO n DO
    FOR j:=0 TO 150000 DO END;
    st:=inp(STATUS); m:=inp(MOTION);
    dx:=s16(m); dy:=s16(m DIV 10000h);
    x:=x+dx; y:=y+dy;
    std.print('type %d conerr %d buttons %$2h reports %3d   dx %4d dy %4d   x %6d y %6d\n',
              st MOD 4, st DIV 16 MOD 2, st DIV 100h MOD 100h, st DIV 10000h MOD 100h,
              dx, dy, x, y)
  END
END usbmou.
