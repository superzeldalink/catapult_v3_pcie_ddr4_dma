# Example accelerator

`cv3_example_accel`: registers + a DDR4 copy engine (A/B → A/B, Avalon-MM bursts up to 64 beats, a read-back fence
at the end, checksum, cycle counter, interrupt). Registers: [`../docs/socket.md`](../docs/socket.md).

| File | |
|---|---|
| `rtl/cv3_example_accel.sv` | socket top: CSR, channel routing |
| `rtl/cv3_copy_engine.sv` | copy engine: credit-limited reads, whole-burst writes, fence |
| `tb/` | testbench with randomized Avalon-MM memories (posted writes) and Avalon-MM rule checks |

```
./run_tb.sh [seeds] [jobs]     # Verilator 5: TEST cv3_example PASS ...
./mutate.sh                    # 8 deliberate bugs, each must fail the test
```
