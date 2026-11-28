`timescale 1ns / 1ps
`default_nettype none

// NOTE: This testbench is largely written by Claude.

// A starting point for testing your core as an AHB-Lite manager: a tiny
// program that writes a word to SRAM, reads it back, and writes what it
// read (as a word, a byte and a halfword), run on the whole system (top_level: your core, the bus, and the
// memory). It watches the bus and checks each SRAM transfer:
//
//   - its address phase (haddr, hwrite, hsize, with htrans NONSEQ) is
//     followed by its data phase, which ends in the first cycle with
//     hready high after it;
//   - a write's data (hwdata) is in the right byte lanes in its data
//     phase;
//   - a read's data (hrdata) comes back in its data phase, and the core
//     uses it (it writes the value it read).
//
// Run it with
//
//   just test manager_tb
//
// It is not a thorough test: the test programs (`just test-programs`)
// check far more. It doesn't check how many cycles anything takes, only
// what the AHB-Lite protocol requires (AMBA AHB, IHI 0033C, §3.1, §6.2),
// so any correct core passes.
//
// The program (assembled with arm-none-eabi-as; the hex is below), after
// the first two words of a vector table (reset reads SP and the reset
// vector from them; the program takes no exceptions, so it needs no more):
//
//   0x00        .word 0x20000400     @ the initial SP
//   0x04        .word 0x00000009     @ the reset vector: 0x08, Thumb
//   0x08  2020  movs r0, #0x20
//   0x0a  0600  lsls r0, r0, #24     @ r0 = 0x20000000 (SRAM)
//   0x0c  4903  ldr  r1, word        @ r1 = 0x12345678 (LDR literal)
//   0x0e  6081  str  r1, [r0, #8]    @ 1. write 0x12345678 to 0x20000008
//   0x10  6882  ldr  r2, [r0, #8]    @ 2. read it back
//   0x12  60c2  str  r2, [r0, #12]   @ 3. write what was read to 0x2000000c
//   0x14  7442  strb r2, [r0, #17]   @ 4. write byte 0x78 to 0x20000011
//   0x16  82c2  strh r2, [r0, #22]   @ 5. write halfword 0x5678 to 0x20000016
//   0x18  de00  udf  #0              @ halt
//   0x1a  46c0  (padding, never run)
//   0x1c  word: .word 0x12345678
//
// The byte and halfword stores check the byte lanes: a byte at an address
// ending in 1 goes in hwdata[15:8], and a halfword at an address ending
// in 2 in hwdata[31:16].
//
// The four writes must be the four stores above, in order, each once.
// Loads from normal memory (Code, SRAM) may be repeated or started early
// (website), so the read of SRAM isn't required, but each one that
// happens must be load 2, and get its data. LDR (literal)'s read of Code
// isn't checked. Every address phase must also say what it is: hprot
// 4'b0010 for a fetch, 4'b0011 for a load or store; hburst SINGLE;
// hmastlock 0.

