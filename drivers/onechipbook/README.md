# OneChipBook OS utilities (Excelsior side)

Modula-2 commands for the board's FPGA features: suspend, the RTC, the USB
mouse and the SLIP/IP link. They talk to the FPGA's registers with the
standard Kronos I/O ops (`inp`, opcode `90h`, and `out`, `91h` =
`mem[iopage+reg]=val`), the same primitives the console driver uses.

## sleep, sleeptime -- suspend-to-RAM

Full feature docs: [`../../fpga/onechipbook/doc/SUSPEND_TO_RAM.md`](../../fpga/onechipbook/doc/SUSPEND_TO_RAM.md).

| Register (I/O word) | Meaning |
|---|---|
| `0x7FF020` | sleep timeout, in **seconds**; `0` disables auto-sleep |
| `0x7FF021` | write anything = **sleep now** |

### Build (on the board, or in the vm/int VM)

Copy the `.m` files onto the machine and compile each with the Modula-2
compiler, then they are ordinary commands:

```
mx sleeptime          # -> sleeptime.cod
mx sleep              # -> sleep.cod
```

Put the resulting `.cod` files somewhere on the command path (e.g. next to the
other utilities).

### Use

```
sleeptime 1200        # auto-sleep after 20 minutes of no key / no output
sleeptime 60          # ... after 1 minute
sleeptime 0           # disable auto-sleep entirely
sleep                 # sleep immediately; press any key to wake
```

The power-on default (before `sleeptime` is run) is 20 minutes, baked into the
bitstream (`SUSPEND_DEFAULT_SEC`). To make a chosen timeout stick across
reboots, run `sleeptime <n>` from your startup script.

### Notes

- Only a **keypress** wakes the machine; console output cannot (the CPU is
  halted while asleep). The screen is blanked (DPMS) during sleep and returns
  a second or so after waking, once the monitor re-locks sync.

## rtcset -- set the DS3231 from the machine

    mx rtcset            # -> rtcset.cod
    rtcset 2026 12 5 14 30 00

Writes the six date fields to I/O 0x030-0x035 and commits at 0x036; the FPGA
(`src/i2c_rtc.vhdl`) performs the I2C write at its next poll boundary, clears
the oscillator-stop flag, and reads the chip back.

**`dt` may still show the old time.** The OS clock is only refreshed from the
RTC when `XD.doio` runs, i.e. on a real disk access -- and a command whose
`.cod` is already resident does not cause one. Run something that touches the
disk (`cat /sys/system.cnf`) and then `dt`. This looks exactly like the set
having been ignored, and cost an hour of misdiagnosis on 2026-09-06. Before this existed the only way to set the clock was to build
and flash the `rtc_probe` bitstream and flip a DIP switch.

**Set the true date.** The board's December-2025 world accepts 1986..2053
(`Time` LAST_YEAR 2053), and so do `rtcset` and `i2c_rtc` (the RTC reads
2000 + BCD, so 2000..2053). A year outside that range would make `tim.pack()`
return -1 and `XD.doio` plant the 1986 epoch on every disk access, so `rtcset`
refuses it. (Until 2026-09-12 the Feb-2001 world's `Time` had a 2017 ceiling and
the clock was kept ten years slow.)

## slping -- IP from Kronos, over the ESP link

    mx slping             # -> slping.cod
    slping n=3            # ping the ESP router, 192.168.240.1
    slping 8 8 8 8 n=3    # ping through its WiFi NAT

Builds an ICMP echo by hand, SLIP-frames it (RFC 1055: END C0, ESC DB, DC, DD)
and drives the SECOND UART at I/O 0x0F0-0x0F3 -- a second `dl11_console` in the
FPGA on the board's factory ESP socket P15 at 115200 (our TX -> FPGA 236 = the
module's RXD, our RX <- FPGA 237 = its TXD). The ESP runs `esp_slip_router`, so
the far side is a WiFi NAT router.

