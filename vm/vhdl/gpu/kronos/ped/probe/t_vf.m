MODULE t_vf; (* 2026-11-24: does the initialisation of VF survive on the card? *)
IMPORT VF;
IMPORT tty: Terminal;
BEGIN tty.print('t_vf: VF initialised\n') END t_vf.
