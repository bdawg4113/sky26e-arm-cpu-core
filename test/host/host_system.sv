`timescale 1ns / 1ps
`default_nettype none

// Everything off the chip: the link host, and behind it the week 8 AHB-Lite
// system (memory, the APB bridge, the LEDs and the cycle counter).

module host_system
  import ahb_pkg::*;
#(
  parameter int CODE_SIZE = 1024,
  parameter int SRAM_SIZE = 1024,
  // 1: the bus comes straight from the d_* ports, without the pins (the
  // `make direct` testbench). 0: from the link host.
  parameter bit DIRECT = 0
) (
  input  logic       clock,
  input  logic       reset_n,

  // pins, named from the chip's side
  input  logic [7:0] tx,
  input  logic       req,
  output logic [7:0] rx,
  output logic       ready,
  output logic       err,

  input  logic [7:0] delay,         // extra cycles per answer byte
  output logic       counter_irq,   // IRQ1
  output logic [5:0] leds,

  // the CPU's own AHB-Lite bus, used only with DIRECT
  input  logic [31:0] d_haddr,
  input  logic  [1:0] d_htrans,
  input  logic        d_hwrite,
  input  logic  [2:0] d_hsize,
  input  logic  [3:0] d_hprot,
  input  logic [31:0] d_hwdata,
  output logic [31:0] d_hrdata,
  output logic        d_hready,
  output logic        d_hresp
);

  logic [31:0] haddr, hwdata, hrdata;
  logic  [1:0] htrans;
  logic        hwrite, hready, hresp;
  logic  [2:0] hsize;
  logic  [3:0] hprot;

  logic [31:0] l_haddr, l_hwdata;
  logic  [1:0] l_htrans;
  logic        l_hwrite;
  logic  [2:0] l_hsize;
  logic  [3:0] l_hprot;

  assign haddr    = DIRECT ? d_haddr  : l_haddr;
  assign htrans   = DIRECT ? d_htrans : l_htrans;
  assign hwrite   = DIRECT ? d_hwrite : l_hwrite;
  assign hsize    = DIRECT ? d_hsize  : l_hsize;
  assign hprot    = DIRECT ? d_hprot  : l_hprot;
  assign hwdata   = DIRECT ? d_hwdata : l_hwdata;
  assign d_hrdata = hrdata;
  assign d_hready = hready;
  assign d_hresp  = hresp;

  link_host link (
    .clock(clock), .reset_n(reset_n),
    .tx(tx), .req(req), .rx(rx), .ready(ready), .err(err), .delay(delay),
    .haddr(l_haddr), .htrans(l_htrans), .hwrite(l_hwrite), .hsize(l_hsize), .hprot(l_hprot),
    .hwdata(l_hwdata), .hrdata(hrdata), .hready(hready), .hresp(hresp)
  );

  logic        hsel_mem, hreadyout_mem, hresp_mem;
  logic [31:0] hrdata_mem;
  logic        hsel_apb, hreadyout_apb, hresp_apb;
  logic [31:0] hrdata_apb;

  ahb_interconnect bus (
    .clock(clock), .reset_n(reset_n),
    .haddr(haddr), .htrans(htrans), .hready(hready), .hresp(hresp), .hrdata(hrdata),
    .hsel_mem(hsel_mem), .hsel_apb(hsel_apb),
    .hreadyout_mem(hreadyout_mem), .hresp_mem(hresp_mem), .hrdata_mem(hrdata_mem),
    .hreadyout_apb(hreadyout_apb), .hresp_apb(hresp_apb), .hrdata_apb(hrdata_apb)
  );

  ahb_mem #(.CODE_SIZE(CODE_SIZE), .SRAM_SIZE(SRAM_SIZE)) memory (
    .clock(clock), .reset_n(reset_n),
    .hsel(hsel_mem), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
    .hwdata(hwdata), .hready(hready),
    .hreadyout(hreadyout_mem), .hresp(hresp_mem), .hrdata(hrdata_mem)
  );

  logic [11:0] paddr;
  logic        penable, pwrite;
  logic [31:0] pwdata;
  logic        psel_led, pready_led, psel_counter, pready_counter;
  logic [31:0] prdata_led, prdata_counter;

  ahb_to_apb apb_bridge (
    .clock(clock), .reset_n(reset_n),
    .hsel(hsel_apb), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hwdata(hwdata),
    .hready(hready),
    .hreadyout(hreadyout_apb), .hresp(hresp_apb), .hrdata(hrdata_apb),
    .paddr(paddr), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
    .psel_led(psel_led), .prdata_led(prdata_led), .pready_led(pready_led),
    .psel_counter(psel_counter), .prdata_counter(prdata_counter),
    .pready_counter(pready_counter)
  );

  led_apb led (
    .clock(clock), .reset_n(reset_n),
    .psel(psel_led), .penable(penable), .pwrite(pwrite), .pwdata(pwdata),
    .prdata(prdata_led), .pready(pready_led), .leds(leds)
  );

  cycle_counter counter (
    .clock(clock), .reset_n(reset_n),
    .psel(psel_counter), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
    .prdata(prdata_counter), .pready(pready_counter), .irq(counter_irq)
  );

endmodule : host_system

`default_nettype wire