**First IP from this machine, 2026-09-06:** 3/3 replies from the ESP and 2/3
from 8.8.8.8.

**It POLLS, and that is why it drops packets.** At 115200 a byte lands every
87 us, which no Modula task can keep up with. The receiver interrupt is wired to
CPU ireq 2 for exactly this reason, and `NETslip` must use it. `slping` is a
bring-up tool: it proves the wiring, the baud, the framing and the firmware, and
nothing more.

## NETslip -- a SLIP link driver for the Excelsior IP stack

    cd /sys/net
    { SYM='. /sys /sym /usr/sym' mxOUT=*=/bin } mx netKernel netDrv   # once
    { SYM='. /sys /sym /usr/sym' } mx NETslip
    NETslip csr=740b trap=110b &        # the board's second UART
    NETslip csr=177610b trap=110b &     # the VM's KRONOS_SLIP_PTY line

Registers as `sl0` through `netdrv.definedriver`, so `confignet`/`ip` bind to it
the way they bind to NETwsARC's `arc0`. Structure follows NETwsARC: an interrupt
coroutine that only un-escapes bytes into a ring, a realtime process woken with
`nos.switch` that calls the stack's `alloc`, and an ordinary process that calls
`input` -- neither of which may run at interrupt level. Transmit is polled and
inline; receive has the interrupt, because nothing forces us to accept bytes
late but the wire will not wait.

**STATE: works** -- it carries IP, ICMP and TCP on silicon (see `ping`, `tget`
and `wget` below). The early symptom -- a SLIP frame echoed back as characters
plus a `password:` prompt -- was the second UART being taken as a terminal; see
also "One NETslip per boot" below. `slecho.m` (ipecho with
`definedriver("sl0")` and `PROT = drv.IP`) is the driver-level loopback test: it
exercises alloc/input/next/move/ready without needing the IP layer bound.

**The stack was never compiled into this world.** /sys/net has the 1992 sources,
but /bin had only netKernel.cod and that one predated the current defCodes
("recompile netKernel: time conflict with defCodes"). Rebuilding netKernel and
netDrv fixes it, and is safe: nothing else in the system imports them.

## The link tools of 2026-09-14: net.@, slstat, esprst, slregs

    net                 # /usr1/c2/net.@: sleeptime 0; NETslip csr=740b trap=110b &; delay 2; slnet; ntp tz=2 -r
    slstat [-c]         # NETslip's counters + the FPGA's rx-FIFO registers; -c clears both
    esprst [-q]         # pulse the ESP-01S RST low for 20 ms through I/O 0F4h (2026-09-14 bitstream)
    slregs [-r]         # RCSR/XCSR of the ESP UART; -r also drains RBUF (steals bytes from NETslip)

`slstat` gets NETslip's counters through the driver registry: it opens `sl0`
with `netdrv.open` and calls the driver's `doio` with the private op
`_stats = 2` and `r.node` pointing at a `stats` record it owns (`r.res = 1`
on entry = clear afterwards). The record layout in `slstat.m` and `NETslip.m`
must match field for field.

The ESP UART's extra registers (`OneChipBook.vhdl`, 2026-09-14 bitstream):

| I/O word | write | read |
|---|---|---|
| `0F4h` | bits 0-4 = which 2# DB9 lines to pull low, open drain (bit0 FPGA 14, bit1 FPGA 12 = the measured RST wire, bit2 13, bit3 15, bit4 16); bit 8 = hold, else a 20 ms pulse; 0 = release | bit0 = active, bits 8-12 = the driven mask |
| `0F5h` | clear 0F5h and 0F6h | rx-FIFO overrun count (bytes dropped, saturates) |
| `0F6h` | -- | rx-FIFO high-water mark |
| `0F7h` | -- | rx-FIFO current fill |

On an older bitstream they read 0 and `esprst` reports "no pulse seen".

**NETslip MTU is 576, not 600**: ip's receive buffers are `(512+64)` bytes and
its `alloc` copies a frame in without a length check. Frames over the MTU are
dropped whole and counted (`too big`).

