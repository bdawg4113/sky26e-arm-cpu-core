`timescale 1ns/1ps
`default_nettype none

module writeback (
    input  logic        clock,
    input  logic        reset_n,
    input  logic        enable_i,
    input  logic        multi_start_i,
    input  logic [3:0]  multi_base_reg_i,
    output logic        start_ready_o,
    output logic        busy_o,

    input  logic        multi_load_valid,
    output logic        multi_load_ready,
    input  logic [3:0]  multi_load_reg,
    input  logic [31:0] multi_load_data,
    input  logic        multi_done,
    input  logic        multi_base_writeback,
    input  logic [31:0] multi_new_base,

    output logic        rf_we_o,
    output logic [3:0]  rf_rd_o,
    output logic [31:0] rf_data_o,
    output logic        redirect_valid_o,
    output logic [31:0] redirect_pc_o,
    output logic        redirect_thumb_o,   // bit 0 of the loaded PC (the Thumb bit)
    output logic        instr_done_o
);
    logic active_q;
    logic [3:0] base_reg_q;
    logic pc_valid_q;
    logic [31:0] pc_q;
    logic pc_thumb_q;
    logic finish_pending_q, base_we_q;
    logic [31:0] base_data_q;
    logic finish_available, load_fire;

    assign start_ready_o = reset_n && !active_q;
    assign busy_o = active_q;
    assign finish_available = active_q && (finish_pending_q || multi_done);
    assign multi_load_ready = reset_n && enable_i && active_q &&
                              !finish_pending_q && !multi_done;
    assign load_fire = multi_load_valid && multi_load_ready;
    assign instr_done_o = reset_n && enable_i && finish_available;
    assign redirect_valid_o = instr_done_o && pc_valid_q;
    assign redirect_pc_o = pc_q;
    assign redirect_thumb_o = pc_thumb_q;

    always_comb begin
        rf_we_o = 1'b0;
        rf_rd_o = 4'b0;
        rf_data_o = 32'b0;
        if (instr_done_o) begin
            rf_we_o = finish_pending_q ? base_we_q : multi_base_writeback;
            rf_rd_o = base_reg_q;
            rf_data_o = finish_pending_q ? base_data_q : multi_new_base;
        end else if (load_fire) begin
            rf_we_o = (multi_load_reg != 4'd15);
            rf_rd_o = multi_load_reg;
            rf_data_o = multi_load_data;
        end
    end

    always_ff @(posedge clock) begin
        if (!reset_n) begin
            active_q <= 1'b0;
            base_reg_q <= '0;
            pc_valid_q <= 1'b0;
            pc_q <= '0;
            pc_thumb_q <= 1'b0;
            finish_pending_q <= 1'b0;
            base_we_q <= 1'b0;
            base_data_q <= '0;
        end else begin
            if (multi_start_i && start_ready_o) begin
                active_q <= 1'b1;
                base_reg_q <= multi_base_reg_i;
                pc_valid_q <= 1'b0;
                pc_q <= '0;
                finish_pending_q <= 1'b0;
            end
            if (load_fire && multi_load_reg == 4'd15) begin
                pc_valid_q <= 1'b1;
                pc_q <= {multi_load_data[31:1], 1'b0};
                pc_thumb_q <= multi_load_data[0];
            end
            // Do not gate capture with enable_i: FINISH lasts one cycle.
            if (active_q && multi_done && !finish_pending_q && !enable_i) begin
                finish_pending_q <= 1'b1;
                base_we_q <= multi_base_writeback;
                base_data_q <= multi_new_base;
            end
            if (instr_done_o) begin
                active_q <= 1'b0;
                finish_pending_q <= 1'b0;
                pc_valid_q <= 1'b0;
            end
        end
    end
endmodule
`default_nettype wire
