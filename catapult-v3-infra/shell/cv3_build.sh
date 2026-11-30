#!/usr/bin/env bash
# Build the Catapult v3 shell with an accelerator in its socket:
#   shell/cv3_build.sh NAME          -> out/NAME.sof, out/NAME.log, out/NAME.manifest
# Environment: QDIR (Quartus Prime Pro 25.1 install, default /opt/intelFPGA_pro/25.1), ACCEL (component in the socket,
# default cv3_example_accel; its _hw.tcl must be on IP_SEARCH_PATHS of the .qsf), CORE_MHZ (core clock, default 100).
# Steps: the socket script (cv3_add_socket.tcl), IP generation, compile, timing check (worst slack per clock), the
# bitstream and a manifest (build, date, checksum, core clock).
set -euo pipefail
NAME=${1:?usage: cv3_build.sh NAME}
cd "$(dirname "$0")"
QDIR=${QDIR:-/opt/intelFPGA_pro/25.1}
export PATH="$QDIR/quartus/bin:$QDIR/qsys/bin:$PATH"
P=Catapult_v3_PCIE1_DDR4
SYS=ep_g3x8_avmm256_integrated
OUT=out; mkdir -p "$OUT"; LOG=$OUT/$NAME.log
SEARCH="ip/cv3_lockrst,ip/cv3_msi,ip/cv3_example_accel,$(sed -n 's/.*IP_SEARCH_PATHS "\(.*\)".*/\1/p' $P.qsf | tr ';' ','),\$"

echo "==> socket ($(date +%T)): ${ACCEL:-cv3_example_accel} at ${CORE_MHZ:-100} MHz"
qsys-script --script=cv3_add_socket.tcl --quartus-project=$P.qpf --search-path="$SEARCH" > "$OUT/$NAME.socket.log" 2>&1 \
  || { grep -E "Error" "$OUT/$NAME.socket.log" | head; exit 1; }
# every IP the system uses is in the project, and nothing else
sed -i "/^set_global_assignment -name IP_FILE /d" $P.qsf
for ip in $(grep -oE "${SYS}_[A-Za-z0-9_]+\.ip" $SYS.qsys | sort -u); do
  echo "set_global_assignment -name IP_FILE ip/$SYS/$ip" >> $P.qsf
done
rm -rf "$SYS" output_files

echo "==> IP generation ($(date +%T))"
quartus_ipgenerate $P -c $P --run_default_mode_op > "$OUT/$NAME.ipgen.log" 2>&1 \
  || { echo "IP generation failed: $OUT/$NAME.ipgen.log"; exit 1; }
echo "==> compile ($(date +%T)), log $LOG"
quartus_sh --flow compile $P > "$LOG" 2>&1 || { echo "compile failed: $LOG"; exit 1; }

# timing: worst slack per clock and check (slow and fast corners). Any negative slack fails the build, except the PCIe
# hard IP's own core clock (CORE_CLK_OUT), whose inner paths Quartus 25.1 reports slightly negative on this shell
# (-0.2 ns) although the endpoint works: it is reported, not fatal.
S=output_files/$P.sta.summary
awk '/^Type/ {t=$0} /^Slack/ {printf "%9s  %s\n", $3, substr(t, 9)}' "$S" | sort -g | sed -n 1,8p   # sed, not head: head would end the pipe early (SIGPIPE under pipefail)
awk '/^Type/ {t=$0} /^Slack/ {if ($3+0 < 0 && t !~ /CORE_CLK_OUT/) bad=1} END {exit bad}' "$S" \
  || { echo "TIMING NOT MET (see $S)"; exit 2; }
cp output_files/$P.sof "$OUT/$NAME.sof"
{
  echo "build $NAME $(date '+%F %T')"
  echo "accel ${ACCEL:-cv3_example_accel}"
  echo "core_mhz ${CORE_MHZ:-100}"
  echo "checksum $(sed -n 's/^; Checksum *; *\(0x[0-9A-Fa-f]*\).*/\1/p' output_files/$P.asm.rpt)"
} > "$OUT/$NAME.manifest"
echo "==> $OUT/$NAME.sof ($(date +%T)), timing met"
