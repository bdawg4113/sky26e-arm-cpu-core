# SPDX-License-Identifier: Apache-2.0
"""Runs a test program on the chip (in tb.v) and checks what it did.

A Python port of the week 8 program_tb.sv and its checker. A program is a
directory programs/<group>/NN_<name>/ holding <name>.imem and the expected
files, any of:

    <name>.pcs            PC of each instruction that reaches execute, in order
    <name>.after.dmem     every byte of SRAM written, exactly
    <name>.results.dmem   some of SRAM's bytes
    <name>.bus            the stores and peripheral loads on the bus, in order
    <name>.irqs           when to raise IRQ0 and IRQ2
    <name>.before.dmem    what SRAM holds at the start

The .pcs and .irqs files need the PC inside the chip, so they work only in
RTL simulation.
"""

import os
import re
from pathlib import Path

from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge
from cocotb.types import LogicArray

ROOT = Path(__file__).parent / "programs"
CODE_SIZE = 1024
SRAM_SIZE = 1024
GATES = os.environ.get("GATES") == "yes"

NO_PC = 0xFFFFFFFF


def discover():
    """Every program, as its path under programs/ (e.g. level0/00_justHalt)."""
    return sorted(str(p.parent.relative_to(ROOT)) for p in ROOT.rglob("*.imem"))


def base_path(program):
    name = re.sub(r"^\d+_", "", Path(program).name)
    return ROOT / program / name


def strip_comments(path):
    for line in path.read_text().splitlines():
        line = line.split("//")[0].strip()
        if line:
            yield line


def read_bytes(path):
    """A $readmemh byte file, as {address: byte}."""
    mem, addr = {}, 0
    for line in strip_comments(path):
        for token in line.split():
            if token.startswith("@"):
                addr = int(token[1:], 16)
            else:
                mem[addr] = int(token, 16)
                addr += 1
    return mem


