`timescale 1ns/1ps
`default_nettype none

// ID-stage decoder. Purely combinational; first matching encoding family wins.
// instr[15:0] = halfword at PC; instr[31:16] = halfword at PC+2 (little-endian
// order, as fetch delivers it). This week every instruction is 16 bits.
module decoder (
  input  logic [31:0] instr,
  output cpu_pkg::decode_t dec
);

  import cpu_pkg::*;
  logic [15:0] h, t;
  logic s, i1, i2;
  logic [2:0] instruction_bytes;
  logic halt_instruction;
  logic fault_instruction;
  logic [7:0] sysm;
  logic sysm_ok;
  assign h = instr[15:0];
  assign t = instr[31:16];
  assign s = h[10];
  assign i1 = ~(t[13] ^ s);
  assign i2 = ~(t[11] ^ s);
  assign sysm = t[7:0];
  assign sysm_ok = (sysm <= 8'd3) || (sysm >= 8'd5 && sysm <= 8'd9) ||
                   (sysm == 8'd16) || (sysm == 8'd20);

  always_comb begin

    dec = '0;
    dec.illegal = 1'b1;
    dec.cond = 4'he;
    dec.bytes = 3'd2;
    if ((h[15:11] == 5'b11101) || (h[15:11] == 5'b11110) ||
        (h[15:11] == 5'b11111)) dec.bytes = 3'd4;
    // Defaults used by low-register ALU instructions.
    dec.ra = {1'b0,h[2:0]};
    dec.rb = {1'b0,h[5:3]};
    dec.rd = {1'b0,h[2:0]};

    // Section numbers (A6.7.x) are from the ARMv6-M Architecture Reference
    // Manual, "Thumb instruction details". T1/T2 = encoding number.

    // NOP A6.7.47, YIELD A6.7.76, WFE A6.7.74, WFI A6.7.75, SEV A6.7.57.
    // Other hints and IT stay undefined.
    if (h == 16'hbf00 || h == 16'hbf10) begin
      dec.valid = 1'b1;
    end 

    else if (h == 16'hbf20 || h == 16'hbf30 || h == 16'hbf40) begin
      dec.valid = 1'b1;
      case (h[7:4])
        4'h2:    dec.sys_op = SYS_WFE;
        4'h3:    dec.sys_op = SYS_WFI;
        default: dec.sys_op = SYS_SEV;
      endcase
    end 

    else if (h == 16'hde00) begin // project-specific stop sentinel = UDF #0 - A6.7.72 UDF
      dec.halt = 1'b1;
    end 

    else if (h[15:11] <= 5'b00010) begin // immediate shifts; MOV reg T2 alias
      // 00000 LSL (imm) A6.7.35 (imm5==0 -> MOVS Rd,Rm = MOV (register) T2, A6.7.40)
      // 00001 LSR (imm) A6.7.37
      // 00010 ASR (imm) A6.7.8
      dec.valid = 1'b1;
      dec.reg_we = 1'b1; dec.use_ra = 1'b1; dec.b_imm = 1'b1;
      dec.ra = {1'b0,h[5:3]};
      dec.imm = {27'b0,h[10:6]};
      dec.flags_mask = 4'b1110;

      case (h[12:11])
        2'b00: begin
          dec.alu = A_LSL;
          if (h[10:6] == 0) begin dec.alu = A_MOV_A; dec.flags_mask = 4'b1100; end
        end
        2'b01: begin dec.alu = A_LSR; if (h[10:6] == 0) dec.imm = 32'd32; end
        2'b10: begin dec.alu = A_ASR; if (h[10:6] == 0) dec.imm = 32'd32; end
        default: dec.valid = 1'b0;
      endcase
    end 

    else if (h[15:11] == 5'b00011) begin // ADD/SUB register T1, imm3 T1
      // h[10:9]: 00 ADD (register) T1 A6.7.3   01 SUB (register) A6.7.66
      //          10 ADD (immediate) T1 A6.7.2  11 SUB (immediate) T1 A6.7.65
      dec.valid = 1'b1; dec.reg_we = 1'b1; dec.use_ra = 1'b1;
      dec.ra = {1'b0,h[5:3]}; dec.rb = {1'b0,h[8:6]};
      
      if (h[9]) dec.alu = A_SUB; 
      
      else dec.alu = A_ADD;
      dec.flags_mask = 4'b1111;
      dec.b_imm = h[10]; dec.use_rb = ~h[10];
      dec.imm = {29'b0,h[8:6]};
    end 
    
    else if (h[15:13] == 3'b001) begin // MOV/CMP/ADD/SUB imm8
      dec.valid = 1'b1; dec.reg_we = 1'b1; dec.b_imm = 1'b1;
      dec.rd = {1'b0,h[10:8]}; dec.ra = {1'b0,h[10:8]};
      dec.imm = {24'b0,h[7:0]}; dec.flags_mask = 4'b1111;
      dec.use_ra = 1'b1;

      case (h[12:11])
        2'b00: begin dec.alu = A_MOV_B; dec.use_ra = 1'b0; dec.flags_mask = 4'b1100; end // MOV (immediate) T1 - A6.7.39
        2'b01: begin dec.alu = A_SUB; dec.reg_we = 1'b0; end // CMP (immediate) T1 - A6.7.17
        2'b10: dec.alu = A_ADD; // ADD (immediate) T2 - A6.7.2
        2'b11: dec.alu = A_SUB; // SUB (immediate) T2 - A6.7.65
      endcase

    end 
    
    else if (h[15:10] == 6'b010000) begin // data processing register T1
      dec.valid = 1'b1; dec.reg_we = 1'b1;
      dec.use_ra = 1'b1; dec.use_rb = 1'b1; dec.flags_mask = 4'b1100;

      case (h[9:6])
        4'h0: dec.alu = A_AND; // AND (register) - A6.7.7
        4'h1: dec.alu = A_EOR; // EOR (register) - A6.7.23
        4'h2: begin dec.alu = A_LSL; dec.flags_mask = 4'b1110; end // LSL (register) - A6.7.36
        4'h3: begin dec.alu = A_LSR; dec.flags_mask = 4'b1110; end // LSR (register) - A6.7.38
        4'h4: begin dec.alu = A_ASR; dec.flags_mask = 4'b1110; end // ASR (register) - A6.7.9
        4'h5: begin dec.alu = A_ADC; dec.flags_mask = 4'b1111; end // ADC (register) - A6.7.1
        4'h6: begin dec.alu = A_SBC; dec.flags_mask = 4'b1111; end // SBC (register) - A6.7.56
        4'h7: begin dec.alu = A_ROR; dec.flags_mask = 4'b1110; end // ROR (register) - A6.7.54
        4'h8: begin dec.alu = A_AND; dec.reg_we = 1'b0; end // TST (register) - A6.7.71
        4'h9: begin // RSB (immediate) #0 - A6.7.55: result = B - A
          dec.alu = A_RSB; dec.ra = {1'b0,h[5:3]};
          dec.use_rb = 1'b0; dec.b_imm = 1'b1; dec.flags_mask = 4'b1111;
        end
        4'ha: begin dec.alu = A_SUB; dec.reg_we = 1'b0; dec.flags_mask = 4'b1111; end // CMP (register) T1 - A6.7.18
        4'hb: begin dec.alu = A_ADD; dec.reg_we = 1'b0; dec.flags_mask = 4'b1111; end // CMN (register) - A6.7.16
        4'hc: dec.alu = A_ORR; // ORR (register) - A6.7.48
        4'hd: dec.alu = A_MUL; // MUL - A6.7.44: Rdm = Rn * Rdm, sets N and Z
        4'he: dec.alu = A_BIC; // BIC (register) - A6.7.11
        4'hf: begin dec.alu = A_MVN; dec.ra = {1'b0,h[5:3]}; dec.use_rb = 1'b0; end // MVN (register) - A6.7.45
      endcase

    end 


    else if (h[15:10] == 6'b010001 && h[9:8] != 2'b11) begin                      // for new L5 commands - ADD/CMP/MOV
      // High-register ADD / CMP / MOV (register). h[9:8] == 11 is BX/BLX, below.
      // Rdn/Rn/Rd = {h[7], h[2:0]}, Rm = h[6:3]. Register 15 (PC) is read as
      // pc_4 by the ID-stage operand mux, so use_* is not special-cased here.
      dec.valid = 1'b1;
      dec.ra = {h[7], h[2:0]}; dec.rd = {h[7], h[2:0]}; dec.rb = h[6:3];
      dec.use_rb = 1'b1;
      case (h[9:8])
        2'b00: begin dec.alu = A_ADD;   
                    dec.use_ra = 1'b1; 
                    dec.reg_we = 1'b1; 
              end // ADD (register) T2 - A6.7.3: no flags 
                                                                                  // ADD (SP + reg) T1/T2 - A6.7.5 
        2'b01: begin dec.alu = A_SUB;   
                    dec.use_ra = 1'b1; 
                    dec.flags_mask = 4'b1111; 
              end // CMP (register) T2 - A6.7.18
        default: begin dec.alu = A_MOV_B; dec.reg_we = 1'b1; end // MOV (register) T1 - A6.7.40: no flags
      endcase
    end

    else if (h[15:11] == 5'b10100 || h[15:11] == 5'b01001) begin            // LDR
      // 10100 = ADR T1 - A6.7.6;  01001 = LDR (literal) T1 - A6.7.27
      // ADR T1 (add) and LDR (literal) T1 (load): address = Align(PC+4, 4) + imm8*4.
      // PC is register 15 on A, aligned down to 4 (pc_align).
      dec.valid = 1'b1; dec.alu = A_ADD; dec.reg_we = 1'b1; dec.b_imm = 1'b1;
      dec.ra = 4'hf; dec.pc_align = 1'b1;
      dec.rd = {1'b0, h[10:8]};
      dec.imm = {22'b0, h[7:0], 2'b0};
      if (h[11]) begin // 01001: LDR literal
        dec.mem_read = 1'b1; dec.mem_size = 2'b10;
      end
    end


    else if (h[15:11] == 5'b10101) begin                                  //10101 - ADD (SP + imm) T1 - A6.7.4: Rd = SP + imm8*4 
      dec.valid = 1'b1; dec.alu = A_ADD; dec.reg_we = 1'b1; dec.b_imm = 1'b1;
      dec.use_ra = 1'b1; dec.ra = 4'd13;  // denotes the SP 
      dec.rd = {1'b0, h[10:8]};
      dec.imm = {22'b0, h[7:0], 2'b0};
    end

    else if ((h & 16'hff07) == 16'h4700 ||
                 (h & 16'hff07) == 16'h4780) begin // BX (A6.7.15, h[7]=0) / BLX (register) (A6.7.14, h[7]=1)

      dec.ra = h[6:3]; dec.use_ra = 1'b1;
      dec.valid = (h[6:3] != 4'hf); // PC target register is UNPREDICTABLE
      dec.branch = BR_REG; dec.link = h[7];
      dec.reg_we = h[7]; dec.rd = 4'he;

    end 
    
    // We chose to do a 2 step store in this example
    // format wise Rm Rn Rt for STR, STRH, and STRB: 
    // STR (register) T1 A6.7.60 - 0101 000 
    // STRH (register) T1 A6.7.64 - 0101 001
    // STRB (register) T1 A6.7.62 - 0101 010
    //   step 1: address = ra (Rn) + rb (Rm), hold value for one more cycle. 
    //   step 2: store the value of rt at that address; mem_write/mem_size describe this step - make sure that id/ex owner should handle: 

    // read Rn and Rm but compute ra + rb and latch the address in a flop. 
    // read rt on one port and store at ra + rb address, with the correct memory size given in the instruction. 

    // 32 bit address extra latch will be added, let's see if we can optimize the access of it.
    else if (h[15:12] == 4'h5 && h[11:9] <= 3'b010) begin
      dec.valid = 1'b1; 
      dec.alu = A_ADD; 
      dec.mem_write = 1'b1;
      dec.ra = {1'b0,h[5:3]}; 
      dec.rb = {1'b0,h[8:6]}; 
      dec.rt = {1'b0,h[2:0]};
      dec.use_ra = 1'b1; 
      dec.use_rb = 1'b1; 
      dec.st2 = 1'b1;
      case (h[11:9])
        3'b000: dec.mem_size = 2'b10;   // STR
        3'b001: dec.mem_size = 2'b01;   // STRH
        default: dec.mem_size = 2'b00;  // STRB
      endcase
    end



    else if (h[15:12] == 4'h5 && h[11:9] >= 3'b011) begin
      // Register-offset loads only (the stores above).
      // h[11:9]: 011 LDRSB (register) A6.7.33   100 LDR (register) A6.7.28
      //          101 LDRH (register) A6.7.32    110 LDRB (register) A6.7.30
      //          111 LDRSH (register) A6.7.34
      dec.valid = 1'b1; dec.mem_read = 1'b1; dec.reg_we = 1'b1;
      dec.alu = A_ADD; dec.ra = {1'b0,h[5:3]}; dec.rb = {1'b0,h[8:6]};
      dec.use_ra = 1'b1; dec.use_rb = 1'b1;

      case (h[11:9])
        3'b011: begin dec.mem_size = 2'b00; dec.load_signed = 1'b1; end
        3'b100: dec.mem_size = 2'b10;
        3'b101: dec.mem_size = 2'b01;
        3'b110: dec.mem_size = 2'b00;
        3'b111: begin dec.mem_size = 2'b01; dec.load_signed = 1'b1; end
        default: dec.valid = 1'b0;
      endcase
    end 

    else if (h[15:12] == 4'h9) begin    // 10010 STR (imm) T2 A6.7.59 / 10011 LDR (imm) T2 A6.7.26, SP-relative
      dec.valid = 1'b1; 
      dec.alu = A_ADD; 
      dec.b_imm = 1'b1; 
      dec.use_ra = 1'b1; 
      dec.ra = 4'd13; 
      dec.imm = {22'b0, h[7:0], 2'b0}; 
      dec.mem_size = 2'b10; 
      dec.mem_read = h[11]; 
      dec.mem_write = ~h[11]; 
      dec.reg_we = h[11];
      dec.rd = {1'b0, h[10:8]};     // load destination 
      dec.rb = {1'b0, h[10:8]};     // store data (Rt) 
      dec.use_rb = ~h[11];
    end


    else if (h[15:8] == 8'hb0) begin    // ADD SP, SP, #imm7*4 (A6.7.4 T2) and SUB SP, SP, #imm7*4 (A6.7.67 T1)
      dec.valid = 1'b1; 
      dec.reg_we = 1'b1; 
      dec.b_imm = 1'b1; 
      dec.use_ra = 1'b1; 
      dec.ra = 4'd13; 
      dec.rd = 4'd13; 
      if (h[7]) dec.alu = A_SUB; else dec.alu = A_ADD;
      dec.imm = {23'b0, h[6:0], 2'b0};    // flags_mask stays 0: these don't update flags
    end

    // PUSH T1 (A6.7.50): 1011 010 M list | POP T1 (A6.7.49): 1011 110 P list
    // STM T1 (A6.7.58):  11000 Rn list   | LDM T1 (A6.7.25):  11001 Rn list
    // One command goes to the LSU's multi-transfer unit; therefore no ALU op or RF write is required here
    // (writeback.sv does the register/base writes). ra/use_ra make EX supply the original base value.
    else if (h[15:9] == 7'b1011010 || h[15:9] == 7'b1011110 ||
             h[15:11] == 5'b11000   || h[15:11] == 5'b11001) begin
      dec.multi          = 1'b1;                                    // set to high to indicate the instruction is a multi reg instruction
      dec.multi_is_stack = (h[15:12] == 4'hb);                                // based off the ARM manual op codes for push/pop/ldm/ltm
      dec.multi_is_push  = (h[15:9] == 7'b1011010);
      dec.multi_is_load  = (h[15:9] == 7'b1011110) || (h[15:11] == 5'b11001);
      dec.multi_base_reg = dec.multi_is_stack ? 4'd13 : {1'b0, h[10:8]};
      dec.multi_reg_list = {(h[15:9] == 7'b1011110) & h[8],    // [15] PC  (POP)
                            (h[15:9] == 7'b1011010) & h[8],    // [14] LR  (PUSH)
                            6'b0,
                            h[7:0]};
      dec.ra     = dec.multi_base_reg;
      dec.use_ra = 1'b1;
      // An empty list is unpredictable: reject it. PUSH/POP's extra bit counts as a register.
      dec.valid  = dec.multi_is_stack ? (h[8:0] != 9'b0) : (h[7:0] != 8'b0);

    end

    else if (h[15:13] == 3'b011 || h[15:12] == 4'h8) begin
      // Immediate word/byte/halfword loads and stores T1.
      // 0110x: STR (imm) A6.7.59 / LDR (imm) A6.7.26   (h[11]=0 store, 1 load)
      // 0111x: STRB (imm) A6.7.61 / LDRB (imm) A6.7.29
      // 1000x: STRH (imm) A6.7.63 / LDRH (imm) A6.7.31
      dec.valid = 1'b1; dec.alu = A_ADD;
      dec.ra = {1'b0,h[5:3]}; dec.rb = {1'b0,h[2:0]};
      dec.use_ra = 1'b1; dec.b_imm = 1'b1;
      dec.mem_read = h[11]; dec.mem_write = ~h[11];
      dec.reg_we = h[11]; dec.use_rb = ~h[11]; // B read is store data; ALU B is imm
      if (h[15:12] == 4'h8) begin
        dec.mem_size = 2'b01; dec.imm = {26'b0,h[10:6],1'b0};
      end else if (h[12]) begin
        dec.mem_size = 2'b00; dec.imm = {27'b0,h[10:6]};
      end else begin
        dec.mem_size = 2'b10; dec.imm = {25'b0,h[10:6],2'b0};
      end
    end 
    else if (h[15:8] == 8'hb2 || h[15:8] == 8'hba) begin // extend (b2xx) / reverse (baxx)
      dec.valid = 1'b1; dec.reg_we = 1'b1; dec.use_ra = 1'b1;
      dec.ra = {1'b0,h[5:3]};

      if (h[11:8] == 4'h2) begin
        case (h[7:6])
          2'b00: dec.alu = A_SXTH; // SXTH - A6.7.70
          2'b01: dec.alu = A_SXTB; // SXTB - A6.7.69
          2'b10: dec.alu = A_UXTH; // UXTH - A6.7.74
          2'b11: dec.alu = A_UXTB; // UXTB - A6.7.73
        endcase
      end else begin
        case (h[7:6])
          2'b00: dec.alu = A_REV;   // REV - A6.7.51
          2'b01: dec.alu = A_REV16; // REV16 - A6.7.52
          2'b10: dec.valid = 1'b0; // reserved
          2'b11: dec.alu = A_REVSH; // REVSH - A6.7.53
        endcase
      end

    end 
    
    else if (h[15:12] == 4'hd && h[11:8] < 4'he) begin // B (conditional) T1 - A6.7.10
      dec.valid = 1'b1; dec.branch = BR_COND; dec.cond = h[11:8];
      dec.imm = {{23{h[7]}},h[7:0],1'b0};
    end 
    
    else if (h[15:11] == 5'b11100) begin // B (unconditional) T2 - A6.7.10
      dec.valid = 1'b1; dec.branch = BR_IMM;
      dec.imm = {{20{h[10]}},h[10:0],1'b0};
    end 
    
    else if (h[15:11] == 5'b11110 && (t & 16'hd000) == 16'hd000) begin // BL T1 (32-bit) - A6.7.13
      dec.valid = 1'b1; dec.branch = BR_IMM; dec.link = 1'b1;
      dec.reg_we = 1'b1; dec.rd = 4'he;
      dec.imm = {{7{s}},s,i1,i2,h[9:0],t[10:0],1'b0};
    end

    else if (h[15:8] == 8'hdf) begin // SVC T1 - A6.7.68
      dec.valid = 1'b1; dec.sys_op = SYS_SVC;
      dec.imm = {24'b0,h[7:0]};
    end

    else if ((h & 16'hffef) == 16'hb662) begin // CPSIE i / CPSID i T1 (h[4] = im) - A6.7.19 CPS
      dec.valid = 1'b1; dec.sys_op = SYS_CPS;
      dec.imm = {31'b0,h[4]};
    end

    else if (h == 16'hf3ef && t[15:12] == 4'h8) begin // MRS T1 - A6.7.42
      dec.valid = sysm_ok && (t[11:8] != 4'd13) && (t[11:8] != 4'd15);
      dec.sys_op = SYS_MRS; dec.sysm = sysm;
      dec.rd = t[11:8]; dec.reg_we = 1'b1;
    end

    else if (h[15:4] == 12'hf38 && t[15:8] == 8'h88) begin // MSR (register) T1 - A6.7.43
      dec.valid = sysm_ok && (h[3:0] != 4'd13) && (h[3:0] != 4'd15);
      dec.sys_op = SYS_MSR; dec.sysm = sysm;
      dec.ra = h[3:0]; dec.use_ra = 1'b1;
    end

    else if (h == 16'hf3bf && t[15:4] == 12'h8f6) begin // ISB T1 - A6.7.24
      dec.valid = 1'b1; dec.sys_op = SYS_ISB;
    end

    // DSB T1 A6.7.22, DMB T1 A6.7.21: memory accesses already finish in order
    else if (h == 16'hf3bf && (t[15:4] == 12'h8f4 || t[15:4] == 12'h8f5)) begin
      dec.valid = 1'b1;
    end

    else if (h[15:8] == 8'hbe) begin // BKPT T1 - A6.7.12
      dec.fault = 1'b1;
    end

    else if (h[15:8] == 8'hde) begin // UDF T1 (other than 0xde00) - A6.7.72
      dec.fault = 1'b1;
    end

    else if (h[15:4] == 12'hf7f && t[15:12] == 4'ha) begin // UDF T2 - A6.7.72
      dec.fault = 1'b1;
    end

    dec.illegal = ~dec.valid;
    
    // no writes/branches/flag changes for unsupported encodings even if partially matched family set intermediate fields above.
    
    instruction_bytes = dec.bytes;
    halt_instruction = dec.halt;
    fault_instruction = ~dec.halt;

    if (!dec.valid) begin
      dec = '0; 
      dec.illegal = 1'b1; 
      dec.bytes = instruction_bytes;
      dec.halt = halt_instruction;
      dec.fault = fault_instruction; 
    end

  end
endmodule

`default_nettype wire
