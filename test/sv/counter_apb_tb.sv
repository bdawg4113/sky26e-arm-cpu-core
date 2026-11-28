`timescale 1ns / 1ps
`default_nettype none

// NOTE: This testbench is largely written by Claude.

// The public test for your cycle counter, and the one it's graded on: APB
// register accesses, driven straight into cycle_counter, with no core and
// no bus bridge in the way. Run it with
//
//   just test counter_apb_tb
//
// It passes when every check passes (the last line says ALL TESTS
// PASSED). It checks the spec's basic behavior, with exact timing:
//
//   1. The website's timing figure: COUNT right after reset, and a write
//      to CLEAR in exactly the figure's cycles.
//   2. COUNT counting on, and a second CLEAR (written with 0).
//   3. Writes to COUNT are ignored.
//   4. Reads of CLEAR and of other offsets return 0, and reading CLEAR
//      doesn't clear.
//   5. Writes to other offsets don't change COUNT (COMPARE's, at +0x8,
//      is 0 here: it was 0 already).
//   6. A reset partway through, and COUNT counting up from it.
//   7. The compare interrupt (WK8): COMPARE and STATUS at reset, MATCH
//      and irq the cycle after COUNT == COMPARE, irq staying 1 until
//      MATCH is cleared (writing 1 to it; writing 0 leaves it), and no
//      match while ENABLE is 0. irq is ENABLE && MATCH.
//
// Every transfer here has at least one idle cycle (psel low) before it.
// It's not every case: a private counter testbench, also graded, tries
// more. Grading runs this file as we ship it, so put checks of your own in
// a copy (e.g. testbench/my_counter_tb.sv, with the module renamed to
// match); the apb_read and apb_write tasks are there for you to reuse, and
// read_at and write_at to run them in given cycles.
//
// Cycles are numbered as in the website's timing figure: reset_n is low
// in cycles 0 and 1, and cycle 2 is the first one with reset_n high, so
// COUNT is 0 in cycle 2, 1 in cycle 3, and so on.
//
// An APB transfer (AMBA APB, IHI 0024E, §3) takes at least two cycles:
//
//                 ____      ____      ____      ____
//   clock     ___/    \____/    \____/    \____/    \___
//                      _________ _________
//   psel      ________/  setup  X access  \__________
//                                _________
//   penable   __________________/         \__________
//
//   paddr,    --------< address and write data,      >---
//   pwrite,             held for the whole transfer
//   pwdata
//
// In the setup cycle psel is high and penable low; in the access cycle
// both are high. The transfer ends in the access cycle where pready is
// high (your counter's pready is always high, so that's the first one).
// A read's data (prdata) is taken in that access cycle, and a write
// takes effect at the end of it.
//
// So a read with its setup cycle in cycle n returns COUNT in cycle n + 1.
// A write to CLEAR with its setup cycle in cycle n makes COUNT 0 in cycle
// n + 2 (the cycle after its access cycle), 1 in cycle n + 3, and so on.

