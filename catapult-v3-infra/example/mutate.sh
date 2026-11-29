#!/usr/bin/env bash
# Mutation check of the testbench: each deliberate RTL bug below must make some seed fail.  example/mutate.sh
set -uo pipefail
cd "$(dirname "$0")"
W=${BUILD:-build}/mut
M=(
  "rtl/cv3_copy_engine.sv|for (int i = 0; i < 16; i++) s = s + d[32*i +: 32];|for (int i = 0; i < 15; i++) s = s + d[32*i +: 32];|checksum misses a word"
  "rtl/cv3_copy_engine.sv|wr_burstcount <= wr_len;|wr_burstcount <= wr_len - 7'd1;|write burst count one short"
  "rtl/cv3_example_accel.sv|assign m_ddr_b_rd_read       = rd_read \&\&  src_ch;|assign m_ddr_b_rd_read       = 1'b0;|source channel B never read"
  "rtl/cv3_copy_engine.sv|<= DEPTH) begin|<= 4 * DEPTH) begin|no FIFO credit check"
  "rtl/cv3_copy_engine.sv|if (fence_go) fence <= 2'd2;|if (fence_go) fence <= 2'd3;|done without waiting for the fence (writes may not have landed)"
  "rtl/cv3_copy_engine.sv|if (rd_go) rd_read <= 1'b0;|if (rd_read) rd_read <= 1'b0;|read command withdrawn under waitrequest"
  "rtl/cv3_example_accel.sv|if (irq_en) irq_flag <= 1'b1;|;|no interrupt"
  "rtl/cv3_example_accel.sv|(src[5:0] != '0)|1'b0|unaligned source accepted"
)
det=0
for i in "${!M[@]}"; do
  IFS='|' read -r f old new what <<< "${M[$i]}"
  d=$W/$i; rm -rf "$d"; mkdir -p "$d"; cp -r rtl tb run_tb.sh "$d/"
  python3 - "$d/$f" "$old" "$new" <<'PY' || { echo "[$i] NOT-APPLIED $what"; continue; }
import sys; p, o, n = sys.argv[1:]; s = open(p).read()
o = o.replace('\\&', '&').replace('\\|', '|'); n = n.replace('\\&', '&').replace('\\|', '|')
assert s.count(o) == 1, "does not occur once"
open(p, "w").write(s.replace(o, n))
PY
  if BUILD=$d/b "$d/run_tb.sh" 3 40 > "$d/out.txt" 2>&1; then echo "[$i] SURVIVED $what"; else echo "[$i] DETECTED $what"; det=$((det+1)); fi
done
echo "MUTATION cv3_example: $det of ${#M[@]} detected"
[ $det = ${#M[@]} ]
