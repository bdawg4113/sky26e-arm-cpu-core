"""Decoder against a reference table written from the ARMv6-M encodings (A5, A6.7).

Every 16-bit halfword is tried, and for the 32-bit prefixes a large set of
second halfwords. A field is compared only where the core uses it.
"""

import random

import cocotb
from cocotb.triggers import Timer

# dec_alu_e, in order
(MOV_A, MOV_B, ADD, SUB, ADC, SBC, RSB, AND, EOR, ORR, BIC, MVN,
 LSL, LSR, ASR, ROR, REV, REV16, REVSH, SXTB, SXTH, UXTB, UXTH, MUL) = range(24)
BR_NONE, BR_COND, BR_IMM, BR_REG = range(4)
SYS_NONE, SVC, CPS, MRS, MSR, ISB, WFI, WFE, SEV = range(9)
BYTE, HALF, WORD = range(3)
SYSM = {0, 1, 2, 3, 5, 6, 7, 8, 9, 16, 20}


def sext(v, bits):
    return (v - (1 << bits) if v >> (bits - 1) & 1 else v) & 0xFFFFFFFF


def reference(h, t):
    """The fields that matter for instruction (h, t), or None if it's undefined."""
    low = h & 7
    mid = (h >> 3) & 7
    high = (h >> 8) & 7
    imm8 = h & 0xFF
    imm5 = (h >> 6) & 31
    top5 = h >> 11
    base = dict(use_ra=0, use_rb=0, reg_we=0, flags_mask=0, mem_read=0, mem_write=0,
                branch=BR_NONE, link=0, multi=0, st2=0, sys_op=SYS_NONE, pc_align=0)

    def f(**kw):
        return {**base, **kw}

    def alu_rr(op, flags, write=1):      # Rdn = Rdn op Rm
        return f(alu=op, ra=low, rb=mid, rd=low, use_ra=1, use_rb=1, reg_we=write,
                 b_imm=0, flags_mask=flags)

    def unary(op, flags):                # Rd = op Rm (the ALU takes Rm on B)
        return f(alu=op, ra=mid, rb=mid, rd=low, use_ra=1, reg_we=1, b_imm=0,
                 flags_mask=flags)

    if h in (0xBF00, 0xBF10):                              # NOP, YIELD
        return f()
    if h in (0xBF20, 0xBF30, 0xBF40):
        return f(sys_op={0xBF20: WFE, 0xBF30: WFI, 0xBF40: SEV}[h])
    if top5 <= 2:                                          # LSL / LSR / ASR (imm)
        if top5 == 0 and imm5 == 0:
            return f(alu=MOV_A, ra=mid, rd=low, use_ra=1, reg_we=1, b_imm=1, imm=0,
                     flags_mask=0b1100)
        return f(alu=(LSL, LSR, ASR)[top5], ra=mid, rd=low, use_ra=1, reg_we=1, b_imm=1,
                 imm=imm5 if imm5 or top5 == 0 else 32, flags_mask=0b1110)
    if top5 == 3:                                          # ADD / SUB reg, imm3
        immediate = (h >> 10) & 1
        out = f(alu=SUB if h >> 9 & 1 else ADD, ra=mid, rd=low, use_ra=1, reg_we=1,
                b_imm=immediate, use_rb=1 - immediate, flags_mask=0b1111)
        out.update({"imm": imm5 & 7} if immediate else {"rb": imm5 & 7})
        return out
    if h >> 13 == 1:                                       # MOV / CMP / ADD / SUB imm8
        op = (h >> 11) & 3
        return f(alu=(MOV_B, SUB, ADD, SUB)[op], ra=high, rd=high, use_ra=int(op != 0),
                 reg_we=int(op != 1), b_imm=1, imm=imm8,
                 flags_mask=0b1100 if op == 0 else 0b1111)
    if h >> 10 == 0b010000:                                # data processing
        op = (h >> 6) & 15
        if op == 9:                                        # RSBS Rd, Rn, #0
            return f(alu=RSB, ra=mid, rd=low, use_ra=1, reg_we=1, b_imm=1, imm=0,
                     flags_mask=0b1111)
        if op == 13:
            return alu_rr(MUL, 0b1100)
        if op == 15:
            return unary(MVN, 0b1100)
        table = {0: (AND, 0b1100, 1), 1: (EOR, 0b1100, 1), 2: (LSL, 0b1110, 1),
                 3: (LSR, 0b1110, 1), 4: (ASR, 0b1110, 1), 5: (ADC, 0b1111, 1),
                 6: (SBC, 0b1111, 1), 7: (ROR, 0b1110, 1), 8: (AND, 0b1100, 0),
                 10: (SUB, 0b1111, 0), 11: (ADD, 0b1111, 0), 12: (ORR, 0b1100, 1),
                 14: (BIC, 0b1100, 1)}
        return alu_rr(*table[op])
    if h >> 10 == 0b010001:
        op = (h >> 8) & 3
        rdn = (h >> 7 & 1) << 3 | low
        rm = (h >> 3) & 15
        if op == 3:                                        # BX / BLX
            if low or rm == 15:
                return None
            blx = (h >> 7) & 1
            out = f(ra=rm, use_ra=1, branch=BR_REG, link=blx, reg_we=blx)
            if blx:
                out["rd"] = 14
            return out
        if op == 0:
            return f(alu=ADD, ra=rdn, rb=rm, rd=rdn, use_ra=1, use_rb=1, reg_we=1, b_imm=0)
        if op == 1:
            return f(alu=SUB, ra=rdn, rb=rm, use_ra=1, use_rb=1, b_imm=0, flags_mask=0b1111)
        return f(alu=MOV_B, rb=rm, rd=rdn, use_rb=1, reg_we=1, b_imm=0)
    if top5 == 0b01001 or top5 == 0b10100:                 # LDR literal, ADR
        out = f(alu=ADD, ra=15, pc_align=1, rd=high, reg_we=1, b_imm=1, imm=imm8 * 4)
        if top5 == 0b01001:
            out.update(mem_read=1, mem_size=WORD, load_signed=0)
        return out
    if h >> 12 == 5:                                       # register offset
        op = (h >> 9) & 7
        rm = (h >> 6) & 7
        if op < 3:                                         # a store: two steps
            return f(alu=ADD, ra=mid, rb=rm, rt=low, use_ra=1, use_rb=1, b_imm=0,
                     mem_write=1, st2=1, mem_size=(WORD, HALF, BYTE)[op])
        size, signed = {3: (BYTE, 1), 4: (WORD, 0), 5: (HALF, 0), 6: (BYTE, 0),
                        7: (HALF, 1)}[op]
        return f(alu=ADD, ra=mid, rb=rm, rd=low, use_ra=1, use_rb=1, b_imm=0, reg_we=1,
                 mem_read=1, mem_size=size, load_signed=signed)
    if h >> 13 == 3 or h >> 12 == 8:                       # immediate offset
        load = (h >> 11) & 1
        size, scale = (HALF, 2) if h >> 12 == 8 else (BYTE, 1) if h >> 12 & 1 else (WORD, 4)
        out = f(alu=ADD, ra=mid, use_ra=1, b_imm=1, imm=imm5 * scale, mem_size=size,
                mem_read=load, mem_write=1 - load, reg_we=load, use_rb=1 - load)
        out.update({"rd": low, "load_signed": 0} if load else {"rb": low})
        return out
    if h >> 12 == 9:                                       # SP-relative
        load = (h >> 11) & 1
        out = f(alu=ADD, ra=13, use_ra=1, b_imm=1, imm=imm8 * 4, mem_size=WORD,
                mem_read=load, mem_write=1 - load, reg_we=load, use_rb=1 - load)
        out.update({"rd": high, "load_signed": 0} if load else {"rb": high})
        return out
    if top5 == 0b10101:                                    # ADD Rd, SP, #imm
        return f(alu=ADD, ra=13, rd=high, use_ra=1, reg_we=1, b_imm=1, imm=imm8 * 4)
    if h >> 8 == 0xB0:                                     # ADD / SUB SP, #imm
        return f(alu=SUB if h >> 7 & 1 else ADD, ra=13, rd=13, use_ra=1, reg_we=1, b_imm=1,
                 imm=(h & 0x7F) * 4)
    push, pop = h >> 9 == 0b1011010, h >> 9 == 0b1011110
    stm, ldm = top5 == 0b11000, top5 == 0b11001
    if push or pop or stm or ldm:
        extra = (h >> 8) & 1 if push or pop else 0
        regs = imm8 | (extra << 14 if push else extra << 15 if pop else 0)
        if not regs:
            return None
        rn = 13 if push or pop else high
        return f(multi=1, multi_is_stack=int(push or pop), multi_is_push=int(push),
                 multi_is_load=int(pop or ldm), multi_base_reg=rn, multi_reg_list=regs,
                 ra=rn, use_ra=1)
    if h >> 8 == 0xB2:
        return unary((SXTH, SXTB, UXTH, UXTB)[h >> 6 & 3], 0)
    if h >> 8 == 0xBA:
        op = h >> 6 & 3
        return None if op == 2 else unary((REV, REV16, None, REVSH)[op], 0)
    if h & 0xFFEF == 0xB662:
        return f(sys_op=CPS, imm=h >> 4 & 1)
    if h >> 12 == 0xD:
        cond = (h >> 8) & 15
        if cond < 14:
            return f(branch=BR_COND, cond=cond, imm=sext(imm8 << 1, 9))
        return f(sys_op=SVC, imm=imm8) if cond == 15 else None   # 0xDExx: UDF
    if top5 == 0b11100:
        return f(branch=BR_IMM, imm=sext((h & 0x7FF) << 1, 12))
    # 32-bit
    if top5 == 0b11110 and t & 0xD000 == 0xD000:           # BL
        s = (h >> 10) & 1
        i1 = 1 - ((t >> 13 & 1) ^ s)
        i2 = 1 - ((t >> 11 & 1) ^ s)
        off = s << 24 | i1 << 23 | i2 << 22 | (h & 0x3FF) << 12 | (t & 0x7FF) << 1
        return f(branch=BR_IMM, link=1, reg_we=1, rd=14, imm=sext(off, 25))
    if h == 0xF3EF and t >> 12 == 8:                       # MRS
        rd = (t >> 8) & 15
        if rd in (13, 15) or t & 0xFF not in SYSM:
            return None
        return f(sys_op=MRS, rd=rd, reg_we=1, sysm=t & 0xFF)
    if h >> 4 == 0xF38 and t >> 8 == 0x88:                 # MSR
        rn = h & 15
        if rn in (13, 15) or t & 0xFF not in SYSM:
            return None
        return f(sys_op=MSR, ra=rn, use_ra=1, sysm=t & 0xFF)
    if h == 0xF3BF and t >> 4 == 0x8F6:                    # ISB
        return f(sys_op=ISB)
    if h == 0xF3BF and t >> 4 in (0x8F4, 0x8F5):           # DSB, DMB
        return f()
    return None


