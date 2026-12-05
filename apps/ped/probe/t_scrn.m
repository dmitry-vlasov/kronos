MODULE t_scrn; (* 2026-11-24: does the initialisation of pedScreen survive on the card? *)
IMPORT pedScreen;
IMPORT tty: Terminal;
BEGIN tty.print('t_scrn: pedScreen initialised\n') END t_scrn.
