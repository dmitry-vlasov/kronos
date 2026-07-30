# attic -- superseded build variants

The live build is `../kronos9k_split.tcl`, driven by `../build.sh`. It is the
only one that produces a bitstream into `impl/pnr/`. Everything here is kept for
one reason: several of these are the **negative controls** that make the current
numbers mean anything. Delete them and "22,831 dhrystones" becomes a number with
nothing to compare against.

These scripts still run correctly from the PARENT directory, because `add_file`
paths in them resolve against the working directory, not the script location:

    cd vm/vhdl/tang_nano_9k
    LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libfreetype.so.6 \
        ~/Downloads/Gowin_V1.9.9.03_Education_linux/IDE/bin/gw_sh attic/kronos9k.tcl

| script | what it was | why it is not the default |
|---|---|---|
| `kronos9k.tcl` | stock 5.0 direct-mapped cache | the cache bug: corrupts a dirty victim on eviction, does not boot |
| `kronos9k_fixed.tcl` | unified 8 KB fixed cache, 27 MHz | superseded by the split cache; **has no CPU PLL**, so its console baud is derived from a clock it does not run at |
| `kronos9k_nocache.tcl` | true cache bypass | the known-good reference used to A/B the cache; ~2,157 dhrystones |
| `kronos9k_slow.tcl` | slower memory clock | fallback while the PSRAM timing was unproven; no longer needed |
| `kronos9k_fixed_slow.tcl` | fixed cache + slow memory clock | same, superseded |
| `phase0_fit.tcl`, `phase0_fit_dm.tcl`, `phase3_fit.tcl` | fit probes | one-off "does it fit in the GW1NR-9C" checks from bring-up |

`kronos9k_slow.sdc` belongs to the two `*_slow` builds. The live build uses
`../kronos9k.sdc`.

## Do not read a stale `.fs` as a result

Old bitstreams were moved to `../impl/pnr/attic/`. They are NOT rebuilt when
sources change, and flashing one after editing RTL produces a board that
disagrees with the tree for reasons that look like hardware faults. That has
already cost this project real debugging time. If you flash from `attic/`,
rebuild it first.
