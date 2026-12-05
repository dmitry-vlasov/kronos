MODULE t_win; (* 2026-11-24: does the initialisation of Windows survive on the card? *)
IMPORT Windows;
IMPORT tty: Terminal;
BEGIN tty.print('t_win: Windows initialised\n') END t_win.
