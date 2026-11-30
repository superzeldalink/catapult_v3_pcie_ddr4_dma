# cv3_base.tcl: turns the repository's reference design (quartus/, copied by cv3_build.sh) into the shell that
# cv3_add_socket.tcl extends:
#   - removed: the two calibration status PIOs and the on-chip RAM (test items of the reference design)
#   - DUT (PCIe hard IP): advanced interrupts on (the MSI interface the socket's cv3_msi uses), INTx exported
#   - pipe_stage_dma_a / _b: 256-bit pipeline stage between the PCIe DMA masters and each DDR4 clock-crossing bridge
#   - DDR4 clock-crossing bridges: bursts of up to 16 beats, 256-deep response FIFO, master side reset by the EMIF
#   - iopll_1: the core clock PLL (100 MHz reference clock_pcie1; cv3_add_socket.tcl sets its frequency)
# Run from the project directory:  qsys-script --script=cv3_base.tcl --quartus-project=Catapult_v3_PCIE1_DDR4.qpf
package require -exact qsys 25.1
load_system ep_g3x8_avmm256_integrated.qsys

foreach i {ddr4_a_status ddr4_b_status onchip_memory2_0} {
  if {[lsearch [get_instances] $i] >= 0} { remove_instance $i }
}
foreach e {ddr4_a_status_external_connection ddr4_b_status_external_connection} {
  if {[lsearch [get_interfaces] $e] >= 0} { remove_interface $e }
}

load_component DUT
set_component_parameter_value cg_enable_advanced_interrupt_hwtcl 1
save_component
add_interface dut_intx_intfc conduit end
set_interface_property dut_intx_intfc EXPORT_OF DUT.intx_intfc

array set base {a 0x0000000200000000 b 0x0000000400000000}
foreach x {a b} {
  set ccb mm_clock_crossing_bridge_ddr4_$x
  set pipe pipe_stage_dma_$x
  load_component $ccb
  set_component_parameter_value MAX_BURST_SIZE 16
  set_component_parameter_value RESPONSE_FIFO_DEPTH 256
  save_component
  add_connection emif_ddr4_$x.emif_usr_reset_n $ccb.m0_reset
  foreach m {dma_rd_master dma_wr_master} { remove_connection DUT.$m/$ccb.s0 }
  add_instance $pipe altera_avalon_mm_bridge
  # 256 bits like the DMA masters: the width adapter to the 512-bit bridge comes after this register stage (in
  # front of it, the adapter and the command demux were one combinational path back into the DMA's command FIFO,
  # which missed timing at 250 MHz)
  foreach {p v} {DATA_WIDTH 256 SYMBOL_WIDTH 8 USE_AUTO_ADDRESS_WIDTH 1 MAX_BURST_SIZE 16
                 MAX_PENDING_RESPONSES 32} {
    set_instance_parameter_value $pipe $p $v
  }
  add_connection DUT.coreclkout_hip $pipe.clk
  add_connection DUT.app_nreset_status $pipe.reset
  foreach m {dma_rd_master dma_wr_master} {
    add_connection DUT.$m $pipe.s0
    set_connection_parameter_value DUT.$m/$pipe.s0 baseAddress $base($x)
  }
  add_connection $pipe.m0 $ccb.s0
  set_connection_parameter_value $pipe.m0/$ccb.s0 baseAddress 0x0000
}

add_instance iopll_1 altera_iopll
foreach {p v} {gui_reference_clock_frequency 100.0 gui_number_of_clocks 1 gui_output_clock_frequency0 100.0
               gui_use_locked 1} {
  set_instance_parameter_value iopll_1 $p $v
}
add_connection DUT.app_nreset_status iopll_1.reset
add_interface iopll_1_refclk clock sink
set_interface_property iopll_1_refclk EXPORT_OF iopll_1.refclk

save_system ep_g3x8_avmm256_integrated.qsys
