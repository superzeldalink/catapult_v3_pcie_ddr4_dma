# catapult-v3-infra

Shell + accelerator socket for the Catapult v3: drop in your design, build, program, run. Prefix `cv3_`.

| Folder | |
|---|---|
| `shell/` | build of the shell (Quartus Prime Pro 25.1) from the repository's reference design `quartus/`: `cv3_base.tcl` (shell), `cv3_add_socket.tcl` (socket), `cv3_build.sh` |
| `example/` | example accelerator (copy engine on both DDR4 channels) and its testbench |
| `driver/` | `cv3dma.ko`: BAR4 registers, DMA to the DDR4 channels, MSI |
| `host/` | Python library `cv3.py`, card test `test_example.py` |
| `scripts/` | program the card, load the driver |
| `docs/` | the socket: [`socket.md`](docs/socket.md) |

| Socket | |
|---|---|
| `csr` | Avalon-MM slave at BAR4 + `0x80000` |
| `m_ddr_a*`, `m_ddr_b*` | Avalon-MM masters, 512-bit |
| `clock`, `reset_n`, `irq` | 100 MHz, reset, MSI |

```
shell/cv3_build.sh my_build                         # -> shell/out/my_build.sof (about 1 h); TIMING NOT MET by a
                                                    #    little: SEED=2 shell/cv3_build.sh my_build (or 3, ...)
sudo scripts/cv3_program.sh shell/out/my_build.sof   # then reboot the host
sudo scripts/cv3_load.sh                             # /dev/cv3dma0, accelerator ID
python3 host/test_example.py                         # the example: random copies on both channels, MSI
```
