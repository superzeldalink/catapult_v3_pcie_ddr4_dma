#!/usr/bin/env bash
# Verilator testbench of the example accelerator:  example/run_tb.sh [seeds (default 3)] [jobs (default 40)]
set -euo pipefail
cd "$(dirname "$0")"
B=${BUILD:-build}
mkdir -p "$B"
verilator --binary --timing --timescale 1ns/1ps -j 0 -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY \
  --top-module tb_cv3_example -Mdir "$B/obj" -o tb \
  rtl/cv3_copy_engine.sv rtl/cv3_example_accel.sv tb/cv3_avmm_mem.sv tb/tb_cv3_example.sv > "$B/build.log" 2>&1 \
  || { tail -30 "$B/build.log"; exit 1; }
grep -E "%Warning" "$B/build.log" | grep "rtl/" && { echo "Verilator warnings in rtl/"; exit 1; }
rc=0
for s in $(seq 1 "${1:-3}"); do
  "$B/obj/tb" +seed=$s +jobs=${2:-40} | grep "^TEST" | tee -a "$B/results.txt" | grep -q " PASS " || rc=1
done
exit $rc
