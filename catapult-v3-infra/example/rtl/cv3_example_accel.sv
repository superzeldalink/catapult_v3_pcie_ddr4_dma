// cv3_example_accel: the example design for the accelerator socket (docs/socket.md).
// A register file on `csr` and a DDR-to-DDR copy engine (cv3_copy_engine): the copy reads from channel SRC_CH through
// that channel's read master and writes to channel DST_CH through its write master (A or B, also A -> A: the shell
// arbitrates two masters on one channel). `irq` is high while STATUS.IRQ is set.
module cv3_example_accel (
  input  logic          clock,
  input  logic          reset_n,
  // csr: Avalon-MM slave, 32-bit, word addresses, read latency 1
  input  logic [9:0]    csr_address,
  input  logic          csr_read,
  input  logic          csr_write,
  input  logic [31:0]   csr_writedata,
  input  logic [3:0]    csr_byteenable,
  output logic [31:0]   csr_readdata,
  output logic          csr_readdatavalid,
  output logic          csr_waitrequest,
  output logic          irq,
  // m_ddr_X_rd: Avalon-MM read masters, m_ddr_X_wr: Avalon-MM write masters (+ the fence read), X = channel a / b
  output logic [31:0]   m_ddr_a_rd_address,
  output logic [6:0]    m_ddr_a_rd_burstcount,
  output logic          m_ddr_a_rd_read,
  input  logic          m_ddr_a_rd_waitrequest,
  input  logic [511:0]  m_ddr_a_rd_readdata,
  input  logic          m_ddr_a_rd_readdatavalid,
  output logic [31:0]   m_ddr_a_wr_address,
  output logic [6:0]    m_ddr_a_wr_burstcount,
  output logic          m_ddr_a_wr_write,
  output logic [511:0]  m_ddr_a_wr_writedata,
  output logic          m_ddr_a_wr_read,
  input  logic          m_ddr_a_wr_waitrequest,
  input  logic [511:0]  m_ddr_a_wr_readdata,
  input  logic          m_ddr_a_wr_readdatavalid,
  output logic [31:0]   m_ddr_b_rd_address,
  output logic [6:0]    m_ddr_b_rd_burstcount,
  output logic          m_ddr_b_rd_read,
  input  logic          m_ddr_b_rd_waitrequest,
  input  logic [511:0]  m_ddr_b_rd_readdata,
  input  logic          m_ddr_b_rd_readdatavalid,
  output logic [31:0]   m_ddr_b_wr_address,
  output logic [6:0]    m_ddr_b_wr_burstcount,
  output logic          m_ddr_b_wr_write,
  output logic [511:0]  m_ddr_b_wr_writedata,
  output logic          m_ddr_b_wr_read,
  input  logic          m_ddr_b_wr_waitrequest,
  input  logic [511:0]  m_ddr_b_wr_readdata,
  input  logic          m_ddr_b_wr_readdatavalid
);
  localparam logic [31:0] ID = 32'hC3E0_0001;

  // ---- registers
  logic [31:0] scratch, src, dst, length, cycles;
  logic        irq_en, irq_flag, src_ch, dst_ch, done_flag, err_flag;
  logic        busy, eng_done, start;
  logic [31:0] checksum;
  logic        bad_job;

  // a job is refused (STATUS.ERROR, DONE at once) when LENGTH is 0 or not a multiple of 64 or an address is not
  // 64-byte aligned
  assign bad_job = (length == '0) || (length[5:0] != '0) || (src[5:0] != '0) || (dst[5:0] != '0);
  assign csr_waitrequest = 1'b0;
  assign irq = irq_flag;

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] d, input logic [3:0] be);
    logic [31:0] r;
    for (int i = 0; i < 4; i++) r[8*i +: 8] = be[i] ? d[8*i +: 8] : old[8*i +: 8];
    return r;
  endfunction

  always_ff @(posedge clock or negedge reset_n) begin : csr_regs
    if (!reset_n) begin
      scratch <= '0; src <= '0; dst <= '0; length <= '0; cycles <= '0;
      irq_en <= 1'b0; irq_flag <= 1'b0; src_ch <= 1'b0; dst_ch <= 1'b0; done_flag <= 1'b0; err_flag <= 1'b0;
      start <= 1'b0; csr_readdatavalid <= 1'b0; csr_readdata <= '0;
    end else begin
      start <= 1'b0;
      if (csr_write) begin
        case (csr_address)
          10'h001: scratch <= merge(scratch, csr_writedata, csr_byteenable);
          10'h002: if (csr_byteenable[0]) begin
            irq_en <= csr_writedata[1];
            if (!busy) begin                          // the channels of a running copy stay
              src_ch <= csr_writedata[4];
              dst_ch <= csr_writedata[6];
            end
            if (csr_writedata[2]) irq_flag <= 1'b0;
            if (csr_writedata[0] && !busy) begin
              done_flag <= 1'b0;
              if (bad_job) begin
                err_flag  <= 1'b1;
                done_flag <= 1'b1;
                if (csr_writedata[1]) irq_flag <= 1'b1;
              end else begin
                err_flag <= 1'b0;
                start    <= 1'b1;
              end
            end
          end
          10'h004: src    <= merge(src, csr_writedata, csr_byteenable);
          10'h005: dst    <= merge(dst, csr_writedata, csr_byteenable);
          10'h006: length <= merge(length, csr_writedata, csr_byteenable);
          default: ;
        endcase
      end
      if (start) cycles <= '0;
      else if (busy) cycles <= cycles + 1'b1;
      if (eng_done) begin
        done_flag <= 1'b1;
        if (irq_en) irq_flag <= 1'b1;
      end
      csr_readdatavalid <= csr_read;
      if (csr_read) begin
        case (csr_address)
          10'h000: csr_readdata <= ID;
          10'h001: csr_readdata <= scratch;
          10'h002: csr_readdata <= {24'b0, 1'b0, dst_ch, 1'b0, src_ch, 2'b0, irq_en, 1'b0};
          10'h003: csr_readdata <= {28'b0, irq_flag, err_flag, done_flag, busy || start};
          10'h004: csr_readdata <= src;
          10'h005: csr_readdata <= dst;
          10'h006: csr_readdata <= length;
          10'h007: csr_readdata <= checksum;
          10'h008: csr_readdata <= cycles;
          default: csr_readdata <= '0;
        endcase
      end
    end
  end

  // ---- copy engine and channel routing
  logic [31:0]  rd_address, wr_address;
  logic [6:0]   rd_burstcount, wr_burstcount;
  logic         rd_read, rd_waitrequest, rd_readdatavalid, wr_write, wr_read, wr_waitrequest, wr_readdatavalid;
  logic [511:0] rd_readdata, wr_writedata;

  cv3_copy_engine #(.AW(32)) u_engine (
    .clk(clock), .rst_n(reset_n), .start, .src, .dst, .nbeats(length[31:6]), .busy, .done(eng_done), .checksum,
    .rd_address, .rd_burstcount, .rd_read, .rd_waitrequest, .rd_readdata, .rd_readdatavalid,
    .wr_address, .wr_burstcount, .wr_write, .wr_writedata, .wr_read, .wr_waitrequest, .wr_readdatavalid
  );

  // reads on SRC_CH (the other read master stays idle)
  assign m_ddr_a_rd_address    = rd_address;
  assign m_ddr_b_rd_address    = rd_address;
  assign m_ddr_a_rd_burstcount = rd_burstcount;
  assign m_ddr_b_rd_burstcount = rd_burstcount;
  assign m_ddr_a_rd_read       = rd_read && !src_ch;
  assign m_ddr_b_rd_read       = rd_read &&  src_ch;
  assign rd_waitrequest        = src_ch ? m_ddr_b_rd_waitrequest   : m_ddr_a_rd_waitrequest;
  assign rd_readdata           = src_ch ? m_ddr_b_rd_readdata      : m_ddr_a_rd_readdata;
  assign rd_readdatavalid      = src_ch ? m_ddr_b_rd_readdatavalid : m_ddr_a_rd_readdatavalid;
  // writes (and the fence read) on DST_CH
  assign m_ddr_a_wr_address    = wr_address;
  assign m_ddr_b_wr_address    = wr_address;
  assign m_ddr_a_wr_burstcount = wr_burstcount;
  assign m_ddr_b_wr_burstcount = wr_burstcount;
  assign m_ddr_a_wr_writedata  = wr_writedata;
  assign m_ddr_b_wr_writedata  = wr_writedata;
  assign m_ddr_a_wr_write      = wr_write && !dst_ch;
  assign m_ddr_b_wr_write      = wr_write &&  dst_ch;
  assign m_ddr_a_wr_read       = wr_read  && !dst_ch;
  assign m_ddr_b_wr_read       = wr_read  &&  dst_ch;
  assign wr_waitrequest        = dst_ch ? m_ddr_b_wr_waitrequest   : m_ddr_a_wr_waitrequest;
  assign wr_readdatavalid      = dst_ch ? m_ddr_b_wr_readdatavalid : m_ddr_a_wr_readdatavalid;

  logic unused;
  assign unused = ^{m_ddr_a_wr_readdata, m_ddr_b_wr_readdata, csr_address[9:4], length[5:0]};
endmodule
