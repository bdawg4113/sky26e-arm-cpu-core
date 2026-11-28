"""exception_controller: which exception is taken (B1.5)."""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, ReadOnly

HARDFAULT, SVC, SYSTICK, IRQ0, IRQ1, IRQ2 = 3, 11, 15, 16, 17, 18
INPUTS = ("primask_i", "systick_i", "irq_i", "fault_i", "svc_i", "irq_boundary_i",
          "entry_accept_i", "return_commit_i", "return_exception_i")


async def start(dut):
    cocotb.start_soon(Clock(dut.clock, 10, unit="ns").start())
    for name in INPUTS:
        getattr(dut, name).value = 0
    dut.reset_n.value = 0
    for _ in range(3):
        await FallingEdge(dut.clock)
    dut.reset_n.value = 1


async def step(dut, **inputs):
    """Drives one cycle and returns the exception offered in it (or None)."""
    await FallingEdge(dut.clock)
    for name in INPUTS[1:]:                       # primask stays as set
        if name != "primask_i":
            getattr(dut, name).value = inputs.get(name, 0)
    if "primask_i" in inputs:
        dut.primask_i.value = inputs["primask_i"]
    await ReadOnly()
    return int(dut.exception_num_o.value) if int(dut.exception_valid_o.value) else None


async def take(dut, **inputs):
    """Offers the inputs and, if an exception is offered, accepts it that cycle."""
    await FallingEdge(dut.clock)
    for name in INPUTS:
        if name != "primask_i":
            getattr(dut, name).value = inputs.get(name, 0)
    dut.entry_accept_i.value = 1
    await ReadOnly()
    return int(dut.exception_num_o.value) if int(dut.exception_valid_o.value) else None


async def ret(dut, num, **inputs):
    await step(dut, return_commit_i=1, return_exception_i=num, **inputs)


@cocotb.test()
async def test_priority_order(dut):
    """Equal priorities: the lowest exception number goes first."""
    await start(dut)
    assert await step(dut, systick_i=1, irq_i=7) is None, "taken off a boundary"
    for want in (SYSTICK, IRQ0, IRQ1, IRQ2):
        assert await take(dut, irq_boundary_i=1) == want
        assert await step(dut, irq_boundary_i=1) is None, "configurable exceptions don't nest"
        await ret(dut, want)
    assert await step(dut, irq_boundary_i=1) is None


@cocotb.test()
async def test_primask(dut):
    await start(dut)
    assert await step(dut, primask_i=1, irq_i=1, irq_boundary_i=1) is None
    assert await step(dut, irq_boundary_i=1) is None
    assert await step(dut, primask_i=0, irq_boundary_i=1) == IRQ0, "the pulse stayed pending"


@cocotb.test()
async def test_hardfault_beats_primask_and_preempts(dut):
    await start(dut)
    assert await step(dut, primask_i=1, fault_i=1) == HARDFAULT
    await step(dut, primask_i=0)
    assert await take(dut, irq_i=1, irq_boundary_i=1) == IRQ0
    assert await take(dut, fault_i=1) == HARDFAULT, "a fault preempts an interrupt handler"
    assert await step(dut, irq_i=2, irq_boundary_i=1) is None, "nothing preempts HardFault"
    await ret(dut, HARDFAULT)
    assert await step(dut, irq_boundary_i=1) is None, "IRQ0 is still active"
    await ret(dut, IRQ0)
    assert await step(dut, irq_boundary_i=1) == IRQ1


@cocotb.test()
async def test_svc_and_escalation(dut):
    await start(dut)
    assert await step(dut, svc_i=1) == SVC
    assert await step(dut, primask_i=1, svc_i=1) == HARDFAULT, "SVC masked by PRIMASK"
    await step(dut, primask_i=0)
    assert await take(dut, svc_i=1) == SVC
    assert await step(dut, svc_i=1) == HARDFAULT, "SVC inside SVC"
    assert await step(dut, irq_i=1, irq_boundary_i=1) is None
    await ret(dut, SVC)
    assert await take(dut, irq_boundary_i=1) == IRQ0
    assert await step(dut, svc_i=1) == HARDFAULT, "SVC inside an interrupt handler"


@cocotb.test()
async def test_pending_rules(dut):
    """Pending: line high while its handler isn't running, or any rising edge."""
    await start(dut)
    assert await take(dut, irq_i=1, irq_boundary_i=1) == IRQ0
    for _ in range(3):                       # held high through its own handler
        await step(dut, irq_i=1)
    await ret(dut, IRQ0, irq_i=1)
    assert await step(dut, irq_i=1, irq_boundary_i=1) == IRQ0, "level pends again"
    assert await take(dut, irq_i=1, irq_boundary_i=1) == IRQ0
    await step(dut, irq_i=0)
    await ret(dut, IRQ0)
    assert await step(dut, irq_boundary_i=1) is None, "pended again without a new edge"
    assert await take(dut, irq_i=4, irq_boundary_i=1) == IRQ2
    await step(dut)
    await step(dut, irq_i=4)                 # a rising edge while active
    await step(dut)
    await ret(dut, IRQ2)
    assert await step(dut, irq_boundary_i=1) == IRQ2


@cocotb.test()
async def test_lockup(dut):
    await start(dut)
    assert await take(dut, fault_i=1) == HARDFAULT
    assert int(dut.lockup_o.value) == 0
    assert await step(dut, fault_i=1) is None
    assert int(dut.lockup_o.value) == 1, "a fault in HardFault locks up"
    await step(dut)
    assert int(dut.lockup_o.value) == 1, "lockup holds"
    assert await step(dut, irq_i=7, irq_boundary_i=1) is None
    await FallingEdge(dut.clock)
    dut.reset_n.value = 0
    await FallingEdge(dut.clock)
    dut.reset_n.value = 1
    await step(dut)
    assert int(dut.lockup_o.value) == 0
