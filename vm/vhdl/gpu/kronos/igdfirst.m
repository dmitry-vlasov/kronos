MODULE igdfirst; (* 2026-11-24: the first picture on the 20K's IGD480 through the ORIGINAL
                    software -- the 1990 driver (/ipr/IGD480, device scr0), Screen and BMG.
                    Attaches to $SCR, prints the bitmap descriptor the driver hands out, sets
                    a 16-colour palette through the driver (set_rgb -> PALET words -> kbusd ->
                    the host's palette RAM), then draws: sixteen horizontal colour bands from
                    y = 0 (colour 0) up to y = 351 (colour 15), a one-pixel white frame round
                    the 480x360 bitmap, a thick white diagonal from (0,0) to (479,359) and a
                    white disc at (40,40). Where the disc and the diagonal's low end appear
                    on the panel is where the bitmap's y = 0 is: that settles the vertical
                    convention (GPU.md 14). The one thing the original software cannot do is
                    pick the card's scanout mode: this program writes VMODE 2 itself. *)

IMPORT  SYSTEM;
IMPORT  defBMG;
IMPORT  BMG;
IMPORT  scr: Screen;
IMPORT  tty: Terminal;

PROCEDURE out(reg,val: INTEGER); CODE 91h END out;

CONST VMODE = 100h;

TYPE DESC = RECORD adr: SYSTEM.ADDRESS; high: INTEGER END;   (* a DYNARR's two words *)

VAR tool: BMG.TOOL;
    bmd : defBMG.BITMAP;
    cols: ARRAY [0..15] OF scr.COLOR;
    pal : scr.PALETTE;
    desc: POINTER TO DESC;
    i,c,y0,y1: INTEGER;

PROCEDURE colour(i,r,g,b: INTEGER);
BEGIN cols[i].r := r; cols[i].g := g; cols[i].b := b END colour;

BEGIN
  scr.loophole(scr.bitmap, bmd);
  IF NOT scr.done THEN
    tty.print('igdfirst: no bitmap screen at $SCR (error %$8h) -- is /ipr/IGD480 running?\n', scr.error); HALT(1)
  END;
  WITH scr.state^ DO
    tty.print('igdfirst: screen type %$2h kind %$8h, %dx%d, %d bpp, ldc (%d,%d), steps %d/%d, RGB range %d\n',
              type, kind, W, H, bpp, ldcx, ldcy, dx, dy, RGB)
  END;
  WITH bmd^ DO
    tty.print('igdfirst: bitmap %dx%d, %d words per line, BASE %$6h, mask %$8h, PATTERN %$8h\n',
              W, H, WPL, BASE, INTEGER(mask), INTEGER(PATTERN));
    tty.print('igdfirst: layers %$6h %$6h %$6h %$6h\n',
              INTEGER(layers[0]), INTEGER(layers[1]), INTEGER(layers[2]), INTEGER(layers[3]))
  END;
  scr.set_ldcy(0); scr.set_ldcx(0);
  (* the classic sixteen: 0 black, 1 red, 2 green, 3 yellow, 4 blue, 5 magenta, 6 cyan, 7 grey,
     8 dark grey, 9..14 the same six bright, 15 white (components 0..3 = the driver's range) *)
  colour(0,0,0,0); colour(1,2,0,0); colour(2,0,2,0); colour(3,2,2,0);
  colour(4,0,0,2); colour(5,2,0,2); colour(6,0,2,2); colour(7,2,2,2);
  colour(8,1,1,1); colour(9,3,0,0); colour(10,0,3,0); colour(11,3,3,0);
  colour(12,0,0,3); colour(13,3,0,3); colour(14,0,3,3); colour(15,3,3,3);
  desc := SYSTEM.ADR(pal); desc^.adr := SYSTEM.ADR(cols); desc^.high := HIGH(cols);
  scr.set_palette(pal, 0, 16);
  IF NOT scr.done THEN tty.print('igdfirst: set_palette failed (%$8h)\n', scr.error) END;
  WITH tool DO
    zX := 0; clip.x := 0; clip.w := 480; mode := BMG.rep; back := {};
    zY := 0; clip.y := 0; clip.h := 360; mask := bmd^.mask; color := {0..3}
  END;
  BMG.erase(bmd);
  FOR c := 0 TO 15 DO
    y0 := c*22; y1 := y0 + 21; IF c = 15 THEN y1 := 359 END;
    tool.color := BITSET(c);
    BMG.rect(bmd, tool, 0, y0, 479, y1)
  END;
  tool.color := {0..3};
  BMG.frame(bmd, tool, 0, 0, 479, 359);
  FOR i := -2 TO 2 DO BMG.line(bmd, tool, 0, 0, 479, 359+i); BMG.line(bmd, tool, 0, i, 479, 359) END;
  BMG.circlef(bmd, tool, 40, 40, 20);
  out(VMODE, 2);
  tty.print('igdfirst: drawn. Bands from y=0 (black) upwards to y=351.. (white), a white frame,\n');
  tty.print('          a thick white diagonal from (0,0) to (479,359) and a white disc at (40,40):\n');
  tty.print('          the disc marks the bitmap''s origin on the panel.\n')
END igdfirst.
