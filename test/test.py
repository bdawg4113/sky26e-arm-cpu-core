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

# These depend on how many cycles something takes, with bounds meant for a
# pipeline wired straight to memory:
#   c/03_loopTiming         a store loop must take at most 40 cycles a pass
#   c/05_counterRegisters   COUNT must still be under 256 a few instructions on
#   c/08_sysTickCounting    SysTick wraps before a few instructions finish
#   interrupts/02_sysTick   a tick every 100 cycles, faster than the handler runs
# custom/02_sysTickPins covers the SysTick interrupt at a rate the bus can take.
TOO_SLOW = ["c/03_loopTiming", "c/05_counterRegisters", "c/08_sysTickCounting",
            "interrupts/02_sysTick"]

ALL = [p for p in programs.discover() if p not in TOO_SLOW]
selected = os.environ.get("PROGRAMS")
if selected:
    ALL = [p for p in ALL if selected in p]

# Gate-level simulation is slow, and can't see the PC: a few programs that cover
# the decoder, ALU, loads and stores, calls, PUSH/POP and the registers.
GATE_SET = [
    "level0/00_justHalt", "level1/05_shifts", "level2/03_bytes", "level2/04_signExtend",
    "level3/02_branches", "level4/03_call", "level5/03_readPc", "level7/01_spRelative",
    "level7/02_pushPop", "level8/01_svc", "level8/06_unaligned", "level8/08_specialRegisters",
    "custom/01_lsuFaultEdges", "custom/02_sysTickPins",
]
if GATES:
    ALL = [p for p in programs.discover() if p in GATE_SET or
           (p.startswith(("level3/", "level7/")) and p in ALL)]

# Run again with the bus timing changing on every cycle.
JITTER_SET = [p for p in ALL if p.startswith(("level2/", "level4/", "level7/", "level8/",
                                              "interrupts/", "custom/"))]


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


# ------------------------------------------------------------ directed programs
# Hand-assembled programs for what the programs/ directory doesn't cover.
START = 0x50          # code starts after the vector table
HANDLER = 0x200       # one handler, for whichever exception a test uses
SRAM = [0x2401, 0x0764]                       # MOVS r4,#1; LSLS r4,r4,#29
HALT = 0xDE00


