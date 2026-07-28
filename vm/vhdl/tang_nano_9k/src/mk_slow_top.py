#!/usr/bin/env python3
"""Generate src/TangNano9K_slow.vhdl from src/TangNano9K.vhdl.

The two differ ONLY in the PLL divisors: 27 * 42/6 / 4 = 166 MHz memory clock
(ps_clk 83 MHz) versus 27 * 40/9 / 4 = 120 MHz (ps_clk 60 MHz).

It is generated because the hand-copied version had already drifted: it was
made before BOOT_DELAY_S and RAM_TOP_BLK existed, so the slow bitstream lacked
the CPU hold that makes a serial capture impossible to miss -- which is exactly
the trap that made the fast build look intermittent.

WHY A SLOW VARIANT IS WORTH KEEPING. The binding critical path in every build
here is inside psram_controller -- init_calib -> rd_data_valid -> the burst
buffer's write enable and address -- and at ~91% CLS whether it closes is
placement luck: the stock cached build makes it by 0.257 ns and the fixed-cache
build misses by 1.613 ns, on the same path, with the same tool, deterministically.
At a 60 MHz ps_clk that path has margin to spare, so the slow build tests the
CACHE without also betting on that knife edge.

    cd vm/vhdl/tang_nano_9k && python3 src/mk_slow_top.py
"""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
src = open(os.path.join(HERE, 'TangNano9K.vhdl')).read()


def sub(old, new):
    global src
    assert src.count(old) == 1, 'pattern not found exactly once:\n%s' % old
    src = src.replace(old, new)


sub('entity TangNano9K is', 'entity TangNano9K_slow is')
sub('end TangNano9K;', 'end TangNano9K_slow;')
sub('architecture Behaviour of TangNano9K is',
    'architecture Behaviour of TangNano9K_slow is')

sub('                     IDIV_SEL => 6, FBDIV_SEL => 42, ODIV_SEL => 4)',
    '''                     -- SLOW: 27 * 40 / 9 = 120.0 MHz, so ps_clk = 60 MHz.
                     -- The 166 MHz build leaves the PSRAM burst-buffer path
                     -- essentially no margin (see src/mk_slow_top.py).
                     IDIV_SEL => 8, FBDIV_SEL => 39, ODIV_SEL => 4)''')

src = src.replace('''-- Kronos on the Tang Nano 9K, with the 8 MB in-package PSRAM as system memory.''',
'''-- Kronos on the Tang Nano 9K -- SLOW MEMORY CLOCK VARIANT.
--
-- GENERATED from TangNano9K.vhdl by src/mk_slow_top.py. Do not edit: run the
-- generator, so this cannot drift from the design it is a variant of (it
-- already had, once -- it predated the BOOT_DELAY_S CPU hold).
--
-- Kronos on the Tang Nano 9K, with the 8 MB in-package PSRAM as system memory.''', 1)

open(os.path.join(HERE, 'TangNano9K_slow.vhdl'), 'w').write(src)
print('wrote src/TangNano9K_slow.vhdl')