module manager_tb;

  logic clock = 0;
  logic reset_n;
  always #5 clock = ~clock;

  logic        halt;
  logic [31:0] pc;
  logic  [5:0] leds;

  top_level dut (
      .clock  (clock),
      .reset_n(reset_n),
      .halt   (halt),
      .pc     (pc),
      .leds   (leds),
      .irq0   (1'b0),
      .irq2   (1'b0)
  );

  // The cycle number: cycle 0 is the first one after reset.
  int cycle = 0;
  always @(posedge clock) begin
    cycle <= reset_n ? cycle + 1 : 0;
  end

  int errors = 0;

  task automatic check(string what, logic [31:0] got, logic [31:0] expected);
    if (got === expected) begin
      $display("PASS: %s: 0x%08h", what, got);
    end else begin
      $display("FAIL: %s: got 0x%08h, expected 0x%08h", what, got, expected);
      errors++;
    end
  endtask

  // ------------------------------------------------------------------
  // The transfers the program must make, in order
  // ------------------------------------------------------------------

  // The writes (stores 1, 3, 4 and 5)
  localparam int NumWrites = 4;
  logic [31:0] exp_addr [NumWrites];
  logic  [2:0] exp_size [NumWrites];
  // The data, in the byte lanes the transfer covers (the rest are masked
  // off)
  logic [31:0] exp_data [NumWrites];

  // (set here rather than with '{...}, which Icarus 12 can't elaborate)
  initial begin
    exp_addr[0] = 32'h2000_0008; exp_size[0] = 3'b010; exp_data[0] = 32'h1234_5678;  // 1.
    exp_addr[1] = 32'h2000_000c; exp_size[1] = 3'b010; exp_data[1] = 32'h1234_5678;  // 3.
    exp_addr[2] = 32'h2000_0011; exp_size[2] = 3'b000; exp_data[2] = 32'h0000_7800;  // 4.
    exp_addr[3] = 32'h2000_0016; exp_size[3] = 3'b001; exp_data[3] = 32'h5678_0000;  // 5.
  end

  // The byte lanes a transfer covers, as a bit mask
  function automatic logic [31:0] lane_mask(logic [2:0] size, logic [1:0] addr);
    case (size)
      3'b000:  return 32'h0000_00ff << (8 * addr);
      3'b001:  return addr[1] ? 32'hffff_0000 : 32'h0000_ffff;
      default: return 32'hffff_ffff;
    endcase
  endfunction

  // ------------------------------------------------------------------
  // The bus monitor
  // ------------------------------------------------------------------
  //
  // At each rising edge, it looks at the bus as it was in the cycle that
  // edge ends. A transfer's address phase ends at an edge where htrans is
  // NONSEQ (or SEQ) and hready is high; its data phase is the cycles
  // after that, and ends at the next edge where hready is high. hready is
  // the bus's, from the interconnect.

  logic        dp_active = 0;  // a data phase is in progress
  logic        dp_write;
  logic [31:0] dp_addr;
  logic  [2:0] dp_size;
  int          dp_cycle;       // its address phase's cycle
  int          seen = 0;       // writes checked so far
  logic [31:0] data, mask;     // the data phase being checked (here, not in the
                               // always block, for Icarus 12)

  always @(posedge clock) begin
    if (!reset_n) begin
      dp_active <= 0;
    end else if (dut.hready === 1) begin
      // A data phase ends: check it.
      if (dp_active && (dp_write || dp_addr >= 32'h2000_0000)) begin
        data = dp_write ? dut.hwdata : dut.hrdata;
        mask = lane_mask(dp_size, dp_addr[1:0]);
        $display("%s 0x%08h, %0d byte(s): address phase in cycle %0d, data phase ends in cycle %0d",
                 dp_write ? "write" : "read ", dp_addr, 1 << dp_size, dp_cycle, cycle);
        if (!dp_write) begin
          // Load 2 (perhaps not the first time, or started early).
          check("  read: haddr", dp_addr, 32'h2000_0008);
          check("  read: hsize", 32'(dp_size), 32'(3'b010));
          check("  read: hrdata, in its byte lanes", data & mask, 32'h1234_5678);
        end else if (seen >= NumWrites) begin
          $display("FAIL: an extra write (only %0d expected)", NumWrites);
          errors++;
        end else begin
          check($sformatf("  write %0d: haddr", seen + 1), dp_addr, exp_addr[seen]);
          check($sformatf("  write %0d: hsize", seen + 1), 32'(dp_size), 32'(exp_size[seen]));
          check($sformatf("  write %0d: hwdata, in its byte lanes", seen + 1), data & mask,
                exp_data[seen]);
          seen <= seen + 1;
        end
      end

      // An address phase ends: its data phase starts. It must be aligned
      // to its size, and no bigger than a word.
      dp_active <= (dut.htrans[1] === 1);
      dp_write  <= dut.hwrite;
      dp_addr   <= dut.haddr;
      dp_size   <= dut.hsize;
      dp_cycle  <= cycle;
      if (dut.htrans[1] === 1 &&
          !((dut.hprot === 4'b0011 || (dut.hprot === 4'b0010 && dut.hwrite === 0)) &&
            dut.hburst === 3'b000 && dut.hmastlock === 0)) begin
        $display("FAIL: cycle %0d: address phase at 0x%08h: hwrite %b, hprot %b, hburst %b, hmastlock %b",
                 cycle, dut.haddr, dut.hwrite, dut.hprot, dut.hburst, dut.hmastlock);
        errors++;
      end
      if (dut.htrans[1] === 1 &&
          (dut.hsize > 3'b010 || (dut.haddr & ((32'd1 << dut.hsize) - 1)) != 0)) begin
        $display("FAIL: cycle %0d: transfer of size %0d at 0x%08h (unaligned, or too big)",
                 cycle, dut.hsize, dut.haddr);
        errors++;
      end
    end
  end

  // ------------------------------------------------------------------
  // Run the program
  // ------------------------------------------------------------------

  localparam int MaxCycles = 200;
  bit done;

  initial begin
    // The program, as 32-bit words (each little-endian: the halfword at
    // the lower address is bits [15:0]). The rest of Code stays X; a core
    // can fetch it as long as it never runs it.
    dut.memory.code_array[0] = 32'h2000_0400;
    dut.memory.code_array[1] = 32'h0000_0009;
    dut.memory.code_array[2] = 32'h0600_2020;
    dut.memory.code_array[3] = 32'h6081_4903;
    dut.memory.code_array[4] = 32'h60c2_6882;
    dut.memory.code_array[5] = 32'h82c2_7442;
    dut.memory.code_array[6] = 32'h46c0_de00;
    dut.memory.code_array[7] = 32'h1234_5678;

    // Reset through one clock edge.
    reset_n = 0;
    @(posedge clock);
    #1;
    reset_n = 1;

    // Run until halt, looking in the middle of each cycle.
    done = 0;
    while (!done) begin
      @(negedge clock);
      if (halt === 1) begin
        $display("Halted in cycle %0d", cycle);
        done = 1;
      end else if (cycle == MaxCycles) begin
        $display("FAIL: no halt after %0d cycles", MaxCycles);
        errors++;
        done = 1;
      end else begin
        @(posedge clock);
      end
    end

    // End the halt cycle, as program_tb does. By then every store ahead of
    // the halt has finished its data phase: the last one may end at this
    // edge.
    @(posedge clock);
    #1;

    // Every write happened, and SRAM holds what was written.
    check("number of writes", 32'(seen), 32'(NumWrites));
    check("SRAM at 0x20000008", dut.memory.sram_array[2], 32'h1234_5678);
    check("SRAM at 0x2000000c", dut.memory.sram_array[3], 32'h1234_5678);
    check("SRAM byte at 0x20000011", 32'(dut.memory.sram_array[4][15:8]), 32'h78);
    check("SRAM halfword at 0x20000016", 32'(dut.memory.sram_array[5][31:16]), 32'h5678);

    // The verdict, in bold green or red (\033[...m are terminal color codes).
    if (errors == 0) begin
      $display("\033[1;32mALL TESTS PASSED\033[0m");
    end else begin
      $display("\033[1;31m%0d TEST(S) FAILED\033[0m", errors);
    end
    $finish;
  end

endmodule : manager_tb
