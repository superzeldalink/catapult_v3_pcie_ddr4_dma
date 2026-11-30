"""Card test of the example accelerator (cv3_example_accel, docs/socket.md):

    python3 test_example.py [--jobs 40] [--seed 1]

ID and SCRATCH, refused jobs, then random copies A->A, A->B, B->A, B->B (64 B ... 1 MiB): the source is
written by DMA with random data, the copy runs on the card, the destination is read back by DMA and compared byte for
byte, CHECKSUM against the host's sum. Every fourth copy runs with IRQ_EN and must raise exactly one MSI, every other
copy none (/proc/interrupts and CV3_WAIT_IRQ, counted around the copy alone: the driver's own DMA transfers raise MSIs too). Prints "TEST cv3_example_card PASS|FAIL ..." and the copy bandwidth.
"""
from __future__ import annotations

import argparse
import random
import struct
import sys
import time

from cv3 import Card, msi_count

ID, SCRATCH, CONTROL, STATUS, SRC, DST, LENGTH, CHECKSUM, CYCLES = range(0, 0x24, 4)
START, IRQ_EN, IRQ_CLR = 1, 2, 4


def copy(card: Card, sch: str, dch: str, src: int, dst: int, n: int, irq: bool, timeout: float = 5.0) -> int:
    card.write_reg(SRC, src)
    card.write_reg(DST, dst)
    card.write_reg(LENGTH, n)
    card.write_reg(CONTROL, START | (IRQ_EN if irq else 0) | ((sch == "B") << 4) | ((dch == "B") << 6))
    t = time.time()
    while True:
        st = card.read_reg(STATUS)
        if st & 2:
            return st
        if time.time() - t > timeout:
            raise TimeoutError(f"copy {sch}->{dch} {n} B: STATUS {st:#x}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--jobs", type=int, default=40)
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    rng = random.Random(a.seed)
    errors = []
    bytes_copied = cycles_total = 0
    msi_expected = msis = 0
    with Card() as card:
        if card.read_reg(ID) != 0xC3E0_0001:
            print(f"TEST cv3_example_card FAIL ID {card.read_reg(ID):#x} (not the example accelerator)")
            return 1
        card.write_reg(SCRATCH, 0x1234_5678)
        if card.read_reg(SCRATCH) != 0x1234_5678:
            errors.append("SCRATCH")
        for src, dst, n in [(0x40, 0x80, 0), (0x40, 0x80, 0x50), (0x44, 0x80, 0x40)]:
            if copy(card, "A", "A", src, dst, n, False) & 0x7 != 0x6:
                errors.append(f"refused job {src:#x} {dst:#x} {n:#x} not refused")
        for j in range(a.jobs):
            sch, dch = rng.choice("AB"), rng.choice("AB")
            n = 64 * (rng.randint(1, 16384) if j % 4 == 0 else rng.randint(1, 80))
            src = 64 * rng.randrange(0, (64 << 20) // 64)                  # sources in the first 64 MiB
            dst = (512 << 20) + 64 * rng.randrange(0, (64 << 20) // 64)    # destinations 512 MiB further
            irq = j % 4 == 3
            data = rng.randbytes(n)
            card.write_mem(sch, src, data)
            msi0, c0 = msi_count(), card.irq_count()
            st = copy(card, sch, dch, src, dst, n, irq)
            c1 = card.wait_irq(c0, 1000) if irq else card.irq_count()    # CV3_WAIT_IRQ sleeps until the MSI
            got_msi = msi_count() - msi0
            msis += got_msi
            if got_msi != int(irq) or c1 - c0 != int(irq):
                errors.append(f"job {j}: {got_msi} MSIs ({c1 - c0} by CV3_WAIT_IRQ), expected {int(irq)}")
            if st & 0x7 != 0x2:
                errors.append(f"job {j}: STATUS {st:#x}")
            want = sum(struct.unpack(f"<{n // 4}I", data)) & 0xFFFFFFFF
            got = card.read_reg(CHECKSUM)
            if got != want:
                errors.append(f"job {j}: CHECKSUM {got:#x}, expected {want:#x}")
            back = card.read_mem(dch, dst, n)
            if back != data:
                bad = next(i for i in range(n) if back[i] != data[i])
                errors.append(f"job {j} {sch}->{dch} {n} B: destination differs from byte {bad}")
            if irq:
                msi_expected += 1
                card.write_reg(CONTROL, IRQ_CLR)
            bytes_copied += n
            cycles_total += card.read_reg(CYCLES)
    for e in errors[:10]:
        print("ERROR", e)
    gbs = bytes_copied / (cycles_total / 100e6) / 1e9 if cycles_total else 0.0
    print(f"TEST cv3_example_card {'PASS' if not errors else 'FAIL'} jobs={a.jobs} bytes={bytes_copied} "
          f"msi={msis}/{msi_expected} copy={gbs:.2f} GB/s at 100 MHz errors={len(errors)}")
    return 0 if not errors else 1


if __name__ == "__main__":
    sys.exit(main())
