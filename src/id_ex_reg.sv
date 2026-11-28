`timescale 1ns / 1ps
`default_nettype none

// includes the registers between id and execute stage

module id_ex_reg
    import cpu_pkg::*;
(
    input logic clock,
    input logic reset_n,
    input logic flush,
    input logic valid_i,
    input logic [31:0] pc_i,
    input decode_t dec_i,
    input logic [31:0] read_a_data_i, read_b_data_i,
    input logic hold,
    output id_ex_t id_ex_o
);

    always_ff @(posedge clock) begin
        if (reset_n == 1'b0)
            id_ex_o <= '0;
        else if (hold == '1)
            id_ex_o <= id_ex_o;
        else if (flush || ~valid_i) begin
            id_ex_o <= '0;
        end
        else begin
            id_ex_o.valid <= 1;
            id_ex_o.pc <= pc_i;
            id_ex_o.dec <= dec_i;
            id_ex_o.read_a_data <= read_a_data_i;
            id_ex_o.read_b_data <= read_b_data_i;
        end
    end

endmodule
