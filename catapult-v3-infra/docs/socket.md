# Accelerator socket

The shell has one socket, instance `accel_0`. Any Platform Designer component with these interfaces fits.

| Interface | Type | Width | Notes |
|---|---|---|---|
| `clock` | clock sink | | core clock from the shell's PLL (`iopll_1`), 100 MHz by default (`CORE_MHZ`) |
| `reset_n` | reset sink, active low | | synchronous to `clock` (`accel_rst`); released after PCIe is up, both DDR4 controllers calibrate and the PLL locks |
| `csr` | Avalon-MM slave | 32-bit data, 10-bit word address (4 KiB) | at BAR4 + `0x80000`; fixed read latency 1 (`readdatavalid`), no wait states needed |
| `m_ddr_a*`, `m_ddr_b*` | Avalon-MM masters, any number per channel | 512-bit data, 32-bit byte address, `burstcount` 7 bits | every master whose name starts with `m_ddr_a` goes to DDR4 channel A, `m_ddr_b` to B (several on one channel are arbitrated); from address 0 (2 GiB of memory each); 64-byte aligned addresses, bursts of 1 … 64 beats; in `clock` (the shell crosses to the DDR4 clocks). Writes have no response: to know that writes have landed, read back through the same master (reads after writes on one master return after them) |
| `irq` | interrupt sender, active high | 1 | a rising edge becomes one PCIe MSI (`accel_msi`); edges while an MSI is pending or MSI is disabled merge into one, so the host reads the accelerator's status after an MSI; `CV3_WAIT_IRQ` (driver) sleeps until the next MSI |

The host reaches the same DDR4 by DMA (`host/`): channel A at host DMA address `0x2_0000_0000`, channel B at
`0x4_0000_0000`.

```mermaid
flowchart LR
  subgraph PCIE["PCIe clock (250 MHz)"]
    HIP["PCIe hard IP + DMA"]
    MSI["accel_msi"]
  end
  subgraph CORE["core clock (iopll_1)"]
    ACC["accel_0"]
    RST["accel_rst"]
  end
  subgraph MEM["DDR4 user clocks"]
    PA["accel_a_pipe"] --> EA[("EMIF A")]
    PB["accel_b_pipe"] --> EB[("EMIF B")]
  end
  HIP -- "BAR4 + 0x80000<br/>csr_ccb" --> ACC
  ACC -- "m_ddr_a*<br/>accel_a_ccb" --> PA
  ACC -- "m_ddr_b*<br/>accel_b_ccb" --> PB
  ACC -- irq --> MSI -- "MSI write (txs)" --> HIP
  RST -. reset_n .-> ACC
```

Building another accelerator into the socket: give it these interfaces in a Platform Designer component (copy
`shell/ip/cv3_example_accel/cv3_example_accel_hw.tcl`) and run
`ACCEL=<component> ACCEL_PATH=<its directory> shell/cv3_build.sh <name>`.

## Example accelerator registers (`cv3_example_accel`)

Byte offsets in the `csr` window.

| Offset | Name | Access | Content |
|---|---|---|---|
| `0x00` | `ID` | R | `0xC3E0_0001` |
| `0x04` | `SCRATCH` | RW | free for host tests |
| `0x08` | `CONTROL` | W | bit 0 `START` (copy), bit 1 `IRQ_EN`, bit 2 `IRQ_CLR`; bits 5:4 `SRC_CH`, 7:6 `DST_CH` (0 = A, 1 = B) |
| `0x0C` | `STATUS` | R | bit 0 `BUSY`, bit 1 `DONE`, bit 2 `ERROR` (a refused job: bad length or address), bit 3 `IRQ` |
| `0x10` | `SRC` | RW | source byte address, 64-byte aligned |
| `0x14` | `DST` | RW | destination byte address, 64-byte aligned |
| `0x18` | `LENGTH` | RW | bytes, a multiple of 64, at least 64 |
| `0x1C` | `CHECKSUM` | R | sum (mod 2³²) of every 32-bit word copied |
| `0x20` | `CYCLES` | R | clock cycles of the last copy |

A copy: write `SRC`, `DST`, `LENGTH`, then `CONTROL` with `START`; wait until `STATUS.DONE` (or the interrupt).
The copy uses `m_ddr_X_rd` of the source channel and `m_ddr_X_wr` of the destination channel; `DONE` comes after a
read-back of the last beat written through `m_ddr_X_wr`, so every write has landed when the host sees it.
