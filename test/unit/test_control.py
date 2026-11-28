"""control: the datapath controls derived from the decoded instruction."""

import itertools
import random

import cocotb
from cocotb.triggers import Timer


async def check(dut, f):
    for name, value in f.items():
        getattr(dut, name).value = value
    await Timer(1, unit="ns")
    want = dict(
        reg_we=int(f["reg_we_i"] and f["rd"] != 15),        # a write to PC is a branch
        b_sel=f["b_imm"],
        set_flags=f["flags_mask"],
        alu_op=f["alu"],
        size=f["mem_size"],
        load_signed=f["load_signed_i"],
        mem_we_size=1 if f["mem_read"] else 2 if f["mem_write"] else 0,
        wb_sel=(2 if f["bytes"] == 4 else 3) if f["link"] else 1 if f["mem_read"] else 0,
    )
    got = {name: int(getattr(dut, name).value) for name in want}
    assert got == want, f"inputs {f}: got {got}, want {want}"


@cocotb.test()
async def test_every_flag_combination(dut):
    """All values of the one-bit fields, with rd, size, flags and op varied."""
    rng = random.Random(1)
    for bits in itertools.product((0, 1), repeat=6):
        for rd in range(16):
            for length in (2, 4):
                await check(dut, dict(
                    zip(("reg_we_i", "b_imm", "mem_read", "mem_write", "load_signed_i", "link"),
                        bits),
                    rd=rd, bytes=length, flags_mask=rng.randrange(16),
                    mem_size=rng.randrange(3), alu=rng.randrange(23)))


@cocotb.test()
async def test_every_operation_and_mask(dut):
    for alu in range(23):
        for mask in range(16):
            for size in range(4):
                await check(dut, dict(reg_we_i=1, b_imm=0, mem_read=0, mem_write=0,
                                      load_signed_i=0, link=0, rd=1, bytes=2,
                                      flags_mask=mask, mem_size=size, alu=alu))
