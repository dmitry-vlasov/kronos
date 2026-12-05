MODULE t_scr; (* 2026-11-24: does the initialisation of SCRtty survive on the card? *)
IMPORT SCRtty;
IMPORT tty: Terminal;
BEGIN tty.print('t_scr: SCRtty initialised\n') END t_scr.
