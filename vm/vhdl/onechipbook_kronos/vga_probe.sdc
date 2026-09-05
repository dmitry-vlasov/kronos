# 21.47727 MHz oscillator on pin 28 (net CLK21M). The video PLL makes x3 of it
# = 64.43 MHz, exactly the pixel clock vga_console runs on.
create_clock -name clk -period 46.560 [get_ports clk]
derive_pll_clocks
derive_clock_uncertainty
set_false_path -from [get_ports rst_n] -to *
set_false_path -from [get_ports {sw[*]}] -to *
set_false_path -from * -to [get_ports {led[*]}]
