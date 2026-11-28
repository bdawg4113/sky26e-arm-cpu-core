// Sequences word transfers through the existing load_store_unit.
// Provide a decoded register mask (including LR for PUSH or PC for POP).
// Requests go out one per cycle; the bus answers them in order.
// Hold the issuing instruction until done. Consume each load at load_valid
// && load_ready; redirect the PC upstream when load_reg is 15.
// At done, apply base_writeback if asserted. Done lasts one cycle.
module multi_transfer_unit (
  input  logic        clock, reset_n,
  input  logic        start,
  input  logic        is_load, is_push, is_stack,
  input  logic [3:0]  base_reg,
  input  logic [31:0] base_addr,
  input  logic [15:0] reg_list,
  output logic        busy, done, base_writeback,
  output logic        fault, // sticky until next start, qualified by done
  output logic [31:0] new_base,

  output logic [3:0]  store_reg,
  input  logic [31:0] store_data,
  output logic        load_valid,
  input  logic        load_ready,
  output logic [3:0]  load_reg,
  output logic [31:0] load_data,

  output logic        req_valid,
  input  logic        req_ready,
  output logic        req_write,
  output logic [31:0] req_addr, req_wdata,
  output logic [1:0]  req_size,
  output logic        req_signed,
  input  logic        rsp_valid,
  output logic        rsp_ready,
  input  logic        rsp_err,
  input  logic [31:0] rsp_rdata
);
  typedef enum logic [1:0] {IDLE, ISSUE, RESPONSE, FINISH} state_t;
  state_t state;
  logic [15:0] remaining, next_remaining, to_issue;
  logic [31:0] address, byte_count;
  logic [3:0] selected_reg, issue_reg;
  logic saved_load, writeback, advance, issue;
  logic [4:0] outstanding;
  logic error_now;
  logic response_valid, response_error, enqueue, dequeue;
  logic [31:0] response_data;
  // AHB responses cannot be stalled. Buffer up to the complete register list
  // when writeback pauses; bypass the FIFO when ready to keep normal latency.
  logic [32:0] replies [0:15];
  logic [3:0] read_ptr, write_ptr;
  logic [4:0] reply_count;
  assign response_valid = reply_count != 0 || rsp_valid;
  assign response_data = reply_count != 0 ? replies[read_ptr][31:0] : rsp_rdata;
  assign response_error = reply_count != 0 ? replies[read_ptr][32] : rsp_err;
  assign error_now = (rsp_valid && rsp_err) || (response_valid && response_error);
  assign enqueue = rsp_valid && (reply_count != 0 || !advance);
  assign dequeue = advance && reply_count != 0;
  always_ff @(posedge clock) begin
    if (!reset_n || (start && state == IDLE)) begin
      read_ptr <= 0;
      write_ptr <= 0;
      reply_count <= 0;
    end else begin
      if (enqueue) begin
        replies[write_ptr] <= {rsp_err, rsp_rdata};
        write_ptr <= write_ptr + 1'b1;
      end
      if (dequeue) read_ptr <= read_ptr + 1'b1;
      case ({enqueue, dequeue})
        2'b10: reply_count <= reply_count + 1'b1;
        2'b01: reply_count <= reply_count - 1'b1;
        default: ;
      endcase
    end
  end

  always_comb begin
    byte_count = 0;
    for (int i = 0; i < 16; i++) begin
      if (reg_list[i]) byte_count = byte_count + 32'd4;
    end

    // The lowest numbered register occupies the lowest address.
    selected_reg = 0;
    for (int i = 15; i >= 0; i--) begin
      if (remaining[i]) selected_reg = 4'(i);
    end
    next_remaining = remaining;
    next_remaining[selected_reg] = 1'b0;
    issue_reg = 0;
    for (int i = 15; i >= 0; i--) begin
      if (to_issue[i]) issue_reg = 4'(i);
    end
  end

  assign busy = state != IDLE;
  assign done = state == FINISH;
  assign base_writeback = done && writeback && !fault;
  assign advance = response_valid && rsp_ready;
  assign issue = req_valid && req_ready;
  assign store_reg = issue_reg;
  assign load_reg = selected_reg;
  assign load_data = response_data;
  assign load_valid = state == RESPONSE && saved_load && response_valid && !error_now && !fault;
  assign req_valid = (state == ISSUE || state == RESPONSE) && (to_issue != 0) && !fault && !error_now;
  assign req_write = !saved_load;
  assign req_addr = address;
  assign req_wdata = store_data;
  assign req_size = 2'b10;
  assign req_signed = 1'b0;
  assign rsp_ready = state == RESPONSE && (fault || error_now || !saved_load || load_ready);

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      state <= IDLE;
      remaining <= 0;
      to_issue <= 0;
      address <= 0;
      new_base <= 0;
      saved_load <= 0;
      writeback <= 0;
      fault <= 0;
      outstanding <= 0;
    end else begin
      case ({issue, advance})
        2'b10: outstanding <= outstanding + 1'b1;
        2'b01: outstanding <= outstanding - 1'b1;
        default: ;
      endcase
      if (error_now && busy) begin
        fault <= 1;
        to_issue <= 0;
      end
      if (issue) begin
        to_issue <= to_issue & ~(16'b1 << issue_reg);
        address <= address + 32'd4;
      end
      case (state)
        IDLE: if (start) begin
          fault <= |base_addr[1:0];
          outstanding <= 0;
          remaining <= reg_list;
          to_issue <= reg_list;
          saved_load <= is_load;
          address <= is_push ? base_addr - byte_count : base_addr;
          new_base <= is_push ? base_addr - byte_count : base_addr + byte_count;
          // LDM retains the loaded base when the list includes it.
          writeback <= (reg_list != 0) &&
                       (is_stack || !is_load || !reg_list[base_reg]);
          if (reg_list == 0 || |base_addr[1:0]) state <= FINISH;
          else state <= ISSUE;
        end
        ISSUE: if (req_ready) state <= RESPONSE;
        RESPONSE: if (advance) begin
          remaining <= next_remaining;
          if ((fault || error_now) ? (outstanding == 1 && !issue) : (next_remaining == 0))
            state <= FINISH;
        end
        FINISH: state <= IDLE;
        default: state <= IDLE;
      endcase
    end
  end
endmodule
