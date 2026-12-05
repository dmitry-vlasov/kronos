MODULE kt; (* can a parked driver task be killed?  kt [-s] : -s parks with suspend *)

IMPORT  err: defErrors;
IMPORT  req: defRequest;
IMPORT  os : osKernel;
IMPORT  fs : osFiles;
IMPORT  env: tskEnv;
IMPORT  arg: tskArgs;
IMPORT  std: Terminal;

VAR park: os.signal_rec; i: INTEGER;

PROCEDURE doio(VAR r: req.REQUEST);
BEGIN r.res := err.ok END doio;

PROCEDURE stop;
BEGIN std.print('kt: final ran\n') END stop;

BEGIN
  i := fs.define_driver("ktd0", "", 0, fs.spec, doio);
  IF i # err.ok THEN std.print('kt: ktd0: error %h\n', i); HALT(i) END;
  env.final(stop);
  std.print('kt: up\n');
  env.become_ipr;
  IF arg.flag('-','s') THEN
    os.suspend(os.active(), -1)
  ELSE
    os.ini_signal(park, {}, 0);
    LOOP os.wait(park) END
  END
END kt.
