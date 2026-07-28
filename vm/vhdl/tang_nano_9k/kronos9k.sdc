// Kronos on Tang Nano 9K.
//
// Without an .sdc the tool invents a 50 MHz constraint for clk_27mhz and
// analyses nothing else -- an empty timing report reads exactly like "no
// violations". Name the PLL output and the IP's clk_out explicitly, because
// the auto-derived names do not exist when this file is parsed.

create_clock -name clk_27mhz -period 37.037 -waveform {0 18.518} [get_ports {clk_27mhz}]
// The CPU no longer runs on the crystal: it runs on cpu_clk, 30.0 MHz from
// the second PLL (30.857 MHz). Constrain THAT, or the tool analyses it against
// the 27 MHz input and reports slack the machine does not have.
create_clock -name cpu_clk -period 32.407 [get_nets {cpu_clk}]
create_clock -name mem_clk -period 6.029 [get_nets {memory_clk}]
create_clock -name ps_clk  -period 12.059 [get_nets {mem/ps_clk}]

// The CPU domain and the PSRAM user domain are unrelated. Everything crossing
// between them goes through psram_controller's req/ack toggle handshake, whose
// payload registers are held stable for the whole transaction. Without this the
// tool analyses those crossings as real paths -- in the phase-1 soak test one
// unsynchronised crossing alone cost 10 ns of slack.
set_clock_groups -asynchronous -group [get_clocks {clk_27mhz cpu_clk}] -group [get_clocks {mem_clk ps_clk}]
