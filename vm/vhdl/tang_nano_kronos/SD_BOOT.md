# Booting the Tang Nano 9K from microSD

At power-on the board loads its boot sector from the microSD/TF card and then
runs it on the Kronos CPU. If no usable card is present it falls back to the
on-chip BootROM, so the board always boots.

## Boot flow

```
power-on ──► sd_boot_loader reads sectors 0..3 (512 words) from the card
             │                                   │
        card OK │                          card error / absent
             ▼                                   ▼
        load into BRAM                    copy on-chip BootROM into BRAM
             │                                   │
             └──────────► self-test mem[6] ◄─────┘
                                │
                                ▼
                        release CPU (warm restart) ──► runs the boot sector
```

The loader speaks SPI mode-0 (CMD0/CMD8/ACMD41/CMD58 init, CMD17 read),
supports SDHC/SDXC (block addressing) and SDv1 (byte addressing), and runs the
SPI clock at ~211 kHz during init (safe for the 400 kHz limit).

## Pins (Tang Nano 9K TF slot)

| Signal  | FPGA pin | Note            |
|---------|----------|-----------------|
| SD_CLK  | 36       | LVCMOS33        |
| SD_MOSI | 37       | LVCMOS33, PU    |
| SD_CS   | 38       | LVCMOS33, PU    |
| SD_MISO | 39       | LVCMOS33, PU    |

## LED meaning (lit = true)

| LED | Meaning                                            |
|-----|----------------------------------------------------|
| 0   | heartbeat (FPGA/clock alive)                       |
| 1   | **SD loaded** — 512 words read from the card       |
| 2   | **SD failed** — fell back to the on-chip BootROM   |
| 3   | CPU fetched the boot code (mem[6] = 0x07F00012)    |
| 4   | CPU ran the booter (wrote `#` to the console)      |
| 5   | CPU halted (booter ran to completion)              |

Expected good boot from a card: LEDs 1,3,4,5 lit (and 0 blinking), LED 2 dark.

## Putting the image on the card

`boot.img` (repo root, 2048 bytes = 512 little-endian words) is the boot sector.
It is written to the **first sectors** of the card (raw, no filesystem):

```sh
# DESTROYS the card's contents. Replace sdX with your card (NOT a partition).
sudo dd if=boot.img of=/dev/sdX bs=512 conv=fsync
sync
```

Regenerate `boot.img` from the VHDL boot source after editing it:

```sh
cd vm/vhdl/tang_nano_kronos/tools
python3 gen_boot_img.py ../src/BootROM.vhdl ../../../../boot.img
```

## Simulation

```sh
cd vm/vhdl/tang_nano_kronos/sim
# loader only: reads 4 sectors, assembles 512 words, checks the pattern
ghdl -a --std=08 --workdir=work_sb ../src/sd_reader.vhdl ../src/sd_boot_loader.vhdl \
        sd_model.vhdl tb_sd_boot.vhdl && \
ghdl -e --std=08 --workdir=work_sb tb_sd_boot && \
ghdl -r --std=08 --workdir=work_sb tb_sd_boot --stop-time=10ms   # *** PASS ***

# end-to-end: card serves the real boot.img -> loader -> CPU boots it
#   (build with the CPU sim variants; see tb_sd_boot_cpu.vhdl header) -> prints "#booter..."
```
