// Testbench of cv3_msi: random interrupt pulses and levels, MSI enable / bus-master enable toggling, random txs
// waitrequest. Model: a rising edge of irq owes an MSI; edges while one is owed merge into it. A write starts only when
// one is owed and both enables were on in the cycle the block decided, carries the MSI address and data of that cycle,
// and holds them while waiting; at the end (enables on) nothing is owed. Plusargs: +seed=N, +cycles=N.
module tb_cv3_msi;
  logic clk = 1'b0, reset_n = 1'b0;
  always #2 clk = ~clk;

  logic        irq = 1'b0;
  logic [63:0] msi_addr = 64'hFEE0_0000_0000_1000;
  logic [15:0] msi_data = 16'h4021;
  logic        msi_en = 1'b0, bm_en = 1'b0;
  logic [63:0] txs_address;
  logic        txs_write, txs_waitrequest;
  logic [31:0] txs_writedata;
  logic [3:0]  txs_byteenable;

  cv3_msi dut (.clk, .reset_n, .irq, .msi_intfc({bm_en, msi_en, msi_data, msi_addr}), .txs_address, .txs_write,
               .txs_writedata, .txs_byteenable, .txs_waitrequest);

  int unsigned seed = 1, cycles = 200000, errors = 0, edges = 0, sent = 0, drains = 0;
  bit          owed = 0;
  logic [31:0] rng;
  function automatic logic [31:0] rnd();
    rng = rng ^ (rng << 13); rng = rng ^ (rng >> 17); rng = rng ^ (rng << 5);
    return rng;
  endfunction

  logic irq_d = 1'b0, wr_d = 1'b0;
  logic [63:0] addr_d;
  logic [31:0] data_d;
  initial begin : main
    logic [31:0] r;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("cycles=%d", cycles));
    rng = seed * 32'h9E37_79B9 | 32'h1;
    txs_waitrequest = 1'b0;
    repeat (4) @(negedge clk);
    reset_n = 1'b1;
    for (int c = 0; c < int'(cycles); c++) begin
      @(negedge clk);
      if (c % 150 == 149) begin                                     // quiet period: no edge, enables on, no wait;
        msi_en = 1'b1; bm_en = 1'b1; txs_waitrequest = 1'b0;        // afterwards nothing may be owed
        repeat (8) @(negedge clk);
        if (owed || txs_write) begin errors++; if (errors < 10) $display("ERROR: an MSI owed after a quiet period"); end
        drains++;
      end
      r = rnd();
      if (r[3:0] == 0) irq = ~irq;                                  // pulses and long levels
      if (r[11:4] == 0) msi_en = ~msi_en;
      if (r[19:12] == 0) bm_en = ~bm_en;
      if (r[27:20] == 0 && !txs_write) begin msi_addr = {rnd(), rnd()} & ~64'h3; msi_data = 16'(rnd()); end
      txs_waitrequest = r[29:28] != 0 && r[31];                     // ~37 % back-pressure
    end
    repeat (4) @(negedge clk);
    msi_en = 1'b1; bm_en = 1'b1; txs_waitrequest = 1'b0; irq = 1'b0;
    repeat (50) @(negedge clk);
    if (owed || txs_write) begin errors++; $display("ERROR: an MSI owed was never sent"); end
    if (edges < 100) begin errors++; $display("ERROR: only %0d interrupt edges (vacuous)", edges); end
    $display("TEST cv3_msi %s edges=%0d sent=%0d quiet=%0d errors=%0d seed=%0d", (errors == 0) ? "PASS" : "FAIL",
             edges, sent, drains, errors, seed);
    $finish;
  end

  // checker at the rising edge (inputs set at the falling edge). `owed` mirrors the block's pending bit: an edge sets
  // it; a write that starts (txs_write rises) was decided at the previous rising edge, which then needed owed and both
  // enables, and left owed = the edge of that cycle.
  bit          owed_prev, edge_prev;
  logic [63:0] msi_addr_q;
  logic [15:0] msi_data_q;
  logic        en_q;
  always @(posedge clk) if (reset_n) begin
    bit edge_now, start;
    edge_now = irq && !irq_d;
    start    = txs_write && !wr_d;
    if (start) begin
      if (!owed_prev) begin errors++; if (errors < 10) $display("ERROR: MSI without an interrupt edge"); end
      if (!en_q)      begin errors++; if (errors < 10) $display("ERROR: MSI decided while disabled"); end
      if (txs_address !== msi_addr_q || txs_writedata[15:0] !== msi_data_q) begin
        errors++; if (errors < 10) $display("ERROR: MSI %h / %h, expected %h / %h", txs_address, txs_writedata,
                                             msi_addr_q, msi_data_q);
      end
      owed = edge_prev;
    end
    if (wr_d && !txs_write) begin errors++; if (errors < 10) $display("ERROR: write withdrawn under waitrequest"); end
    if (txs_write && wr_d && (txs_address !== addr_d || txs_writedata !== data_d)) begin
      errors++; if (errors < 10) $display("ERROR: address / data changed while waiting");
    end
    if (txs_write && !txs_waitrequest) begin
      sent++;
      if (txs_writedata[31:16] !== 16'h0) begin errors++; if (errors < 10) $display("ERROR: data upper half not 0"); end
      if (txs_byteenable !== 4'hF) begin errors++; if (errors < 10) $display("ERROR: byteenable %h", txs_byteenable); end
    end
    if (edge_now) begin edges++; owed = 1; end
    owed_prev  = owed;
    edge_prev  = edge_now;
    irq_d      <= irq;
    wr_d       <= txs_write && txs_waitrequest;                     // the same write is still on the bus next cycle
    addr_d     <= txs_address;
    data_d     <= txs_writedata;
    msi_addr_q <= msi_addr;
    msi_data_q <= msi_data;
    en_q       <= msi_en && bm_en;
  end

  initial begin #(64'd100_000_000); $display("TEST cv3_msi FAIL timeout"); $finish; end
endmodule
