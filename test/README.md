# Tests

Everything runs on Icarus Verilog with cocotb. With OSS CAD Suite: `source /opt/oss-cad-suite/environment`.

| Command | What it runs |
| --- | --- |
| `make` | The chip (`tb.v`), through its pins, connected to the off-chip system in `host/`. A boot and pin test, every program in `programs/` except four that assume a fast bus, and the exception, interrupt and timer programs again with random delays on the bus. This is what CI runs first. |
| `make direct` | Every program on the CPU wired straight to memory (`tb_direct.v`), as in the course project. Also prints each interrupt's latency. |
| `make unit` | `unit/`: the ALU and decoder against reference models (every 16-bit encoding), control, SysTick and the exception controller. |
| `make sv` | `sv/`: the course's SystemVerilog benches (bus manager, LSU, multi-transfer writeback, exception memory port, cycle counter). |
| `make all-tests` | All four. |
| `make GATES=yes` | The gate-level netlist, on a smaller set of programs. Copy the netlist to `gate_level_netlist.v` first. |
| `make lint` | Verilator lint of the chip. |

Run a subset with `make PROGRAMS=level8` (any part of a program's path). Add `WAVES=1` to write `tb.fst`.

## Files

- `test.py`, `programs.py`: the chip tests, and the program runner and checker. The checker is a port of the
  course's `program_tb.sv` and `just check-program`.
- `programs/<group>/NN_<name>/`: each program's `.imem` and expected results (`.pcs`, `.after.dmem`,
  `.results.dmem`, `.bus`, `.irqs`).
- `host/`: `link_host.sv` (the host end of the pin bus), `host_system.sv`, and the course's memory, bus,
  APB bridge, LED and cycle counter.
- `sv/support/top_level.sv`: the course's whole system, used by `sv/manager_tb.sv`.

## Waveforms

```sh
gtkwave tb.fst tb.gtkw
```
