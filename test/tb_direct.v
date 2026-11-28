`default_nettype none
`timescale 1ns / 1ps

/* The CPU core wired straight to the memory system, without the pins: the
   week 8 timing. `make direct` runs every program on it, including the ones
   whose pass bounds depend on how long a bus access takes. Signal names match
   tb.v, so test.py works on both.
*/
module direct_core (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [2:0]  irq,
    output wire        halt,
    output wire [31:0] haddr,
    output wire [1:0]  htrans,
    output wire        hwrite,
    output wire [2:0]  hsize,
    output wire [3:0]  hprot,
    output wire [31:0] hwdata,
    input  wire [31:0] hrdata,
    input  wire        hready,
    input  wire        hresp
);
  wire [31:0] pc;

  cpu_core cpu (
      .clock(clk), .reset_n(rst_n), .halt_o(halt), .pc_o(pc),
      .haddr_o(haddr), .htrans_o(htrans), .hwrite_o(hwrite), .hsize_o(hsize),
      .hburst_o(), .hprot_o(hprot), .hmastlock_o(), .hwdata_o(hwdata),
      .hrdata_i(hrdata), .hready_i(hready), .hresp_i(hresp), .irq_i(irq)
  );
endmodule

module tb_direct ();

  initial begin
    if ($test$plusargs("WAVES")) begin
      $dumpfile("tb_direct.fst");
      $dumpvars(0, tb_direct);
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

  wire        counter_irq, halt;
  wire [5:0]  leds;
  wire [31:0] haddr, hwdata, hrdata;
  wire [1:0]  htrans;
  wire        hwrite, hready, hresp;
  wire [2:0]  hsize;
  wire [3:0]  hprot;
  wire [7:0]  uio_out = {1'b0, halt, 6'b0};
  wire        _unused = &{ena, 1'b0};   // test.py drives it, as on tb.v

  direct_core user_project (
      .clk(clk), .rst_n(rst_n), .irq({irq2, counter_irq, irq0}), .halt(halt),
      .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize), .hprot(hprot),
      .hwdata(hwdata), .hrdata(hrdata), .hready(hready), .hresp(hresp)
  );

  host_system #(.DIRECT(1)) system (
      .clock(clk), .reset_n(host_reset_n),
      .tx(8'b0), .req(1'b0), .rx(), .ready(), .err(), .delay(host_delay),
      .counter_irq(counter_irq), .leds(leds),
      .d_haddr(haddr), .d_htrans(htrans), .d_hwrite(hwrite), .d_hsize(hsize), .d_hprot(hprot),
      .d_hwdata(hwdata), .d_hrdata(hrdata), .d_hready(hready), .d_hresp(hresp)
  );

endmodule
