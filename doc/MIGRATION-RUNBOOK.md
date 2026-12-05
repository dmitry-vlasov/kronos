# Runbook: the December world on the board, the network kernel, and the six forks

*Exact procedures for the three steps proposed in the handbook (§6), written
2026-09-12. Every emulator part was rehearsed that day on copies of the
December-2025 image; the board and card parts follow the same tools and are
marked where they have not yet been run on hardware.*

Conventions used throughout:

- `$R` is the repository root (`/home/dmitry/dev/kronos`), `$W` a scratch
  directory of your choice (`export W=~/dev/kronos-migration; mkdir -p $W` —
  the directory the roadmap and the sessions use).
  Run everything from `$R`.
- `mkxd` means `python3 $R/fpga/onechipbook/mkxd.py`.
- The emulator boots from the **second** image, writes to every image it is
  given, and is driven by `vm/int/tools/vmdrive.py`, which logs in as `sys`
  when `KUSER=sys`, answers the OS's `?` and `password:` prompts when
  `YES=1`, paces the console input, and stops when `boo` powers the devices
  off (the emulator never returns from `boo`; relaunch to boot the new
  image). `KRONOS_YEAR=real` is required for the December world to show the
  true date.
- **Never write to a volume with host tools after the OS has booted it.**
  `mkxd put` is used only on images the OS has not touched yet, or on
  partitions pulled from a powered-off card.
- OS command lines are kept under ~70 characters (`cd` first, then the
  command). Scripts are run by name from `/sys` (`comp`, `allx`, `cpbin`).
- The card is written partition by partition through the partition device
  nodes (`/dev/sdX2`, `/dev/sdX3`); `mkcard.py` sizes each partition to
  exactly its image, so a same-size image is a drop-in replacement. Nothing
  here touches partition 1 (`xd0`, the boot volume) or partition 4 (FAT).
- To kill a stray emulator: `pkill -f 'build/kronos_v[m]'` (a plain pattern
  kills the shell that runs it).

Recovery at any point: `dd` the whole-card backup of step 1.1 back onto the
card. The board itself is not modified by steps 1–3 except in 1.9 (a new
bitstream), which is optional.

---

## Step 1 — migrate the board to the December world

What this achieves: the 2017 date ceiling is gone (`Time` with
`LAST_YEAR = 2053`, `dt` to 2053), the VGA console is 128 columns from the
source, `kc` adapts its width, and every Modula-compiled program on the card
is re-keyed to the new world. The C worlds keep working because C-built
`.cod` import Modula modules with `-1` keys; only their two Modula bridge
modules must be rebuilt.

### 1.0 Preconditions

```
cd $R
git log --oneline -1                      # at or after the commit that added this runbook
cd vm/int && cmake -B build && cmake --build build && cd $R     # the emulator
python3 -c "import struct, hashlib"       # python3 only, no other packages
ls vm/int/build/kronos_vm vm/int/tools/{vmdrive.py,worldbuild.sh,mkoverlay.sh}
```

You need: the SD card from the board and a reader; the serial console
(CP2102 at 57600 8N1, `/dev/serial/by-id/usb-Silicon_Labs_CP2102_*`); a
host terminal at least 128 columns wide for the migrated console.

Decide the RTC policy now: the card migration works with the RTC still
ten years slow (dates read 2016 until 1.9 is done; valid until 2027-12-31).
1.9 was done on 2026-09-12: the board's RTC holds the true date.
1.9 is the only step that needs Quartus and a flash.

### 1.1 Back up the card

Backups live outside the repository in `~/dev/kronos-backups/<date>/`
(the directory of 2026-09-12 already holds the bitstream that is on the
board, a full git bundle, the uncommitted working-tree patch and the July
card snapshots — see its `README.md`). The card is imaged by
`tools/backup_card.sh`, which copies the whole card, carves the four
partitions out of the image and runs `mkxd info` on the Excelsior ones:

```
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL        # find the card: 4 partitions, one FAT16 labelled KRONOS
sudo bash fpga/onechipbook/tools/backup_card.sh /dev/sdX
#   -> ~/dev/kronos-backups/<date>/card/{card.img, card.img.sha256, partitions.txt,
#      p1_xd0.dsk, p2_xd1.dsk, p3_xd2.dsk, p4_fat.img, p*_info.txt}
sudo blockdev --getsz /dev/sdX2              # must print 41680 (= 21340160 bytes / 512, the xd1 image)
```

The script refuses a device with a mounted partition and never guesses the
device name. If `--getsz` does not print 41680, the card was built from a
differently sized `xd1`; then skip the per-partition writes in 1.7 and
rebuild the whole card with `mkcard.py` (the alternative given there).
Restoring the whole card is `sudo dd if=~/dev/kronos-backups/<date>/card/card.img
of=/dev/sdX bs=4M conv=fsync`.

### 1.2 Pull the live system and ctool volumes

The board has written to both volumes since the images in git were made
(`MSDOS.cod`, `netdrv.cod`, the C worlds, `netres.@`, …), so work from the
card, not from the repo copies.

