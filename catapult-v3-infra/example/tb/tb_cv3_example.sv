// Testbench of cv3_example_accel: random copies A->A, A->B, B->A, B->B (64 B ... 64 KiB)
// through two randomized Avalon-MM memory models (cv3_avmm_mem, posted writes); every destination beat, the checksum, STATUS and the
// interrupt are checked against a model; refused jobs (length 0, unaligned length or address) end with ERROR.
// Plusargs: +seed=N (default 1), +jobs=N (default 40). Prints "TEST cv3_example PASS|FAIL ...".
module tb_cv3_example;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [9:0]  csr_address;
  logic        csr_read = 1'b0, csr_write = 1'b0;
  logic [31:0] csr_writedata;
  logic [3:0]  csr_byteenable;
  logic [31:0] csr_readdata;
  logic        csr_readdatavalid, csr_waitrequest, irq;
  int unsigned seed = 1, jobs = 40;
  int rd_wait_pct = 30, wr_wait_pct = 30, r_pct = 70, post_max = 8;   // memory speed profile, varied per job

  `define CV3_AVMM_WIRES(p) \
    logic [31:0] p``_rd_address, p``_wr_address; logic [6:0] p``_rd_burstcount, p``_wr_burstcount; \
    logic p``_rd_read, p``_rd_waitrequest, p``_rd_readdatavalid; \
    logic p``_wr_write, p``_wr_read, p``_wr_waitrequest, p``_wr_readdatavalid; \
    logic [511:0] p``_rd_readdata, p``_wr_writedata, p``_wr_readdata;
  `CV3_AVMM_WIRES(a)
  `CV3_AVMM_WIRES(b)

  `define CV3_AVMM_PORTS(m, p) \
    .m``_rd_address(p``_rd_address), .m``_rd_burstcount(p``_rd_burstcount), .m``_rd_read(p``_rd_read), \
    .m``_rd_waitrequest(p``_rd_waitrequest), .m``_rd_readdata(p``_rd_readdata), \
    .m``_rd_readdatavalid(p``_rd_readdatavalid), \
    .m``_wr_address(p``_wr_address), .m``_wr_burstcount(p``_wr_burstcount), .m``_wr_write(p``_wr_write), \
    .m``_wr_writedata(p``_wr_writedata), .m``_wr_read(p``_wr_read), .m``_wr_waitrequest(p``_wr_waitrequest), \
    .m``_wr_readdata(p``_wr_readdata), .m``_wr_readdatavalid(p``_wr_readdatavalid)

  cv3_example_accel dut (
    .clock(clk), .reset_n(rst_n), .csr_address, .csr_read, .csr_write, .csr_writedata, .csr_byteenable,
    .csr_readdata, .csr_readdatavalid, .csr_waitrequest, .irq,
    `CV3_AVMM_PORTS(m_ddr_a, a), `CV3_AVMM_PORTS(m_ddr_b, b)
  );

  `define CV3_MEM(inst, ch, p) \
    cv3_avmm_mem #(.CH(ch)) inst ( \
      .clk, .rst_n, .seed, .rd_wait_pct, .wr_wait_pct, .r_pct, .post_max, \
      .rd_address(p``_rd_address), .rd_burstcount(p``_rd_burstcount), .rd_read(p``_rd_read), \
      .rd_waitrequest(p``_rd_waitrequest), .rd_readdata(p``_rd_readdata), .rd_readdatavalid(p``_rd_readdatavalid), \
      .wr_address(p``_wr_address), .wr_burstcount(p``_wr_burstcount), .wr_write(p``_wr_write), \
      .wr_writedata(p``_wr_writedata), .wr_read(p``_wr_read), .wr_waitrequest(p``_wr_waitrequest), \
      .wr_readdata(p``_wr_readdata), .wr_readdatavalid(p``_wr_readdatavalid));
  `CV3_MEM(u_mem_a, 0, a)
  `CV3_MEM(u_mem_b, 1, b)

  int errors = 0, checks = 0;
  logic [31:0] rng;
  function automatic logic [31:0] rnd();
    rng = rng ^ (rng << 13); rng = rng ^ (rng >> 17); rng = rng ^ (rng << 5);
    return rng;
  endfunction
  task automatic expect_eq(input logic [31:0] got, input logic [31:0] want, input string what);
    checks++;
    if (got !== want) begin
      errors++;
      if (errors <= 20) $display("ERROR %s: got %h, want %h", what, got, want);
    end
  endtask

  // ---- CSR access (drive at the falling edge, the DUT samples at the rising edge)
  task automatic csr_wr(input int word, input logic [31:0] d, input logic [3:0] be = 4'hF);
    @(negedge clk);
    csr_address = 10'(word); csr_writedata = d; csr_byteenable = be; csr_write = 1'b1;
    @(negedge clk);
    csr_write = 1'b0;
  endtask
  task automatic csr_rd(input int word, output logic [31:0] d);
    @(negedge clk);
    csr_address = 10'(word); csr_read = 1'b1;
    @(negedge clk);
    csr_read = 1'b0;
    while (!csr_readdatavalid) @(negedge clk);
    d = csr_readdata;
  endtask

  // ---- one copy job and its check
  task automatic copy(input bit sch, input bit dch, input logic [31:0] src, input logic [31:0] dst,
                      input logic [31:0] len, input bit use_irq);
    logic [31:0] st, sum, want_sum, word;
    logic [511:0] d, s;
    int n;
    // the source as it is now (the model's memory or its pattern)
    want_sum = '0;
    for (int i = 0; i < int'(len / 64); i++) begin
      if (sch) s = u_mem_b.peek(longint'(src[31:6]) + longint'(i));
      else     s = u_mem_a.peek(longint'(src[31:6]) + longint'(i));
      for (int k = 0; k < 16; k++) want_sum = want_sum + s[32*k +: 32];
      if (s == '0) begin errors++; $display("ERROR: source beat reads as zero (model broken)"); end
    end
    csr_wr(4, src); csr_wr(5, dst); csr_wr(6, len);
    csr_wr(2, {24'b0, 1'b0, dch, 1'b0, sch, 1'b0, 1'b0, use_irq, 1'b1});   // DST_CH bit 6, SRC_CH bit 4
    n = 0;
    do begin
      if (use_irq) begin
        while (!irq && n < 400000) begin @(negedge clk); n++; end
        st = 32'h2;                                     // the interrupt says DONE; read STATUS to confirm
      end
      csr_rd(3, st);
      n++;
    end while (!st[1] && n < 400000);
    expect_eq({28'b0, st[3:0]} & 32'h7, 32'h2, $sformatf("STATUS after copy %0d->%0d len %0d", sch, dch, len));
    if (use_irq) begin
      expect_eq({31'b0, irq}, 32'h1, "irq after done");
      csr_wr(2, 32'h4);                                // IRQ_CLR
      @(negedge clk);
      expect_eq({31'b0, irq}, 32'h0, "irq after IRQ_CLR");
    end
    csr_rd(7, sum);
    expect_eq(sum, want_sum, "CHECKSUM");
    for (int i = 0; i < int'(len / 64); i++) begin
      if (sch) s = u_mem_b.peek(longint'(src[31:6]) + longint'(i));
      else     s = u_mem_a.peek(longint'(src[31:6]) + longint'(i));
      if (dch) d = u_mem_b.peek(longint'(dst[31:6]) + longint'(i));
      else     d = u_mem_a.peek(longint'(dst[31:6]) + longint'(i));
      checks++;
      if (d !== s && (sch != dch || src != dst)) begin
        errors++;
        if (errors <= 20) $display("ERROR copy %0d->%0d beat %0d: data differs", sch, dch, i);
      end
    end
  endtask

  initial begin : main
    logic [31:0] v, st, len, src, dst, r;
    bit sch, dch;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("jobs=%d", jobs));
    rng = seed * 32'h9E37_79B9 | 32'h1;
    csr_address = '0; csr_writedata = '0; csr_byteenable = '0;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    repeat (5) @(negedge clk);
    csr_rd(0, v); expect_eq(v, 32'hC3E0_0001, "ID");
    csr_wr(1, 32'h1234_5678); csr_wr(1, 32'hAB00_00CD, 4'b1001); csr_rd(1, v); expect_eq(v, 32'hAB34_56CD, "SCRATCH byte enables");
    // refused jobs: ERROR + DONE at once, no traffic
    csr_wr(4, 32'h40); csr_wr(5, 32'h80); csr_wr(6, 32'h0);  csr_wr(2, 32'h1); csr_rd(3, st); expect_eq(st & 32'h7, 32'h6, "STATUS length 0");
    csr_wr(6, 32'h50); csr_wr(2, 32'h1); csr_rd(3, st); expect_eq(st & 32'h7, 32'h6, "STATUS length not a multiple of 64");
    csr_wr(6, 32'h40); csr_wr(4, 32'h44); csr_wr(2, 32'h1); csr_rd(3, st); expect_eq(st & 32'h7, 32'h6, "STATUS unaligned SRC");
    // random copies; source and destination regions do not overlap (separate 1 MiB halves per channel)
    for (int j = 0; j < int'(jobs); j++) begin
      r = rnd(); sch = r[0]; dch = r[1];
      len = (rnd() % 4 == 0) ? 32'd64 * (1 + rnd() % 1024) : 32'd64 * (1 + rnd() % 80);
      src = 32'h0000_0000 + ((rnd() % 16384) << 6);
      dst = 32'h0010_0000 + ((rnd() % 16384) << 6);
      r = rnd();
      // speed profile: normal; a slow write side (the FIFO fills: read credits must hold back the reads) with writes
      // landing late (the fence must wait for them); fast memory
      case (r[5:4])
        2'd1:    begin rd_wait_pct = 10; wr_wait_pct = 90; r_pct = 95; post_max = 40; end
        2'd2:    begin rd_wait_pct = 60; wr_wait_pct = 5;  r_pct = 30; post_max = 0;  end
        default: begin rd_wait_pct = 30; wr_wait_pct = 30; r_pct = 70; post_max = 8;  end
      endcase
      copy(sch, dch, src, dst, len, r[2]);
    end
    expect_eq(u_mem_a.errors + u_mem_b.errors, 0, "Avalon-MM rule violations");
    $display("TEST cv3_example %s checks=%0d errors=%0d seed=%0d jobs=%0d beats_read=%0d beats_written=%0d",
             (errors == 0) ? "PASS" : "FAIL", checks, errors, seed, jobs,
             u_mem_a.beats_read + u_mem_b.beats_read, u_mem_a.beats_written + u_mem_b.beats_written);
    $finish;
  end

  initial begin : watchdog
    #(64'd2_000_000_000);
    $display("TEST cv3_example FAIL timeout");
    $finish;
  end
endmodule
