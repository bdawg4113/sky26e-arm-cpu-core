`timescale 1ns / 1ps
`default_nettype none

// Sends one memory transfer over the pins, one byte per clock. The protocol is
// the same as ahb_pin_bridge used:
//
//   CMD   [7] write, [6] instruction fetch, [5:4] size (0, 1, 2 = 1, 2, 4
//         bytes), [3:0] zero
//   A0-A3 the address, low byte first
//   Wn    write data, only the bytes the size covers, low address first
//
// then one cycle of `ready` per read byte, or a single one for a write. `ready`
// with `err` ends the transfer with a bus error.
//
// It holds no address or data: the core keeps addr_i, wdata_i, write_i,
// fetch_i and size_i steady while start_i is high, and takes each read byte
// from rx_o as byte_valid_o pulses. The core may change addr_i once the first
// read byte arrives. done_o or error_o pulses once, and the core must drop or
// change its request on the next cycle.
module mc_pin_bus (
  input  logic        clock,
  input  logic        reset_n,

  input  logic        start_i,
  input  logic        write_i,
  input  logic        fetch_i,
  input  logic  [1:0] size_i,
  input  logic [31:0] addr_i,
  input  logic [31:0] wdata_i,
  output logic        byte_valid_o,
  output logic  [1:0] byte_index_o,
  output logic  [7:0] rx_o,
  output logic        done_o,
  output logic        error_o,

  // pins
  output logic  [7:0] tx_o,
  output logic        req_o,
  input  logic  [7:0] rx_i,
  input  logic        ready_i,
  input  logic        err_i
);

  typedef enum logic [2:0] {IDLE, CMD, ADDR, WDATA, WAIT} state_t;
  state_t state;

  logic [1:0] count;       // byte number within the address or the data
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

  always_ff @(posedge clock) rx_o <= rx_i;

  logic last_byte;
  assign last_byte = (count == ((size_i == 2'b00) ? 2'd0 : (size_i == 2'b01) ? 2'd1 : 2'd3));

  assign byte_valid_o = (state == WAIT) && ready_q && !err_q && !write_i;
  assign byte_index_o = count;
  assign error_o      = (state == WAIT) && ready_q && err_q;
  assign done_o       = (state == WAIT) && ready_q && !err_q && (write_i || last_byte);

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      state <= IDLE;
      count <= 2'd0;
    end else begin
      case (state)
        IDLE: if (start_i) state <= CMD;
        CMD: state <= ADDR;
        ADDR: begin
          count <= count + 2'd1;     // wraps back to 0 after the last byte
          if (count == 2'd3) begin
            if (write_i) state <= WDATA;
            else         state <= WAIT;
          end
        end
        WDATA: begin
          count <= last_byte ? 2'd0 : count + 2'd1;
          if (last_byte) state <= WAIT;
        end
        WAIT: begin
          if (done_o || error_o) begin
            state <= IDLE;
            count <= 2'd0;
          end else if (byte_valid_o) begin
            count <= count + 2'd1;
          end
        end
        default: state <= IDLE;
      endcase
    end
  end

  assign req_o = (state != IDLE);

  always_comb begin
    case (state)
      CMD:     tx_o = {write_i, fetch_i, size_i, 4'b0000};
      ADDR:    tx_o = addr_i[{count, 3'b000} +: 8];
      WDATA:   tx_o = wdata_i[{count, 3'b000} +: 8];
      default: tx_o = 8'h00;
    endcase
  end

endmodule : mc_pin_bus

`default_nettype wire