# ---------------------------------------------------------------- memory
async def load_memory(dut, code, sram, fill_code):
    memory = dut.system.memory
    for array, data, size, fill in ((memory.code_array, code, CODE_SIZE, fill_code),
                                    (memory.sram_array, sram, SRAM_SIZE, None)):
        for i in range(size // 4):
            bits = ""
            for b in (3, 2, 1, 0):
                byte = data.get(4 * i + b, fill)
                bits += "XXXXXXXX" if byte is None else f"{byte:08b}"
            array[i].value = LogicArray(bits)


def dump_sram(dut):
    """Every byte of SRAM that isn't X, as {offset: byte}."""
    out = {}
    for i in range(SRAM_SIZE // 4):
        bits = str(dut.system.memory.sram_array[i].value)
        for b in range(4):
            byte = bits[24 - 8 * b:32 - 8 * b]
            if set(byte) <= {"0", "1"}:
                out[4 * i + b] = int(byte, 2)
    return out


async def reset(dut, host_delay=0):
    """Resets the chip and the host. Returns with both just released."""
    dut.ena.value = 1
    dut.irq0.value = 0
    dut.irq2.value = 0
    dut.host_delay.value = host_delay
    dut.rst_n.value = 0
    dut.host_reset_n.value = 0
    await ClockCycles(dut.clk, 5)
    await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    dut.host_reset_n.value = 1


def bit(signal, n):
    return str(signal.value[n]) == "1"


def to_int(signal):
    value = signal.value
    return int(value) if value.is_resolvable else None


# ---------------------------------------------------------------- monitors
class BusMonitor:
    """The off-chip AHB bus, one line per finished load or store."""

    def __init__(self, dut):
        self.s = dut.system
        self.phase = None          # the transfer in its data phase
        self.lines = []

    def sample(self):
        s = self.s
        if str(s.hready.value) != "1":
            return
        if self.phase:
            addr, write, size = self.phase
            kind = "device" if addr >= 0x40000000 else "normal"
            if write:
                data = str(s.hwdata.value)
                lo = 8 * (addr & 3) if size < 4 else 0
                part = data[32 - lo - 8 * size:32 - lo]
                text = f"{int(part, 2):0{2 * size}x}" if set(part) <= {"0", "1"} else "x" * 2 * size
                self.lines.append(f"write addr={addr:08x} ({kind}) size={size} data={text}")
            else:
                self.lines.append(f"read  addr={addr:08x} ({kind}) size={size}")
            self.phase = None
        if to_int(s.htrans) is not None and to_int(s.htrans) & 2:
            if to_int(s.hprot) & 1:                    # a load or store, not a fetch
                self.phase = (to_int(s.haddr), to_int(s.hwrite), 1 << to_int(s.hsize))


class Irqs:
    """The .irqs events (see program_tb.sv)."""

    def __init__(self, path):
        self.events = []
        if not path.exists():
            return
        for line in strip_comments(path):
            m = re.match(r"irq([02]) at pc (\S+)", line)
            assert m, f"{path}: bad line: {line}"

            def word(key, default, base=10):
                found = re.search(rf"\b{key} (\S+)", line)
                return int(found.group(1), base) if found else default

            until = re.search(r"until pc (\S+)", line)
            self.events.append(dict(
                irq=int(m.group(1)), pc=int(m.group(2), 16), nth=word("nth", 1),
                delay=word("delay", 0), until=int(until.group(1), 16) if until else None,
                length=0 if until else word("for", 1), seen=0, start=None, on=False))
        self.last_pc = NO_PC

    def next_lines(self, now, pc):
        """The irq0 and irq2 values for the next cycle."""
        out = {0: 0, 2: 0}
        if not self.events:
            return out
        for e in self.events:
            if pc == e["pc"] and pc != self.last_pc:
                e["seen"] += 1
                if e["seen"] == e["nth"]:
                    e["start"], e["on"] = now + 1 + e["delay"], True
            if e["until"] is not None and e["on"] and e["start"] <= now and pc == e["until"]:
                e["on"] = False
            if e["start"] is not None and now + 1 >= e["start"]:
                if e["until"] is not None:
                    up = e["on"]
                else:
                    up = now + 1 < e["start"] + e["length"]
                if up:
                    out[e["irq"]] = 1
        self.last_pc = pc
        return out


class Result:
    def __init__(self):
        self.halted = False
        self.cycles = 0
        self.pcs = []          # (pc, cycle)
        self.latency = []      # (irq number, cycles)
        self.bus = []
        self.sram = {}


async def run_program(dut, program, max_cycles=400000, host_delay=0, delay_fn=None):
    base = base_path(program)
    file = lambda ext: Path(f"{base}.{ext}")
    code = read_bytes(file("imem"))
    assert max(code) < CODE_SIZE, f"{program}: code doesn't fit in {CODE_SIZE} bytes"
    sram = read_bytes(file("before.dmem")) if file("before.dmem").exists() else {}

    dut.rst_n.value = 0
    dut.host_reset_n.value = 0
    await ClockCycles(dut.clk, 2)
    await load_memory(dut, code, sram, fill_code=0 if GATES else None)
    await reset(dut, host_delay)

    irqs = Irqs(file("irqs"))
    handlers = [sum(code.get(4 * (16 + k) + b, 0) << (8 * b) for b in range(4)) & ~1
                for k in range(3)]
    rose, was = [None] * 3, [0] * 3
    bus = BusMonitor(dut)
    result = Result()
    pc_signal = None if GATES else dut.user_project.pc

    for cycle in range(max_cycles):
        await FallingEdge(dut.clk)      # the middle of the cycle: everything is settled
        bus.sample()
        pc = None
        if pc_signal is not None:
            pc = to_int(pc_signal)
            if pc is not None and pc != NO_PC and (result.pcs or pc != 0):
                if not result.pcs or result.pcs[-1][0] != pc:
                    result.pcs.append((pc, cycle))
            lines = [str(dut.irq0.value) == "1", str(dut.counter_irq.value) == "1",
                     str(dut.irq2.value) == "1"]
            for k in range(3):
                if lines[k] and not was[k] and rose[k] is None:
                    rose[k] = cycle
                if rose[k] is not None and pc == handlers[k]:
                    result.latency.append((k, cycle - rose[k]))
                    rose[k] = None
                was[k] = lines[k]
        if bit(dut.uio_out, 6):
            result.halted = True
            result.cycles = cycle + 1
            break
        nxt = irqs.next_lines(cycle, pc)
        await RisingEdge(dut.clk)
        if irqs.events:
            dut.irq0.value = nxt[0]
            dut.irq2.value = nxt[2]
        if delay_fn:
            dut.host_delay.value = delay_fn()

    result.bus = bus.lines
    result.sram = dump_sram(dut)
    return result


# ---------------------------------------------------------------- checks
def check(program, result):
    """Raises AssertionError listing everything that doesn't match."""
    base = base_path(program)
    file = lambda ext: Path(f"{base}.{ext}")
    problems, checked = [], 0
    assert result.halted, f"{program}: the chip never raised halt"

    if file("pcs").exists() and not GATES:
        checked += 1
        want = [(int(l.split()[0][3:], 16), "optional" in l) for l in strip_comments(file("pcs"))]
        got = [p for p, _ in result.pcs]
        j = 0
        for pc, optional in want:
            if j < len(got) and got[j] == pc:
                j += 1
            elif not optional:
                seen = f"{got[j]:08x} at cycle {result.pcs[j][1]}" if j < len(got) else "nothing"
                problems.append(f".pcs: instruction {j + 1}: expected {pc:08x}, got {seen}")
                break
        else:
            if j < len(got):
                problems.append(f".pcs: instruction {j + 1}: expected nothing, got {got[j]:08x}")

    for ext, exact in (("after.dmem", True), ("results.dmem", False)):
        path = file(ext)
        if program.startswith("submit/") and ext == "results.dmem":
            path = ROOT / "submit/exceptions/passWord.results.dmem"
        if not path.exists():
            continue
        checked += 1
        want = read_bytes(path)
        bad = [a for a in sorted(want) if result.sram.get(a) != want[a]]
        if exact:
            bad += sorted(set(result.sram) - set(want))
        if bad:
            shown = ", ".join(
                f"@{a:08x} expected {want.get(a, 'nothing')!s} got {result.sram.get(a, 'X')!s}"
                for a in bad[:6])
            problems.append(f".{ext}: {len(bad)} bytes differ: {shown}")

    if file("bus").exists():
        checked += 1
        skip = re.compile(r"^(fetch|read +addr=\S+ \(normal\))")
        want = [l for l in strip_comments(file("bus")) if not skip.match(l)]
        got = [l for l in result.bus if not skip.match(l)]
        if want != got:
            n = next((i for i, (a, b) in enumerate(zip(want, got)) if a != b),
                     min(len(want), len(got)))
            problems.append(f".bus: differs at transfer {n + 1}: expected "
                            f"{want[n] if n < len(want) else 'nothing'!r}, got "
                            f"{got[n] if n < len(got) else 'nothing'!r}")

    assert not problems, f"{program}: " + "; ".join(problems)
    return checked
