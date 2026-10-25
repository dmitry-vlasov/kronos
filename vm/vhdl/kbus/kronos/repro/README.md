# Repros found while bringing up kbusd (2026-10-25)

Build with `../build_kronos.sh OUT kt3.m kc.m`, put the .cod files on a copy of the
world's xd2 with mkxd, boot vm/int (vmdrive, KUSER=sys).

* `kt.m`, `kt2.m`, `kt3.m` -- a driver task shaped like kbusd (define_driver, become_ipr,
  park; kt2 adds the interrupt coroutine on vector 13h, kt3 also runs it once). All three
  DIE CLEANLY on `kill` -- the park wait and the coroutine are NOT why kbusd hung in "stop".
* `kc.m PATH` -- open PATH for writing, write 4 bytes, close, reporting each step.
  `kc :ktd0` -> open OK, write 87h (bad_desc), and afterwards `kill` of the driver task
  leaves it in "stop" for ever. `mknode /dev/ktd0 ktd0; kc /dev/ktd0` -> all fine and
  kill works. **BIO's ':' open of a spec device is broken** (ROADMAP direction 2 q. 5).
