MODULE t_mod; (* 2026-11-24: does the initialisation of Model ModelFS ModelIO ModelMisc survive on the card? *)
IMPORT Model;
IMPORT ModelFS;
IMPORT ModelIO;
IMPORT ModelMisc;
IMPORT tty: Terminal;
BEGIN tty.print('t_mod: Model ModelFS ModelIO ModelMisc initialised\n') END t_mod.
