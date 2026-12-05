MODULE rdtest; (* 2026-11-24: VF.load_font's steps, one print per step -- which one kills the task
                  on ped_signs.bmf (12304 bytes) when ped_c.bmf (11280) loads fine? *)
IMPORT  SYSTEM;
IMPORT  BIO;
IMPORT  Heap;
IMPORT  tty: Terminal;

PROCEDURE load(name: ARRAY OF CHAR; split: BOOLEAN);
  VAR f: BIO.FILE; size,n: INTEGER; a: SYSTEM.ADDRESS;
BEGIN
  tty.print('rdtest: %s: open', name);
  BIO.open(f,name,'r');
  IF NOT BIO.done THEN tty.print(' FAILED %$8h\n', BIO.error); RETURN END;
  n:=BIO.eof(f); size:=(n+3) DIV 4;
  tty.print(' ok, %d bytes = %d words; allocate', n, size);
  Heap.allocate(a,size);
  IF NOT Heap.done THEN tty.print(' FAILED %$8h\n', Heap.error); BIO.close(f); RETURN END;
  tty.print(' ok at %$6h; read', INTEGER(a));
  IF split THEN
    BIO.read(f,a,2048);
    IF NOT BIO.done THEN tty.print(' (first 2048) FAILED %$8h\n', BIO.error) ELSE tty.print(' 2048'); END;
    BIO.read(f,a+512,size*4-2048);
    IF NOT BIO.done THEN tty.print(' (rest) FAILED %$8h\n', BIO.error) ELSE tty.print(' +%d', size*4-2048) END
  ELSE
    BIO.read(f,a,size*4);
    IF NOT BIO.done THEN tty.print(' FAILED %$8h\n', BIO.error) ELSE tty.print(' %d', size*4) END
  END;
  tty.print(' ok; close');
  BIO.close(f);
  tty.print(' ok\n');
  Heap.deallocate(a,size)
END load;

BEGIN
  load('ped_c.bmf',FALSE);
  load('ped_signs.bmf',TRUE);
  load('ped_signs.bmf',FALSE);
  tty.print('rdtest: done\n')
END rdtest.
