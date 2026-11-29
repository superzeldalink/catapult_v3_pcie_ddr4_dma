// cv3_copy_engine: copies `nbeats` 64-byte beats from `src` (read master) to `dst` (write master) over Avalon-MM.
//
// Read side: bursts of up to 64 beats, issued ahead as long as the FIFO has room for every beat requested
// (FIFO depth >= beats held + beats in flight + the new burst), so read data is never refused.
// Write side: a burst starts only when all its beats are in the FIFO, so `write` stays high through the burst.
// Avalon-MM writes have no response: after the last beat, the write master reads the last beat written back (the
// fence). Its data comes after the writes on the same path, so at `done` every write has reached the memory.
// `checksum` is the sum (mod 2^32) of all 32-bit words read.
module cv3_copy_engine #(
  parameter int AW      = 32,           // byte address width
  parameter int FIFO_AW = 7             // FIFO depth 2^FIFO_AW beats (128 x 512 bits)
) (
  input  logic          clk,
  input  logic          rst_n,
  // job
  input  logic          start,          // pulse; ignored while busy
  input  logic [AW-1:0] src,            // byte addresses, 64-byte aligned
  input  logic [AW-1:0] dst,
  input  logic [25:0]   nbeats,         // >= 1
  output logic          busy,
  output logic          done,           // pulse at the end of a job
  output logic [31:0]   checksum,
  // read master (source)
  output logic [AW-1:0] rd_address,
  output logic [6:0]    rd_burstcount,
  output logic          rd_read,
  input  logic          rd_waitrequest,
  input  logic [511:0]  rd_readdata,
  input  logic          rd_readdatavalid,
  // write master (destination; reads only for the fence)
  output logic [AW-1:0] wr_address,
  output logic [6:0]    wr_burstcount,
  output logic          wr_write,
  output logic [511:0]  wr_writedata,
  output logic          wr_read,
  input  logic          wr_waitrequest,
  input  logic          wr_readdatavalid
);
  localparam int DEPTH = 1 << FIFO_AW;

  // beats of the next burst: at most 64
  function automatic logic [6:0] burst_beats(input logic [25:0] left);
    return (left < 26'd64) ? 7'(left) : 7'd64;
  endfunction

  // ---- FIFO: RAM with a registered first-word output stage
  logic [511:0]       mem [DEPTH];
  logic [FIFO_AW-1:0] wptr, rptr;
  logic [FIFO_AW:0]   mem_cnt;          // beats in the RAM (not in the output stage)
  logic               out_valid;
  logic [511:0]       out_data;
  logic               push, pop, load;
  logic [FIFO_AW+1:0] held;             // beats in the FIFO (RAM + output stage)

  assign push = rd_readdatavalid;       // credits guarantee room
  assign pop  = wr_write && !wr_waitrequest;
  assign load = (mem_cnt != '0) && (!out_valid || pop);
  assign held = (FIFO_AW+2)'(mem_cnt) + (FIFO_AW+2)'(out_valid);

  always_ff @(posedge clk) begin : fifo_mem
    if (push) mem[wptr] <= rd_readdata;
    if (load) out_data  <= mem[rptr];
  end

  always_ff @(posedge clk or negedge rst_n) begin : fifo_ctl
    if (!rst_n) begin
      wptr <= '0; rptr <= '0; mem_cnt <= '0; out_valid <= 1'b0;
    end else begin
      if (push) wptr <= wptr + 1'b1;
      if (load) rptr <= rptr + 1'b1;
      mem_cnt <= mem_cnt + (FIFO_AW+1)'(push) - (FIFO_AW+1)'(load);
      if (load)     out_valid <= 1'b1;
      else if (pop) out_valid <= 1'b0;
    end
  end

  // ---- read side
  logic [AW-1:0]      rd_addr;
  logic [25:0]        rd_left;          // beats not yet requested
  logic [FIFO_AW+1:0] rd_flight;        // beats requested, not yet received
  logic [6:0]         rd_len;
  logic               rd_go;

  assign rd_len = burst_beats(rd_left);
  assign rd_go  = rd_read && !rd_waitrequest;

  // ---- write side
  logic [AW-1:0]      wr_addr;
  logic [25:0]        wr_left;          // beats not yet in a burst
  logic [6:0]         wr_len;
  logic               wb_active;        // a write burst is open
  logic [6:0]         wb_left;          // its beats still to send
  logic [1:0]         fence;            // 0 none, 1 read held, 2 data owed, 3 returned
  logic               fence_go;

  assign wr_len       = burst_beats(wr_left);
  assign wr_write     = wb_active && out_valid;
  assign wr_writedata = out_data;
  assign wr_read      = (fence == 2'd1);
  assign fence_go     = wr_read && !wr_waitrequest;

  always_ff @(posedge clk or negedge rst_n) begin : engine
    if (!rst_n) begin
      busy <= 1'b0; done <= 1'b0; checksum <= '0;
      rd_addr <= '0; rd_left <= '0; rd_flight <= '0; rd_read <= 1'b0; rd_address <= '0; rd_burstcount <= '0;
      wr_addr <= '0; wr_left <= '0; wb_active <= 1'b0; wb_left <= '0; wr_address <= '0; wr_burstcount <= '0;
      fence <= '0;
    end else begin
      done <= 1'b0;
      if (start && !busy) begin
        busy <= 1'b1; checksum <= '0; fence <= '0;
        rd_addr <= src; rd_left <= nbeats;
        wr_addr <= dst; wr_left <= nbeats;
      end
      // read command: one held at a time, issued when the FIFO has room for the whole burst
      if (rd_go) rd_read <= 1'b0;
      if (busy && rd_left != '0 && (!rd_read || rd_go) &&
          32'(held) + 32'(rd_flight) + (rd_read ? 32'(rd_burstcount) : 32'd0) + 32'(rd_len) <= DEPTH) begin
        rd_read       <= 1'b1;
        rd_address    <= rd_addr;
        rd_burstcount <= rd_len;
        rd_addr       <= rd_addr + AW'({rd_len, 6'b0});
        rd_left       <= rd_left - 26'(rd_len);
      end
      rd_flight <= rd_flight + (rd_go ? (FIFO_AW+2)'(rd_burstcount) : '0) - (FIFO_AW+2)'(push);
      if (push) checksum <= checksum + word_sum(rd_readdata);
      // write burst: opened when every beat of it is in the FIFO; address and burst count stay for the whole burst
      if (pop) begin
        wb_left <= wb_left - 7'd1;
        if (wb_left == 7'd1) wb_active <= 1'b0;
      end
      if (busy && wr_left != '0 && !wb_active && 32'(held) >= 32'(wr_len)) begin
        wb_active     <= 1'b1;
        wb_left       <= wr_len;
        wr_address    <= wr_addr;
        wr_burstcount <= wr_len;
        wr_addr       <= wr_addr + AW'({wr_len, 6'b0});
        wr_left       <= wr_left - 26'(wr_len);
      end
      // fence: after the last write beat, read the last beat written (one beat) and wait for its data
      if (busy && fence == 2'd0 && wr_left == '0 && !wb_active) begin
        fence         <= 2'd1;
        wr_address    <= wr_addr - AW'(64);
        wr_burstcount <= 7'd1;
      end
      if (fence_go) fence <= 2'd2;
      if (fence == 2'd2 && wr_readdatavalid) fence <= 2'd3;
      // done: everything read, written and fenced
      if (busy && !start && fence == 2'd3 && rd_left == '0 && !rd_read && rd_flight == '0 && held == '0) begin
        busy <= 1'b0;
        done <= 1'b1;
      end
    end
  end

  function automatic logic [31:0] word_sum(input logic [511:0] d);
    logic [31:0] s;
    s = '0;
    for (int i = 0; i < 16; i++) s = s + d[32*i +: 32];
    return s;
  endfunction
endmodule
