// cv3_msi: the accelerator socket's interrupt as a PCIe MSI. On a rising edge of irq (the accelerator's interrupt,
// crossed into the PCIe clock by Platform Designer) the block writes the MSI data to the MSI address through the
// PCIe hard IP's TX slave (txs), as the host programmed them in the MSI capability (msi_intfc of the hard IP:
// [63:0] address, [79:64] data, [80] MSI enable, [81] bus-master enable). An edge while MSI or bus mastering is off
// stays pending until both are on; edges while an MSI is pending merge into it (the host reads the accelerator's
// STATUS to see what happened).
module cv3_msi (
  input  logic        clk,                // the hard IP's coreclkout_hip
  input  logic        reset_n,
  input  logic        irq,
  input  logic [81:0] msi_intfc,
  // Avalon-MM master -> txs
  output logic [63:0] txs_address,
  output logic        txs_write,
  output logic [31:0] txs_writedata,
  output logic [3:0]  txs_byteenable,
  input  logic        txs_waitrequest
);
  logic irq_q, pending;
  logic can_send;

  assign can_send       = msi_intfc[80] && msi_intfc[81];
  assign txs_byteenable = 4'hF;

  always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      irq_q <= 1'b0; pending <= 1'b0; txs_write <= 1'b0; txs_address <= '0; txs_writedata <= '0;
    end else begin
      irq_q <= irq;
      if (irq && !irq_q) pending <= 1'b1;
      if (txs_write) begin
        if (!txs_waitrequest) txs_write <= 1'b0;          // the write was taken
      end else if (pending && can_send) begin
        txs_write     <= 1'b1;
        txs_address   <= msi_intfc[63:0];
        txs_writedata <= {16'h0000, msi_intfc[79:64]};
        pending       <= irq && !irq_q;                   // an edge in this very cycle stays pending
      end
    end
  end
endmodule
