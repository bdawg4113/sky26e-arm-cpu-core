`timescale 1ns / 1ps
`default_nettype none
// Owns the manager's DATA channel, not its fetch channel. Assert exc_active
// before entry/return and keep it high through the final response. New normal
// requests stop immediately; do not request takeover partway through a normal
// PUSH/POP/LDM/STM (wait for its done, including fault drain). Already accepted normal requests drain before exc_grant.
// Exception requests are pipelined, word sized, in order. Responses are pulses
// (no backpressure), including stores and cancelled requests. Capture EVERY
// response and treat exc_rsp_err as a stacking/unstacking/vector fault.
module exception_mem_port (
  input logic clock, reset_n,
  input logic normal_busy,
  input logic normal_req_valid,
  output logic normal_req_ready,
  input logic normal_req_write,
  input logic [31:0] normal_req_addr, normal_req_wdata,
  input logic [1:0] normal_req_size,
  output logic normal_rsp_valid, normal_rsp_err,
  output logic [31:0] normal_rsp_data,
  input logic exc_active, exc_req_valid,
  output logic exc_grant, exc_req_ready,
  input logic exc_req_write,
  input logic [31:0] exc_req_addr, exc_req_wdata,
  output logic exc_rsp_valid, exc_rsp_err,
  output logic [31:0] exc_rsp_data,
  output logic data_req_valid,
  input logic data_req_ready,
  output logic data_req_write,
  output logic [31:0] data_req_addr, data_req_wdata,
  output logic [1:0] data_req_size,
  input logic data_rsp_valid, data_rsp_err,
  input logic [31:0] data_rsp_data
);
  logic owner, local_error, misaligned;
  logic [2:0] outstanding;
  logic [1:0] normal_out; // normal transfers still in their data phase
  logic take, finish, normal_take;
  // the exception side may start while older normal transfers are still in
  // their data phase: answers come back in order, so those go to the LSU first
  assign exc_grant = reset_n && (owner || (exc_active && !normal_busy));
  assign misaligned = |exc_req_addr[1:0];
  assign normal_req_ready = reset_n && !exc_grant && data_req_ready;
  assign exc_req_ready = exc_grant && !local_error &&
                        (misaligned ? outstanding == 0 : data_req_ready);
  assign data_req_valid = reset_n && (exc_grant ?
                         (exc_req_valid && !misaligned && !local_error) :
                         normal_req_valid);
  assign data_req_addr = exc_grant ? exc_req_addr : normal_req_addr;
  assign data_req_wdata = exc_grant ? exc_req_wdata : normal_req_wdata;
  assign data_req_size = exc_grant ? 2'b10 : normal_req_size;
  assign data_req_write = exc_grant ? exc_req_write : normal_req_write;
  assign normal_rsp_valid = reset_n && data_rsp_valid && (!owner || normal_out != 0);
  assign normal_rsp_err = normal_rsp_valid && data_rsp_err;
  assign normal_rsp_data = data_rsp_data;
  assign exc_rsp_valid = reset_n && owner && ((data_rsp_valid && normal_out == 0) || local_error);
  assign exc_rsp_err = exc_rsp_valid && (data_rsp_err || local_error);
  assign exc_rsp_data = local_error ? 32'b0 : data_rsp_data;
  assign take = data_req_valid && data_req_ready;
  assign normal_take = take && !exc_grant;
  assign finish = data_rsp_valid;
  always_ff @(posedge clock) begin
    if (!reset_n) begin
      owner <= 0;
      outstanding <= 0;
      normal_out <= 0;
      local_error <= 0;
    end else begin
      if (exc_grant) owner <= 1;
      if (owner && !exc_active && outstanding == 0 && !local_error && !exc_req_valid)
        owner <= 0;
      local_error <= exc_req_valid && exc_req_ready && misaligned;
      case ({normal_take, finish && normal_out != 0})
        2'b10: normal_out <= normal_out + 1'b1;
        2'b01: normal_out <= normal_out - 1'b1;
        default: ;
      endcase
      case ({take, finish})
        2'b10: outstanding <= outstanding + 1'b1;
        2'b01: outstanding <= outstanding - 1'b1;
        default: ;
      endcase
    end
  end
endmodule
`default_nettype wire
