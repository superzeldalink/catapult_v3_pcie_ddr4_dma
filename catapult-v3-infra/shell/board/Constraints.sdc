# Catapult v3 shell: board clocks. The PCIe hard IP, the EMIFs and the PLLs bring their own constraints.
derive_pll_clocks -create_base_clocks
create_clock -period 10    [get_ports clk_u59]     ;# 100 MHz: transceiver reconfiguration, power-on reset
create_clock -period 1.551 [get_ports clk_y5]
create_clock -period 1.551 [get_ports clk_y6]
create_clock -period 10    [get_ports clk_pcie2]

set_false_path -to [get_ports {leds[*]}]

# cv3_lockrst: its synchronizer is cleared asynchronously (reset or PLL unlock) and released on the core clock
set_false_path -to [get_registers {*accel_rst*|sync[*]}]
