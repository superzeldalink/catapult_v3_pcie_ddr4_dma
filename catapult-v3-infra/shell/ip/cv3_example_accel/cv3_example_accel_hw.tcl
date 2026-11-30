# cv3_example_accel: Platform Designer component of the example accelerator (docs/socket.md). Any design with the
# same interfaces fits the socket: copy this file, change NAME, TOP_LEVEL and the file list.
package require -exact qsys 25.1
set_module_property NAME cv3_example_accel
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "Catapult v3 example accelerator (DDR copy engine)"
set_module_property DESCRIPTION "Register file on csr, a DDR-to-DDR copy engine on Avalon-MM masters (a read and a write master per DDR4 channel), an interrupt."
set_module_property AUTHOR "catapult-v3-infra"
set_module_property GROUP "Catapult v3"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false

set RTL ../../../example/rtl
foreach fs {QUARTUS_SYNTH SIM_VERILOG} {
  add_fileset $fs $fs "" ""
  set_fileset_property $fs TOP_LEVEL cv3_example_accel
  add_fileset_file cv3_copy_engine.sv   SYSTEM_VERILOG PATH $RTL/cv3_copy_engine.sv
  add_fileset_file cv3_example_accel.sv SYSTEM_VERILOG PATH $RTL/cv3_example_accel.sv TOP_LEVEL_FILE
}

add_interface clock clock end
add_interface_port clock clock clk Input 1

add_interface reset_n reset end
set_interface_property reset_n associatedClock clock
set_interface_property reset_n synchronousEdges DEASSERT
add_interface_port reset_n reset_n reset_n Input 1

# csr: 32-bit registers, word addresses, read data one cycle after the read (readdatavalid), no wait states
add_interface csr avalon end
set_interface_property csr associatedClock clock
set_interface_property csr associatedReset reset_n
set_interface_property csr addressUnits WORDS
set_interface_property csr readLatency 0
set_interface_property csr maximumPendingReadTransactions 1
set_interface_property csr bitsPerSymbol 8
add_interface_port csr csr_address       address       Input  10
add_interface_port csr csr_read          read          Input  1
add_interface_port csr csr_write         write         Input  1
add_interface_port csr csr_writedata     writedata     Input  32
add_interface_port csr csr_byteenable    byteenable    Input  4
add_interface_port csr csr_readdata      readdata      Output 32
add_interface_port csr csr_readdatavalid readdatavalid Output 1
add_interface_port csr csr_waitrequest   waitrequest   Output 1

add_interface irq interrupt end
set_interface_property irq associatedAddressablePoint csr
set_interface_property irq associatedClock clock
set_interface_property irq associatedReset reset_n
add_interface_port irq irq irq Output 1

# m_ddr_X_rd, m_ddr_X_wr (X = a, b): Avalon-MM masters, 512-bit data, 32-bit byte addresses (2 GiB of DDR4 each from
# 0), bursts of 1 ... 64 beats; the socket connects every master named m_ddr_a* to channel A and m_ddr_b* to B
proc avmm_master {name ports} {
  add_interface $name avalon start
  set_interface_property $name associatedClock clock
  set_interface_property $name associatedReset reset_n
  set_interface_property $name addressUnits SYMBOLS
  set_interface_property $name burstcountUnits WORDS
  set_interface_property $name bitsPerSymbol 8
  set_interface_property $name linewrapBursts false
  set_interface_property $name burstOnBurstBoundariesOnly false
  foreach {sig dir w} $ports {
    add_interface_port $name ${name}_$sig $sig $dir $w
  }
}
foreach x {a b} {
  avmm_master m_ddr_${x}_rd {address Output 32  burstcount Output 7  read Output 1  waitrequest Input 1
                             readdata Input 512  readdatavalid Input 1}
  avmm_master m_ddr_${x}_wr {address Output 32  burstcount Output 7  write Output 1  writedata Output 512
                             read Output 1  waitrequest Input 1  readdata Input 512  readdatavalid Input 1}
}
