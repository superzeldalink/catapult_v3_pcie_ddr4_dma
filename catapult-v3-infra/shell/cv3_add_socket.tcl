# cv3_add_socket.tcl: adds the accelerator socket (docs/socket.md) to the shell's Platform Designer system:
#   accel_0      the accelerator (default: cv3_example_accel; ACCEL=<component> to plug in another), on the core
#                clock iopll_1.outclk0 (CORE_MHZ, default 100)
#   csr_ccb      PCIe BAR4 + 0x80000 (4 KiB) -> accel_0.csr, clock crossing PCIe -> core clock
#   accel_X_ccb  every Avalon-MM master of accel_0 named m_ddr_X* (core clock) -> DDR4 channel X (EMIF user clock),
#                X = a, b; several masters on one channel are arbitrated here
#   accel_X_pipe pipeline stage, into the shell's pipeline stage in front of the EMIF (pipe_stage_ddr4X_dimm)
#   accel_rst    core-clock reset: PCIe up, both DDR4 controllers calibrated, core PLL locked
#   accel_msi    accel_0.irq -> one PCIe MSI per rising edge (cv3_msi: a write of the MSI data to the MSI address
#                through the hard IP's TX slave; the hard IP's msi_intfc gives address, data and enables)
# Run from the shell directory:  qsys-script --script=cv3_add_socket.tcl --quartus-project=Catapult_v3_PCIE1_DDR4.qpf
package require -exact qsys 25.1
set accel [expr {[info exists ::env(ACCEL)] ? $::env(ACCEL) : "cv3_example_accel"}]
set mhz   [expr {[info exists ::env(CORE_MHZ)] ? $::env(CORE_MHZ) : "100.0"}]
load_system ep_g3x8_avmm256_integrated.qsys

# the core clock (accel_0.clock): iopll_1, from the 100 MHz PCIe reference clock
load_component iopll_1
set_component_parameter_value gui_output_clock_frequency0 $mhz
set_component_parameter_value gui_use_locked 1
save_component
foreach i {accel_0 accel_rst accel_msi csr_ccb accel_a_ccb accel_b_ccb accel_a_pipe accel_b_pipe} {
  if {[lsearch [get_instances] $i] >= 0} { remove_instance $i }
}

add_instance accel_0 $accel
add_instance accel_msi cv3_msi
add_instance accel_rst cv3_lockrst
set_instance_parameter_value accel_rst SYNC 3

add_instance csr_ccb altera_avalon_mm_clock_crossing_bridge
foreach {p v} {DATA_WIDTH 32 SYMBOL_WIDTH 8 ADDRESS_WIDTH 12 ADDRESS_UNITS SYMBOLS USE_AUTO_ADDRESS_WIDTH 0
               MAX_BURST_SIZE 1 COMMAND_FIFO_DEPTH 4 RESPONSE_FIFO_DEPTH 4 MASTER_SYNC_DEPTH 2 SLAVE_SYNC_DEPTH 2} {
  set_instance_parameter_value csr_ccb $p $v
}
foreach x {a b} {
  add_instance accel_${x}_ccb altera_avalon_mm_clock_crossing_bridge
  foreach {p v} {DATA_WIDTH 512 SYMBOL_WIDTH 8 ADDRESS_WIDTH 32 ADDRESS_UNITS SYMBOLS USE_AUTO_ADDRESS_WIDTH 0
                 MAX_BURST_SIZE 64 COMMAND_FIFO_DEPTH 32 RESPONSE_FIFO_DEPTH 256 MASTER_SYNC_DEPTH 2 SLAVE_SYNC_DEPTH 2} {
    set_instance_parameter_value accel_${x}_ccb $p $v
  }
  add_instance accel_${x}_pipe altera_avalon_mm_bridge
  foreach {p v} {DATA_WIDTH 512 SYMBOL_WIDTH 8 ADDRESS_WIDTH 32 ADDRESS_UNITS SYMBOLS USE_AUTO_ADDRESS_WIDTH 0
                 MAX_BURST_SIZE 64 MAX_PENDING_RESPONSES 32 PIPELINE_COMMAND 1 PIPELINE_RESPONSE 1} {
    set_instance_parameter_value accel_${x}_pipe $p $v
  }
}

