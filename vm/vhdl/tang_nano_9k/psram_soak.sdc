// Phase-1 soak test timing constraints.
//
// Without an .sdc the Gowin timing engine reports nothing at all -- the first
// build of this produced an empty Timing Analysis Report, which reads exactly
// like "no violations".

create_clock -name clk_27mhz -period 37.037 -waveform {0 18.518} [get_ports {clk_27mhz}]

// Name the PLL output and the IP's clk_out explicitly. The auto-derived names
// (pll/CLKOUT.default_gen_clk and psram/clkdiv/CLKOUT.default_gen_clk) do not
// exist yet when this file is parsed, so get_clocks cannot match them; naming
// them here off my own nets gives the clock-group statement something to bind.
create_clock -name mem_clk -period 6.029 [get_nets {memory_clk}]
create_clock -name ps_clk  -period 12.059 [get_nets {ps_clk}]

// The 27 MHz board oscillator and the IP's clk_out are unrelated. Every signal
// crossing between them is either synchronised (freq_ready through frdy_s1/s2,
// and the req/ack toggle handshake) or static by construction (mfreq/pfreq
// freeze after the first one-second gate; tag/val are held while a request is
// outstanding). Without this the tool analyses those crossings as real paths:
// freq_ready -> FSM state alone cost -10.197 ns and pinned ps_clk at 67.4 MHz
// against the 82.93 MHz it must actually run at.
set_clock_groups -asynchronous -group [get_clocks {clk_27mhz}] -group [get_clocks {mem_clk ps_clk}]
