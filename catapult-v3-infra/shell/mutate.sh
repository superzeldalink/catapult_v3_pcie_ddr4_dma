#!/usr/bin/env bash
# Mutation check of the shell testbenches: each deliberate RTL bug below must make some seed fail.  shell/mutate.sh
set -uo pipefail
cd "$(dirname "$0")"
W=${BUILD:-build}/mut
M=(
  "ip/cv3_msi/cv3_msi.sv|if (irq \&\& !irq_q) pending <= 1'b1;|if (irq) pending <= 1'b1;|level, not edge"
  "ip/cv3_msi/cv3_msi.sv|assign can_send       = msi_intfc[80] \&\& msi_intfc[81];|assign can_send       = msi_intfc[80];|bus-master enable ignored"
  "ip/cv3_msi/cv3_msi.sv|if (!txs_waitrequest) txs_write <= 1'b0;|txs_write <= 1'b0;|write dropped under waitrequest"
  "ip/cv3_msi/cv3_msi.sv|txs_writedata <= {16'h0000, msi_intfc[79:64]};|txs_writedata <= {16'h0000, msi_intfc[78:63]};|wrong data bits"
  "ip/cv3_msi/cv3_msi.sv|pending       <= irq \&\& !irq_q;|pending       <= 1'b0;|edge in the send cycle lost"
)
det=0
for i in "${!M[@]}"; do
  IFS='|' read -r f old new what <<< "${M[$i]}"
  d=$W/$i; rm -rf "$d"; mkdir -p "$d"; cp -r ip tb run_tb.sh "$d/"
  python3 - "$d/$f" "$old" "$new" <<'PY' || { echo "[$i] NOT-APPLIED $what"; continue; }
import sys; p, o, n = sys.argv[1:]; s = open(p).read()
o = o.replace('\\&', '&').replace('\\|', '|'); n = n.replace('\\&', '&').replace('\\|', '|')
assert s.count(o) == 1, "does not occur once"
open(p, "w").write(s.replace(o, n))
PY
  if BUILD=$d/b "$d/run_tb.sh" 3 > "$d/out.txt" 2>&1; then echo "[$i] SURVIVED $what"; else echo "[$i] DETECTED $what"; det=$((det+1)); fi
done
echo "MUTATION cv3_shell: $det of ${#M[@]} detected"
[ $det = ${#M[@]} ]
