MODULE t_cds; (* 2026-11-24: does the initialisation of cdsImp cdsSeq survive on the card? *)
IMPORT cdsImp;
IMPORT cdsSeq;
IMPORT tty: Terminal;
BEGIN tty.print('t_cds: cdsImp cdsSeq initialised\n') END t_cds.
