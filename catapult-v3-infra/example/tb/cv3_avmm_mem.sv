// cv3_avmm_mem: memory model of one DDR4 channel for the example testbench, with two Avalon-MM slave ports as the
// shell gives them (docs/socket.md): `rd` (reads) and `wr` (writes, and reads that follow them). Random wait states,
// random read latency, and posted writes: an accepted write beat reaches the memory only some cycles later, in order;
// a read on `wr` returns its data only after every write accepted before it has landed (one in-order path), a read
// on `rd` does not wait for writes (another path). Checks of the rules the socket requires: 64-byte aligned
// addresses, bursts of 1 ... 64 beats, command held while waitrequest, address and burst count held through a write
// burst, no read inside an open write burst, never read and write together.
// Unwritten memory reads as pattern(channel, beat address), so a copy of untouched memory is checkable.
module cv3_avmm_mem #(
  parameter int CH = 0
) (
  input  logic          clk,
  input  logic          rst_n,
  input  logic [31:0]   seed,
  input  int            rd_wait_pct,    // waitrequest high on rd / wr, percent of cycles (the testbench varies
  input  int            wr_wait_pct,    // the rates per job)
  input  int            r_pct,          // read data beat returned, percent of cycles
  input  int            post_max,       // a posted write beat lands 0 ... post_max cycles after its turn
  // rd port
  input  logic [31:0]   rd_address,
  input  logic [6:0]    rd_burstcount,
  input  logic          rd_read,
  output logic          rd_waitrequest,
  output logic [511:0]  rd_readdata,
  output logic          rd_readdatavalid,
  // wr port
  input  logic [31:0]   wr_address,
  input  logic [6:0]    wr_burstcount,
  input  logic          wr_write,
  input  logic [511:0]  wr_writedata,
  input  logic          wr_read,
  output logic          wr_waitrequest,
  output logic [511:0]  wr_readdata,
  output logic          wr_readdatavalid
);
  logic [511:0] mem [longint];          // beat index -> data
  int           errors;
  longint       beats_read, beats_written;
  logic [31:0]  rng;

  // word i of beat b: (16 b + i) XOR a channel constant. Loop-free on purpose: Verilator (--timing) mis-runs a loop
  // inside a function called within an expression of a timed process; 16 b has four zero low bits, so 16 b + i =
  // 16 b | i for every word at once.
  localparam logic [511:0] RAMP = {32'd15, 32'd14, 32'd13, 32'd12, 32'd11, 32'd10, 32'd9, 32'd8,
                                   32'd7, 32'd6, 32'd5, 32'd4, 32'd3, 32'd2, 32'd1, 32'd0};
  localparam logic [31:0]  CHC  = (CH != 0) ? 32'hB0B0_0000 : 32'hA0A0_0000;

  function automatic logic [511:0] pattern(input longint beat);
    logic [511:0] d;
    d = ({16{32'(beat * 16)}} | RAMP) ^ {16{CHC}};
    return d;
  endfunction

  // call as a statement (v = peek(b);), never inside a larger expression
  function automatic logic [511:0] peek(input longint beat);
    logic [511:0] d;
    if (mem.exists(beat)) d = mem[beat];
    else d = pattern(beat);
    return d;
  endfunction

  function automatic int rand_pct();    // 0 ... 99, from the model's own LFSR (one sequence per seed)
    rng = rng ^ (rng << 13); rng = rng ^ (rng >> 17); rng = rng ^ (rng << 5);
    return int'(rng % 100);
  endfunction

  task automatic check(input bit cond, input string what);
    if (!cond) begin
      errors++;
      if (errors <= 10) $display("AVMM-MEM %0d ERROR: %s", CH, what);
    end
  endtask

  typedef struct { longint beat; int left; longint after; } burst_t;   // after: posted writes that must land first
  typedef struct { longint beat; logic [511:0] data; int wait_cycles; } post_t;
  burst_t rq_rd [$], rq_wr [$];
  post_t  posts [$];
  longint posted, landed;               // write beats accepted / landed so far
  // command hold and write-burst state (sampled at the rising edge)
  logic        rd_wait, wr_wait;
  logic [31:0] rd_h_addr, wr_h_addr;
  logic [6:0]  rd_h_cnt, wr_h_cnt;
  logic        wr_h_write, wr_h_read;
  logic [511:0] wr_h_data;
  int          wb_left;                 // beats left in the open write burst (0: none)
  longint      wb_beat;
  logic [31:0] wb_addr;
  logic [6:0]  wb_cnt;

  always @(negedge clk) begin : drive
    if (!rst_n) begin
      rd_waitrequest <= 1'b1; wr_waitrequest <= 1'b1; rd_readdatavalid <= 1'b0; wr_readdatavalid <= 1'b0;
    end else begin
      rd_waitrequest <= rand_pct() < rd_wait_pct;
      wr_waitrequest <= rand_pct() < wr_wait_pct;
      // posted writes land in order
      if (posts.size() != 0) begin
        if (posts[0].wait_cycles == 0) begin
          mem[posts[0].beat] = posts[0].data;
          landed++;
          void'(posts.pop_front());
        end else begin
          posts[0].wait_cycles = posts[0].wait_cycles - 1;
        end
      end
      // read data, in order per port
      rd_readdatavalid <= 1'b0;
      if (rq_rd.size() != 0 && rand_pct() < r_pct) begin
        logic [511:0] v;
        v = peek(rq_rd[0].beat);
        rd_readdata      <= v;
        rd_readdatavalid <= 1'b1;
        beats_read++;
        if (rq_rd[0].left == 1) void'(rq_rd.pop_front());
        else begin rq_rd[0].beat = rq_rd[0].beat + 1; rq_rd[0].left = rq_rd[0].left - 1; end
      end
      wr_readdatavalid <= 1'b0;
      if (rq_wr.size() != 0 && landed >= rq_wr[0].after && rand_pct() < r_pct) begin
        logic [511:0] v;
        v = peek(rq_wr[0].beat);
        wr_readdata      <= v;
        wr_readdatavalid <= 1'b1;
        beats_read++;
        if (rq_wr[0].left == 1) void'(rq_wr.pop_front());
        else begin rq_wr[0].beat = rq_wr[0].beat + 1; rq_wr[0].left = rq_wr[0].left - 1; end
      end
    end
  end

  always @(posedge clk) begin : take
    if (!rst_n) begin
      rq_rd.delete(); rq_wr.delete(); posts.delete(); posted = 0; landed = 0;
      errors = 0; beats_read = 0; beats_written = 0; rd_wait = 1'b0; wr_wait = 1'b0; wb_left = 0;
      rng = seed ^ ((CH != 0) ? 32'h9E37_79B9 : 32'h7F4A_7C15) | 32'h1;
    end else begin
      // a command seen with waitrequest high must be there again, unchanged
      if (rd_wait) check(rd_read && rd_address == rd_h_addr && rd_burstcount == rd_h_cnt, "rd: read dropped or changed under waitrequest");
      if (wr_wait) check(wr_write == wr_h_write && wr_read == wr_h_read && wr_address == wr_h_addr &&
                         wr_burstcount == wr_h_cnt && (!wr_h_write || wr_writedata == wr_h_data),
                         "wr: command dropped or changed under waitrequest");
      rd_wait = rd_read && rd_waitrequest;
      rd_h_addr = rd_address; rd_h_cnt = rd_burstcount;
      wr_wait = (wr_write || wr_read) && wr_waitrequest;
      wr_h_write = wr_write; wr_h_read = wr_read; wr_h_addr = wr_address; wr_h_cnt = wr_burstcount; wr_h_data = wr_writedata;
      check(!(wr_write && wr_read), "wr: read and write together");
      if (wb_left != 0) begin
        check(!wr_read, "wr: read inside an open write burst");
        if (wr_write) check(wr_address == wb_addr && wr_burstcount == wb_cnt, "wr: address or burst count changed inside a burst");
      end
      if (rd_read && !rd_waitrequest) begin
        burst_t b;
        check(rd_address[5:0] == '0 && rd_burstcount >= 7'd1 && rd_burstcount <= 7'd64, "rd: burst form");
        b.beat = longint'(rd_address[31:6]); b.left = int'(rd_burstcount); b.after = 0;
        rq_rd.push_back(b);
      end
      if (wr_read && !wr_waitrequest) begin
        burst_t b;
        check(wr_address[5:0] == '0 && wr_burstcount >= 7'd1 && wr_burstcount <= 7'd64, "wr: read burst form");
        b.beat = longint'(wr_address[31:6]); b.left = int'(wr_burstcount); b.after = posted;
        rq_wr.push_back(b);
      end
      if (wr_write && !wr_waitrequest) begin
        post_t p;
        if (wb_left == 0) begin             // first beat: the burst's address and length
          check(wr_address[5:0] == '0 && wr_burstcount >= 7'd1 && wr_burstcount <= 7'd64, "wr: write burst form");
          wb_left = int'(wr_burstcount); wb_beat = longint'(wr_address[31:6]);
          wb_addr = wr_address; wb_cnt = wr_burstcount;
        end
        p.beat = wb_beat; p.data = wr_writedata; p.wait_cycles = (post_max > 0) ? rand_pct() % (post_max + 1) : 0;
        posts.push_back(p);
        posted++; beats_written++;
        wb_beat = wb_beat + 1;
        wb_left = wb_left - 1;
      end
    end
  end
endmodule