```
B=~/dev/kronos-backups/$(date +%F)/card                        # written by backup_card.sh in 1.1
cp $B/p2_xd1.dsk $W/board_xd1.dsk                              # /dev/xd1 = the system volume
cp $B/p3_xd2.dsk $W/board_xd2.dsk                              # /dev/xd2 = /usr1, the C worlds
mkxd info $W/board_xd1.dsk        # magic OK (CXE), 5210 blocks
mkxd info $W/board_xd2.dsk        # magic OK, label ctool
mkxd ls   $W/board_xd2.dsk -l --md5 > $W/board_xd2.lst
grep -E '\.(cod)$' $W/board_xd2.lst | grep -E '/(k_run|c_run|rx|rx2|rx3|sleeptime|sleep|rtcset|slping|slecho|slsend|NETslip)\.cod' > $W/modula-on-xd2.lst
cat $W/modula-on-xd2.lst
```

The last file lists every **Modula-compiled** program on `/usr1` — each of
these is keyed to the old world and must be replaced in 1.5/1.6. Expected
entries (from the tooling history; the live card is authoritative):
`/c/k_run.cod`, `/c/c_run.cod` (the K&R world's bridge), the ANSI world's
bridge copies under `/c3` or beside its clib, `/c/rx3.cod`, `/c/sleeptime.cod`,
`/c2/rtcset.cod`, `/c2/slping.cod`, `/c2/NETslip.cod`, `/c2/slsend.cod`,
`/c2/slecho.cod`. C-built programs (`csum`, `unhex`, `tohex`, `cpp`, `p_code`,
`a_asm`, `lnk`, `anstest`, `kmm`, …) need nothing.

Also note from `board_xd1` anything you want to carry over that the
December image does not have: `/etc/KC.SETUP` and `/etc/EX.SETUP` (user
settings) are the only candidates; `/bin/MSDOS.cod`, `/bin/netdrv.cod`,
`/bin/netKernel.cod` are old-world binaries and are rebuilt below.

### 1.3 Build the December world with the tree's changes

```
bash vm/int/tools/mkoverlay.sh $W/ovl                # sys/drvVM/*.m + usr/util/*.m from git
INSTALL=1 OVERLAY=$W/ovl OUT=$W/world bash vm/int/tools/worldbuild.sh
```

Expected report (about 60 s): `compiled modules: 158`; `REBOOT (boo)`;
codes `153 identical (modulo times)` with `TT2ANSI.cod` differing by 9 bytes
(the 128-column immediate plus the two time words), `kc.cod` 35 836 bytes,
`LD.cod` 36 bytes (1991 import keys), four `NEW` printer/plotter drivers;
`SYSTEM.BOOT: 298520 bytes, ~100 words differ`. Any `DIFF` outside that set,
any `***`, `time conflict` or `no such entry` line means stop and look at
`$W/world/build.log`.

`$W/world/xd1.dsk` is now the new system volume: `SYSTEM.BOOT` installed,
`/bin`, `/ipr`, `/usr/bin`, `/sym`, `/ref` refreshed by `cpbin.sh`
(`cp -om` = copy over existing names and delete the source), `/sys` tidy.
Do **not** run `mkxd put` on it from here on; the OS has booted it.

### 1.4 Rebuild the Modula parts of the C world against the new keys

Stage the sources on a small volume, compile them in one emulator boot on
the new system volume, then harvest.

```
mkdir -p $W/stage/bridge $W/stage/u
cp toolchain/pcc/bridge/{k_run.d,c_run.d,k_run.m,c_run.m} $W/stage/bridge/
cp drivers/onechipbook/{sleeptime,sleep,rtcset}.m tools/uart/{rx,rx2,rx3}.m $W/stage/u/
mkxd create $W/stage.dsk --size-mb 8 --label stage
mkxd import $W/stage.dsk $W/stage
```

Only the four bridge units are staged — never `bridge/BIO.d`, `Heap.d`,
`Strings.d`, `lowLevel.d`, `StdIO.d`, `tskEnv.d`: compiling those would mint
new keys for the system libraries and break the world.

```
KUSER=sys YES=1 KRONOS_YEAR=real XD0=$W/world/xd0.dsk XD1=$W/world/xd1.dsk XD2=$W/stage.dsk \
WAIT=180 LOG=$W/compile.log \
CMDS="cd /usr1/bridge;\
{ SYM='. /sym /usr/sym' mxOUT=*=. } mx k_run.d;\
{ SYM='. /sym /usr/sym' mxOUT=*=. } mx c_run.d;\
{ SYM='. /sym /usr/sym' mxOUT=*=. } mx k_run;\
{ SYM='. /sym /usr/sym' mxOUT=*=. } mx c_run;\
cd /usr1/u;\
{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx sleeptime sleep rtcset;\
{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx rx rx2 rx3;\
cd /sys/net;\
{ SYM='/sym /usr/sym' mxOUT=*=/bin } mx msdos;\
delay 5" python3 vm/int/tools/vmdrive.py | grep -E 'lines [0-9]+ +time|\*\*\*|no such|conflict'
```

Expected: one `lines N time … "X.cod" N words` line per module
(`k_run.sym`, `c_run.sym`, `k_run.cod` 250 words, `c_run.cod` 244 words,
`sleeptime`, `sleep`, `rtcset`, `rx`, `rx2`, `rx3`, `MSDOS.cod`) and no
error lines. `MSDOS.cod` lands directly in `/bin` of the new system volume
(written by the OS, which is fine).

```
mkxd export $W/stage.dsk /bridge $W/out/bridge --raw
mkxd export $W/stage.dsk /u      $W/out/u      --raw
ls -l $W/out/bridge/*.cod $W/out/u/*.cod
cp $W/out/bridge/{k_run,c_run}.{cod,sym} toolchain/pcc/bridge/bin/      # the repo's bridge, for future host-built volumes
bash toolchain/pcc/crts/build_ansi.sh                                     # refreshes crts/build3 with the new bridge
```

The new `k_run.cod`/`c_run.cod` differ from `toolchain/pcc/bridge/bin` in
28/40 bytes (times and import keys) — expected.

### 1.5 Update the pulled ctool volume

Replace every Modula-compiled program found in 1.2 with its new build, on
the pulled copy (the card is out of the board, so the OS holds no cache of
it):

```
for p in $(awk '{print $NF}' $W/modula-on-xd2.lst); do
  n=$(basename $p .cod)
  case $n in k_run|c_run) src=$W/out/bridge/$n.cod ;; *) src=$W/out/u/$n.cod ;; esac
  [ -f "$src" ] && mkxd put $W/board_xd2.dsk $p $src || echo "no new build for $p"
done
mkxd ls $W/board_xd2.dsk -l --md5 | grep -E '/(k_run|c_run|rx3|sleeptime|rtcset)\.cod'   # dated today
```

Programs from `drivers/onechipbook` that the loop reports as "no new build" (`slping`,
`slecho`, `slsend`, `NETslip`) belong to step 2; leave them, they simply
will not load until then.

### 1.6 Rehearse the migrated pair in the emulator

```
KUSER=sys YES=1 KRONOS_YEAR=real XD0=$W/world/xd0.dsk XD1=$W/world/xd1.dsk XD2=$W/board_xd2.dsk \
WAIT=120 LOG=$W/rehearse.log \
CMDS="dt;cat /sys/system.cnf;du /bin;ls -la /usr1/c2/*;cd /usr1/c3;anstest;cd /usr1/c;cc qtest;qtest" \
python3 vm/int/tools/vmdrive.py | tail -60
```

Pick the C programs from what `$W/board_xd2.lst` actually contains (one
from each world that is on the card). Pass criteria: `dt` prints the true
2026 date; `cat`, `du`, `ls` run (these are exactly the commands that died
with `time conflict with "Terminal"` when only the boot image was
transplanted); the C programs load and run. The one failure signature that
matters is `recompile "X": time conflict with "Y"` — it names a
Modula-compiled file keyed to the old world that 1.2 missed; rebuild it as
in 1.4 and `put` it as in 1.5.

### 1.7 Write the card

```
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL                  # the card must be listed; its name can change between insertions
sudo bash fpga/onechipbook/tools/write_card.sh /dev/sdX $W/world/xd1.dsk $W/board_xd2.dsk
```

`write_card.sh` refuses a target that is not a block device of exactly the
image's size, writes with `fsync`, reads each partition back and compares it
with the image, then ejects. **Never use a bare `dd of=/dev/sdX2`**: with
the card absent it creates a regular file `/dev/sdX2` at RAM speed and
reports success (this happened on 2026-09-12; the symptom was a `dd` that
"finished in a fraction of a second"). If that has happened, `sudo rm
/dev/sdX2 /dev/sdX3` before inserting the card again.

Alternative when the sizes do not match (1.1): rebuild the whole card and
write it entirely — the FAT partition's contents are lost, copy them off
first.

```
python3 fpga/onechipbook/mkcard.py --xd0 excelsior/xd/xd0.dsk \
    --xd1 $W/world/xd1.dsk --xd2 $W/board_xd2.dsk --card-mb 1024 --out $W/card.img
sudo dd if=$W/card.img of=/dev/sdX bs=4M status=progress conv=fsync
```

### 1.8 Boot the board and verify

Host terminal ≥128 columns (`stty cols 128` in the console program, or a
wide window). Power on, log in as `sys` at the VGA or serial console. Then:

```
dt                              -- still 2016 until 1.9 (the RTC offset)
cat /sys/system.cnf
dt                              -- the clock refreshes on a disk access
ls -la /bin                     -- long listing, 128 columns wide
cd /usr1/c2
sleeptime 0
MSDOS &
mknode /dev/xd3 xd3             -- only if `ls /dev` lacks it
mou /mnt /dev/xd3 fs=MSDOS
cd /mnt
ls                              -- empty unless files were dropped on the FAT partition from Linux
cd /                            -- leave the mount point before releasing it
mou /mnt -r
cd /usr1/c3
anstest                         -- or whichever C program you used in 1.6
cd /usr1/mm
metamath exit                   -- the 24 MB heap that the emulator could not give it
kc                              -- the 126-wide layout; F10 exits
```

Done on the board 2026-09-12 (driven over the serial console with
`tools/uart/bcmd.py`): `dt` 2016, the config file and `dt` again, `sleeptime 0`,
`qtest`/`csum` (`/c2`), `anstest`/`hello3` (`/c3`), `strtest` (`/c`),
`metamath exit` (`/mm`, full heap), `kmm3` (`/mmx`), the FAT mount and
release. All as expected; the FAT partition was empty because nothing had
been put on it.

From the host, one UART round trip proves the transfer tools:
`PORT=... GAP=0.0006 bash tools/uart/pushcod.sh /usr1/c2 tools/uart/csum.cod`
(uses the rebuilt `rx3.cod` and the C-built `unhex`/`csum`).

If the board does not reach a login: power off, put the card in the
reader, `dd` the backup from 1.1 back, and compare `$W/world/xd1.dsk`
against the emulator boot of 1.6 — they are the same bytes, so a board-only
failure points at the card write (sizes, partition node) rather than at the
world.

### 1.9 The RTC: run the true date (optional now, required before 2028) — done 2026-09-12

The DS3231 was kept ten years slow because `i2c_rtc` refused years outside
`YEAR_MIN..YEAR_MAX` = 1986..2017. `rtcset.m` accepts 1986..2053 (rebuilt
in 1.4) and, since commit "ocb/rtc: YEAR_MAX 2053", so does the RTL
(`src/i2c_rtc.vhdl` default; benches updated and passing). What is left is
the bitstream:

1. Build and flash (board on, USB-Blaster attached, the CP2102 unplugged —
   they share a USB port): `bash fpga/onechipbook/tools/flash.sh
   kronos_onechip` (compile, the mandatory `quartus_cpf`, program). Check
   the fit summary it prints stays near 10,950 LE and the setup slack
   positive. Unplug the Blaster, power-cycle.
2. On the board: `cd /usr1/c2; rtcset 2026 9 12 14 30 00` (the true date),
   then `cat /sys/system.cnf; dt`. New files are stamped with the true date.
   If `dt` shows the 2017-07-19 fallback instead, the module was not read
   (I²C or a value out of range): `rtcset` again, and check with
   `rtc_probe` if it persists.
3. Save the new bitstream beside the old one:
   `cp fpga/onechipbook/output_files/kronos_onechip.{sof,pof}
   ~/dev/kronos-backups/$(date +%F)/bitstream/`.

The emulator needs `KRONOS_YEAR=real` for the same effect (default still
pins 2017, which the December `Time` also accepts).

**Done 2026-09-12** (e9cbe65: the bitstream with `YEAR_MAX` 2053 flashed —
kept as `kronos_onechip_PREV_2026-09-12_rtc2053.pof`, see 2.6 — and the RTC
set to the true date).

---

## Step 2 — the network kernel

What this achieves: `netKernel`, `netdrv` and `ip` become part of
`SYSTEM.BOOT`, so their registry is one instance for every task; a link
driver started from the shell (`NETslip`) is then visible to every client.
Rehearsed in the emulator 2026-09-12: the kernel boots with the four extra
modules, `NETslip` registers `sl0`, and `slsend` — a separate task — opens
it and transmits (previously `open sl0: 143`).

### 2.1 Build the world with the net kernel

The overlay adds `sys/os/system.m` with `IMPORT osNet`, a reduced
`sys/net/osNet.m` (netKernel + netdrv + ip; the original also pulls udp, rpc,
nfs, which are not compiled in this world), and the tree's
`sys/net/netKernel.m`, whose byte copy is a Modula loop instead of the
`bmv` opcode (97h) that the OneChipBook microcode does not implement — the
image's copy compiles and runs in the emulator but traps 7h on the board
the moment a frame is copied (found 2026-09-12 with the first `slsend`). `PRE` compiles the stack before
`comp.sh` runs, because no `comp.@` covers `sys/net`. `ip.d` and `osNet.d`
are compiled too (they have no `.sym` on the image; nothing else imports
them, so no cascade). `netKernel` and `netdrv` keep their 1992 keys from
`/sym` and `/usr/sym`.

```
bash vm/int/tools/mkoverlay.sh $W/ovl --net --vm-pty      # --vm-pty: frees tty3 for the emulator's pty line
PRE="cd /sys/net;{ SYM='/sym /usr/sym /sys' mxOUT=*=/sys } mx ip.d osNet.d;{ SYM='/sym /usr/sym /sys' mxOUT=*=/sys } mx netKernel netDrv ip osNet" \
INSTALL=1 OVERLAY=$W/ovl OUT=$W/world bash vm/int/tools/worldbuild.sh
```

Expected: `compiled modules: 158`, `ip.sym`, `osNet.sym`, `netKernel.cod`
318 words, `netdrv.cod` 71, `ip.cod` 877, `osNet.cod` 1; the kernel-only
image grows from 44K to 50K; `SYSTEM.BOOT: size 304748 vs reference 298520`
(expected — a different module set); `DIFF system.cod` (+12 bytes) and
`netKernel.cod` (16 bytes: times and import keys), `NEW ip.cod netdrv.cod
osNet.cod`. For the board build, omit `--vm-pty` (the board's link is a
different device; its `profile.@` line for tty3 fails harmlessly).

### 2.2 Compile the link driver and its tests against that world

```
mkdir -p $W/stage2/u
cp drivers/onechipbook/{NETslip,slsend,slecho,slping}.m $W/stage2/u/
mkxd create $W/stage2.dsk --size-mb 8 --label stage
mkxd import $W/stage2.dsk $W/stage2
```

The working tree may carry a VM-reduced `NETslip.m` (`MTU = 300`, `NBUF = 2`,
uncommitted); for the board use the committed values (`MTU = 600`,
`NBUF = 4`): `git stash` before staging, or copy from `git show
HEAD:drivers/onechipbook/NETslip.m`.

```
KUSER=sys YES=1 KRONOS_YEAR=real KRONOS_SLIP_PTY=1 \
XD0=$W/world/xd0.dsk XD1=$W/world/xd1.dsk XD2=$W/stage2.dsk WAIT=180 LOG=$W/net.log \
CMDS="cd /sys;config -l system;cd /usr1/u;\
{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx NETslip slsend slecho slping;\
NETslip csr=177610b trap=110b &;delay 3;slsend;delay 3" \
python3 vm/int/tools/vmdrive.py | grep -v -E '^\s*[0-9]+\s*$' | tail -40
```

Pass criteria: `config -l` lists `netKernel netdrv ip osNet` before
`system`; the four modules compile; `NETslip: sl0 up on csr=FF88 trap=0048`;
`slsend: 192.168.240.2 -> 192.168.240.1 through sl0` followed by three
`seq N: no reply` lines (no peer is attached) and **not** `open sl0: 143`.

To get replies in the emulator, attach the host to the pty the emulator
announces in `$W/net.log.err` (`slip-pty: /dev/pts/N`) before running
`slsend`: `sudo slattach -p slip -s 115200 /dev/pts/N &` and `sudo ip addr
add 192.168.240.1 peer 192.168.240.2 dev sl0; sudo ip link set sl0 up`.
The host kernel then answers the echo requests. (Not re-run this session;
the same attachment worked for `slping` in September.)

```
mkxd export $W/stage2.dsk /u $W/out/u2 --raw
```

### 2.3 Deploy to the board

Put the four `.cod` from `$W/out/u2` onto the pulled ctool volume at the
paths listed in `$W/modula-on-xd2.lst` (`/c2/NETslip.cod`, `/c2/slsend.cod`,
…), exactly as in 1.5, then write both partitions as in 1.7 (the system
volume now carries the net kernel). On the board:

```
cd /usr1/c2
NETslip csr=740b trap=110b &        -- the second UART: I/O 0F0h, ireq 2
slsend                              -- through the driver; the ESP answers 192.168.240.1
slping n=3                          -- the old direct-register test, for comparison
```

Pass: `sl0 up on csr=01E0 trap=0048` and `slsend: 3/3 replies through the
driver`. Do not put `NETslip` in `system.cnf`: it is a shell-started task
by design (the boot-time loader would need it resident, and the 2026-09-06
attempt did not boot).

**Done on the board 2026-09-12 21:00**: `config -l system` lists
`netKernel netdrv ip osNet` before `system`; `NETslip csr=740b trap=110b &`
→ `sl0 up on csr=01E0 trap=0048`; `slsend` → three `36 bytes, icmp_type=00,
from 192.168.240.1` and `3/3 replies through the driver`. The registry
problem of 2026-09-06 is closed. (A `hi` afterwards shows `MOUSEqq`
aborted at boot: the image's `/profile.@` starts a mouse driver the board
does not have; harmless, and a candidate for removal from that profile.)

### 2.4 The IP layer: requests to real servers (done in the emulator 2026-09-12)

Three things stood between the link and a request to an internet server,
all found with a user-space SLIP peer on the emulator's pty
(`vm/int/tools/slippeer.py /dev/pts/N`: answers ICMP echo itself, forwards
UDP through an ordinary socket, no root needed):

1. **`ip.m` spoke a private dialect.** The 1991 code laid the IP header
   out in little-endian 16/32-bit fields with byte 0 as `54h` and stored the
   checksum *un*complemented; only another Kronos on the same ARCNET could
   read it. It now builds and parses the header in network byte order
   (`swap32` for the addresses, RFC flags/fragment offset, the checksum
   complemented). `udp.m` likewise (ports, length).
2. **`definepath` never linked its path** into the list `findpath` walks,
   so no gateway route ever worked; one `nos.tie(paths,p)` fixes it.
3. **Modula-X `<<`/`>>` on a BITSET rotate**, so every byte-swap term must
   be masked (192.168.240.2 came out as 240.170.240.170 until it was).

`mkoverlay.sh --net` carries the corrected `ip.m` and `udp.m`; the build's
`PRE` compiles `udp.d`/`udp` too (the board's kernel gets `udp.cod` in
`/bin`; `udp` is instantiated by the client task and registers with the
kernel's `ip`). Three programs in `drivers/onechipbook`:

- `slnet` — `ip.sethost(192.168.240.2)`, `definedriver("sl0", hosts 1..254)`,
  `definepath(net, host 1, every other network)`: run once per boot after
  `NETslip … &`.
- `ipping [a= b= c= d=] [n=]` — ICMP echo through `ip.transmit`/`ip.install`
  (not through the driver as `slsend` does).
- `ntp [a= b= c= d=] [tz=H] [-s] [-r]` — the first request: SNTP to
  time.google.com (216.239.35.0), prints the date; `-s` sets the OS clock,
  `-r` writes the board's RTC through the FPGA registers.

Emulator result, peer on the pty: `ipping` 3/3 to the peer and 2/2 to
8.8.8.8, `ntp: 2026-09-12 19:59:44 UTC (stratum 1, from 216.239.35.0)`.

Board build and deployment (the `PRE` now includes `udp`):

```
bash vm/int/tools/mkoverlay.sh $W/ovl --net
PRE="cd /sys/net;{ SYM='/sym /usr/sym /sys' mxOUT=*=/sys } mx ip.d osNet.d udp.d;{ SYM='/sym /usr/sym /sys' mxOUT=*=/sys } mx netKernel netDrv ip osNet;{ SYM='/sym /usr/sym /sys' mxOUT=*=/bin } mx udp;{ SYM='/sym /usr/sym' mxOUT=*=/bin } mx msdos" \
INSTALL=1 OVERLAY=$W/ovl OUT=$W/world bash vm/int/tools/worldbuild.sh
#  stage drivers/onechipbook/{slnet,ipping,ntp}.m on a volume, compile them in one boot of $W/world
#  ({ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx slnet ipping ntp), export, then
for n in slnet ipping ntp; do mkxd put $W/board_xd2.dsk /c2/$n.cod $W/out/u3/$n.cod; done
sudo bash fpga/onechipbook/tools/write_card.sh /dev/sdX $W/world/xd1.dsk $W/board_xd2.dsk
```

On the board (ESP in its socket):

```
cd /usr1/c2
NETslip csr=740b trap=110b &
slnet
ipping                          -- the ESP answers
ipping a=8 b=8 c=8 d=8          -- through the ESP's NAT
ntp tz=2 -r                     -- time.google.com, and the RTC is set from it
cat /sys/system.cnf
dt
```

### 2.5 On the board (2026-09-13): the Kronos reached the internet

Deployed entirely over UART, no card reader: the corrected `SYSTEM.BOOT`
was pushed with `pushcod.sh` to `/sys/system.boot` and installed with
`config -b /dev/xd1 system` (verified with `sdf`); then a **power cycle**
(never `boo` over the UART — it leaves the board half-restarted);
`udp.cod` pushed to `/bin`, and `slnet`/`ipping`/`ntp` to `/usr1/c2`.

On the board: `NETslip csr=740b trap=110b &` → `sl0 up`; `slnet` bound the
layer with no version conflict (the pushed programs match the pushed
kernel); **`ipping a=8 b=8 c=8 d=8` got a reply from 8.8.8.8** — an ICMP
echo to a real internet host, out through the ESP's WiFi NAT and back up
the OS IP stack. That is the goal reached.

**Reliability is the open problem.** The link is intermittent: the first
ping to 8.8.8.8 replied, a later run of six got nothing, `ntp` got no
reply across several tries. The path is proven, so this is loss, not a
code fault. Most likely causes, to try in order:
- the ESP-01S dropping its WiFi association (check/reset the ESP;
  `esp_slip_router` firmware);
- console-UART traffic starving the SLIP receive interrupt (the board
  drops input bytes while it does its own I/O) — test with minimal console
  output, or from the VGA console instead of over the serial line;
- `NETslip` buffers (`NBUF=4`, `MTU=600`) not draining — a program that
  works right after `slnet` but not after several packets points here.
`ntp` retries nothing internally; wrap it, or fix the link first.

**UDP specifically needed a real checksum (fixed 2026-09-13).** A UDP datagram
with checksum 0 is dropped when it crosses the ESP's NAT (the NAT rewrites the
source port and corrupts the zero field); `udp.m` now computes the real
checksum, verified in the emulator (`slippeer.py` reports `udp checksum OK` and
NTP replies). ICMP has no checksum field and always crossed the NAT. So on the
board ICMP to 8.8.8.8 replies when the link is up, and `ntp` will too once the
link is stable. Deploy the key-matched `udp.cod` by recompiling `udp.m` INSIDE
the board's world (`mx udp` against its `/sys` keys), not by rebuilding the
world (which re-keys `ip` and would force a `SYSTEM.BOOT` re-push).

Beyond this: TCP (`tcp.m`, 1492 lines, untested; it will need the same
byte-order treatment), a DNS query over `udp` (same shape as `ntp`), and a
bridge so C programs can use the stack.

### 2.6 The link tools and the ESP reset (2026-09-14)

Bring the link up in one command from a fresh boot, then measure:

```
cd /usr1/c2
net                             -- = sleeptime 0; NETslip csr=740b trap=110b &; delay 2; slnet; ntp tz=2 -r
ipping a=8 b=8 c=8 d=8          -- the first request after boot often gets no reply; the second does
slstat                          -- NETslip's counters (frames/bytes in and out, bad IP checksum, short,
                                --   ring full, too big) + the FPGA's rx-FIFO overrun/high-water/fill
slstat -c                       -- ...and clear them
slregs                          -- RCSR/XCSR of the ESP UART: 40h = armed, nothing pending; C0h = a byte
                                --   is waiting that nobody reads (Kronos-side fault)
esprst                          -- pulse the module's RST (needs the 2026-09-14 bitstream; on an older
                                --   one it says "no pulse seen")
```

**ONE `net` (one NETslip) per boot.** Until the 2026-09-14 fix NETslip armed
the interrupt vector before registering `sl0`; a second start hijacked the
vector, halted on the duplicate registration, and its orphaned coroutine ate
every incoming byte — `slstat` shows tx rising and rx frozen at 0, `slregs`
40h, the FIFO high-water mark 1-2 with nothing waiting, `ps` lists several
`NETslip` tasks (`stop`, `stop`, `run`). Only a power cycle clears it. The
fixed NETslip says `sl0 is already up (one NETslip per boot)` and touches
nothing. `slien 0` disarms the ESP rx interrupt so polled tools (`slping`)
can still be used for diagnosis beside a ghost; `slien 1` re-arms.

How the death looks (measured 2026-09-14 on the 2026-09-12 bitstream): after a
`pushcod` the pings get no reply, `slstat` shows the tx counter rising and the
rx bytes frozen, no bad frames, `slregs` says 40h, and `slping n=3` (polled,
to the module's own 192.168.240.1) still gets answered — so the module's WiFi
side is silent while its serial side is alive. **It came back by itself after
about six minutes**; `esprst` is meant to make that seconds.

The other, independent loss (measured the same day): while the link is alive
and the CPU reads the disk for a minute (`csum /usr1/c2/set100k.mm` with
`ipping ... n=120 &` running), 14 of 36 incoming frames arrived corrupted
(`slstat`: bad sum 5, short 9). That is the io2 microcode polling the SD
controller inside one instruction with interrupts blind for ~170 ms per 4 KB;
the FPGA's overrun counter (0F5h) will put a byte count on it once the
2026-09-14 bitstream is flashed.

NETslip now has MTU 576 (ip's buffers are 576 bytes and `alloc` does not check
the length — 600 was a latent overrun) and a private `doio` op `_stats`=2 that
`slstat` calls through `netdrv.open("sl0")`: the driver's procedure runs in
the caller's task, exactly as the kernel's ip calls it for a transmit.

Compiling userland against the board's world without touching the card:

```
S=/tmp/stage; mkdir -p $S/u; cp drivers/onechipbook/{NETslip,esprst,slstat,slregs}.m $S/u/
cp $W/world/xd0.dsk $S/; cp $W/world/xd1.dsk $S/          # the VM writes to its disks
python3 fpga/onechipbook/mkxd.py create $S/stage.dsk --size-mb 8 --label stage; python3 fpga/onechipbook/mkxd.py import $S/stage.dsk $S
KUSER=sys YES=1 KRONOS_YEAR=real XD0=$S/xd0.dsk XD1=$S/xd1.dsk XD2=$S/stage.dsk WAIT=240 LOG=$S/comp.log \
CMDS="cd /usr1/u;{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx NETslip esprst slstat slregs" python3 vm/int/tools/vmdrive.py
python3 fpga/onechipbook/mkxd.py export $S/stage.dsk /u $S/out --raw
PORT=/dev/ttyUSB0 bash tools/uart/pushcod.sh /usr1/c2 $S/out/*.cod       # ~1 min for four small .cod
SIMPLE=1 CONTENT_FILE=drivers/onechipbook/net.@ DEST=/usr1/c2/net.@ GAP=0.005 python3 tools/uart/rxstream.py   # text: rx, from /usr1/c
```

(FPGA 14 turned out to be the wrong line: the register now drives a mask
over FPGA 14/12/13/15/16 and `esprst` defaults to FPGA 12, the real RST wire,
found the same day — `src/esp_reset.vhdl:15-19`, `kronos_onechip.qsf:166-176`,
`drivers/onechipbook/esprst.m:6-17`.)

Flashing the 2026-09-14 bitstream (esp_rst on FPGA 14 at 0x0F4, rx FIFO +
counters at 0x0F5-0x0F7): `bash tools/flash.sh kronos_onechip --no-build`
programs `output_files/kronos_onechip.pof` (md5 `dbebbd07e0d0…`; the previous
one is kept as `kronos_onechip_PREV_2026-09-12_rtc2053.pof`), then unplug the
Blaster and power-cycle. First test: `net`, `esprst` (must say "RST low 20 ms,
released"), `ipping a=8 b=8 c=8 d=8` answers again within ~10 s.

### 2.7 TCP (2026-09-14): works in the emulator and on the board

`excelsior/src/sys/net/tcp.m` was given the ip.m/udp.m treatment (network
byte order, a real checksum sent AND checked, sequence numbers compared
modulo 2^32 -- `$T-` for the whole module -- header options skipped and the
peer's MSS honoured, our segment size 536, IP TTL 64 instead of 4). `tcp.d`
is unchanged. Like udp, tcp is instantiated in the client's task.

Compile against the board's world (the copy of xd1 keeps `tcp.sym` in /sys):

```
S=/tmp/stage; cp $W/world/xd1.dsk $S/xd1_tcp.dsk
# stage tcp.d tcp.m tget.m in $S/stage/u, then one boot:
CMDS="cd /usr1/u;{ SYM='/sym /usr/sym /sys' mxOUT=*=/sys } mx tcp.d;{ SYM='/sym /usr/sym /sys' mxOUT=*=. } mx tcp tget;cp /sys/tcp.sym /usr1/u/tcp.sym"
pushcod.sh /bin tcp.cod ; pushcod.sh /usr1/c2 tget.cod
```

Emulator oracle without root: `slippeer.py` now TERMINATES TCP itself (a SYN
opens a real socket, one segment in flight, retransmit after 1 s, FIN both
ways, every checksum checked). `python3 vm/int/tools/test_slippeer_tcp.py`
proves the peer alone; `S=$S bash vm/int/tools/tcptest.sh` boots the VM with
`KRONOS_SLIP_PTY=1`, attaches the peer, and runs `tget` against a fake
console on 127.0.0.1:7777. Result 2026-09-14: `tget: connected`, the
greeting printed, `hello from kronos` sent and echoed back, 72 bytes in,
closed -- SYN/SYN-ACK/ACK, data both ways, FIN/ACK both ways, all checksums
OK. Four bugs of the 1991 code had to go first, each found by this test:
the peer's window (`twin`) and the window-update reference points were never
taken from the SYN-ACK, so nothing was ever transmitted; an ACK requested
while a send was queued behind a shut window was swallowed; a receive
request larger than already-buffered pushed data waited for its full length;
and the push mark was stored modulo the PUSH ring's size (17) instead of the
data ring's, so the first mark landed at byte 3.

On the board (after a power cycle and ONE `net`):

```
tget show stats                 -- the ESP's own console at 192.168.240.1:7777
tget a=.. b=.. c=.. d=.. p=80 GET / HTTP/1.0 |     -- "|" = the empty line HTTP wants
```

`tget [a= b= c= d=] [p=] [t=ticks] words...` sends the words + CR LF and
prints until the server closes or `t` ticks (default 500 = 10 s) of silence.

Run on silicon the evening of 2026-09-14: `tget show stats` read the ESP
router's console over TCP. The losses seen there are the marginal WiFi
(RSSI -80 dBm), not TCP (`doc/ROADMAP.md`, direction 1).

### The UART deploy loop (what this answered)

Once the kernel on the board matches your build, iterate without a card:
- change a **userland** program → compile it against the board's world,
  `pushcod.sh /usr1/c2 x.cod`, run it. Seconds.
- change a **resident** module (anything in `SYSTEM.BOOT`: `ip`, `netKernel`,
  the OS) → push the new `SYSTEM.BOOT` to `/sys/system.boot`, `config -b
  /dev/xd1 system`, **power-cycle**, then push any userland recompiled
  against it. ~10 min for the 300 KB image.
The one rule: a pushed program only loads if it was compiled against the
exact kernel on the board (else `recompile "X": time conflict`).

---

## Step 3 — decide the six forked utilities

`config`, `find`, `cp`, `dsu`, `ls`, `mv` exist in two lineages: git holds
Leo's later or alternative sources, the December image (and its binaries)
the older ones. Each is decided by building git's version into the world
and testing it in the emulator; the reference behaviour is util.doc
(`doc/util.doc`, the 1992 edition) and the December binary.

### 3.1 Build the candidates

```
bash vm/int/tools/mkoverlay.sh $W/ovl3
mkdir -p $W/ovl3/sys/util/major
cp excelsior/src/sys/util/major/{config,find,cp,dsu,ls,mv}.m $W/ovl3/sys/util/major/
INSTALL=1 OVERLAY=$W/ovl3 OUT=$W/forks bash vm/int/tools/worldbuild.sh
```

The compare step will now list `DIFF` for the six (expected). Two things
it also tells you for free:

- **config**: `allx` ran with **git's** `config`. If `SYSTEM.BOOT` still
  reports only ~100 differing words against the December image, git's
  `config` produces the same image — its extra `-R … cnf=` and the
  `first_word_neq`/`dis_nodes` code do not change the normal path.
- any `***` compile error names a source that no longer matches the
  libraries (none expected; all six compiled in 1991-92 against the same
  definitions).

### 3.2 Test each one in one emulator boot

```
KUSER=sys YES=1 KRONOS_YEAR=real XD0=$W/forks/xd0.dsk XD1=$W/forks/xd1.dsk XD2= WAIT=120 LOG=$W/forks.log \
CMDS="cd /sys;ls;ls -r;ls -t;ls -a;\
cd /sys;config -l system;config -h;\
cd /usr;mkdir ta;mkdir tb;cp /sys/system.cnf ta/f -q;mv ta/f tb/ -q;ls ta/*;ls tb/*;\
mv tb/f /nowhere/ -q;ls tb/*;cp -h;cp ta/ tb/ -q;\
find -h;find /sys -n *.cnf;\
dsu -h" python3 vm/int/tools/vmdrive.py | tail -120
```

Run the same command list once on the untouched December image
(`XD1=excelsior/xd/xd1.dsk` copied to `$W/dec_xd1.dsk`) and diff the two
logs. Decide per utility:

| utility | what differs | keep git's version if… |
|---|---|---|
| `ls` | sort direction of directories vs files and the meaning of `-r` are inverted between the two | its `ls` / `ls -r` order matches util.doc's `ls` page (`-r` = reverse order) and the December output looks wrong against the doc |
| `mv` | git unlinks first and relinks on failure; the image links first | after `mv tb/f /nowhere/` the file is still in `tb` (the rollback works) |
| `cp` | the image adds Excelsior↔MS-DOS text conversion keys | `cp -h` of git's version lists every key util.doc documents and the conversion is not needed (the `MSDOS` server and `msex` convert text) |
| `find` | git adds the `@` verbosity flag and `-v` handling | `find -h` matches util.doc and a search prints its matches |
| `config` | git adds `-R … cnf=` | the `SYSTEM.BOOT` comparison in 3.1 shows the same ~100 words, and `config -l system` prints the same listing |
| `dsu` | image = Dec-1990 menu version (ttyWindows), git = May-1990 plain | `dsu -h` runs and, at the console, its menu is usable; otherwise the plain one. Never run `dsu` with `-f` (format) on a real volume during the test |

Record each decision in the handbook (§4.4) and, for a utility where the
image's version wins, copy it into git from the image:
`mkxd export excelsior/xd/xd1.dsk /sys/util/major/X.m $W/x && cp $W/x/X.m
excelsior/src/sys/util/major/`.

### 3.3 After the decision

Rebuild once more with the chosen sources (`mkoverlay.sh` without extra
copies if git won everywhere), and use that image as the board's system
volume in 1.7. Until then the December binaries stay installed on the
board — they are the ones that were built from the image's sources, so
nothing is lost by deferring this step.

**Done 2026-09-12: git won all six** (see the handbook §4.4 for the
evidence per utility). `mkoverlay.sh` now copies the six from the tree
unconditionally, so the standard build of step 2.1 produces the final
world; the compare step reports them as `DIFF` against the December image
by design (`ls.cod` same size, `cp.cod` 1.1 KB smaller, `dsu.cod` 4.9 KB
smaller, `config.cod`/`find.cod`/`mv.cod` slightly larger).

**On the board 2026-09-12 21:35** (partition 2 rewritten with that world):
`ls` ascending and `ls -r` reversed, git's `config -h` and the plain-text
`dsu -h`, and `NETslip` + `slsend` still `3/3 replies`. The migration plan
of the handbook (§6) is complete; the card holds: the December world with
the 128-column console, the re-keyed C bridge in five worlds, the net
kernel, git's six utilities, and the true-date RTC bitstream.
