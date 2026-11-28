`timescale 1ns / 1ps
`default_nettype none

// pushes the frame and jumps to the handler, pops it again on return

module exception_unit (
    input logic clock,
    input logic reset_n,

    input logic entry_req,
    input logic [5:0] exc_num,
    input logic [31:0] ret_addr,
    input logic exit_req,
    input logic [31:0] exc_return,

    input logic [31:0] msp,
    input logic [31:0] psp,
    input logic sp_fwd_valid, // an older write to the current SP, not in the register file yet
    input logic [31:0] sp_fwd,
    input logic spsel,
    input logic [31:0] xpsr,

    output logic [3:0] rf_raddr,
    input logic [31:0] rf_rdata,
    output logic rf_we,
    output logic [3:0] rf_waddr,
    output logic [31:0] rf_wdata,

    output logic mem_valid,
    input logic mem_ready,
    output logic mem_write,
    output logic [31:0] mem_addr,
    output logic [31:0] mem_wdata,
    input logic mem_rsp_valid,
    input logic mem_rsp_err,
    input logic [31:0] mem_rdata,

    output logic msp_we,
    output logic psp_we,
    output logic [31:0] sp_wdata,
    output logic spsel_we,
    output logic spsel_wdata,
    output logic xpsr_we,
    output logic [31:0] xpsr_wdata,

    output logic busy, // stall the pipeline while this is high
    output logic redirect,
    output logic [31:0] redirect_pc,

    // for the exception controller
    output logic entry_start,
    output logic exit_done, // only if the whole frame came back ok
    output logic bad_return,
    output logic frame_err  // bus error while pushing or popping
);

    logic exit_start;
    logic good_return;
    logic handler_mode;
    logic use_psp;
    logic [31:0] sp;

    // only these three are allowed, anything else is a hardfault
    assign good_return = exc_return == 32'hFFFFFFF1 || exc_return == 32'hFFFFFFF9 || exc_return == 32'hFFFFFFFD;

    // if both come at once the return goes first
    assign exit_start = exit_req && !busy && good_return;
    assign bad_return = exit_req && !busy && !good_return;
    assign entry_start = entry_req && !busy && !exit_req;

    assign handler_mode = xpsr[5:0] != 6'd0;
    assign use_psp = spsel && !handler_mode; // handler mode always uses msp
    assign sp = sp_fwd_valid ? sp_fwd : use_psp ? psp : msp;

    // grab everything at the start, the inputs dont have to stay put after that
    logic [31:0] frame;
    logic [31:0] lr_value;
    logic [31:0] saved_psr;
    logic [31:0] saved_pc;
    logic [5:0] num;
    logic on_psp; // which stack the frame is on

    always_ff @(posedge clock) begin
        if (entry_start) begin
            frame <= (sp - 32) & ~32'd7;
            saved_psr <= {xpsr[31:10], sp[2], xpsr[8:0]}; // bit 9 set if we had to realign
            saved_pc <= ret_addr;
            num <= exc_num;
            on_psp <= use_psp;

            if (handler_mode)
                lr_value <= 32'hFFFFFFF1;
            else if (use_psp)
                lr_value <= 32'hFFFFFFFD;
            else
                lr_value <= 32'hFFFFFFF9;
        end else if (exit_start) begin
            frame <= exc_return[2] ? psp : msp;
            on_psp <= exc_return[2];
        end
    end

    typedef enum logic [2:0] {IDLE, VECTOR, PUSH, PUSH_WAIT, POP, POP_WAIT} state_t;
    state_t state, next_state;

    logic [2:0] slot; // which word of the frame
    logic [3:0] sent; // requests the bus took
    logic [3:0] rsp_count;
    logic [31:0] push_data;
    logic thumb; // bit 0 of the vector
    logic vector_rsp;
    logic last_rsp;
    logic entry_done;
    logic popping;
    logic pc_rsp;
    logic pop_done;
    logic had_err;
    logic any_err;

    assign busy = (state != IDLE);

    // frame is r0 r1 r2 r3 r12 lr pc xpsr
    function automatic logic [3:0] frame_reg(input logic [2:0] i);
        case (i)
            3'd4: frame_reg = 4'd12;
            3'd5: frame_reg = 4'd14;
            default: frame_reg = {1'b0, i};
        endcase
    endfunction

    always_comb begin
        rf_raddr = frame_reg(slot);
        case (slot)
            3'd6: push_data = saved_pc;
            3'd7: push_data = saved_psr;
            default: push_data = rf_rdata;
        endcase
    end

    // after a bus error we send nothing new and just wait for what's still out
    assign any_err = had_err || (mem_rsp_valid && mem_rsp_err);

    always_comb begin
        next_state = state;
        mem_valid = 1'b0;
        mem_write = 1'b0;
        mem_addr = frame + slot * 4;
        mem_wdata = push_data;

        case (state)
            IDLE: begin
                // ask for the vector in the very cycle the entry starts
                if (exit_start) begin
                    // and the first pop in the cycle the return starts
                    mem_valid = 1'b1;
                    mem_write = 1'b0;
                    mem_addr = exc_return[2] ? psp : msp;
                    next_state = POP;
                end else if (entry_start) begin
                    mem_valid = 1'b1;
                    mem_addr = {24'd0, exc_num, 2'b00};
                    if (mem_ready) next_state = PUSH;
                    else next_state = VECTOR;
                end
            end
            VECTOR: begin
                // read the handler address first so fetch can start early
                mem_valid = 1'b1;
                mem_addr = num * 4;
                if (mem_ready) next_state = PUSH;
            end
            PUSH: begin
                mem_valid = !any_err;
                mem_write = 1'b1;
                if (entry_done) next_state = IDLE;
                else if (any_err || (mem_ready && slot == 3'd7)) next_state = PUSH_WAIT;
            end
            PUSH_WAIT: begin
                if (entry_done) next_state = IDLE;
            end
            POP: begin
                mem_valid = !any_err;
                if (pop_done) next_state = IDLE;
                else if (any_err || (mem_ready && slot == 3'd7)) next_state = POP_WAIT;
            end
            POP_WAIT: begin
                if (pop_done) next_state = IDLE;
            end
            default: next_state = IDLE;
        endcase
    end

    // done when the last request we sent is answered and nothing else is coming
    assign last_rsp = mem_rsp_valid && rsp_count + 4'd1 == sent &&
                      (state == PUSH_WAIT || state == POP_WAIT || any_err);

    // entry: first answer is the vector
    assign vector_rsp = mem_rsp_valid && rsp_count == 4'd0 && (state == PUSH || state == PUSH_WAIT);
    assign entry_done = last_rsp && (state == PUSH || state == PUSH_WAIT);

    // exit: answer n is frame word n
    assign popping = mem_rsp_valid && (state == POP || state == POP_WAIT);
    assign pc_rsp = popping && rsp_count == 4'd6;
    assign pop_done = last_rsp && (state == POP || state == POP_WAIT);

    assign frame_err = (entry_done || pop_done) && any_err;
    assign exit_done = pop_done && !any_err;

    always_ff @(posedge clock) begin
        if (reset_n == 1'b0) begin
            state <= IDLE;
            slot <= '0;
            sent <= '0;
            rsp_count <= '0;
            had_err <= 1'b0;
        end else begin
            state <= next_state;
            if (entry_start || exit_start) begin
                // the vector, or the first pop, may already be out
                slot <= (exit_start && mem_valid && mem_ready) ? 3'd1 : 3'd0;
                sent <= (mem_valid && mem_ready) ? 4'd1 : 4'd0;
                rsp_count <= '0;
                had_err <= 1'b0;
            end else begin
                if (mem_valid && mem_ready) sent <= sent + 4'd1;
                if ((state == PUSH || state == POP) && mem_valid && mem_ready) slot <= slot + 3'd1;
                if (busy && mem_rsp_valid) rsp_count <= rsp_count + 4'd1;
                if (busy && mem_rsp_valid && mem_rsp_err) had_err <= 1'b1;
            end
        end
    end

    always_ff @(posedge clock) begin
        if (vector_rsp) thumb <= mem_rdata[0];
    end

    // jump as soon as we know where to, the pipeline is still held by busy.
    // nothing from a frame that already had an error
    assign redirect = (vector_rsp || pc_rsp) && !any_err;
    assign redirect_pc = {mem_rdata[31:1], 1'b0};

    always_comb begin
        rf_we = 1'b0;
        rf_waddr = frame_reg(rsp_count[2:0]);
        rf_wdata = mem_rdata;
        msp_we = 1'b0;
        psp_we = 1'b0;
        sp_wdata = frame;
        spsel_we = 1'b0;
        spsel_wdata = 1'b0;
        xpsr_we = 1'b0;
        xpsr_wdata = {saved_psr[31:28], 3'b0, thumb, 18'b0, num};

        // r0-r3, r12, lr come back one by one
        if (popping && rsp_count < 4'd6 && !any_err)
            rf_we = 1'b1;

        // everything else changes at the very end, and only if nothing went
        // wrong. on an error the controller takes a hardfault instead
        if (entry_done && !any_err) begin
            rf_we = 1'b1;
            rf_waddr = 4'd14;
            rf_wdata = lr_value;
            msp_we = !on_psp;
            psp_we = on_psp;
            spsel_we = 1'b1;
            xpsr_we = 1'b1;
        end

        if (exit_done) begin
            msp_we = !on_psp;
            psp_we = on_psp;
            sp_wdata = frame + 32 + (mem_rdata[9] ? 4 : 0); // undo the realign
            spsel_we = 1'b1;
            spsel_wdata = on_psp;
            xpsr_we = 1'b1;
            xpsr_wdata = {mem_rdata[31:28], 3'b0, mem_rdata[24], 18'b0, mem_rdata[5:0]};
        end
    end

endmodule
`default_nettype wire
