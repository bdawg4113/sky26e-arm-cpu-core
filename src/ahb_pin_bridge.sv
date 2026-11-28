`timescale 1ns / 1ps
`default_nettype none

// AHB-Lite subordinate that carries the CPU's bus over the Tiny Tapeout pins.
// Memory and peripherals sit off chip (an FPGA); this module turns each AHB
// transfer into bytes, one byte per clock.
//
// One transaction:
//
//   req   ____/^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^\______
//   tx    ----< CMD >< A0 >< A1 >< A2 >< A3 >< W0 .. Wn >------------
//   ready _________________________________________/^\___/^\________
//
//   CMD   [7] write, [6] instruction fetch, [5:4] size (0, 1, 2 = 1, 2, 4
//         bytes), [3:0] zero
//   A0-A3 the address, low byte first
//   Wn    write data, only the bytes the size covers, low address first
//
// Then the chip waits. The host answers with one cycle of `ready` per read
// byte (on rx, low address first), or a single cycle for a write. `ready`
// together with `err` ends the transaction with a bus error. The host may
// take any number of cycles before and between its answers, and must not
// raise `ready` before it has received the last byte the chip sends.
// `req` is low for at least one cycle between transactions.
//
// rx, ready and err are registered once on the way in.

module ahb_pin_bridge
  import ahb_pkg::*;
(
  input  logic        clock,
  input  logic        reset_n,

  // AHB-Lite, from the CPU's manager
  input  logic [31:0] haddr_i,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic  [1:0] htrans_i,   // only bit 1 matters
  input  logic  [2:0] hsize_i,    // only bytes, halfwords and words exist
  input  logic  [3:0] hprot_i,    // only bit 0 (data, not fetch) matters
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic        hwrite_i,
  input  logic [31:0] hwdata_i,
  output logic [31:0] hrdata_o,
  output logic        hready_o,
  output logic        hresp_o,

  // pins
  output logic  [7:0] tx_o,
  output logic        req_o,
  input  logic  [7:0] rx_i,
  input  logic        ready_i,
  input  logic        err_i
);

  typedef enum logic [2:0] {IDLE, CMD, ADDR, WDATA, WAIT, DONE, ERR1, ERR2} state_t;
  state_t state;

  logic [31:0] addr;
  logic        write, fetch;
  logic  [1:0] size;
  logic  [1:0] count;       // byte number within the address or the data
  logic [31:0] rdata;

  // input registers
  logic [7:0] rx_q;
  logic       ready_q, err_q;

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      ready_q <= 1'b0;
      err_q   <= 1'b0;
    end else begin
      ready_q <= ready_i;
      err_q   <= err_i;
    end
  end

  always_ff @(posedge clock) rx_q <= rx_i;

  logic       start, last_byte;
  logic [1:0] lane, last_count;

  assign hready_o = (state == IDLE) || (state == DONE) || (state == ERR2);
  assign hresp_o  = (state == ERR1) || (state == ERR2);
  assign hrdata_o = rdata;
  assign start    = hready_o && htrans_i[1];

  // bytes in this transfer, minus one, and the byte lane of the current byte
  assign last_count = (size == 2'b00) ? 2'd0 : (size == 2'b01) ? 2'd1 : 2'd3;
  assign lane       = addr[1:0] + count;
  assign last_byte  = (count == last_count);

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      state <= IDLE;
      count <= 2'd0;
      write <= 1'b0;
      fetch <= 1'b0;
      size  <= 2'b00;
    end else if (start) begin
      state <= CMD;
      count <= 2'd0;
      write <= hwrite_i;
      fetch <= !hprot_i[0];
      size  <= hsize_i[1:0];
    end else begin
      case (state)
        CMD: state <= ADDR;
        ADDR: begin
          count <= count + 2'd1;     // wraps back to 0 after the last byte
          if (count == 2'd3) begin
            if (write) state <= WDATA;
            else       state <= WAIT;
          end
        end
        WDATA: begin
          if (last_byte) begin
            state <= WAIT;
            count <= 2'd0;
          end else begin
            count <= count + 2'd1;
          end
        end
        WAIT: begin
          if (ready_q) begin
            if (err_q)                    state <= ERR1;
            else if (write || last_byte)  state <= DONE;
            else                          count <= count + 2'd1;
          end
        end
        ERR1: state <= ERR2;
        DONE, ERR2: state <= IDLE;
        default: ;
      endcase
    end
  end

  always_ff @(posedge clock) begin
    if (start) addr <= haddr_i;
  end

  // read data goes into the byte lanes its address picks
  always_ff @(posedge clock) begin
    if (state == WAIT && ready_q && !write) rdata[{lane, 3'b000} +: 8] <= rx_q;
  end

  assign req_o = (state == CMD) || (state == ADDR) || (state == WDATA) || (state == WAIT);

  always_comb begin
    case (state)
      CMD:     tx_o = {write, fetch, size, 4'b0000};
      ADDR:    tx_o = addr[{count, 3'b000} +: 8];
      WDATA:   tx_o = hwdata_i[{lane, 3'b000} +: 8];
      default: tx_o = 8'h00;
    endcase
  end

endmodule : ahb_pin_bridge

`default_nettype wire
