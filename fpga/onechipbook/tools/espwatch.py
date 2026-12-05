#!/usr/bin/env python3
"""Watch what the ESP-01S actually says, without slattach in the way.

Pass 1 reads at 74880 -- the ESP8266 boot ROM's own baud rate. Power-cycle the
module while this runs and the ROM prints its banner, which names the BOOT MODE:

    boot mode:(1,x)  -> IO0 is LOW  = UART bootloader. The app is NOT running;
                        the IO0-to-GND wire is still fitted.
    boot mode:(3,x)  -> IO0 is HIGH = normal flash boot, the app should run.

Pass 2 reads at 115200 and hex-dumps whatever arrives, so you can see if the
SLIP router is emitting anything (SLIP frames are delimited by 0xC0).

DTR and RTS are explicitly deasserted: if either is wired to RST or IO0, simply
opening the port would otherwise hold the chip in reset or in the bootloader.

    python3 espwatch.py            # 74880 for 12s, then 115200 for 12s
"""
import sys, time, serial

PORT = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB0"

def watch(baud, secs):
    print(f"\n=== {baud} baud for {secs}s -- POWER-CYCLE THE ESP NOW ===", flush=True)
    s = serial.Serial(PORT, baud, timeout=0.3, rtscts=False, dsrdtr=False)
    s.setRTS(False); s.setDTR(False)        # do not hold RST/IO0 down
    end, total = time.time() + secs, 0
    while time.time() < end:
        b = s.read(256)
        if b:
            total += len(b)
            sys.stdout.write(b.decode("latin1", "replace"))
            sys.stdout.flush()
    s.close()
    print(f"\n--- {total} bytes at {baud} ---", flush=True)
    return total

n1 = watch(74880, 12)
n2 = watch(115200, 12)
if n1 == 0 and n2 == 0:
    print("\nNOTHING AT EITHER RATE: the module is not running, not powered,")
    print("or TX/RX are not reaching the adapter. Check power and wiring first.")
