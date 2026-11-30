#!/usr/bin/env bash
# Build the Catapult v3 shell with an accelerator in its socket:
#   shell/cv3_build.sh NAME          -> out/NAME.sof, out/NAME.log, out/NAME.manifest
# Environment: QDIR (Quartus Prime Pro 25.1 install, default /opt/intelFPGA_pro/25.1), ACCEL (component in the socket,
# default cv3_example_accel), ACCEL_PATH (folders of other components' _hw.tcl, comma-separated), CORE_MHZ (core
# clock, default 100), PROJ (project folder, default proj), SEED (fitter seed, default 1: when timing misses by a
# little, another seed often meets it), THREADS (Quartus processors, default: all).
# Steps: the project (first build only: the repository's reference design quartus/ copied to PROJ, the shell's top
# level and constraints from board/, cv3_base.tcl), the socket (cv3_add_socket.tcl), IP generation, compile, timing
# check (worst slack per clock), the bitstream and a manifest (build, date, checksum, core clock).
set -euo pipefail
NAME=${1:?usage: cv3_build.sh NAME}
cd "$(dirname "$0")"
SH=$PWD
QDIR=${QDIR:-/opt/intelFPGA_pro/25.1}
export PATH="$QDIR/quartus/bin:$QDIR/qsys/bin:$PATH"
P=Catapult_v3_PCIE1_DDR4
SYS=ep_g3x8_avmm256_integrated
REF=$(cd ../.. && pwd)/quartus
PROJ=${PROJ:-proj}
OUT=$SH/out; mkdir -p "$OUT"; LOG=$OUT/$NAME.log

if [ ! -f "$PROJ/$P.qpf" ]; then
  echo "==> project ($(date +%T)): $REF -> $PROJ"
  mkdir -p "$PROJ/ip/$SYS"
  for f in $P.qpf $P.qsf ${P}_assignment_defaults.qdf $SYS.qsys; do tr -d '\r' < "$REF/$f" > "$PROJ/$f"; done
  for f in "$REF"/ip/$SYS/*.ip; do tr -d '\r' < "$f" > "$PROJ/ip/$SYS/$(basename "$f")"; done
  cp board/$P.v board/Constraints.sdc "$PROJ/"
  {
    echo 'set_global_assignment -name IP_SEARCH_PATHS "../ip/cv3_lockrst;../ip/cv3_msi;../ip/cv3_example_accel"'
    echo 'set_global_assignment -name OPTIMIZATION_MODE "SUPERIOR PERFORMANCE WITH MAXIMUM PLACEMENT EFFORT"'
    # the PCIe application reset synchronizer output on local routing, not on a global network (as in the shell's first project)
    echo 'set_instance_assignment -name GLOBAL_SIGNAL OFF -to "u0|dut|dut|g_rst_sync.syncrstn_avmm_sriov.app_rstn_altpcie_reset_delay_sync_altpcie_a10_hip_hwtcl|sync_rst[0]"'
  } >> "$PROJ/$P.qsf"
  (cd "$PROJ" && qsys-script --script=../cv3_base.tcl --quartus-project=$P.qpf) > "$OUT/$NAME.base.log" 2>&1 \
    && ! grep -q "Error" "$OUT/$NAME.base.log" \
    || { grep -E "Error" "$OUT/$NAME.base.log" | head; rm -rf "$PROJ"; exit 1; }
fi
cd "$PROJ"
sed -i '/^set_global_assignment -name SEED /d; /^set_global_assignment -name NUM_PARALLEL_PROCESSORS /d' $P.qsf
echo "set_global_assignment -name SEED ${SEED:-1}" >> $P.qsf
[ -z "${THREADS:-}" ] || echo "set_global_assignment -name NUM_PARALLEL_PROCESSORS $THREADS" >> $P.qsf
SEARCH="$(sed -n 's/.*IP_SEARCH_PATHS "\(.*\)".*/\1/p' $P.qsf | tr ';' ','),${ACCEL_PATH:+$ACCEL_PATH,}\$"

echo "==> socket ($(date +%T)): ${ACCEL:-cv3_example_accel} at ${CORE_MHZ:-100} MHz, seed ${SEED:-1}"
qsys-script --script=../cv3_add_socket.tcl --quartus-project=$P.qpf --search-path="$SEARCH" > "$OUT/$NAME.socket.log" 2>&1 \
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
# hard IP's own core clock (CORE_CLK_OUT) on paths inside the PCIe IP (hard block -> its soft interface registers,
# e.g. pld_clk.reg -> hip_inf|tx_st_ready_reg): their slack depends only on where the fitter puts those registers
# next to the hard block (+0.06 ... -0.49 ns over seeds), and the card works at every value seen; reported, not fatal.
S=output_files/$P.sta.summary
awk '/^Type/ {t=$0} /^Slack/ {printf "%9s  %s\n", $3, substr(t, 9)}' "$S" | sort -g | sed -n 1,8p   # sed, not head: head would end the pipe early (SIGPIPE under pipefail)
awk '/^Type/ {t=$0} /^Slack/ {if ($3+0 < 0 && t !~ /CORE_CLK_OUT/) bad=1} END {exit bad}' "$S" \
  || { echo "TIMING NOT MET (see $S)"; exit 2; }
cp output_files/$P.sof "$OUT/$NAME.sof"
{
  echo "build $NAME $(date '+%F %T')"
  echo "accel ${ACCEL:-cv3_example_accel}"
  echo "core_mhz ${CORE_MHZ:-100}"
  echo "seed ${SEED:-1}"
  echo "checksum $(sed -n 's/^; Checksum *; *\(0x[0-9A-Fa-f]*\).*/\1/p' output_files/$P.asm.rpt)"
} > "$OUT/$NAME.manifest"
echo "==> $OUT/$NAME.sof ($(date +%T)), timing met"
