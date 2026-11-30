#!/usr/bin/env bash
# After programming and a reboot: build and load the driver, then check the accelerator answers.
#   sudo scripts/cv3_load.sh        -> /dev/cv3dma0 (mode 0666), the accelerator's ID register
set -euo pipefail
cd "$(dirname "$0")/.."
lspci -d 1172:e003 | grep -q . || { echo "no Catapult v3 shell on PCIe (1172:e003): programmed and rebooted?" >&2; exit 1; }
make -s -C driver
if lsmod | grep -q "^cv3dma "; then rmmod cv3dma; fi
insmod driver/cv3dma.ko
for i in 1 2 3 4 5; do [ -e /dev/cv3dma0 ] && break; sleep 1; done
ls -l /dev/cv3dma0
python3 -c "import sys; sys.path.insert(0, 'host'); from cv3 import Card; print('accelerator ID %#010x' % Card().read_reg(0))"
