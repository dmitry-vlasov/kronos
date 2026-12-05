MODULE t_chips; (* 2026-11-24: does the initialisation of pedChipType pedChips survive on the card? *)
IMPORT pedChipType;
IMPORT pedChips;
IMPORT tty: Terminal;
BEGIN tty.print('t_chips: pedChipType pedChips initialised\n') END t_chips.