def image(main, handler=(HALT,), vectors=(3,)):
    """Code memory with `main` at the reset address; `vectors` point at `handler`."""
    words = {0: 0x20000400, 1: START | 1}
    for n in vectors:
        words[n] = HANDLER | 1
    mem = {}
    for n in range(START // 4):
        for b in range(4):
            mem[4 * n + b] = (words.get(n, 0) >> (8 * b)) & 0xFF
    for base, code in ((START, main), (HANDLER, handler)):
        for i, half in enumerate(code):
            mem[base + 2 * i], mem[base + 2 * i + 1] = half & 0xFF, half >> 8
    return mem


async def boot(dut, code, sram=None):
    start_clock(dut)
    dut.rst_n.value = 0
    dut.host_reset_n.value = 0
    await ClockCycles(dut.clk, 2)
    await load_memory(dut, code, sram or {}, fill_code=0)
    await reset(dut)


async def until_halt(dut, limit=20000):
    for _ in range(limit):
        await FallingEdge(dut.clk)
        if bit(dut.uio_out, 6):
            return
    raise AssertionError("never halted")


async def until_asleep(dut, limit=20000):
    """No transfer for 200 cycles, and not halted: WFI or WFE is waiting."""
    quiet = 0
    for _ in range(limit):
        await FallingEdge(dut.clk)
        assert not bit(dut.uio_out, 6), "halted instead of sleeping"
        quiet = 0 if bit(dut.uio_out, 0) else quiet + 1
        if quiet == 200:
            return
    raise AssertionError("never went to sleep")


def words_at(sram, offset, n):
    return [sum(sram.get(offset + 4 * i + b, 0) << (8 * b) for b in range(4))
            for i in range(n)]


@cocotb.test(skip=GATES)
async def test_multiply(dut):
    """MULS: the low 32 bits, N and Z set, C and V unchanged."""
    rng = random.Random(32)
    pairs = [(0, 0x12345678), (1, 0xFFFFFFFF), (0xFFFFFFFF, 0xFFFFFFFF), (0x80000000, 2),
             (0x80000000, 1), (3, 5)] + [(rng.getrandbits(32), rng.getrandbits(32))
                                         for _ in range(2)]
    code = list(SRAM)
    for i, _ in enumerate(pairs):
        code += [0x6820 | (2 * i) << 6,        # LDR r0,[r4,#8i]
                 0x6821 | (2 * i + 1) << 6,    # LDR r1,[r4,#8i+4]
                 0x2200, 0x4252,               # MOVS r2,#0; RSBS r2,r2: C = 1
                 0x4341,                       # MULS r1,r0,r1
                 0xF3EF, 0x8200,               # MRS r2,APSR
                 0x6021 | (16 + 2 * i) << 6,   # STR r1,[r4,#64+8i]
                 0x6022 | (17 + 2 * i) << 6]   # STR r2,[r4,#68+8i]
    sram = {}
    for i, value in enumerate(v for pair in pairs for v in pair):
        for b in range(4):
            sram[4 * i + b] = (value >> (8 * b)) & 0xFF
    await boot(dut, image(code + [HALT]), sram)
    await until_halt(dut, 60000)
    got = words_at(programs.dump_sram(dut), 64, 2 * len(pairs))
    for i, (x, y) in enumerate(pairs):
        product = (x * y) & 0xFFFFFFFF
        flags = (product >> 31) << 31 | (product == 0) << 30 | 1 << 29
        assert got[2 * i:2 * i + 2] == [product, flags], f"{x:#x} * {y:#x}: {got[2 * i:2 * i + 2]}"


@cocotb.test(skip=GATES)
async def test_barriers_and_hints(dut):
    """DMB, DSB, ISB, YIELD, NOP and SEV followed by WFE all carry on."""
    code = SRAM + [0xF3BF, 0x8F5F, 0xF3BF, 0x8F4F, 0xF3BF, 0x8F6F, 0xBF10, 0xBF00,
                   0xBF40, 0xBF20,             # SEV; WFE
                   0x2007, 0x6020, HALT]       # MOVS r0,#7; STR r0,[r4]
    await boot(dut, image(code))
    await until_halt(dut)
    assert words_at(programs.dump_sram(dut), 0, 1) == [7]


@cocotb.test(skip=GATES)
@cocotb.parametrize(wait=["wfi", "wfe"])
async def test_sleep_until_interrupt(dut, wait):
    """WFI and WFE wait for an interrupt, and wake even while PRIMASK masks it."""
    sleep = {"wfi": 0xBF30, "wfe": 0xBF20}[wait]
    main = SRAM + [0xB672, sleep,              # CPSID i; WFI or WFE
                   0x2001, 0x6020,             # r0 = 1 -> [r4]
                   0xB662, 0xBF00,             # CPSIE i: the interrupt is taken
                   0x6861, 0x60A1, HALT]       # r1 = [r4,#4] -> [r4,#8]
    handler = [0x2002, 0x6060, 0x4770]         # r0 = 2 -> [r4,#4]; BX lr
    await boot(dut, image(main, handler, vectors=(16,)))
    await until_asleep(dut)
    assert words_at(programs.dump_sram(dut), 0, 1) != [1], "didn't wait"
    dut.irq0.value = 1
    await ClockCycles(dut.clk, 3)
    dut.irq0.value = 0
    await until_halt(dut)
    assert words_at(programs.dump_sram(dut), 0, 3) == [1, 2, 2]


# Each of these faults into HardFault. The handler stores a marker and halts.
FAULTS = {
    "undefined": [0xDE01],                  # UDF #1
    "bkpt": [0xBE00],
    "unaligned_load": [0x2001, 0x6801],     # MOVS r0,#1; LDR r1,[r0]
    "bus_error": [0x2001, 0x0780, 0x6801],  # MOVS r0,#1; LSLS r0,r0,#30; LDR r1,[r0]
    "bx_to_arm": [0x2008, 0x4700],          # MOVS r0,#8; BX r0
    "masked_svc": [0xB672, 0xDF00],         # CPSID i; SVC #0
}


@cocotb.test(skip=GATES)
@cocotb.parametrize(fault=list(FAULTS))
async def test_fault_enters_hardfault(dut, fault):
    handler = SRAM + [0x2003, 0x6020, HALT]
    await boot(dut, image(FAULTS[fault] + [HALT], handler))
    await until_halt(dut)
    assert words_at(programs.dump_sram(dut), 0, 1) == [3]


@cocotb.test()
@cocotb.parametrize(cause=["fault_in_handler", "bad_stack"])
async def test_lockup_halts(dut, cause):
    """A fault that HardFault can't take raises HALT, and no more transfers follow."""
    if cause == "fault_in_handler":
        code = image([0xDE01], handler=[0xDE01])
    else:                                   # MOVS r0,#0; MOV sp,r0; UDF #1
        code = image([0x2000, 0x4685, 0xDE01])
    await boot(dut, code)
    await until_halt(dut)
    for _ in range(200):
        await FallingEdge(dut.clk)
        assert bit(dut.uio_out, 6), "halt dropped"
        assert not bit(dut.uio_out, 0), "a transfer after halt"
