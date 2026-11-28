`timescale 1ns/1ps
`default_nettype none

module pipeline_control (
    input logic mem_memop,
    input logic wb_memop,
    input logic halt_in_ex,
    input logic ld_use_stall,
    input logic lsu_req_ready,
    input logic lsu_rsp_valid,
    input logic lsu_busy,
    input logic multi_stall,
    input logic multi_wait,
    /* verilator lint_off UNUSEDSIGNAL */
    input logic [31:0] mem_addr,
    /* verilator lint_on UNUSEDSIGNAL */
    input logic  [1:0] mem_size,
    // for interrupts: the accesses older than EX, in MEM (any kind) and in WB
    input logic        mem_any_access,
    input logic        wb_load,
    input logic        wb_store_risky,
    /* verilator lint_off UNUSEDSIGNAL */
    input logic [31:0] wb_addr,
    /* verilator lint_on UNUSEDSIGNAL */
    input logic  [1:0] wb_size,
    output logic       irq_mem_ok,
    output logic front_stall,
    output logic id_ex_hold,
    output logic ex_mem_hold,
    output logic mem_wb_hold,
    output logic mem_wb_bubble,
    output logic fire_ex,
    output logic flags_we,
    output logic reg_we_en,
    output logic lsu_req_valid,
    output logic lsu_rsp_ready,
    output logic halt_o
);

    logic wb_wait, mem_wait, halt_wait, mem_risky;

    // an access in MEM that may still fault: nothing younger may execute in EX until it's done
    assign mem_risky = mem_memop &&
        (!(mem_addr[31:30] == 2'b00 || mem_addr[31:12] == 20'h4000_1 || mem_addr[31:12] == 20'h4000_2) ||
         (mem_size == 2'b01 && mem_addr[0]) || (mem_size == 2'b10 && mem_addr[1:0] != 2'b00));

    // an interrupt doesn't wait for older accesses that can't fault (Code or SRAM,
    // aligned): they go on the bus ahead of the exception's own requests
    function automatic logic safe_access(input logic [31:0] a, input logic [1:0] sz);
        safe_access = a[31:30] == 2'b00 && !(sz == 2'b01 && a[0]) && !(sz == 2'b10 && a[1:0] != 2'b00);
    endfunction
    assign irq_mem_ok = (!mem_any_access || safe_access(mem_addr, mem_size)) &&
                        (!wb_load || safe_access(wb_addr, wb_size)) && !wb_store_risky;

    assign wb_wait = wb_memop  && !lsu_rsp_valid;
    assign mem_wait = (mem_memop && !lsu_req_ready) || multi_wait;
    assign halt_wait = halt_in_ex && (mem_memop || lsu_busy);

    assign front_stall = wb_wait || mem_wait || halt_wait || ld_use_stall || multi_stall || mem_risky;
    assign id_ex_hold = wb_wait || mem_wait || halt_wait || mem_risky;
    assign ex_mem_hold = wb_wait || mem_wait;
    assign mem_wb_hold = wb_wait;
    assign mem_wb_bubble = mem_wait && !wb_wait;

    assign fire_ex = !(wb_wait || mem_wait || mem_risky);
    assign flags_we = fire_ex;
    assign reg_we_en = !wb_wait;

    assign lsu_req_valid = mem_memop && !wb_wait;
    // don't add mem_wait here, it depends on this signal through the LSU and would loop
    assign lsu_rsp_ready = wb_memop;

    assign halt_o = halt_in_ex && !halt_wait;

endmodule
