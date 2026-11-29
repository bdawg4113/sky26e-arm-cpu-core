# SPDX-FileCopyrightText: © 2026 bdawg4113
# SPDX-License-Identifier: Apache-2.0
"""Tests of the whole chip, through its pins, with the off-chip system in tb.v.

    make                              every test
    make PROGRAMS=level7              only the programs whose path matches
    make GATES=yes                    the gate-level netlist (a smaller set)
"""

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

import programs
from programs import GATES, bit, check, load_memory, reset, run_program

CLOCK_NS = 40   # 25 MHz

# Programs for features the multicycle core doesn't have yet. They stay in
# programs/ to be enabled as the features are added.
UNSUPPORTED = [
    # exceptions, interrupts, SVC, MRS/MSR
    "benchmarks/05_svcLoop", "custom/01_lsuFaultEdges",
    "interrupts/01_latency", "interrupts/02_sysTick", "interrupts/03_counterIrq",
    "interrupts/04_externalIrqs",
    "level8/01_svc", "level8/02_svcEscalation", "level8/03_undefined", "level8/04_busFault",
    "level8/05_storeAfterSvc", "level8/06_unaligned", "level8/07_thumbBit",
    "level8/08_specialRegisters",
    # SysTick
    "c/07_sysTickRegisters", "c/08_sysTickCounting", "custom/02_sysTickPins",
]

# These check how many cycles something takes, with bounds meant for a pipeline
# wired straight to memory:
#   c/03_loopTiming         a store loop must take at most 40 cycles a pass
#   c/05_counterRegisters   COUNT must still be under 256 a few instructions on
TOO_SLOW = ["c/03_loopTiming", "c/05_counterRegisters"]

ALL = [p for p in programs.discover() if p not in UNSUPPORTED + TOO_SLOW]
selected = os.environ.get("PROGRAMS")
if selected:
    ALL = [p for p in ALL if selected in p]

# Gate-level simulation is slow, and can't see the PC: a few programs that cover
# the decoder, ALU, loads and stores, calls, PUSH/POP and the registers.
GATE_SET = [
    "level0/00_justHalt", "level1/05_shifts", "level2/03_bytes", "level2/04_signExtend",
    "level3/02_branches", "level4/03_call", "level5/03_readPc", "level7/01_spRelative",
    "level7/02_pushPop",
]
if GATES:
    ALL = [p for p in programs.discover() if p in GATE_SET or
           (p.startswith(("level3/", "level7/")) and p in ALL)]

# Run again with the bus timing changing on every cycle.
JITTER_SET = [p for p in ALL if p.startswith(("level2/", "level4/", "level7/"))]


def start_clock(dut):
    cocotb.start_soon(Clock(dut.clk, CLOCK_NS, unit="ns").start())


async def receive(dut, n):
    """The next n bytes of a transaction, as the host sees them."""
    out = []
    while len(out) < n:
        await FallingEdge(dut.clk)
        if bit(dut.uio_out, 0):
            out.append(int(dut.uo_out.value))
        else:
            assert not out, "req dropped in the middle of a transaction"
    return out


@cocotb.test()
async def test_pins_and_boot(dut):
    """Pin directions, reset state, and the vector-table reads after reset."""
    start_clock(dut)
    await load_memory(dut, {0: 0x00, 1: 0x04, 2: 0x00, 3: 0x20,
                            4: 0x09, 5: 0, 6: 0, 7: 0,
                            8: 0x00, 9: 0xDE, 10: 0x00, 11: 0xBF}, {}, fill_code=0)
    dut.ena.value = 1
    dut.irq0.value = 0
    dut.irq2.value = 0
    dut.host_delay.value = 0
    dut.rst_n.value = 0
    dut.host_reset_n.value = 0
    await ClockCycles(dut.clk, 8)
    await FallingEdge(dut.clk)
    assert int(dut.uio_oe.value) == 0b11000001
    assert not bit(dut.uio_out, 0), "req in reset"
    assert not bit(dut.uio_out, 6), "halt in reset"

    await reset(dut)
    # Each is a command byte (a fetch of a word: 0b0110_0000) and the address.
    assert await receive(dut, 5) == [0x60, 0x00, 0, 0, 0], "first read isn't word 0"
    while bit(dut.uio_out, 0):
        await FallingEdge(dut.clk)
    assert await receive(dut, 5) == [0x60, 0x04, 0, 0, 0], "second read isn't word 1"

    for _ in range(2000):
        await FallingEdge(dut.clk)
        if bit(dut.uio_out, 6):
            break
    else:
        raise AssertionError("never halted")
    await ClockCycles(dut.clk, 20)
    assert bit(dut.uio_out, 6), "halt didn't stay up"


@cocotb.parametrize(program=ALL)
@cocotb.test()
async def test_program(dut, program):
    start_clock(dut)
    result = await run_program(dut, program)
    dut._log.info("%s: halted=%s cycles=%d", program, result.halted, result.cycles)
    for irq, cycles in result.latency:
        dut._log.info("IRQ_LATENCY %s irq%d %d", program, irq, cycles)
    checked = check(program, result)
    assert checked or GATES, f"{program}: there was nothing to check"


@cocotb.parametrize(program=JITTER_SET or ["none"])
@cocotb.test(skip=not JITTER_SET)
async def test_program_random_bus_delay(dut, program):
    start_clock(dut)
    rng = random.Random(program)
    result = await run_program(dut, program, max_cycles=1500000,
                               delay_fn=lambda: rng.choice((0, 0, 1, 2, 5)))
    dut._log.info("%s: halted=%s cycles=%d", program, result.halted, result.cycles)
    check(program, result)


# What stops the core until it has exception hardware. Each is the code at the
# reset address; r0 = 0 after reset.
FAULTS = {
    "undefined": [0xDE01],                  # UDF #1
    "svc": [0xDF00],                        # SVC #0
    "unaligned_load": [0x2001, 0x6801],     # MOVS r0,#1; LDR r1,[r0]
    "bus_error": [0x2001, 0x0780, 0x6801],  # MOVS r0,#1; LSLS r0,r0,#30; LDR r1,[r0]
    "bx_to_arm": [0x2008, 0x4700],          # MOVS r0,#8; BX r0
}


@cocotb.test()
@cocotb.parametrize(fault=list(FAULTS))
async def test_fault_halts(dut, fault):
    """A fault raises HALT and no more transfers follow."""
    start_clock(dut)
    code = {0: 0x00, 1: 0x04, 2: 0x00, 3: 0x20, 4: 0x09, 5: 0, 6: 0, 7: 0}
    # a second halfword after the sequence that would store if the core ran on
    for i, half in enumerate(FAULTS[fault] + [0xBF00, 0xDE00]):
        code[8 + 2 * i], code[9 + 2 * i] = half & 0xFF, half >> 8
    dut.rst_n.value = 0
    dut.host_reset_n.value = 0
    await ClockCycles(dut.clk, 2)
    await load_memory(dut, code, {}, fill_code=0)
    await reset(dut)
    for _ in range(3000):
        await FallingEdge(dut.clk)
        if bit(dut.uio_out, 6):
            break
    else:
        raise AssertionError("never halted")
    for _ in range(200):
        await FallingEdge(dut.clk)
        assert bit(dut.uio_out, 6), "halt dropped"
        assert not bit(dut.uio_out, 0), "a transfer after halt"
