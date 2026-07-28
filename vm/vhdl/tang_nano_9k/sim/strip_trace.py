# The 5.0 cache carries a debug trace process GHDL cannot compile (a
# std_logic_textio write() overload ambiguity). The OneChipBook copy had it
# deleted for the same reason. Strip it mechanically rather than fork the file.
src = open('../../5.0/cpu/DataCacheFM.vhdl').read().split('\n')
a = next(i for i, l in enumerate(src) if 'print_trace : process' in l)
b = next(i for i, l in enumerate(src) if 'end process print_trace;' in l)
open('DataCacheFM_dm.vhdl', 'w').write('\n'.join(src[:a] + src[b+1:]))
