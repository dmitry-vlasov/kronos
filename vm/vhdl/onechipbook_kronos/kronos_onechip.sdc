# Timing constraints for the OneChipBook Kronos bring-up.
# Master oscillator: 21.47727 MHz on pin 28 (net CLK21M). Period = 46.560 ns.
create_clock -name clk -period 46.560 [get_ports clk]
derive_clock_uncertainty
# rst_n is asynchronous
set_false_path -from [get_ports rst_n] -to *
# LEDs are static/slow status outputs
set_false_path -from * -to [get_ports {led[*]}]
