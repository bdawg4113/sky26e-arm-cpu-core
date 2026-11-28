`timescale 1ns / 1ps
`default_nettype none

//  fetch module

module fetch
    import cpu_pkg::*;
(
    input logic clock,
    input logic reset_n,
    input logic stall,

    input logic [31:0] branch_target_EX,    // redirect from EX (wins over ID)
    input logic        branch_taken_EX,
    input logic [31:0] branch_target_ID,    // redirect from ID (B/BL)
    input logic        branch_taken_ID,

    input logic [2:0] instr_bytes,      // not using now

    //from the AHB manager (valid/ready request, one response per request)
    output logic        if_req_valid,   // fetch wants a word
    output logic [31:0] if_req_addr,    // word-aligned address
    input  logic        if_req_ready,   
    input  logic        if_rsp_valid,   // a requested word arrives this cycle
    input  logic [31:0] if_rsp_data,
    input  logic        if_rsp_err,     // that word came back with a bus ERROR

    input  logic        thumb_we,       // a branch sets the Thumb bit (BX, BLX, POP {pc}, ...)
    input  logic        thumb_wdata,    // bit 0 of its target

    output logic [31:0] instruction,
    output logic        instr_valid,    // 1: instruction is real; 0: nothing to send this cycle (bubble)
    output logic        instr_fault,    // the instruction can't run: bus error on its fetch, or Thumb bit clear

    output logic [31:0] pc,
    output logic [31:0] pc_2,           //pc+2 for blx, write in r14(lr)
    output logic [31:0] pc_4,           //pc+4 for bl and branches

    output logic        boot_msp_we,    // the initial SP (vector table word 0) arrives: write it to MSP
    output logic [31:0] boot_msp_wdata,

    output logic        thumb_o         // EPSR.T, the exception unit stacks it
);

logic [31:0] buf0, buf1;                // buf0 = word_buffer[0], buf1 = word_buffer[1] (word_buffer is in fetch_buffer)
logic [1:0]  count;                     // how many words in the buffer (0~2) now
logic        err0, err1;                // bus error flags of buf0, buf1
logic        word_fault;                // the word(s) holding this instruction had a bus error
logic        thumb;                     // EPSR.T: 0 means the next instructions can't execute

logic have_instr;                // there is an instruction to send in this cycle
logic discard;                   // word_buffer[0] is used up this cycle
logic room;                      // buffer (plus words on the way) has room for another word
logic is32;                      // this instruction is BL (from fetch_align)

logic       accepted;            // my request is taken this cycle (goes into the AHB address stage)
logic [1:0] n_out;               // taken requests whose word has not arrived yet (0~2)
logic [1:0] n_out_next;          // n_out next cycle: +accepted, -if_rsp_valid
logic [1:0] n_kill;              // the next n_kill words to arrive are from before a branch: drop them
logic [1:0] live;                // words on the way that will go into the buffer(n_out - n_kill)
logic       rvalid;              // a wanted word arrives this cycle

logic        branch_taken;       // pc is replaced this cycle (from EX or from ID)
logic [31:0] branch_target;

assign branch_taken        = branch_taken_EX || branch_taken_ID;
assign branch_target = branch_taken_EX ? branch_target_EX : branch_target_ID;

assign pc_2 = pc + 2;
assign pc_4 = pc + 4;

assign instr_valid = have_instr;

// boot: after reset, read the vector table (word 0 = initial SP, word 1 = reset vector) before fetching
logic       booting;             // 1 from reset until the reset vector arrives
logic [1:0] boot_sent;           // vector table words requested so far (0~2)
logic       boot_sp_done;        // word 0 (initial SP) has arrived

always_ff @(posedge clock) begin
    if (!reset_n) begin
        booting      <= 1'b1;
        boot_sent    <= 2'd0;
        boot_sp_done <= 1'b0;
    end
    else if (booting) begin
        if (if_req_valid && if_req_ready)
            boot_sent <= boot_sent + 2'd1;
        if (if_rsp_valid) begin
            if (boot_sp_done)
                booting <= 1'b0;             // word 1 arrived: start fetching from it
            else
                boot_sp_done <= 1'b1;
        end
    end
end

assign boot_msp_we    = booting && if_rsp_valid && !boot_sp_done;
assign boot_msp_wdata = if_rsp_data;

