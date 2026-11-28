`timescale 1ns / 1ps
`default_nettype none

module hazard_unit (
    input logic [3:0] ra_ID, rb_ID,
    input logic use_ra_ID, use_rb_ID,
    input logic [3:0] ra_EX, rb_EX,
    input logic [3:0] rd_EX, rd_MEM, rd_WB,
    input logic we_EX, we_MEM, we_WB,
    input logic load_EX, //instruction in execute stage is load
    input logic sp_access_ID, // MRS/MSR in ID: reads or writes MSP/PSP in EX
    output logic stall,
    output logic [1:0] fwd_a, fwd_b
);

    // MRS/MSR also wait until an older write to SP has reached WB
    assign stall = (we_EX && load_EX && ((use_ra_ID && rd_EX == ra_ID) || (use_rb_ID && rd_EX == rb_ID))) ||
                   (sp_access_ID && ((we_EX && rd_EX == 4'd13) || (we_MEM && rd_MEM == 4'd13)));

    always_comb begin
        fwd_a = 2'b00;
        if      (we_MEM && rd_MEM == ra_EX) fwd_a = 2'b01;
        else if (we_WB  && rd_WB  == ra_EX) fwd_a = 2'b10;
        fwd_b = 2'b00;
        if      (we_MEM && rd_MEM == rb_EX) fwd_b = 2'b01;
        else if (we_WB  && rd_WB  == rb_EX) fwd_b = 2'b10;
    end


endmodule
