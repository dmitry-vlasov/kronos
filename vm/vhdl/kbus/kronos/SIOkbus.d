DEFINITION MODULE SIOkbus; (* SIOqqBUS's interface over the interprocessor bus -- 2026-11-24; Igo & Leo 27-Nov-89. (c) KRONOS *)

IMPORT  SYSTEM;
IMPORT  req: defRequest;

VAR coder: ARRAY CHAR OF CHAR;
    nwrq : INTEGER;                          (* diagnostics: tty requests seen by TT2KB *)
----------------------------- Hady. 06-Mar-90.

PROCEDURE raw_out(on: BOOLEAN);

PROCEDURE doio(VAR r: req.REQUEST);

PROCEDURE get(): CHAR;

PROCEDURE put(ch: CHAR);

PROCEDURE init(csr: INTEGER; trap: SYSTEM.ADDRESS): INTEGER;

PROCEDURE stop;

PROCEDURE x_inp(on: BOOLEAN);

PROCEDURE monitor(m: PROC);

END SIOkbus.
