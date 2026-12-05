MODULE kt3; (* kill test with an interrupt coroutine hung on a vector, like kbusd *)

IMPORT  SYSTEM;
IMPORT  cod: defCodes;
IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  os : osKernel;
IMPORT  fs : osFiles;
IMPORT  env: tskEnv;
IMPORT  std: Terminal;

TYPE ADDRESS = SYSTEM.ADDRESS;
CONST VECTOR = 13h * 2;

VAR park: os.signal_rec; i: INTEGER; a: ADDRESS; m: BITSET;
    driver, ipted: ADDRESS; wsp: ARRAY [0..255] OF INTEGER;
    oldv0, oldv1: SYSTEM.WORD;

PROCEDURE transfer(VAR f,t: ADDRESS); CODE cod.tra END transfer;
PROCEDURE di(): BITSET;  CODE cod.getm cod.copt 3 cod.bic cod.setm END di;
PROCEDURE ei(m: BITSET); CODE cod.setm END ei;

PROCEDURE interrupt;
BEGIN
  LOOP transfer(driver, ipted) END
END interrupt;

PROCEDURE doio(VAR r: req.REQUEST);
BEGIN r.res := err.ok END doio;

PROCEDURE stop;
BEGIN
  m := di(); a := VECTOR; a^ := oldv0; a := a + 1; a^ := oldv1; ei(m);
  std.print('kt3: final ran\n')
END stop;

BEGIN
  i := fs.define_driver("ktd0", "", 0, fs.spec, doio);
  IF i # err.ok THEN std.print('kt3: ktd0: error %h\n', i); HALT(i) END;
  m := di();
    os.new_process(interrupt, SYSTEM.ADR(wsp), SIZE(wsp), driver);
    a := VECTOR; oldv0 := a^; a^ := driver;
    a := a + 1;  oldv1 := a^; a^ := SYSTEM.ADR(ipted);
  ei(m);
  env.final(stop);
  m := di(); transfer(ipted, driver); ei(m);   (* as an interrupt would *)
  std.print('kt3: up\n');
  env.become_ipr;
  os.ini_signal(park, {}, 0);
  LOOP os.wait(park) END
END kt3.
