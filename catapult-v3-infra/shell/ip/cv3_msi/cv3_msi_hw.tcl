# cv3_msi: Platform Designer component of the socket's interrupt-to-MSI block (cv3_msi.sv).
package require -exact qsys 25.1
set_module_property NAME cv3_msi
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "Catapult v3 interrupt to PCIe MSI"
set_module_property DESCRIPTION "Sends one MSI through the PCIe hard IP's TX slave per rising edge of its interrupt input."
set_module_property AUTHOR "catapult-v3-infra"
set_module_property GROUP "Catapult v3"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false

foreach fs {QUARTUS_SYNTH SIM_VERILOG} {
  add_fileset $fs $fs "" ""
  set_fileset_property $fs TOP_LEVEL cv3_msi
  add_fileset_file cv3_msi.sv SYSTEM_VERILOG PATH cv3_msi.sv TOP_LEVEL_FILE
}

add_interface clock clock end
add_interface_port clock clk clk Input 1

add_interface reset_n reset end
set_interface_property reset_n associatedClock clock
set_interface_property reset_n synchronousEdges DEASSERT
add_interface_port reset_n reset_n reset_n Input 1

add_interface txs avalon start
set_interface_property txs associatedClock clock
set_interface_property txs associatedReset reset_n
set_interface_property txs addressUnits SYMBOLS
set_interface_property txs bitsPerSymbol 8
add_interface_port txs txs_address     address     Output 64
add_interface_port txs txs_write       write       Output 1
add_interface_port txs txs_writedata   writedata   Output 32
add_interface_port txs txs_byteenable  byteenable  Output 4
add_interface_port txs txs_waitrequest waitrequest Input  1

add_interface irq interrupt start
set_interface_property irq associatedAddressablePoint txs
set_interface_property irq associatedClock clock
set_interface_property irq associatedReset reset_n
set_interface_property irq irqScheme INDIVIDUAL_REQUESTS
add_interface_port irq irq irq Input 1

add_interface msi conduit end
add_interface_port msi msi_intfc msi_intfc Input 82
