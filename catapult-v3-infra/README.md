# catapult-v3-infra

Shell + accelerator socket for the Catapult v3: drop in your design, build, program, run. Prefix `cv3_`. **Work in progress.**

| Folder | |
|---|---|
| `shell/` | Quartus Pro 25.1 project |
| `example/` | example accelerator |
| `driver/` | `a10dma.ko` |
| `host/` | Python library |
| `scripts/` | build, program, deploy |

| Socket | |
|---|---|
| `csr` | Avalon-MM slave at BAR4 + `0x80000` |
| `m_ddr_a*`, `m_ddr_b*` | Avalon-MM masters, 512-bit |
| `clock`, `reset_n`, `irq` | 100 MHz, reset, MSI |

```
scripts/build.sh && scripts/deploy.sh out/cv3.sof && python3 -m host.selftest
```
