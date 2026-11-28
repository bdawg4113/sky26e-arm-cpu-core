`timescale 1ns / 1ps
`default_nettype none

// Mostly Claude generated but I wanted to see if there were any extreme test cases I couldn't think of that Claude thinks 
// may or may not be tested for in the counter I wrote 

// claude wrote the testbench, but some test cases I thought of that Claude also thought of were: 

// 1. What if pready was set to low in one cycle but high in all other cycles 
// 2. What if you set psel low with either penable or pwrite high - nothing should happen if psel was low (and my code should reflect this correctly) 
// 3. What if you assert a reset during an access cycle - reset and CLEAR must be inputs such that COUNT is 0 afterwards, which should be covered since if reset = 0, then count also gets reset to 0 
// 4. When COUNT at its max possible value - 0xFFFF... it must be reset to 00000... in the cycle right afterwards, so make sure that it goes to 0000... and not 0000...1. Claude checked this by reaching 2^32 value and seeing if it wrapped around. It did 

// Claude thought of these test cases: 

//
//   A. COUNT wrapping from 0xFFFF_FFFF to 0
//   B. Back-to-back transfers, with no idle cycle between them
//   C. CLEAR next to reads and to another CLEAR
//   D. A setup cycle alone (penable low) does not CLEAR
//   E. penable and pwrite without psel do nothing
//   F. CLEAR with any write data                   
//   G. A one-cycle reset, and a reset in a CLEAR's access cycle
//   H. pready is high in every cycle (checked all the time)
//   I. A random run of transfers, idle gaps and resets, checked against a
//      model of the counter written in this testbench
//
// Cycles are numbered as in the website's figure (see counter_apb_tb.sv):
// COUNT is 0 in the first cycle with reset_n high. A read with its setup
// in cycle n sees COUNT as it is in cycle n + 1. To get COUNT near the
// wrap without waiting 2^32 cycles, the test sets dut.count directly,
// just after a rising edge.