assign live = n_out - n_kill;
assign room = (count + live) < 3'd2;   // 3'd2 makes the add 3 bits wide, so 2+2 cannot wrap

// no request on a branch cycle: the address would be for the old path
assign if_req_valid = booting ? (boot_sent != 2'd2) : (room && !branch_taken);
assign if_req_addr  = booting ? {28'b0, boot_sent, 2'b00}       // 0x0, then 0x4
                              : {pc[31:2], 2'b00} + ({30'b0, count} + {30'b0, live}) * 32'd4;  // word after buffer and words on the way

// boot words do not go into the buffer
assign accepted = !booting && if_req_valid && if_req_ready;
assign rvalid   = !booting && if_rsp_valid && (n_kill == 2'd0);   // stale words are not wanted

assign n_out_next = n_out + {1'b0, accepted} - {1'b0, if_rsp_valid && !booting};

always_ff @(posedge clock) begin
    if (!reset_n) begin
        n_out  <= 2'd0;
        n_kill <= 2'd0;
    end
    else begin
        n_out <= n_out_next;
        if (branch_taken)                                // everything on the way is old path (n_out_next: this cycle's arrival is already ignored)
            n_kill <= n_out_next;
        else if (if_rsp_valid && n_kill != 2'd0)         // one stale word has arrived
            n_kill <= n_kill - 2'd1;
    end
end



// Thumb bit: set at reset from the reset vector, then by branches that change it.
// A redirect flushes everything fetched before it, so the bit is right for every
// instruction that reaches decode.
always_ff @(posedge clock) begin
    if (!reset_n)
        thumb <= 1'b1;
    else if (booting) begin
        if (if_rsp_valid && boot_sp_done)
            thumb <= if_rsp_data[0];
    end
    else if (thumb_we)
        thumb <= thumb_wdata;
end

assign instr_fault = !thumb || word_fault;
assign thumb_o     = thumb;

// buffer
fetch_buffer u_buffer (
    .clock        (clock),
    .reset_n      (reset_n),
    .branch_taken (branch_taken),
    .stall        (stall),
    .fetching     (rvalid),             
    .discard      (discard),
    .mem_rdata    (if_rsp_data),
    .mem_err      (if_rsp_err),
    .buf0         (buf0),
    .buf1         (buf1),
    .err0         (err0),
    .err1         (err1),
    .count        (count)
);

// select 16-bit or 32-bit instruction
fetch_align u_align (
    .pc1          (pc[1]),
    .count        (count),
    .fetching     (rvalid),
    .buf0         (buf0),
    .buf1         (buf1),
    .mem_rdata    (if_rsp_data),
    .mem_err      (if_rsp_err),
    .err0         (err0),
    .err1         (err1),
    .word_fault   (word_fault),
    .instruction  (instruction),
    .have_instr   (have_instr),
    .discard      (discard),
    .is32         (is32)
);



//pc update
always_ff @(posedge clock) begin : PC_update
    if (!reset_n)
        pc <= 32'b0;
    else if (booting) begin
        if (if_rsp_valid && boot_sp_done)
            pc <= {if_rsp_data[31:1], 1'b0};  // reset vector; bit 0 is the Thumb bit
    end
    else if (branch_taken)
        pc <= branch_target;
    else if (have_instr && !stall)
        pc <= is32 ? pc_4 : pc_2;
end : PC_update

endmodule



//fetch_buffer: 

module fetch_buffer (
    input  logic        clock,
    input  logic        reset_n,
    input  logic        branch_taken,
    input  logic        stall,
    input  logic        fetching,           // read memory this cycle
    input  logic        discard,            // word_buffer[0] is used up this cycle
    input  logic [31:0] mem_rdata,
    input  logic        mem_err,            // mem_rdata came with a bus error
    output logic [31:0] buf0,               // word_buffer[0]
    output logic [31:0] buf1,               // word_buffer[1]
    output logic        err0,               // error flag of word_buffer[0]
    output logic        err1,               // error flag of word_buffer[1]
    output logic [1:0]  count               // how many words in the buffer (0~2) now
);

logic [31:0] word_buffer [0:1];         // 2 words, [0] is the word pc is in
logic        err_buffer  [0:1];         // bus error flag of each word

assign buf0 = word_buffer[0];
assign buf1 = word_buffer[1];
assign err0 = err_buffer[0];
assign err1 = err_buffer[1];

// buffer
always_ff @(posedge clock) begin : BUF_update
    if (!reset_n || branch_taken) begin
        count <= 2'd0;
    end
    else begin
        case ({discard && !stall, fetching})  // fetching is in, discarding is out
            2'b01: begin                        // new word in, noting out
                if (count == 0) begin
                    word_buffer[0] <= mem_rdata;
                    err_buffer[0]  <= mem_err;
                end
                else begin
                    word_buffer[1] <= mem_rdata;
                    err_buffer[1]  <= mem_err;
                end
                count <= count + 1;
            end
            2'b10: begin                        // word out, nothing in
                word_buffer[0] <= word_buffer[1];
                err_buffer[0]  <= err_buffer[1];
                count <= count - 1;
            end
            2'b11: begin                        // one out, one in
                if (count == 2) begin
                    word_buffer[0] <= word_buffer[1];
                    word_buffer[1] <= mem_rdata;
                    err_buffer[0]  <= err_buffer[1];
                    err_buffer[1]  <= mem_err;
                end
                else if(count == 1) begin
                    word_buffer[0] <= mem_rdata;
                    err_buffer[0]  <= mem_err;
                end
            end
            default: ;
        endcase
    end
end : BUF_update

endmodule



// fetch_align: select 16-bit or 32-bit (BL) instruction from buffer / mem_rdata

module fetch_align (
    input  logic        pc1,                // pc[1]
    input  logic [1:0]  count,              // how many words in the buffer (0~2) now
    input  logic        fetching,           // a fetched word arrives this cycle
    input  logic [31:0] buf0,               // word_buffer[0]
    input  logic [31:0] buf1,               // word_buffer[1]
    input  logic [31:0] mem_rdata,
    input  logic        mem_err,            // mem_rdata came with a bus error
    input  logic        err0,               // bus error flag of buf0
    input  logic        err1,               // bus error flag of buf1
    output logic        word_fault,         // a word holding this instruction had a bus error
    output logic [31:0] instruction,
    output logic        have_instr,         // there is an instruction to send in this cycle
    output logic        discard,            // word_buffer[0] is used up this cycle
    output logic        is32                //detect this is BL
);

//for 16bits instructions
logic [31:0] instruction16;
logic have_instr16;                // there is an instruction to send in this cycle
                                 // this week will always == 1, shouldn't without instr
logic discard16;                 // word_buffer[0] is used up this cycle (16-bit)

assign have_instr16 = (count != 0) || fetching;                    //have at least a instruction to send out

assign discard16 = have_instr16 && pc1 ;                            //can sending the high half

// buffer have no words, so use mem_rdata directly; If nothing to send then the intra is NOP
assign instruction16 = !have_instr16  ? 32'h0000_BF00
                   :     (count != 0) ? (pc1 ? {16'h0, buf0[31:16]} : {16'h0, buf0[15:0]})// if word_buffer isn't empty, use the word in word_buffer[0], first half or last half
                   :                    (pc1 ? {16'h0, mem_rdata[31:16]}      : {16'h0, mem_rdata[15:0]}); // if the word_buffer is empty, use the instr fetched in this cycle

//for 32bis
logic have_instr32;
logic [15:0] second_half;
logic [31:0] instruction32;

assign is32 = (instruction16[15:11] == 5'b11110); //detect this is BL


assign have_instr32 = (!pc1) ? ((count != 0) || fetching) : ((count == 2) || (fetching && count == 1));

//the second half of the bl instr
assign second_half = !pc1         ? ((count != 0) ? buf0[31:16] : mem_rdata[31:16])
                    :               ((count == 2) ? buf1[15:0] : mem_rdata[15:0]);

assign instruction32 = have_instr32 ? {second_half, instruction16[15:0]} : 32'h0000_BF00;

// bus error: on the word(s) the instruction is made of
logic fault16, fault32;

assign fault16 = (count != 0) ? err0 : mem_err;
assign fault32 = !pc1 ? ((count != 0) ? err0 : mem_err)
               :        (err0 || ((count == 2) ? err1 : mem_err));

//select
assign word_fault  = is32 ? fault32           : fault16;
assign have_instr  = is32 ? have_instr32      : have_instr16;
assign discard     = is32 ? have_instr32       : discard16;   // 32-bit must discard if fetch have instr to send out
assign instruction = is32 ? instruction32      : instruction16;

endmodule