**One NETslip per boot.** Before 2026-09-14 NETslip installed its interrupt
vector before `definedriver`, so a second start in the same boot stole the
vector, died on `err.duplicate`, and its orphaned coroutine ate every byte
(`ps`: several `NETslip` tasks; `slstat`: rx frozen; FIFO high-water 1-2).
Now it registers first and exits cleanly when `sl0` is already up. `slien 0|1`
disarms/arms the ESP UART's receive interrupt for polled diagnosis.

## tget -- the first TCP client (2026-09-14)

    tget [a=192 b=168 c=240 d=1] [p=7777] [t=ticks] words of a line...
    tget show stats                          # the ESP router's console
    tget a=.. p=80 GET / HTTP/1.0 |          # "|" adds the blank line

Uses the ported `tcp` (`excelsior/src/sys/net/tcp.m`, compiled per program
against the board's world like udp; `tcp.cod` lives in `/bin`). Proven in the
emulator through `vm/int/tools/slippeer.py`'s user-space TCP
(`vm/int/tools/tcptest.sh`). The tcp API is asynchronous (done procedures +
a session event procedure); `tget` waits on a signal with `os.wait_del`
instead of tcp's per-request timeout, which would tear the session down.

`esprst` now takes a MASK of the five spare 2# DB9 lines (bit0 FPGA 14, 1 =
12, 2 = 13, 3 = 15, 4 = 16), `all`, `-h` (hold until `esprst -r`): the RST
wire is not on FPGA 14 and is found from the shell with the mask bitstream.

## Uniform CLI (2026-09-14): --help and dotted IP addresses

Every net tool takes `--help` (prints a usage summary and exits) and the ones
that take an address now use standard dotted notation instead of the old
`a= b= c= d= p=` form:

```
tget [<ip>[:port]] [t=TICKS] [g=TICKS] [words...]   # default 192.168.240.1:7777
ipping [<ip>] [n=COUNT]                             # default 192.168.240.1
ntp    [<ip>] [tz=HOURS] [-s] [-r]                  # default 216.239.35.0
slnet  [<ip>]                                       # default 192.168.240.2
slping [<ip>] [n=COUNT]                             # polled; default 192.168.240.1
```

Examples: `ipping 8.8.8.8`, `tget 8.8.8.8:53`, `tget show stats`,
`ntp 132.163.97.1 tz=2 -r`. A bare `help` word shows the usage for every tool
EXCEPT `tget`, where `help` is forwarded to the server as a command (the ESP
console has its own `help`); use `tget --help` for tget's own usage.

The `t` and `g` parameters of `tget`: `t` is the idle timeout -- how many OS
ticks (50 per second) of silence before it stops waiting and closes (default
500 = 10 s). `g` is how long it waits for the server's opening greeting before
it sends your line (default 50 = 1 s). A slow server such as the ESP's `scan`
(several seconds of channel hopping before it answers) needs a larger `t`,
e.g. `tget t=400 scan`; `g` rarely needs changing.

The parser lives inline in each tool (`parseaddr`); `--help` is detected as
`arg.flag('-','-')` (any `--x`) plus a `help` word, because the OS argument
parser turns `--help` into the flag set {-,h,e,l,p}.

## ping (2026-09-19): ICMP with names, RTT and a summary

`ping` is `ipping` grown up: it resolves a hostname first (DNS over UDP to
8.8.8.8 -- the same code as `wget`), then sends ICMP echo through the IP layer,
times each round trip (`os.timer` ticks -> ms via `os.tick`, ~20 ms
granularity, so a fast LAN reply may read 0 ms) and prints a min/avg/max/loss
summary.  ICMP goes through `ip.install` (protocol 1), NOT tcp, so it is simple
and robust -- none of tcp's traps apply.

