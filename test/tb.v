`default_nettype none
`timescale 1ns / 1ps

/* The chip, wired to the off-chip system (test/host/) the way an FPGA would be.
   test.py drives clk, rst_n, the two external interrupts and the host's delay.
*/
module tb ();

  // Dump the waveform only when asked (make WAVES=1): a full run is long.
  initial begin
    if ($test$plusargs("WAVES")) begin
      $dumpfile("tb.fst");
      $dumpvars(0, tb);
    end
    #1;
  end

  reg clk;
  reg rst_n;
  reg ena;
  reg irq0;
  reg irq2;
  reg host_reset_n;
  reg [7:0] host_delay;

  wire [7:0] ui_in;
  wire [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;
  wire       host_ready, host_err, counter_irq;
  wire [5:0] leds;
`ifdef GL_TEST
  wire VPWR = 1'b1;
  wire VGND = 1'b0;
`endif

  assign uio_in = {2'b00, irq2, counter_irq, irq0, host_err, host_ready, 1'b0};

  tt_um_bdawg4113_armv6m user_project (

      // Include power ports for the Gate Level test:
`ifdef GL_TEST
      .VPWR(VPWR),
      .VGND(VGND),
`endif

      .ui_in  (ui_in),    // Dedicated inputs
      .uo_out (uo_out),   // Dedicated outputs
      .uio_in (uio_in),   // IOs: Input path
      .uio_out(uio_out),  // IOs: Output path
      .uio_oe (uio_oe),   // IOs: Enable path (active high: 0=input, 1=output)
      .ena    (ena),      // enable - goes high when design is selected
      .clk    (clk),      // clock
      .rst_n  (rst_n)     // not reset
  );

  host_system system (
      .clock      (clk),
      .reset_n    (host_reset_n),
      .tx         (uo_out),
      .req        (uio_out[0]),
      .rx         (ui_in),
      .ready      (host_ready),
      .err        (host_err),
      .delay      (host_delay),
      .counter_irq(counter_irq),
      .leds       (leds),
      .d_haddr    (32'b0),
      .d_htrans   (2'b0),
      .d_hwrite   (1'b0),
      .d_hsize    (3'b0),
      .d_hprot    (4'b0),
      .d_hwdata   (32'b0),
      .d_hrdata   (),
      .d_hready   (),
      .d_hresp    ()
  );

endmodule
