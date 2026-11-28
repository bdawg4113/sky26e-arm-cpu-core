"""ALU against a reference written from the ARMv6-M pseudocode (A2.2)."""

import random

import cocotb
from cocotb.triggers import Timer

OPS = ["add", "adc", "sub", "sbc", "rsb", "and", "orr", "eor", "bic", "mvn", "mov",
       "lsl", "lsr", "asr", "ror", "rev", "rev16", "revsh", "sxtb", "sxth", "uxtb", "uxth"]
M = 0xFFFFFFFF


def add_with_carry(x, y, c):
    unsigned = x + y + c
    signed = lambda v: v - (1 << 32) if v >> 31 else v
    result = unsigned & M
    return result, int(result != unsigned), int(signed(result) != signed(x) + signed(y) + c)


def sext(v, bits):
    return (v | (M << bits)) & M if v >> (bits - 1) & 1 else v & ((1 << bits) - 1)


def model(op, a, b, nzcv):
    n, z, c, v = (nzcv >> 3) & 1, (nzcv >> 2) & 1, (nzcv >> 1) & 1, nzcv & 1
    byte = lambda i: (b >> (8 * i)) & 0xFF
    nz = True
    if op in ("add", "adc", "sub", "sbc", "rsb"):
        args = {"add": (a, b, 0), "adc": (a, b, c), "sub": (a, b ^ M, 1),
                "sbc": (a, b ^ M, c), "rsb": (b, a ^ M, 1)}[op]
        r, c, v = add_with_carry(*args)
    elif op in ("and", "orr", "eor", "bic", "mvn", "mov"):
        r = {"and": a & b, "orr": a | b, "eor": a ^ b, "bic": a & (b ^ M),
             "mvn": b ^ M, "mov": b}[op]
    elif op in ("lsl", "lsr", "asr", "ror"):
        s = b & 0xFF
        r = a
        if s:
            if op == "lsl":
                wide = a << s
                r, c = wide & M, (wide >> 32) & 1
            elif op == "lsr":
                r, c = a >> s, (a >> (s - 1)) & 1
            elif op == "asr":
                signed = a - (1 << 32) if a >> 31 else a
                r, c = (signed >> s) & M, (signed >> (s - 1)) & 1
            else:
                k = s % 32
                r = ((a >> k) | (a << (32 - k))) & M
                c = r >> 31
    else:
        nz = False
        r = {"rev": byte(0) << 24 | byte(1) << 16 | byte(2) << 8 | byte(3),
             "rev16": byte(2) << 24 | byte(3) << 16 | byte(0) << 8 | byte(1),
             "revsh": sext(byte(0) << 8 | byte(1), 16),
             "sxtb": sext(b & 0xFF, 8), "sxth": sext(b & 0xFFFF, 16),
             "uxtb": b & 0xFF, "uxth": b & 0xFFFF}[op]
    if nz:
        n, z = r >> 31, int(r == 0)
    return r, n << 3 | z << 2 | c << 1 | v


CORNERS = [0, 1, 2, 3, 0x7F, 0x80, 0xFF, 0x100, 0x7FFF, 0x8000, 0xFFFF, 0x7FFFFFFE,
           0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFFFFFE, M, 0x12345678, 0xA5A5A5A5]


async def check(dut, op, a, b, flags):
    dut.op.value, dut.a.value, dut.b.value, dut.nzcv_in.value = OPS.index(op), a, b, flags
    await Timer(1, unit="ns")
    want = model(op, a, b, flags)
    got = (int(dut.result.value), int(dut.nzcv_out.value))
    assert got == want, (f"{op} a={a:08x} b={b:08x} nzcv={flags:04b}: "
                         f"got {got[0]:08x} {got[1]:04b}, want {want[0]:08x} {want[1]:04b}")


@cocotb.parametrize(op=OPS)
@cocotb.test()
async def test_op(dut, op):
    """Corner values, every shift amount, and random operands."""
    rng = random.Random(op)
    for a in CORNERS:
        for b in CORNERS:
            for flags in (0b0000, 0b1111, 0b0010):
                await check(dut, op, a, b, flags)
    if op in ("lsl", "lsr", "asr", "ror"):
        for a in CORNERS:
            for s in range(256):
                await check(dut, op, a, s | (rng.getrandbits(24) << 8), rng.getrandbits(4))
    for _ in range(3000):
        await check(dut, op, rng.getrandbits(32), rng.getrandbits(32), rng.getrandbits(4))


@cocotb.test()
async def test_decoder_op_mapping(dut):
    """dec_to_alu: the decoder's operation to the ALU's."""
    dec = ["mov_a", "mov_b", "add", "sub", "adc", "sbc", "rsb", "and", "eor", "orr", "bic",
           "mvn", "lsl", "lsr", "asr", "ror", "rev", "rev16", "revsh", "sxtb", "sxth",
           "uxtb", "uxth"]
    # MOVS Rd, Rm is a shift left by 0, which passes A and leaves C alone
    rename = {"mov_a": "lsl", "mov_b": "mov"}
    for i, name in enumerate(dec):
        dut.dec_op.value = i
        await Timer(1, unit="ns")
        assert int(dut.mapped.value) == OPS.index(rename.get(name, name)), name