module counter_extreme_cases;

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

  cycle_counter dut (
      .clock  (clock),
      .reset_n(reset_n),
      .psel   (psel),
      .penable(penable),
      .pwrite (pwrite),
      .paddr  (paddr),
      .pwdata (pwdata),
      .prdata (prdata),
      .pready (pready)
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

  // If something hangs, stop rather than run forever.
  initial begin
    #400000;
    $display("FAIL: timed out (the test should take about 1500 cycles)");
    $display("\033[1;31mTEST(S) FAILED\033[0m");
    $finish;
  end


  // ------------------------------------------------------------------
  // H. pready must be high all the time
  // ------------------------------------------------------------------
  always @(negedge clock) begin
    if (pready !== 1'b1) begin
      $display("FAIL: cycle %0d: pready is %b (it must always be 1)", cycle, pready);
      errors++;
    end
  end

  // ------------------------------------------------------------------
  // A model of the counter, for the random run. It follows the spec, not
  // the RTL: reset or a CLEAR's access cycle makes COUNT 0 in the next
  // cycle, otherwise COUNT goes up by one.
  // ------------------------------------------------------------------
  logic [31:0] model_count;
  logic        model_on = 0;   // the check is on once the model has been reset

  always @(posedge clock) begin
    if (!reset_n) begin
      model_count <= 32'h0;
      model_on    <= 1'b1;
    end else if (psel && penable && pwrite && paddr == 12'h004) begin
      model_count <= 32'h0;
    end else begin
      model_count <= model_count + 32'd1;
    end
  end

  // Every read's access cycle (middle of the cycle): prdata must be
  // COUNT at offset 0 and 0 anywhere else. Only on when `scoreboard_on`.
  bit scoreboard_on = 0;
  int scoreboard_reads = 0;

  always @(negedge clock) begin
    if (scoreboard_on && model_on && psel && penable && !pwrite) begin
      scoreboard_reads++;
      if (prdata !== ((paddr == 12'h000) ? model_count : 32'h0)) begin
        $display("FAIL: cycle %0d: read of 0x%03h returned 0x%08h, expected 0x%08h", cycle,
                 paddr, prdata, (paddr == 12'h000) ? model_count : 32'h0);
        errors++;
      end
    end
  end

  // ------------------------------------------------------------------
  // The tests
  // ------------------------------------------------------------------

  logic [31:0] d;
  logic [31:0] wrap_to;

  initial begin
    psel    = 0;
    penable = 0;
    pwrite  = 0;
    paddr   = 0;
    pwdata  = 0;

    // Reset: low in cycles 0 and 1, high from cycle 2 on.
    reset_n = 0;
    wait_until_cycle(2);
    reset_n = 1;

    // A. Wrap-around. dut.count is set just after the edge that starts the
    //    cycle, so COUNT has that value in that cycle.
    $display("A. COUNT wraps from 0xFFFFFFFF to 0:");
    wait_until_cycle(5);
    dut.count = 32'hFFFF_FFFE;                       // COUNT in cycle 5
    read_at(5, 12'h000, 32'hFFFF_FFFF, "COUNT just before the wrap (cycle 6)");
    read_at(7, 12'h000, 32'd1, "COUNT after the wrap (0 in cycle 7, 1 in cycle 8)");
    wait_until_cycle(12);
    dut.count = 32'hFFFF_FFFF;                       // COUNT in cycle 12
    read_at(12, 12'h000, 32'd0, "COUNT right after the wrap (cycle 13)");
    // A CLEAR whose access cycle is where COUNT would wrap: either way COUNT is 0.
    wait_until_cycle(20);
    dut.count = 32'hFFFF_FFFE;                       // 0xFFFFFFFF in cycle 21
    write_at(20, 12'h004, 32'h0);                    // access in cycle 21
    read_at(22, 12'h000, 32'd1, "COUNT after a CLEAR at the wrap (0 in cycle 22)");

    // B. Back-to-back transfers: the next setup cycle follows the last
    //    access cycle at once, so reads are two cycles apart.
    $display("B. Back-to-back reads:");
    write_at(28, 12'h004, 32'h0);                    // access 29, COUNT 0 in cycle 30
    wait_until_cycle(30);
    apb_read(12'h000, d);  check("first back-to-back read (access in 31)", d, 32'd1);
    apb_read(12'h000, d);  check("second back-to-back read (access in 33)", d, 32'd3);
    apb_read(12'h000, d);  check("third back-to-back read (access in 35)", d, 32'd5);
    apb_read(12'h004, d);  check("back-to-back read of CLEAR (access in 37)", d, 32'd0);
    apb_read(12'h000, d);  check("COUNT after reading CLEAR (access in 39)", d, 32'd9);

    // C. CLEAR next to reads and to another CLEAR
    $display("C. CLEAR next to other transfers:");
    wait_until_cycle(40);
    apb_write(12'h004, 32'h0);                       // setup 40, access 41, COUNT 0 in 42
    apb_read(12'h000, d);  check("read right after a CLEAR (access in 43)", d, 32'd1);
    apb_write(12'h004, 32'h0);                       // setup 44, access 45
    apb_write(12'h004, 32'h0);                       // setup 46, access 47, COUNT 0 in 48
    apb_read(12'h000, d);  check("read right after two CLEARs (access in 49)", d, 32'd1);
    apb_read(12'h000, d);
    apb_write(12'h004, 32'h0);                       // setup 52, access 53, COUNT 0 in 54
    apb_write(12'h000, 32'h0);                       // a write to COUNT: ignored
    apb_read(12'h000, d);  check("read after a CLEAR then a write to COUNT (access in 57)", d, 32'd3);

    // D. A setup cycle alone does not CLEAR (COUNT 0 in cycle 54)
    $display("D. A setup cycle alone does not CLEAR:");
    wait_until_cycle(60);
    psel = 1; penable = 0; pwrite = 1; paddr = 12'h004; pwdata = 32'h0;
    @(posedge clock); #1;                            // cycle 61
    psel = 0; penable = 0; pwrite = 0;
    read_at(64, 12'h000, 32'd11, "COUNT after a lone setup cycle to CLEAR (access in 65)");

    // E. penable and pwrite without psel do nothing
    $display("E. Without psel, nothing happens:");
    wait_until_cycle(70);
    psel = 0; penable = 1; pwrite = 1; paddr = 12'h004; pwdata = 32'h0;
    @(posedge clock); #1;
    @(posedge clock); #1;                            // cycle 72
    penable = 0; pwrite = 0;
    read_at(80, 12'h000, 32'd27, "COUNT after penable and pwrite without psel (access in 81)");

    // F. CLEAR with any write data
    $display("F. CLEAR with any data:");
    write_at(90, 12'h004, 32'hFFFF_FFFF);            // access 91, COUNT 0 in 92
    read_at(92, 12'h000, 32'd1, "COUNT after CLEAR with 0xFFFFFFFF (access in 93)");
    write_at(94, 12'h004, 32'hDEAD_BEEF);            // access 95, COUNT 0 in 96
    read_at(96, 12'h000, 32'd1, "COUNT after CLEAR with 0xDEADBEEF (access in 97)");

    // G. Reset: one cycle low, then low in a CLEAR's access cycle
    $display("G. Resets:");
    reset_at(100, 1);                                // low in 100, COUNT 0 in 101
    read_at(101, 12'h000, 32'd1, "COUNT after a one-cycle reset (access in 102)");
    wait_until_cycle(110);
    psel = 1; penable = 0; pwrite = 1; paddr = 12'h004; pwdata = 32'h0;   // setup 110
    @(posedge clock); #1;
    penable = 1; reset_n = 0;                        // access 111, with reset
    @(posedge clock); #1;
    psel = 0; penable = 0; pwrite = 0; reset_n = 1;  // cycle 112: COUNT 0
    read_at(112, 12'h000, 32'd1, "COUNT after a reset in a CLEAR's access cycle (access in 113)");
    // Reset while COUNT is high (cycle 119 sets it, then reset)
    wait_until_cycle(118);
    dut.count = 32'hFFFF_FF00;
    reset_at(119, 2);                                // low in 119, 120; COUNT 0 in 121
    read_at(121, 12'h000, 32'd1, "COUNT after reset when it was high (access in 122)");

    // I. A random run, checked against the model
    $display("I. Random transfers, gaps and resets:");
    scoreboard_on = 1;
    repeat (400) begin
      int kind, gap;
      kind = $urandom_range(0, 99);
      gap  = $urandom_range(0, 3);
      repeat (gap) begin @(posedge clock); #1; end
      if (kind < 40)        apb_read(12'h000, d);                          // COUNT
      else if (kind < 55)   apb_write(12'h004, $urandom());                // CLEAR
      else if (kind < 65)   apb_read(12'h004, d);                          // CLEAR (reads 0)
      else if (kind < 75)   apb_read($urandom_range(12'h008, 12'hFFC), d); // other offset
      else if (kind < 85)   apb_write($urandom_range(12'h008, 12'hFFC), $urandom()); // ignored
      else if (kind < 92)   apb_write(12'h000, $urandom());                // COUNT: ignored
      else if (kind < 96) begin                                            // wrap
        wrap_to = 32'hFFFF_FFFF - $urandom_range(0, 5);
        dut.count   = wrap_to;       // set COUNT in the counter and in the model
        model_count = wrap_to;
        apb_read(12'h000, d);
      end else begin                                                       // a reset
        reset_n = 0;
        @(posedge clock); #1;
        reset_n = 1;
      end
    end
    scoreboard_on = 0;
    $display("  the model checked %0d reads", scoreboard_reads);
    if (scoreboard_reads < 100) begin
      $display("FAIL: the random run made only %0d reads", scoreboard_reads);
      errors++;
    end

    if (errors == 0) begin
      $display("\033[1;32mALL TESTS PASSED\033[0m");
    end else begin
      $display("\033[1;31m%0d TEST(S) FAILED\033[0m", errors);
    end
    $finish;
  end

endmodule : counter_extreme_cases
