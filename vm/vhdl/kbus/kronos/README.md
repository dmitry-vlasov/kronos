# The bus from the Kronos side

`kbtest.m` — a Modula-2 command that drives the host's bus node through its
registers (I/O page 0E0h–0E8h, data window 7F4000h; doc/BUS.md §8) and
exchanges `kbus_pattern` packets with the 20K's bench exerciser (node 1).

    kbtest            send 1000 packets to node 1, check what node 1 sends
    kbtest n=20000    more
    kbtest rx         receive only, for a while
    kbtest regs       print the registers
    kbtest pat        four pattern words, to compare with kbus_pattern

## Build (in the emulator, against the board's world)

    S=<scratch>; mkdir -p $S/stage/u; cp kbtest.m $S/stage/u/
    python3 vm/vhdl/onechipbook_kronos/mkxd.py create $S/stage.dsk --size-mb 8 --label stage
    python3 vm/vhdl/onechipbook_kronos/mkxd.py import $S/stage.dsk $S/stage
    KUSER=sys YES=1 KRONOS_YEAR=real XD0=<copy of world xd0> XD1=<copy of world xd1> XD2=$S/stage.dsk \
      CMDS="cd /usr1/u;{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx kbtest;kbtest pat" \
      python3 vm/int/tools/vmdrive.py
    mkdir -p out; python3 vm/vhdl/onechipbook_kronos/mkxd.py export $S/stage.dsk /u/kbtest.cod out
    ls -l out/kbtest.cod      # a FILE of ~1.5 KB -- export creates a directory if given a file name

On the board, after `vm/uart/pushcod.sh /usr1/c2 out/kbtest.cod`, `csum` must
match the PC's (`kbtest.cod 1492 50251` for the 2026-10-24 build). `kbtest pat` must print `pat 5B588828 37B13AD8 E34E77C7 FB8BC2FA` (checked
2026-10-24 against the VHDL algorithm). A plain `kbtest` in the emulator stops
with TRAP 3h: the emulator traps on I/O addresses it does not model
(`INP 0E0 ???`); the real I/O page answers every address.

## The host bitstream

`WITH_KBUS => true` in `onechipbook_kronos/src/OneChipBookTop.vhdl` (default
false), full compile, then `quartus_cpf -c -d EPCS4`. Built 2026-10-24:
11,197 LE (93 %), CPU domain 28.3 MHz (needs 25.77), video 70.5 MHz, no
critical warnings, VLD# on FPGA 175. BCLK = CPU clock / 2 = 12.9 MHz.
WITH_PERF and WITH_PANIC are off in that build.

## kbusd -- the driver (2026-10-25)

`kbusd &` registers `kbo0` (send) and `kbi0` (receive), makes the device
nodes `/dev/kbo0` and `/dev/kbi0` if they are missing (as the superuser, once
per system disk), takes interrupt line 3 (vector 13h) and arms the node's
receive interrupt; `kill <task>` stops it cleanly (CTL cleared, vector
restored). Message format and bulk writes: the header comment of `kbusd.m`.
`kbusd stat [KBO0]`: registers, counters, and the failed transmit tries by
reason. `kbdtest [n=N] [me=N] [peer=N] [bulk] [tx|rx] [KBO0 KBI0]` exercises
it through BIO only; every path defaults to `/dev/kbo0` / `/dev/kbi0`.

**Never open the devices as `:kbo0` / `:kbi0`.** BIO's `:` open succeeds but
every write then fails with 87h (bad_desc), CONTROL answers OK with garbage,
and the open leaves a reference behind that keeps the driver's task from
ever being removed: `kill` leaves it in `stop`, still holding the names, and
only a reboot frees them (a new `kbusd` fails with 8Dh). Reproduced in vm/int
with a 30-line driver and client (2026-10-25); through a device node the
same driver writes and dies cleanly. The fault is in BIO's `_spec` path,
not in kbusd.

A refusal (the receiver's ring of 8 messages is full) is flow control: the
sender waits it out for up to ~1 s (BUSY tries) before the 8 TRIES kept for
real failures are used. Still, one process cannot read while it is inside a
write, so two machines that each send and receive in one process can refuse
each other; for a two-way run use `kbdtest rx &` plus `kbdtest tx` on each.

Measured on the board: plain 1000 messages and bulk 200 x 8
full packets, 0 failed / wrong / dup; aborted first tries ~2 % (plain) and
~7 % (255-word packets), all recovered by the retry. Host <-> Tang Nano 20K
(two Excelsior machines, 2026-10-25): 1009 + 732 received good, 0 wrong.

Build with `build_kronos.sh OUTDIR kbusd.m kbdtest.m` (it refuses an empty
or missing .cod). Two traps found on the way: `lowLevel.move`'s code is cold
after a trip through BIO, and the transmitter waits only 64 BCLK for the
first word -- the driver warms the move up before each header (106 -> 2
aborts per 1000); and an emulator stopped too soon leaves a 0-byte .cod on
the staging image.
