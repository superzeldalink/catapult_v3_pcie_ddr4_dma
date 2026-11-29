# Catapult v3 PCIe + DDR4 + DMA

FPGA infrastructure for the **Microsoft Catapult v3 SmartNIC** (Intel Arria 10 GX 1150, `10AXF40GAA`): PCIe Gen3 x8,
two 72-bit DDR4 channels, host DMA.

| Folder | What it is |
|---|---|
| `quartus/`, `linux/`, `windows/` | The original reference design: Intel's PCIe AVMM DMA example ported to the card (Quartus Prime 20.1), its Linux driver and Windows test tools |
| [`catapult-v3-infra/`](catapult-v3-infra/README.md) | **Catapult v3 infrastructure** (Quartus Prime Pro 25.1): the same PCIe + DDR4 shell with an **accelerator socket**, so your own design plugs in without touching the shell; an example accelerator, the PCIe DMA driver, a Python host library, build / program / deploy scripts and a bring-up guide |

Start with `catapult-v3-infra/` if you want to run your own logic on the card: replace the example accelerator by
your module (same interfaces), build, program, and talk to it from the host in Python.

## The card

The Catapult v3 is a SmartNIC built around a large Arria 10 FPGA. This repository uses the **PCIe variant** (a
standard full-height card with a x16 edge) and only the FPGA side of it: the on-board Mellanox NIC and the QSFP+ port
are not used.

| | |
|---|---|
| FPGA | Intel Arria 10 GX, `10AXF40GAA` (1 150 K logic elements) |
| Host link | the FPGA's first PCIe Gen3 x8 interface, on lanes 1–8 of the card edge (PCIe hard IP, Avalon-MM DMA) |
| Memory | 2 independent DDR4-2133 channels, 72-bit (64 data + 8 ECC), 2.25 GB each on the card (2 GiB each mapped here); 17.07 GB/s peak per channel |
| Clocks | on-board oscillators for the PCIe reference, both DDR4 controllers and the user logic |
| Programming | on-board USB JTAG (FTDI FT232H, USB type B); Quartus needs the `jtag-mpsse-blaster` driver to see it (see Credits) |
| Other | 9 LEDs driven by the FPGA; a fan header (keep the card cooled) |

## How the card connects to the host

```mermaid
flowchart LR
  subgraph BUILD["Build machine"]
    PGM["quartus_pgm"]
  end
  subgraph HOST["Host PC (Linux)"]
    JTAGD["jtagd<br/>(JTAG server)"]
    APP["host library<br/>(Python)"]
    DRV["a10dma.ko<br/>/dev/a10dma0"]
    MEM[("host memory")]
  end
  subgraph CARD["Catapult v3 card"]
    FT["FT232H<br/>USB JTAG"]
    subgraph FPGA["Arria 10 FPGA"]
      HIP["PCIe Gen3 x8<br/>hard IP + DMA"]
      ACC["accelerator socket<br/>(your design)"]
    end
    DA[("DDR4 A")]
    DB[("DDR4 B")]
  end
  PGM -->|"network"| JTAGD
  JTAGD -->|"USB cable"| FT
  FT -->|"configure"| FPGA
  APP --> DRV
  DRV <-->|"PCIe x16 slot<br/>BAR4 registers"| HIP
  MEM <-->|"DMA"| HIP
  HIP -->|"BAR4 + 0x80000"| ACC
  HIP <-->|"DMA"| DA
  HIP <-->|"DMA"| DB
  ACC <-->|"Avalon-MM"| DA
  ACC <-->|"Avalon-MM"| DB
```

- **PCIe:** the card sits in a x16 slot of the host PC and comes up as an Altera device (vendor `1172`, device `e003`
  in `lspci`). The driver maps **BAR4**: the accelerator's registers are at BAR4 + `0x80000`. Bulk data moves by
  **DMA** between host memory and either DDR4 channel; the accelerator reads and writes the same DDR4 over its own
  masters.
- **JTAG:** the card's USB port goes to the host PC. `jtagd` there serves the cable, so a bitstream can be programmed
  from the host itself or from a build machine on the network (`quartus_pgm`). The FPGA configuration is volatile:
  after a power cycle the card loads whatever its flash holds, and a new design is programmed again over JTAG.
- **Programming drops the PCIe link.** Unload the driver before programming and **reboot the host** afterwards: a PCIe
  rescan does not bring this endpoint back. `catapult-v3-infra/scripts/` does the whole sequence (unload, program,
  reboot, load, check).

## Credits

Board facts (pinout, clocks, DDR4, JTAG) from [tow3rs/catapult-v3-smartnic-re](https://github.com/tow3rs/catapult-v3-smartnic-re);
Quartus support for the on-board FT232H JTAG from [tow3rs/jtag-mpsse-blaster](https://github.com/tow3rs/jtag-mpsse-blaster).
