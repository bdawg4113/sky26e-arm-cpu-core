"""SysTick (B3.3): registers, counting, COUNTFLAG and the interrupt pulse."""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly

CSR, RVR, CVR, CALIB = range(4)
ENABLE, TICKINT, COUNTFLAG = 1, 2, 1 << 16
CLKSOURCE = 4       # reads 1: the core clock


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.sel.value, dut.write.value, dut.addr.value, dut.wdata.value = 0, 0, 0, 0
    dut.rst_n.value = 0
    for _ in range(3):
        await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def cycle(dut, addr=0, write=False, read=False, data=0):
    """One cycle. Returns (rdata, tick_irq) as seen during it."""
    await FallingEdge(dut.clk)
    dut.sel.value, dut.write.value = int(write or read), int(write)
    dut.addr.value, dut.wdata.value = addr, data
    await ReadOnly()
    return int(dut.rdata.value), int(dut.tick_irq.value)


async def read(dut, addr):
    return (await cycle(dut, addr, read=True))[0]


async def write(dut, addr, data):
    await cycle(dut, addr, write=True, data=data)


async def idle(dut, n):
    return [(await cycle(dut, CVR))[1] for _ in range(n)]


@cocotb.test()
async def test_reset_values_and_fields(dut):
    await start(dut)
    assert await read(dut, CSR) == CLKSOURCE
    assert await read(dut, RVR) == 0
    assert await read(dut, CVR) == 0
    assert await read(dut, CALIB) == 0
    await write(dut, RVR, 0xFFFFFFFF)
    assert await read(dut, RVR) == 0x00FFFFFF, "RVR is 24 bits"
    await write(dut, CSR, TICKINT)
    assert await read(dut, CSR) == CLKSOURCE | TICKINT


@cocotb.test()
async def test_period_and_irq(dut):
    """One interrupt pulse every RVR + 1 cycles."""
    await start(dut)
    for reload in (1, 2, 5, 99):
        await write(dut, CSR, 0)
        await write(dut, RVR, reload)
        await write(dut, CVR, 0)
        await write(dut, CSR, ENABLE | TICKINT)
        ticks = [i for i, t in enumerate(await idle(dut, 6 * (reload + 1))) if t]
        assert len(ticks) >= 5, f"RVR {reload}: {len(ticks)} ticks"
        assert {b - a for a, b in zip(ticks, ticks[1:])} == {reload + 1}, f"RVR {reload}"


@cocotb.test()
async def test_countflag_and_cvr_write(dut):
    await start(dut)
    await write(dut, RVR, 10)
    await write(dut, CSR, ENABLE)
    assert not any(await idle(dut, 25)), "an interrupt with TICKINT clear"
    assert await read(dut, CSR) & COUNTFLAG
    assert not await read(dut, CSR) & COUNTFLAG, "reading CSR clears COUNTFLAG"
    await idle(dut, 25)
    await write(dut, CVR, 12345)                 # any write clears CVR and COUNTFLAG
    assert await read(dut, CVR) == 0
    assert not await read(dut, CSR) & COUNTFLAG


@cocotb.test()
async def test_disable_and_zero_reload(dut):
    await start(dut)
    await write(dut, RVR, 50)
    await write(dut, CSR, ENABLE)
    await idle(dut, 10)
    await write(dut, CSR, 0)
    held = await read(dut, CVR)
    await idle(dut, 10)
    assert await read(dut, CVR) == held, "CVR moved while disabled"
    await write(dut, CSR, ENABLE | TICKINT)
    await write(dut, RVR, 0)
    await idle(dut, 60)
    assert await read(dut, CVR) == 0
    assert not any(await idle(dut, 20)), "RVR 0 stops the counter at 0"


@cocotb.test()
async def test_random_against_model(dut):
    await start(dut)
    rng = random.Random(24)
    enable = tickint = flag = reload = current = 0
    for n in range(20000):
        op = rng.choice(("idle", "idle", "idle", "read", "write"))
        addr = rng.randrange(4)
        data = rng.choice((0, 1, 2, 3, rng.randrange(8)))
        rdata, tick = await cycle(dut, addr, write=op == "write", read=op == "read", data=data)
        cvr_write = op == "write" and addr == CVR
        want = (flag << 16 | CLKSOURCE | tickint << 1 | enable, reload, current, 0)[addr]
        assert rdata == want, f"cycle {n}: register {addr} reads {rdata:x}, want {want:x}"
        assert tick == int(enable and tickint and not cvr_write and current == 1), f"cycle {n}"
        # the next state
        next_current, next_flag = current, flag
        if cvr_write:
            next_current = next_flag = 0
        else:
            if op == "read" and addr == CSR:
                next_flag = 0
            if enable:
                if current == 0:
                    next_current = reload
                else:
                    next_current = current - 1
                    if current == 1:
                        next_flag = 1
        if op == "write" and addr == CSR:
            enable, tickint = data & 1, data >> 1 & 1
        if op == "write" and addr == RVR:
            reload = data
        current, flag = next_current, next_flag
