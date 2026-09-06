# Suspend-to-RAM OS utilities

Two small Modula-2 commands for the sleep feature. Full feature docs:
[`../SUSPEND_TO_RAM.md`](../SUSPEND_TO_RAM.md). They talk to the FPGA's
sleep registers with the standard Kronos I/O-out op (`out`, opcode `91h` =
`mem[iopage+reg]=val`), the same primitive the console driver uses.

| Register (I/O word) | Meaning |
|---|---|
| `0x7FF020` | sleep timeout, in **seconds**; `0` disables auto-sleep |
| `0x7FF021` | write anything = **sleep now** |

## Build (on the board, or in the vm/int VM)

Copy the two `.m` files onto the machine and compile each with the Modula-2
compiler, then they are ordinary commands:

```
mx sleeptime          # -> sleeptime.cod
mx sleep              # -> sleep.cod
```

Put the resulting `.cod` files somewhere on the command path (e.g. next to the
other utilities).

## Use

```
sleeptime 1200        # auto-sleep after 20 minutes of no key / no output
sleeptime 60          # ... after 1 minute
sleeptime 0           # disable auto-sleep entirely
sleep                 # sleep immediately; press any key to wake
```

The power-on default (before `sleeptime` is run) is 20 minutes, baked into the
bitstream (`SUSPEND_DEFAULT_SEC`). To make a chosen timeout stick across
reboots, run `sleeptime <n>` from your startup script.

## Notes

- Only a **keypress** wakes the machine; console output cannot (the CPU is
  halted while asleep). The screen is blanked (DPMS) during sleep and returns
  a second or so after waking, once the monitor re-locks sync.
- These were written against the OS's own command sources (`mkdir.m` style:
  `Terminal`/`tskArgs`/`Strings`) but have not been compiled here — if `mx`
  reports anything, send the message and it's a quick fix.

## rtcset -- set the DS3231 from the machine

    mx rtcset            # -> rtcset.cod
    rtcset 2016 9 6 14 30 00

Writes the six date fields to I/O 0x030-0x035 and commits at 0x036; the FPGA
(`src/i2c_rtc.vhdl`) performs the I2C write at its next poll boundary, clears
the oscillator-stop flag, and reads the chip back.

**`dt` may still show the old time.** The OS clock is only refreshed from the
RTC when `XD.doio` runs, i.e. on a real disk access -- and a command whose
`.cod` is already resident does not cause one. Run something that touches the
disk (`cat /sys/system.cnf`) and then `dt`. This looks exactly like the set
having been ignored, and cost an hour of misdiagnosis on 2026-09-06. Before this existed the only way to set the clock was to build
and flash the `rtc_probe` bitstream and flip a DIP switch.

**Keep the clock ten years behind real time.** This OS build's `Time` holds leap
years in a 32-bit BITSET, so it rejects any year after 2017; a later one makes
`tim.pack()` return -1 and `XD.doio` plants the 1986 epoch on every disk access.
`rtcset` refuses such a year rather than letting that happen.