async def check(dut, h, t):
    dut.instr.value = t << 16 | h
    await Timer(1, unit="ns")
    get = lambda name: int(getattr(dut, name).value)
    where = f"instruction {h:04x} {t:04x}"
    length = 4 if h >> 11 >= 0b11101 else 2
    assert get("bytes") == length, f"{where}: bytes"

    if h == 0xDE00:
        assert (get("halt"), get("valid"), get("fault")) == (1, 0, 0), f"{where}: halt"
        return "halt"
    want = reference(h, t)
    if want is None:
        assert (get("valid"), get("illegal"), get("fault"), get("halt")) == (0, 1, 1, 0), \
            f"{where}: should fault, got valid={get('valid')} fault={get('fault')}"
        # an undefined instruction must not write or branch
        for name in ("reg_we", "mem_read", "mem_write", "branch", "multi", "flags_mask",
                     "sys_op"):
            assert get(name) == 0, f"{where}: undefined, but {name}={get(name)}"
        return "fault"
    assert (get("valid"), get("illegal"), get("fault"), get("halt")) == (1, 0, 0, 0), \
        f"{where}: should be valid"
    wrong = {k: (get(k), v) for k, v in want.items() if get(k) != v}
    assert not wrong, f"{where}: (got, want) {wrong}"
    return "valid"


