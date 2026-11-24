MODULE t_mac; (* 2026-11-24: does the initialisation of pedMacro survive on the card? *)
IMPORT pedMacro;
IMPORT tty: Terminal;
BEGIN tty.print('t_mac: pedMacro initialised\n') END t_mac.
