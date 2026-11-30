#!/usr/bin/env bash
# Program the card's FPGA over JTAG:  sudo scripts/cv3_program.sh file.sof
# Unloads cv3dma first (programming drops the PCIe link); reboot the host afterwards (a PCIe rescan does not bring
# the endpoint back), then scripts/cv3_load.sh. Environment: QDIR (Quartus Prime Pro 25.1 or the standalone
# Programmer, default /opt/intelFPGA_pro/25.1), CABLE (quartus_pgm cable name, e.g. from `jtagconfig`; default: the
# first cable).
set -euo pipefail
SOF=$(readlink -f "${1:?usage: cv3_program.sh file.sof}")
QDIR=${QDIR:-/opt/intelFPGA_pro/25.1}
export PATH="$QDIR/quartus/bin:$QDIR/qprogrammer/quartus/bin:$PATH"
if lsmod | grep -q "^cv3dma "; then rmmod cv3dma; fi
CDF=$(mktemp --suffix=.cdf)
trap 'rm -f "$CDF"' EXIT
cat > "$CDF" <<CDFEOF
JedecChain;
	FileRevision(JESD32A);
	DefaultMfr(6E);
	P ActionCode(Cfg)
		Device PartName(10AXF40AA) Path("$(dirname "$SOF")/") File("$(basename "$SOF")") MfrSpec(OpMask(1));
ChainEnd;
AlteraBegin;
	ChainType(JTAG);
AlteraEnd;
CDFEOF
quartus_pgm ${CABLE:+-c "$CABLE"} "$CDF"
echo "programmed $(basename "$SOF"): reboot the host now, then scripts/cv3_load.sh"