# clocks
foreach end {accel_0.clock accel_rst.clock csr_ccb.m0_clk accel_a_ccb.s0_clk accel_b_ccb.s0_clk} {
  add_connection iopll_1.outclk0/$end clock
}
add_connection DUT.coreclkout_hip/csr_ccb.s0_clk clock
add_connection DUT.coreclkout_hip/accel_msi.clock clock
foreach x {a b} {
  add_connection emif_ddr4_${x}.emif_usr_clk/accel_${x}_ccb.m0_clk clock
  add_connection emif_ddr4_${x}.emif_usr_clk/accel_${x}_pipe.clk clock
}
# resets
add_connection iopll_1.locked/accel_rst.locked conduit
add_connection DUT.app_nreset_status/accel_rst.reset_in reset
add_connection DUT.app_nreset_status/csr_ccb.s0_reset reset
add_connection DUT.app_nreset_status/accel_msi.reset_n reset
foreach x {a b} {
  add_connection emif_ddr4_${x}.emif_usr_reset_n/accel_rst.reset_in reset
  add_connection emif_ddr4_${x}.emif_usr_reset_n/accel_${x}_ccb.m0_reset reset
  add_connection reset_controller_ddr4${x}_1.reset_out/accel_${x}_pipe.reset reset
}
foreach end {accel_0.reset_n csr_ccb.m0_reset accel_a_ccb.s0_reset accel_b_ccb.s0_reset} {
  add_connection accel_rst.reset_out/$end reset
}
# data paths
add_connection DUT.rxm_bar4/csr_ccb.s0 avalon
set_connection_parameter_value DUT.rxm_bar4/csr_ccb.s0 baseAddress 0x00080000
add_connection csr_ccb.m0/accel_0.csr avalon
set_connection_parameter_value csr_ccb.m0/accel_0.csr baseAddress 0x0000
set masters [get_instance_interfaces accel_0]
foreach x {a b} {
  set n 0
  foreach m $masters {
    if {![string match m_ddr_${x}* $m]} continue
    add_connection accel_0.$m/accel_${x}_ccb.s0 avalon
    set_connection_parameter_value accel_0.$m/accel_${x}_ccb.s0 baseAddress 0x00000000
    incr n
  }
  if {$n == 0} { send_message warning "accel_0 has no master named m_ddr_${x}*: DDR4 channel $x unused by the socket" }
  add_connection accel_${x}_ccb.m0/accel_${x}_pipe.s0 avalon
  set_connection_parameter_value accel_${x}_ccb.m0/accel_${x}_pipe.s0 baseAddress 0x00000000
  # into the shell's pipeline stage in front of the EMIF, not the EMIF itself: one master on the EMIF, so the
  # arbitration between the DMA and the accelerator sits before a register (directly in front of the EMIF's PHY
  # registers it missed timing)
  add_connection accel_${x}_pipe.m0/pipe_stage_ddr4${x}_dimm.s0 avalon
  set_connection_parameter_value accel_${x}_pipe.m0/pipe_stage_ddr4${x}_dimm.s0 baseAddress 0x00000000
}
# interrupt -> MSI (the hard IP's MSI conduit goes to accel_msi instead of the top level)
if {[lsearch [get_interfaces] dut_msi_intfc] >= 0} { remove_interface dut_msi_intfc }
add_connection DUT.msi_intfc/accel_msi.msi conduit
add_connection accel_msi.txs/DUT.txs avalon
set_connection_parameter_value accel_msi.txs/DUT.txs baseAddress 0x0000
add_connection accel_msi.irq/accel_0.irq interrupt
set_connection_parameter_value accel_msi.irq/accel_0.irq irqNumber 0

save_system ep_g3x8_avmm256_integrated.qsys
