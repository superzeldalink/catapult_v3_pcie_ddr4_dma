"""cv3: host access to a Catapult v3 card running the catapult-v3-infra shell (docs/socket.md).

    from cv3 import Card
    card = Card()                          # /dev/cv3dma0 (driver/cv3dma.c)
    card.write_reg(0x04, 0x1234)           # accelerator register (byte offset in its csr window)
    card.write_mem("A", 0x1000, data)      # DMA into DDR4 channel A at byte address 0x1000
    data = card.read_mem("B", 0, 4096)     # DMA out of channel B

Registers: ioctls on the driver's BAR4 window ({u32 offset, u32 value}); the accelerator's csr window starts at
BAR4 + 0x80000. Memory: pwrite / pread at the channel's host DMA address (A 0x2_0000_0000, B 0x4_0000_0000); both
must be 64-byte aligned, lengths multiples of 64.
"""
from __future__ import annotations

import fcntl
import os
import struct

DEV = "/dev/cv3dma0"
IOC_WRITE_REG = 0x40086102      # _IOW('a', 2, struct {u32 offset; u32 value})
IOC_READ_REG = 0xC0086101       # _IOWR('a', 1, ...)
IOC_WAIT_IRQ = 0xC0086103       # _IOWR('a', 3, struct {u32 count; u32 timeout_ms})
CSR_BASE = 0x80000
CHANNEL = {"A": 0x2_0000_0000, "B": 0x4_0000_0000}
CHANNEL_BYTES = 2 << 30


class Card:
    def __init__(self, dev: str = DEV, csr_base: int = CSR_BASE):
        self.fd = os.open(dev, os.O_RDWR)
        self.csr_base = csr_base

    def write_reg(self, off: int, value: int) -> None:
        fcntl.ioctl(self.fd, IOC_WRITE_REG, struct.pack("II", self.csr_base + off, value & 0xFFFFFFFF))

    def read_reg(self, off: int) -> int:
        out = fcntl.ioctl(self.fd, IOC_READ_REG, struct.pack("II", self.csr_base + off, 0))
        return struct.unpack("II", out)[1]

    def _addr(self, channel: str, addr: int, n: int) -> int:
        if addr % 64 or n % 64 or addr < 0 or addr + n > CHANNEL_BYTES:
            raise ValueError(f"channel {channel}: {n} bytes at {addr:#x} (64-byte aligned, inside 2 GiB)")
        return CHANNEL[channel] + addr

    def write_mem(self, channel: str, addr: int, data: bytes) -> None:
        a = self._addr(channel, addr, len(data))
        done = 0
        while done < len(data):
            done += os.pwrite(self.fd, data[done:], a + done)

    def read_mem(self, channel: str, addr: int, n: int) -> bytes:
        a = self._addr(channel, addr, n)
        out = bytearray()
        while len(out) < n:
            chunk = os.pread(self.fd, n - len(out), a + len(out))
            if not chunk:
                raise IOError(f"short DMA read at {a + len(out):#x}")
            out += chunk
        return bytes(out)

    def wait_irq(self, count: int, timeout_ms: int = 1000) -> int:
        """Sleep until the driver's MSI count differs from `count` (or the timeout); returns the count. Every MSI
        (the accelerator's and the DMA completions) counts, so read the accelerator's status after it returns."""
        out = fcntl.ioctl(self.fd, IOC_WAIT_IRQ, struct.pack("II", count & 0xFFFFFFFF, timeout_ms))
        return struct.unpack("II", out)[0]

    def irq_count(self) -> int:
        """The driver's MSI count now (a wait with no timeout)."""
        return self.wait_irq(0xFFFFFFFF, 0)

    def close(self) -> None:
        os.close(self.fd)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


def msi_count(name: str = "cv3dma") -> int:
    """Interrupts the driver has taken so far (/proc/interrupts, all CPUs)."""
    total = 0
    with open("/proc/interrupts") as f:
        for line in f:
            if name in line:
                total += sum(int(x) for x in line.split()[1:] if x.isdigit())
    return total