module counter_apb_tb;

  logic clock = 0;
  logic reset_n;
  always #5 clock = ~clock;  // a rising edge at 5, 15, 25, ...

  // The APB wires, driven by this testbench (it plays the bridge)
  logic        psel;
  logic        penable;
  logic        pwrite;
  logic [11:0] paddr;
  logic [31:0] pwdata;
  logic [31:0] prdata;
  logic        pready;
  logic        irq;

  cycle_counter dut (
      .clock  (clock),
      .reset_n(reset_n),
      .psel   (psel),
      .penable(penable),
      .pwrite (pwrite),
      .paddr  (paddr),
      .pwdata (pwdata),
      .prdata (prdata),
      .pready (pready),
      .irq    (irq)
  );

  // The cycle number, as in the website's figure: each rising edge starts
  // the next cycle, and the first rising edge starts cycle 0.
  int cycle = -1;
  always @(posedge clock) begin
    cycle <= cycle + 1;
  end

  int errors = 0;

  // ------------------------------------------------------------------
  // APB tasks
  // ------------------------------------------------------------------
  //
  // Each task is called just after a rising edge, and does one whole
  // transfer: its setup cycle starts at that edge. It returns just after
  // the rising edge that ends the transfer's last access cycle, so the
  // next transfer can start at once (back to back), or you can wait
  // first with @(posedge clock); #1;
  //
  // The testbench changes its inputs just after a rising edge (#1 later),
  // and looks at the counter's outputs in the middle of a cycle (just
  // after the falling edge), so nothing changes at the same moment as
  // the clock.

  // One APB transfer. `rdata` is prdata in the access cycle that ends it.
  // The counter must never hold pready low, so a low pready is a failure;
  // this waits for it anyway, for up to 16 access cycles, so the rest of
  // the test can go on.
  task automatic apb_transfer(input logic write, input logic [11:0] addr,
                              input logic [31:0] wdata, output logic [31:0] rdata);
    bit done;
    int waits;

    // The setup cycle
    psel    = 1;
    penable = 0;
    pwrite  = write;
    paddr   = addr;
    pwdata  = wdata;
    @(posedge clock);
    #1;

    // Access cycles, until pready is high (in the middle of the cycle).
    // A `done` flag rather than `break`: see milestones' Icarus quirks.
    penable = 1;
    done = 0;
    waits = 0;
    rdata = 'x;
    while (!done) begin
      @(negedge clock);
      #1;
      if (pready === 1) begin
        rdata = prdata;
        if (write) begin
          $display("  cycle %0d: wrote 0x%08h to 0x%03h", cycle, wdata, addr);
        end else begin
          $display("  cycle %0d: read 0x%08h from 0x%03h", cycle, prdata, addr);
        end
        done = 1;
      end else begin
        if (waits == 0) begin
          $display("FAIL: cycle %0d: pready is %b in an access cycle (it must always be 1)",
                   cycle, pready);
          errors++;
        end
        waits++;
        if (waits == 16) begin
          $display("FAIL: cycle %0d: gave up waiting for pready", cycle);
          errors++;
          done = 1;
        end
      end
      @(posedge clock);
      #1;
    end

    // Back to idle (the next transfer's setup cycle may start right here)
    psel    = 0;
    penable = 0;
  endtask

  task automatic apb_read(input logic [11:0] addr, output logic [31:0] rdata);
    apb_transfer(1'b0, addr, 32'h0, rdata);
  endtask

  task automatic apb_write(input logic [11:0] addr, input logic [31:0] wdata);
    logic [31:0] ignored;
    apb_transfer(1'b1, addr, wdata, ignored);
  endtask

  // Wait until just after the rising edge that starts cycle `n`. If cycle
  // `n` has already started, the transfer before took longer than it
  // should have (or a cycle number below is wrong): that's a failure,
  // since every check after it would be at the wrong cycle.
  task automatic wait_until_cycle(int n);
    if (cycle > n) begin
      $display("FAIL: wanted to start something in cycle %0d, but it's already cycle %0d",
               n, cycle);
      errors++;
    end
    while (cycle < n) begin
      @(posedge clock);
      #1;
    end
  endtask

  task automatic check(string what, logic [31:0] got, logic [31:0] expected);
    if (got === expected) begin
      $display("PASS: %s: %0d", what, got);
    end else begin
      $display("FAIL: %s: got %0d (0x%08h), expected %0d", what, got, got, expected);
      errors++;
    end
  endtask

  // A read with its setup cycle in cycle `setup` (so its access cycle is
  // setup + 1), checked against `expected`.
  task automatic read_at(int setup, logic [11:0] addr, logic [31:0] expected, string what);
    logic [31:0] data;
    wait_until_cycle(setup);
    apb_read(addr, data);
    check($sformatf("%s (read 0x%03h, access in cycle %0d)", what, addr, setup + 1), data,
          expected);
  endtask

  // A write with its setup cycle in cycle `setup`
  task automatic write_at(int setup, logic [11:0] addr, logic [31:0] wdata);
    wait_until_cycle(setup);
    apb_write(addr, wdata);
  endtask

  // Reset: reset_n low in cycles first .. first + n - 1, high after.
  task automatic reset_at(int first, int n);
    wait_until_cycle(first);
    $display("  cycles %0d to %0d: reset_n low", first, first + n - 1);
    reset_n = 0;
    wait_until_cycle(first + n);
    reset_n = 1;
  endtask

  // irq in the middle of cycle `n` (just after its falling edge), checked
  // against `expected`. Returns just after the rising edge that ends it.
  task automatic irq_at(int n, logic expected, string what);
    wait_until_cycle(n);
    @(negedge clock);
    #1;
    if (irq === expected) begin
      $display("PASS: %s: irq is %b in cycle %0d", what, irq, n);
    end else begin
      $display("FAIL: %s: irq is %b in cycle %0d, expected %b", what, irq, n, expected);
      errors++;
    end
    @(posedge clock);
    #1;
  endtask

  // If something hangs, stop rather than run forever.
  initial begin
    #100000;
    $display("FAIL: timed out (the test should take about 500 cycles)");
    $display("\033[1;31mTEST(S) FAILED\033[0m");
    $finish;
  end

  // ------------------------------------------------------------------
  // The test
  // ------------------------------------------------------------------

  initial begin
    // Nothing on the bus to start with
    psel    = 0;
    penable = 0;
    pwrite  = 0;
    paddr   = 0;
    pwdata  = 0;

    // Reset: low in cycles 0 and 1, high from cycle 2 on.
    reset_n = 0;
    wait_until_cycle(2);
    reset_n = 1;

    // 1. The website's figure. COUNT is 0 in cycle 2 (the first cycle with
    //    reset_n high), so 1 in cycle 3, the earliest a read can see it.
    //    The CLEAR has its setup in cycle 6 and access in cycle 7 (when
    //    COUNT is 5), so COUNT is 0 in cycle 8: 2 in cycle 10, 5 in 13.
    $display("1. The website's figure:");
    read_at(2, 12'h000, 32'd1, "COUNT right after reset");
    write_at(6, 12'h004, 32'h0000_0001);  // CLEAR: access in cycle 7
    read_at(9, 12'h000, 32'd2, "COUNT two cycles after CLEAR's access cycle");
    read_at(12, 12'h000, 32'd5, "COUNT five cycles after CLEAR's access cycle");

    // 2. Counting on (COUNT was 0 in cycle 8). Then CLEAR again, with 0
    //    (any value clears): access in cycle 45, so COUNT is 0 in 46.
    $display("2. Counting on, and CLEAR with 0:");
    read_at(19, 12'h000, 32'd12, "COUNT, counting on from the CLEAR");
    read_at(39, 12'h000, 32'd32, "COUNT, still counting");
    write_at(44, 12'h004, 32'h0000_0000);  // CLEAR: access in cycle 45
    read_at(49, 12'h000, 32'd4, "COUNT after a CLEAR with 0");

    // 3. COUNT is read-only: writes to it change nothing (COUNT was 0 in
    //    cycle 46).
    $display("3. Writes to COUNT are ignored:");
    write_at(54, 12'h000, 32'h0000_0000);
    read_at(57, 12'h000, 32'd12, "COUNT after writing 0 to it");
    write_at(60, 12'h000, 32'h1234_5678);
    read_at(63, 12'h000, 32'd18, "COUNT after writing 0x12345678 to it");

    // 4. CLEAR is write-only, and the unused offsets read 0 (and so does
    //    COMPARE, at +0x8: it resets to 0).
    //    Reading CLEAR doesn't clear (COUNT was 0 in cycle 46).
    $display("4. Reads of CLEAR, COMPARE (still 0) and unused offsets return 0:");
    read_at(70, 12'h004, 32'd0, "reading CLEAR");
    read_at(73, 12'h000, 32'd28, "COUNT after reading CLEAR (no clear)");
    read_at(76, 12'h008, 32'd0, "reading COMPARE (0, as at reset)");
    read_at(79, 12'h010, 32'd0, "reading an unused offset");
    read_at(82, 12'h100, 32'd0, "reading an unused offset");
    read_at(85, 12'h104, 32'd0, "reading an unused offset");
    read_at(88, 12'h800, 32'd0, "reading an unused offset");
    read_at(91, 12'hffc, 32'd0, "reading an unused offset");
    read_at(94, 12'h000, 32'd49, "COUNT after all those reads");

    // 5. Writes anywhere but CLEAR don't change COUNT (COUNT was 0 in cycle
    //    46; the write to COMPARE, at +0x8, writes the 0 it holds).
    $display("5. Writes to other offsets don't change COUNT:");
    write_at(100, 12'h008, 32'h0000_0000);
    write_at(103, 12'h010, 32'h0000_0000);
    write_at(106, 12'h014, 32'hffff_ffff);
    write_at(109, 12'h104, 32'h0000_0001);
    write_at(112, 12'h804, 32'h0000_0000);
    write_at(115, 12'hffc, 32'h0000_0000);
    read_at(118, 12'h000, 32'd73, "COUNT after writes to other offsets");

    // 6. A reset partway through: reset_n low in cycles 125 and 126, so
    //    COUNT is 0 in cycle 127, and counts up from there.
    $display("6. A reset partway through:");
    reset_at(125, 2);
    read_at(127, 12'h000, 32'd1, "COUNT right after the reset");
    read_at(130, 12'h000, 32'd4, "COUNT, counting up from the reset");
    read_at(140, 12'h000, 32'd14, "COUNT, still counting");
    read_at(160, 12'h000, 32'd34, "COUNT, still counting");

    // 7. The compare interrupt. COUNT was 0 in cycle 127, so it's n - 127
    //    in cycle n. COMPARE and STATUS are 0 after the reset.
    $display("7. The compare interrupt:");
    read_at(164, 12'h008, 32'd0, "COMPARE after reset");
    read_at(167, 12'h00c, 32'd0, "STATUS after reset");
    irq_at(170, 1'b0, "after reset");
    //    COMPARE = 200: COUNT is 200 in cycle 327. ENABLE from cycle 177.
    write_at(171, 12'h008, 32'd200);       // access in cycle 172
    read_at(174, 12'h008, 32'd200, "COMPARE after writing 200");
    write_at(176, 12'h00c, 32'h0000_0001); // ENABLE: access in cycle 177
    read_at(179, 12'h00c, 32'd1, "STATUS: ENABLE, no MATCH yet");
    irq_at(327, 1'b0, "the cycle COUNT == COMPARE");
    irq_at(328, 1'b1, "the cycle after (MATCH is a flip-flop)");
    read_at(331, 12'h00c, 32'd3, "STATUS: ENABLE and MATCH");
    irq_at(340, 1'b1, "still (it's level-sensitive)");
    //    Writing ENABLE again with MATCH's bit 0 leaves MATCH.
    write_at(342, 12'h00c, 32'h0000_0001);
    irq_at(345, 1'b1, "after writing STATUS with MATCH's bit 0");
    //    Writing 1 to MATCH clears it (ENABLE stays 1): irq 0 from the
    //    cycle after the access cycle.
    write_at(348, 12'h00c, 32'h0000_0003); // access in cycle 349
    irq_at(350, 1'b0, "after clearing MATCH");
    read_at(352, 12'h00c, 32'd1, "STATUS after clearing MATCH");
    //    No match while ENABLE is 0: COMPARE = 260 (COUNT is 260 in
    //    cycle 387), with ENABLE 0 then.
    write_at(355, 12'h00c, 32'h0000_0000); // ENABLE 0: access in 356
    write_at(358, 12'h008, 32'd260);
    irq_at(388, 1'b0, "no match while ENABLE is 0");
    read_at(390, 12'h00c, 32'd0, "STATUS: no MATCH");
    //    irq is ENABLE && MATCH: a match, then ENABLE 0 (MATCH stays).
    write_at(393, 12'h008, 32'd300);       // COUNT is 300 in cycle 427
    write_at(396, 12'h00c, 32'h0000_0001); // ENABLE: access in 397
    irq_at(428, 1'b1, "the cycle after the match");
    write_at(430, 12'h00c, 32'h0000_0000); // ENABLE 0: access in 431
    irq_at(432, 1'b0, "ENABLE 0 (MATCH is still 1)");
    read_at(434, 12'h00c, 32'd2, "STATUS: MATCH without ENABLE");

    // The verdict, in bold green or red (\033[...m are terminal color codes).
    if (errors == 0) begin
      $display("\033[1;32mALL TESTS PASSED\033[0m");
    end else begin
      $display("\033[1;31m%0d TEST(S) FAILED\033[0m", errors);
    end
    $finish;
  end

endmodule : counter_apb_tb
