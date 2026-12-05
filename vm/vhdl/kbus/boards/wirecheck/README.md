# wirecheck — the beacon self-test of the 20K's slot carrier

Proves every wire between the OneChipBook's internal slot and the Tang Nano
20K before any bus logic runs. Nothing here drives a pin.

1. Save the host `.pof` you are running, then flash
   `onechipbook_kronos/output_files/expansion_beacon_epcs4.pof` into the host
   (as in July 2026). Every slot line now transmits its own Cyclone pin number,
   `Pddd\r\n` at 2400 8N1, for ever. `output_files/` is not in git: on a
   fresh clone build and flash the beacon with the project's own recipe,
   `bash vm/vhdl/onechipbook_kronos/tools/flash.sh expansion_beacon`
   (`quartus_sh --flow compile`, `quartus_cpf -c -d EPCS4`, `quartus_pgm -m AS`;
   its image is `output_files/expansion_beacon.pof`).
2. `./build_wirecheck.sh`, then over the carrier's USB-C:
   `openFPGALoader -b tangnano20k work/wirecheck_20k/impl/pnr/wirecheck_20k.fs`
3. A terminal on the 20K's UART at 115200 shows, once a second:

       77:144 ok 76:178 ok 48:175 ok 74:176 ok 73:162 ok 72:163 ok 71:164 ok 27:165 ok 28:166 ok 29:167 ok 30:168 ok 31:169 ok 41:122 ok 42:123 ok 86:--- ok | ALL OK

   `20K pad : what it hears`. `ddd` a Cyclone pin number; `---` no edge, line
   high; `LOW` no edge, line low; `???` edges but no valid frame. Two pads
   showing each other's numbers = two wires swapped. 86 (RST#, contact 15) is
   the beacon's own reset input and must read `---`.
4. Flash the host `.pof` back.

The expected table is `EXPECT` in `wirecheck_20k.vhdl` = doc/BUS.md §5b.
`tb_wirecheck.vhdl` runs it against a modelled beacon with one wrong and one
stuck line (`ghdl -a --std=93 beacon_rx.vhdl wirecheck_20k.vhdl
tb_wirecheck.vhdl; ghdl -e --std=93 tb_wirecheck; ghdl -r --std=93 tb_wirecheck`).
