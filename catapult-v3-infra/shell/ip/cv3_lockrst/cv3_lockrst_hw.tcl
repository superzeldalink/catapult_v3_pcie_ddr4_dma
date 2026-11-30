# cv3_lockrst: Platform Designer component of the socket reset (cv3_lockrst.sv).
package require -exact qsys 25.1
set_module_property NAME cv3_lockrst
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "Catapult v3 socket reset (PLL lock + DDR4 calibration)"
set_module_property DESCRIPTION "Reset held while the input reset is asserted or the PLL is unlocked; released synchronously on the PLL's clock."
set_module_property AUTHOR "catapult-v3-infra"
set_module_property GROUP "Catapult v3"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false

add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL cv3_lockrst
add_fileset_file cv3_lockrst.sv SYSTEM_VERILOG PATH cv3_lockrst.sv TOP_LEVEL_FILE
add_fileset SIM_VERILOG SIM_VERILOG "" ""
set_fileset_property SIM_VERILOG TOP_LEVEL cv3_lockrst
add_fileset_file cv3_lockrst.sv SYSTEM_VERILOG PATH cv3_lockrst.sv TOP_LEVEL_FILE

add_parameter SYNC INTEGER 3
set_parameter_property SYNC HDL_PARAMETER true
set_parameter_property SYNC ALLOWED_RANGES {2:8}

add_interface clock clock end
add_interface_port clock clk clk Input 1

add_interface reset_in reset end
set_interface_property reset_in associatedClock ""
set_interface_property reset_in synchronousEdges NONE
add_interface_port reset_in reset_n_in reset_n Input 1

add_interface locked conduit end
add_interface_port locked locked export Input 1

add_interface reset_out reset start
set_interface_property reset_out associatedClock clock
set_interface_property reset_out associatedResetSinks reset_in
set_interface_property reset_out synchronousEdges DEASSERT
add_interface_port reset_out reset_n_out reset_n Output 1
