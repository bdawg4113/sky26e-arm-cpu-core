# Tests

Everything runs on Icarus Verilog with cocotb. With OSS CAD Suite: `source /opt/oss-cad-suite/environment`.

| Command | What it runs |
| --- | --- |
| `make` | The chip (`tb.v`), through its pins, connected to the off-chip system in `host/`. A boot and pin test, every supported program in `programs/`, some again with random delays on the bus, and a check that each kind of fault halts the CPU. This is what CI runs first. |
| `make unit` | `unit/`: the ALU and decoder against reference models (every 16-bit encoding). |
| `make all-tests` | Both. |
| `make GATES=yes` | The gate-level netlist, on a smaller set of programs. Copy the netlist to `gate_level_netlist.v` first and set `PDK_ROOT`. |
| `make lint` | Verilator lint of the chip. |

Programs that need features the CPU doesn't have yet (exceptions, interrupts, SVC, MRS/MSR, SysTick) or that
bound cycle counts too tightly for it are listed in `UNSUPPORTED` and `TOO_SLOW` in `test.py` and skipped.

Run a subset with `make PROGRAMS=level7` (any part of a program's path). Add `WAVES=1` to write `tb.fst`.

## Files

- `test.py`, `programs.py`: the chip tests, and the program runner and checker. The checker is a port of the
  course's `program_tb.sv` and `just check-program`.
- `programs/<group>/NN_<name>/`: each program's `.imem` and expected results (`.pcs`, `.after.dmem`,
  `.results.dmem`, `.bus`, `.irqs`).
- `host/`: `link_host.sv` (the host end of the pin bus), `host_system.sv`, and the course's memory, bus,
  APB bridge, LED and cycle counter.
- `sv/` and `unit/`'s control, SysTick and exception tests: benches for blocks of the earlier pipeline that the
  chip doesn't use now. CI doesn't run them; `sv/run.sh` and `make -C unit DUT=systick` still do.

## Waveforms

```sh
gtkwave tb.fst tb.gtkw
```
