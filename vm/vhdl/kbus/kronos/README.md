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