```
ping google.com                # resolve, then 4 echoes with RTT
ping 8.8.8.8 n=5
ping                           # default: 4 echoes to the ESP (192.168.240.1)
ping --help
```

`ipping` (dotted IP only, no names/RTT) and `slping` (polled, no IP layer, no
`net`) stay as the lower-level diagnostics.  Verified: on the board `ping`
replied 4/4 off the ESP with real RTT (min/avg/max 0/5/20 ms); the emulator
showed the full path -- `ping 8.8.8.8` and `ping google.com` (resolved to
172.217.x.x) both 100 %.  Internet echoes are subject to the same marginal-WiFi
limit as `wget`/`dns` (`ipping` and `ping` lose to 8.8.8.8 together in a weak
window).

## dns and wget (2026-09-14): names and HTTP

`dns` resolves a hostname to an IPv4 address with a UDP A-record query (same
shape as `ntp`); `wget` resolves a name and fetches one URL over HTTP/1.0 with
a proper `Host:` header (which `tget` cannot send -- it is why public servers
behind a CDN or virtual hosting need `wget`, not `tget`).

```
dns google.com                 # -> dns: google.com has address 142.251.x.x
dns example.com 1.1.1.1        # ask a different resolver
wget checkip.amazonaws.com     # prints your public IP (a tiny body)
wget google.com               # a 301 redirect (small)
wget example.com/index.html
wget 192.168.1.96:8090 -H     # a dotted IP; -H = body only (no headers)
```

Both take `--help`. `dns` defaults to 8.8.8.8; `wget` resolves via 8.8.8.8,
defaults to port 80 and path `/`, and imports BOTH `udp` (for the lookup) and
`tcp` (for the fetch) into the task -- so `tcp.cod` and `udp.cod` must be in
`/bin` (they are). No TLS: http only, not https.

**Proven in the emulator against the real internet** (through
`vm/int/tools/slippeer.py`, which forwards UDP and terminates TCP):
`dns google.com` resolved, `wget checkip.amazonaws.com` returned the public
IP, `wget -H google.com` printed the 301 page with headers stripped. On the
board they run correctly but need the ESP's WiFi uplink to have a working
internet path -- which is the standing reliability limit (the ESP joins a
mobile hotspot whose internet is intermittent, and small internet round-trips
are the first to be lost at RSSI -78).

**DNS/UDP reliability is an ESP-firmware bug (investigated 2026-09-14).** ICMP
to 8.8.8.8 is reliable (10/10) but a DNS/UDP round-trip to the same host is
~1/10 raw. The failing replies never arrive (NETslip's counters show tx rising,
rx flat, `bad sum`/overrun 0 -- so it is not our SLIP receive), while ICMP
through the same NAT is fine. `martin-ger/esp_slip_router`'s own README flags
it: *"If you are experiencing DNS-issues ... have a look here:
https://github.com/e1z0/esp_slip_router"* -- a fork that fixes the UDP/DNS
NAPT. So `dns`/`wget` retry the DNS query 8x with a random source port each run,
and `wget` retries the WHOLE fetch up to 4 times (fresh port/session each,
printing `no data, retry N`), stopping as soon as bytes arrive. That lifts
`dns` to ~5/10 but cannot beat multi-second UDP/TCP dead windows. Real fixes:
reflash the ESP with the e1z0 fork, and/or move the ESP off the mobile hotspot.
`wget`'s own TCP is sound -- it receives fine from the ESP console over local
TCP and fetches in full through the emulator.

## usbmou -- watch the USB mouse

    mx usbmou             # -> usbmou.cod
    usbmou                # 40 lines, about 4 a second
    usbmou n              # n lines

Prints I/O 044h STATUS (bits 1:0 device type: 0 none, 1 keyboard, 2 mouse,
3 gamepad; bit 4 connect error; bits 15:8 buttons; bits 23:16 the report
count) and 045h MOTION (dx in bits 15:0, dy in 31:16, summed since the last
read, which clears them) of `src/usb/usb_mouse.vhdl`.
