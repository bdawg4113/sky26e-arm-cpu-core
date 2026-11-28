`timescale 1ns / 1ps
`default_nettype none

// The FPGA end of the pin bus (see src/ahb_pin_bridge.sv): collects the bytes
// of a transaction, runs it as one AHB-Lite transfer (as manager), and sends
// the answer back. Synthesizable, so it can be the start of the FPGA design.
//
// `delay` adds that many wait cycles in front of every answer byte (the
// testbench uses it to change the chip's bus timing).

module link_host
  import ahb_pkg::*;
(
  input  logic        clock,
  input  logic        reset_n,

  // pins, named from the chip's side
  input  logic  [7:0] tx,        // chip -> host
  input  logic        req,
  output logic  [7:0] rx,        // host -> chip
  output logic        ready,
  output logic        err,

  input  logic  [7:0] delay,

  // AHB-Lite manager
  output logic [31:0] haddr,
  output logic  [1:0] htrans,
  output logic        hwrite,
  output logic  [2:0] hsize,
  output logic  [3:0] hprot,
  output logic [31:0] hwdata,
  input  logic [31:0] hrdata,
  input  logic        hready,
  input  logic        hresp
);

  typedef enum logic [2:0] {IDLE, ADDR, WDATA, AHB_A, AHB_D, ANSWER, DRAIN} state_t;
  state_t state;

  logic        write, fetch;
  logic  [1:0] size;
  logic  [1:0] count;
  logic  [7:0] waited;
  logic [31:0] addr, wdata, rdata;
  logic        failed;

  logic [1:0] lane, last_count;
  logic       last_byte;
  assign last_count = (size == 2'b00) ? 2'd0 : (size == 2'b01) ? 2'd1 : 2'd3;
  assign lane       = addr[1:0] + count;
  assign last_byte  = (count == last_count);

  assign haddr  = addr;
  assign htrans = (state == AHB_A) ? HtransNonseq : HtransIdle;
  assign hwrite = write;
  assign hsize  = {1'b0, size};
  assign hprot  = fetch ? HprotPrivileged : (HprotPrivileged | HprotData);
  assign hwdata = wdata;

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      state  <= IDLE;
      count  <= 2'd0;
      waited <= 8'd0;
      write  <= 1'b0;
      fetch  <= 1'b0;
      size   <= 2'b00;
      addr   <= '0;
      wdata  <= '0;
      rdata  <= '0;
      failed <= 1'b0;
      ready  <= 1'b0;
      err    <= 1'b0;
      rx     <= 8'h00;
    end else begin
      ready <= 1'b0;
      err   <= 1'b0;
      case (state)
        IDLE: if (req === 1'b1) begin
          write <= tx[7];
          fetch <= tx[6];
          size  <= tx[5:4];
          count <= 2'd0;
          wdata <= '0;
          state <= ADDR;
        end
        ADDR: begin
          addr[{count, 3'b000} +: 8] <= tx;
          count <= count + 2'd1;
          if (count == 2'd3) begin
            if (write) state <= WDATA;
            else       state <= AHB_A;
          end
        end
        WDATA: begin
          wdata[{lane, 3'b000} +: 8] <= tx;
          if (last_byte) begin
            count <= 2'd0;
            state <= AHB_A;
          end else begin
            count <= count + 2'd1;
          end
        end
        AHB_A: if (hready) state <= AHB_D;
        AHB_D: if (hready) begin
          rdata  <= hrdata;
          failed <= hresp;
          waited <= 8'd0;
          count  <= 2'd0;
          state  <= ANSWER;
        end
        ANSWER: begin
          if (waited < delay) begin
            waited <= waited + 8'd1;
          end else begin
            waited <= 8'd0;
            ready  <= 1'b1;
            err    <= failed;
            rx     <= rdata[{lane, 3'b000} +: 8];
            if (failed || write || last_byte) state <= DRAIN;
            else count <= count + 2'd1;
          end
        end
        // wait for the chip to drop req
        DRAIN: if (req === 1'b0) state <= IDLE;
        default: state <= IDLE;
      endcase
    end
  end

endmodule : link_host

`default_nettype wire