@cocotb.test()
async def test_every_halfword(dut):
    """All 65536 first halfwords (the second one random)."""
    rng = random.Random(16)
    counts = {"valid": 0, "fault": 0, "halt": 0}
    for h in range(0x10000):
        counts[await check(dut, h, rng.getrandbits(16))] += 1
    dut._log.info("16-bit space: %s", counts)


@cocotb.test()
async def test_32_bit(dut):
    """BL, MRS, MSR, the barriers and UDF.W, with their second halfwords swept."""
    rng = random.Random(32)
    for _ in range(20000):                       # BL, over both halfwords
        await check(dut, 0xF000 | rng.getrandbits(11), 0xD000 | (rng.getrandbits(16) & 0x2FFF))
    for rd in range(16):                         # MRS: every Rd and SYSm
        for sysm in range(256):
            await check(dut, 0xF3EF, 0x8000 | rd << 8 | sysm)
    for rn in range(16):                         # MSR: every Rn and SYSm
        for sysm in range(256):
            await check(dut, 0xF380 | rn, 0x8800 | sysm)
    for t in range(0x8F00, 0x9000):              # DSB, DMB, ISB, and neighbours
        await check(dut, 0xF3BF, t)
    for imm4 in range(16):                       # UDF.W
        for _ in range(64):
            await check(dut, 0xF7F0 | imm4, 0xA000 | rng.getrandbits(12))
    for _ in range(40000):                       # anything with a 32-bit prefix
        h = rng.randrange(0xE800, 0x10000)
        await check(dut, h, rng.getrandbits(16))
    for h in (0xF3EF, 0xF380, 0xF3BF, 0xF7F0, 0xF000):
        for _ in range(4000):
            await check(dut, h, rng.getrandbits(16))
