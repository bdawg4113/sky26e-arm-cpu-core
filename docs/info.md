<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A five-stage pipelined CPU (fetch, decode, execute, memory, writeback) that runs most of the ARMv6-M Thumb
instruction set. It is not an Arm product and is not claimed to be compatible with one. It comes from a
UCSD CSE 141 course project.

**On the chip:**

- The pipeline, with forwarding, and branches resolved in decode (B, BL) or execute.
- The register file, with separate main and process stack pointers (MSP, PSP) selected by CONTROL.SPSEL.
- Special registers: PRIMASK, IPSR and the flags, used by MRS, MSR and CPS.
- PUSH, POP, LDM and STM, done as a sequence of word transfers.
- Exceptions: reset from the vector table, HardFault, SVC, SysTick and three external interrupts (IRQ0-2).
  Entry stacks the eight-word frame, and return accepts EXC_RETURN 0xFFFFFFF1, 0xFFFFFFF9 and 0xFFFFFFFD.
  BKPT, undefined encodings, bus errors and unaligned accesses cause a HardFault.
- SysTick, at 0xE000_E010-0xE000_E01F.
- A bridge that carries the CPU's AHB-Lite bus over the pins.

**Off the chip (an FPGA):** all memory and the other peripherals. Code is at 0x0000_0000 (the vector table
first), SRAM at 0x2000_0000, LEDs at 0x4000_1000, and a cycle counter at 0x4000_2000 whose compare interrupt
drives IRQ1. Any other address should answer with a bus error, which the CPU takes as a HardFault.

The halfword 0xDE00 (UDF #0) halts the CPU: HALT goes high and stays high until reset.

### The pin bus

Each bus transfer the CPU makes is sent as bytes on TX (`uo_out`), one per clock, while REQ is high:

| Byte | Contents |
| --- | --- |
| Command | bit 7 write, bit 6 instruction fetch, bits 5:4 size (0 byte, 1 halfword, 2 word), bits 3:0 zero |
| Address | four bytes, low byte first |
| Write data | writes only: the bytes the size covers, low address first |

The CPU then waits for the host's answer on the inputs:

- **Read:** one cycle of READY per data byte, low address first, with the byte on RX (`ui_in`).
- **Write:** a single cycle of READY.
- **Bus error:** READY together with ERR ends the transfer with a bus error.

The host may wait any number of cycles before and between its answers, but must not raise READY until it has
received the last byte. REQ goes low for at least one cycle between transfers. The chip registers RX, READY
and ERR before using them, and puts each interrupt input through two flip-flops.

A word read takes at least about eight clocks, so the CPU spends most of its time waiting for the bus. In
simulation, the benchmark programs take 6 to 9 times as many clocks as with memory wired directly to the core.
The worst interrupt latency measured was 192 clocks over the pins, against 16 wired directly.

### Pinout

| Pin | Direction | Use |
| --- | --- | --- |
| `uo_out[7:0]` | out | TX: command, address, write data |
| `ui_in[7:0]` | in | RX: read data |
| `uio[0]` | out | REQ: a transfer is being sent or waiting for its answer |
| `uio[1]` | in | READY |
| `uio[2]` | in | ERR (with READY) |
| `uio[3]`, `uio[4]`, `uio[5]` | in | IRQ0, IRQ1, IRQ2 (active high, level or rising edge) |
| `uio[6]` | out | HALT |
| `uio[7]` | out | EXECUTING: an instruction is in the execute stage this cycle |

## How to test

The host has to supply memory over the pin bus. `test/host/link_host.sv` is a synthesizable host that turns the
pin bus back into AHB-Lite, and `test/host/host_system.sv` connects it to the memory, LEDs and cycle counter.
They are a starting point for the FPGA design.

1. Build the host design for the FPGA, with the program in its code memory. The program starts with the vector
   table: word 0 is the initial stack pointer, and word 1 is the reset address with bit 0 set.
2. Connect the pins (see "External hardware") and select this project on the demo board.
3. Hold `rst_n` low for at least five clocks, then release it. The CPU reads words 0 and 1 of the vector table,
   then runs from the reset address.
4. The program ends with `udf #0`, which raises HALT. Check its results in the FPGA's SRAM.

Start with a slow clock, such as 1 MHz, and raise it once the bus works. The design targets 25 MHz.

In simulation (`test/`, cocotb and Icarus Verilog):

```sh
cd test
make             # the chip with the host system, through the pins
make direct      # the CPU wired straight to memory, at full speed
make unit        # ALU, decoder, control, SysTick, exception controller
make sv          # SystemVerilog benches: bus manager, LSU, counter, exception memory port
```

The 59 test programs in `test/programs/` cover the instructions, the stack, exceptions, interrupts, SysTick and
the cycle counter. Four of them check timing bounds that assume a fast bus, so they run only in `make direct`.

## External hardware

An FPGA board, such as a Digilent Arty A7, holding the memory and peripherals and running the host side of the
pin bus. Connect it with short wires, at 3.3 V, with a common ground. It should also drive `clk` and `rst_n`.
Put the Tiny Tapeout demo board in `ASIC_MANUAL_INPUTS` mode, with every DIP switch off, so that its
microcontroller doesn't drive the same inputs.
