`timescale 1ns / 1ps
`default_nettype none
// Week 6 replacement: explicit request/completion handshake, one outstanding
// data instruction. The response remains valid until the pipeline accepts it.
// Upstream must issue only committed/non-squashed memory operations, and
// remove each request after req_valid && req_ready (not after completion).
module load_store_unit #(parameter bit ENABLE_MULTI = 1'b0) (
  input logic clock, reset_n,
  input logic req_valid,
  output logic req_ready,
  input logic req_write,
  input logic [31:0] req_addr, req_wdata,
  input logic [1:0] req_size, // 00 byte, 01 halfword, 10 word; aligned accesses
  input logic req_signed,
  output logic rsp_err, // held with rsp_valid; faulting loads MUST NOT write back
  output logic rsp_valid,
  input logic rsp_ready,
  output logic [31:0] rsp_rdata,
  output logic busy,
  output logic bus_busy, // a push/pop is running: the exception port waits for it
  output logic data_req_valid,
  input logic data_req_ready,
  output logic [31:0] data_req_addr,
  output logic data_req_write,
  output logic [1:0] data_req_size,
  output logic [31:0] data_req_wdata,
  input logic data_rsp_valid,
  input logic data_rsp_err,
  input logic [31:0] data_rsp_data,
  input logic multi_valid, multi_is_load, multi_is_push, multi_is_stack,
  input logic [3:0] multi_base_reg,
  input logic [31:0] multi_base_addr,
  input logic [15:0] multi_reg_list,
  output logic multi_ready, multi_done, multi_base_writeback,
  output logic multi_fault, // valid with multi_done; no base writeback on failure
  output logic [31:0] multi_new_base,
  output logic [3:0] multi_store_reg, multi_load_reg,
  input logic [31:0] multi_store_data,
  output logic multi_load_valid,
  input logic multi_load_ready,
  output logic [31:0] multi_load_data
);
  logic pending, saved_write, saved_signed;
  logic [1:0] saved_size, saved_low;
  logic [31:0] shifted, extended;
  logic available, response_valid, response_ready;
  logic multi_busy, multi_request, multi_write, multi_response_ready;
  logic [31:0] multi_addr, multi_wdata;
  logic [1:0] multi_size;
  logic multi_signed, selected_signed;
  logic reserve_port, unaligned, single_accept;
  assign unaligned = (req_size == 2'b01 && req_addr[0]) ||
                     (req_size == 2'b10 && |req_addr[1:0]) || req_size == 2'b11;
  assign single_accept = req_valid && req_ready;

  assign reserve_port = ENABLE_MULTI && (multi_busy || multi_valid);
  assign multi_ready = ENABLE_MULTI && reset_n && !busy;
  assign response_ready = multi_busy ? multi_response_ready : rsp_ready;
  assign rsp_valid = response_valid && !multi_busy;
  assign available = !pending && (!response_valid || response_ready);
  assign req_ready = reset_n && available && (unaligned || data_req_ready) && !reserve_port;
  assign data_req_valid = reset_n && available &&
                          (multi_busy ? multi_request : (req_valid && !reserve_port && !unaligned));
  assign data_req_addr = multi_busy ? multi_addr : req_addr;
  assign data_req_write = multi_busy ? multi_write : req_write;
  assign data_req_size = multi_busy ? multi_size : req_size;
  assign selected_signed = multi_busy ? multi_signed : req_signed;
  assign data_req_wdata = (multi_busy ? multi_wdata : req_wdata)
                          << {data_req_addr[1:0], 3'b000};
  assign busy = pending || response_valid || multi_busy;
  assign bus_busy = multi_busy;

  if (ENABLE_MULTI) begin : g_multi
    multi_transfer_unit u_multi_transfer (
      .clock(clock), .reset_n(reset_n), .start(multi_valid && multi_ready),
      .is_load(multi_is_load), .is_push(multi_is_push), .is_stack(multi_is_stack),
      .base_reg(multi_base_reg), .base_addr(multi_base_addr), .reg_list(multi_reg_list),
      .busy(multi_busy), .done(multi_done), .fault(multi_fault), .base_writeback(multi_base_writeback),
      .new_base(multi_new_base), .store_reg(multi_store_reg), .store_data(multi_store_data),
      .load_valid(multi_load_valid), .load_ready(multi_load_ready),
      .load_reg(multi_load_reg), .load_data(multi_load_data),
      .req_valid(multi_request), .req_ready(available && data_req_ready),
      .req_write(multi_write), .req_addr(multi_addr), .req_wdata(multi_wdata),
      .req_size(multi_size), .req_signed(multi_signed),
      .rsp_valid(data_rsp_valid && multi_busy), .rsp_ready(multi_response_ready),
      .rsp_rdata(data_rsp_data), .rsp_err(data_rsp_err)
    );
  end else begin : g_single
    assign {multi_busy, multi_request, multi_write, multi_response_ready,
            multi_addr, multi_wdata, multi_size, multi_signed,
            multi_done, multi_fault, multi_base_writeback, multi_new_base,
            multi_store_reg, multi_load_reg, multi_load_valid, multi_load_data} = '0;
  end
  assign shifted = data_rsp_data >> {saved_low, 3'b000};
  always_comb begin
    case (saved_size)
      2'b00: extended = saved_signed ? {{24{shifted[7]}}, shifted[7:0]}
                                    : {24'b0, shifted[7:0]};
      2'b01: extended = saved_signed ? {{16{shifted[15]}}, shifted[15:0]}
                                    : {16'b0, shifted[15:0]};
      2'b10: extended = shifted;
      default: extended = 0;
    endcase
  end
  always_ff @(posedge clock) begin
    if (!reset_n) begin
      pending <= 0; response_valid <= 0; rsp_rdata <= 0; rsp_err <= 0;
      saved_write <= 0; saved_signed <= 0; saved_size <= 0; saved_low <= 0;
    end else begin
      if (response_valid && response_ready) response_valid <= 0;
      if (single_accept && unaligned) begin
        response_valid <= 1; rsp_err <= 1; rsp_rdata <= 0;
      end
      if (single_accept && !unaligned) begin
        pending <= 1;
        saved_write <= data_req_write; saved_signed <= selected_signed;
        saved_size <= data_req_size; saved_low <= data_req_addr[1:0];
      end
      if (pending && data_rsp_valid) begin
        pending <= 0; response_valid <= 1;
        rsp_err <= data_rsp_err;
        rsp_rdata <= (saved_write || data_rsp_err) ? 32'b0 : extended;
      end
    end
  end
endmodule
`default_nettype wire

// `timescale 1ns / 1ps
// `default_nettype none

// // Combinational LSU for the supplied simple_mem interface.
// // Proposed control contract (agree with the control-block owner):
// // mem_we_size: 00 = idle, 01 = load, 10 = store, 11 = reserved.
// // size:        00 = byte, 01 = halfword, 10 = word, 11 = reserved.
// // load_signed: 1 for LDRSB/LDRSH, 0 for other loads.
// // Address calculation and immediate scaling happen upstream in the ALU.
// // All buses stay 32 bits wide, regardless of the transfer size.
// module load_store_unit
//   import cpu_pkg::*;
// (
//   input  logic [1:0]  mem_we_size,
//   input  logic [1:0]  size,
//   input  logic        load_signed,
//   input  logic [31:0] rdata,
//   input  logic [31:0] result_o,
//   input  logic [31:0] read_b_data,
//   output logic [31:0] load_data_output,
//   output logic [31:0] addr,
//   output logic [31:0] wdata,
//   output mem_transaction_t mem_transaction,
//   output logic [1:0]  mem_size
// );
//   assign addr = result_o;

//   // Request for shared_mem. data_access tells fetch to yield the port.
//   always_comb begin
//     case (mem_we_size)
//       2'b01:   mem_transaction = MemRead;
//       2'b10:   mem_transaction = MemWrite;
//       default: mem_transaction = MemNop;
//     endcase
//   end
//   assign mem_size    = size;

//   // simple_mem consumes only the low 8/16/32 bits on a store.
//   // Preserve the full register value on the bus, including for tracing.
//   assign wdata = read_b_data;

//   // simple_mem already right-justifies narrow reads. Do not shift by addr.
//   always_comb begin
//     load_data_output = 32'b0;
//     if (mem_we_size == 2'b01) begin
//       case (size)
//         2'b00: load_data_output = load_signed
//                                   ? {{24{rdata[7]}}, rdata[7:0]}
//                                   : {24'b0, rdata[7:0]};
//         2'b01: load_data_output = load_signed
//                                   ? {{16{rdata[15]}}, rdata[15:0]}
//                                   : {16'b0, rdata[15:0]};
//         2'b10: load_data_output = rdata;
//         default: load_data_output = 32'b0;
//       endcase
//     end
//   end
// endmodule

// `default_nettype wire
