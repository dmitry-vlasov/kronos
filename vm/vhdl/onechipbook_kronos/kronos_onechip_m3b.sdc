# 21.47727 MHz oscillator on pin 28 (net CLK21M). Period = 46.560 ns.
create_clock -name clk -period 46.560 [get_ports clk]
derive_pll_clocks
derive_clock_uncertainty
set_false_path -from [get_ports rst_n] -to *
set_false_path -from * -to [get_ports {led[*]}]
# SDRAM I/O timing is tuned on hardware (PLL c1 phase + the controller's READ_LAT).
set_false_path -from * -to [get_ports uart_txd]
set_false_path -from [get_ports uart_rxd] -to *
