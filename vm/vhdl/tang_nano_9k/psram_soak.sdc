// Phase-1 soak test timing constraints.
//
// Without an .sdc the Gowin timing engine reports nothing at all -- the first
// build of this produced an empty Timing Analysis Report, which reads exactly
// like "no violations". Constrain the source clock so the PLL-derived
// memory_clk (~165.9 MHz) and the IP's clk_out (~82.9 MHz, where the whole
// test FSM lives) are actually analysed.

create_clock -name clk_27mhz -period 37.037 -waveform {0 18.518} [get_ports {clk_27mhz}]
