#!/usr/bin/env bash
# Verilator testbenches of the shell's own blocks:  shell/run_tb.sh [seeds (default 3)]
set -euo pipefail
cd "$(dirname "$0")"
B=${BUILD:-build}
mkdir -p "$B"
verilator --binary --timing --timescale 1ns/1ps -j 0 -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL \
  --top-module tb_cv3_msi -Mdir "$B/msi" -o tb ip/cv3_msi/cv3_msi.sv tb/tb_cv3_msi.sv > "$B/msi.log" 2>&1 \
  || { tail -30 "$B/msi.log"; exit 1; }
grep -E "%Warning" "$B/msi.log" | grep "ip/" && { echo "Verilator warnings in ip/"; exit 1; }
rc=0
for s in $(seq 1 "${1:-3}"); do
  "$B/msi/tb" +seed=$s | grep "^TEST" | tee -a "$B/results.txt" | grep -q " PASS " || rc=1
done
exit $rc
