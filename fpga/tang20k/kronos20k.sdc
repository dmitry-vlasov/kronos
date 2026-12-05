// Kronos on the Tang Nano 20K.
// Without an .sdc the tool invents a constraint for the input and analyses
// nothing else. The CPU runs on the PLL's CLKOUT (net cpu_clk); the SDRAM's
// clock pin gets CLKOUTP, the same frequency at 180 degrees, which only
// leaves the package and clocks nothing in the fabric.
create_clock -name clk_27mhz -period 37.037 -waveform {0 18.518} [get_ports {clk_27mhz}]
create_clock -name cpu_clk -period 19.608 [get_nets {cpu_clk}]    // 51.000 MHz since 2026-11-29 evening (50.143 that day, 46.286 from 2026-11-27)
// The bus clock from the host (pad 77, ~12.9 MHz; 74 ns covers it with margin,
// as in the bench builds). The node's FIFOs carry everything between BCLK and
// cpu_clk, so the two domains are unrelated.
create_clock -name bclk -period 74 [get_ports {bclk}]
set_clock_groups -asynchronous -group [get_clocks {bclk}] -group [get_clocks {cpu_clk clk_27mhz}]
// The video return path's pixel clock (the second PLL's CLKOUT, net vclk,
// 64.8 MHz): the console runs on it alone; CON_TX is sampled into it by a
// two-flop synchroniser, nothing crosses from the CPU domain.
create_clock -name vclk -period 15.432 [get_nets {vclk}]
set_clock_groups -asynchronous -group [get_clocks {vclk}] -group [get_clocks {cpu_clk clk_27mhz}] -group [get_clocks {bclk}]
