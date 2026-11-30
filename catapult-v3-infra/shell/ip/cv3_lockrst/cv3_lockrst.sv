// cv3_lockrst: the accelerator socket's reset. Asserted (low) while the input reset is asserted (the PCIe hard IP
// not yet up, or a DDR4 controller not yet calibrated: Platform Designer ORs them into reset_n_in) or the core PLL is
// unlocked; released SYNC cycles later, synchronously to the core clock.
module cv3_lockrst #(
  parameter int SYNC = 3
) (
  input  logic clk,
  input  logic reset_n_in,
  input  logic locked,
  output logic reset_n_out
);
  logic             rst_n;
  logic [SYNC-1:0]  sync;

  assign rst_n = reset_n_in && locked;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) sync <= '0;
    else        sync <= {sync[SYNC-2:0], 1'b1};
  end
  assign reset_n_out = sync[SYNC-1];
endmodule
