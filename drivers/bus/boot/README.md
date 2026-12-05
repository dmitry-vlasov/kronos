# Boot hooks (2026-10-25; the 20K's installed 2026-11-24)

`profile.@` = the world's /profile.@ with one line added after `human -i`: `/usr1/rc`.
Each machine then runs its own `/usr1/rc.@` from its data volume (a missing one only
prints "no such entry"):

* `host_rc.@` -> the OneChipBook's /usr1/rc.@: `sleeptime 0` (from /usr1/c) and `/usr1/c2/kbusd &`.
  kbnet stays manual there: `net` (slnet) must set the host's address first.
* `k20_rc.@`  -> the Tang Nano 20K's /usr1/rc.@: `/usr1/kb/kbusd &`, `delay 2` (gpud HALTs if
  /dev/kbi1 is not there yet), `/usr1/c2/gpud &`, then from /usr1/kb `TT2KB 1 0 0 &` (the bus
  console driver: tty1/key1 for the profile's `login`; the loader finds SIOkbus.cod
  through BIN's "."), `/usr1/ped/busmouse` (the mou0 driver ped and bCAD need, fed by
  kterm's mouse words), `delay 1`. kbnet (10.0.0.2) and pingd stay manual on the 20K:
  kbnet beside gpud has not been tried.
  **The card's /dev/tty1 was a plain file, not a device node** (2026-11-24): fixed on
  the card's disk with `rm /dev/tty1; mknode /dev/tty1 tty1` as sys -- a login on tty1
  needs that node (kbus README, the terminal section).

On the OneChipBook since 2026-10-25 (old profile kept as /profile.bak on the board).

On the 20K since 2026-11-24. The card in the module was NOT the v5 image of
`~/dev/kronos-backups/2026-10-25-tang20k-card/`: its /profile.@ had no `/usr1/rc` line
(and nine logins, tty0-tty8, where the world's has eight) and /usr1 had no rc.@, so kbusd
and gpud had to be started by hand after every power cycle. Installed over the UART:
`PORT=/dev/ttyUSB2 tools/uart/pushcod.sh /usr1 profile.@ rc.@` (the profile goes to /usr1
first: pushcod's `$DEST/name` would make `//profile.hex` for `/`), then on the card's
console `cp /profile.@ /profile.bak` and `cp /usr1/profile.@ /profile.@` -- `cp` asks
`name ?` and wants a `y`; a command sent while it waits is eaten as the answer (that cost
one failed push). Verified with `csum`: /profile.@ 921 1531 (= the v5 hook profile byte
for byte), /profile.bak 912 1619, /usr1/rc.@ 41 3174. Proven by `openFPGALoader -b
tangnano20k -r`: the boot console prints kbusd's and gpud's start lines before
`username:`, and the host's `gpush status` answers at once.
