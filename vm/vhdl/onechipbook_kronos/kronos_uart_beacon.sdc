create_clock -name clk -period 46.560 [get_ports clk]
derive_clock_uncertainty
set_false_path -from [get_ports rst_n] -to *
set_false_path -from * -to [get_ports {led[*]}]
set_false_path -from * -to [get_ports uart_txd]
