module register_file(
    input logic clk, rst_n,
    input logic [3:0] ra,
    input logic [3:0] rb,
    input logic [3:0] rd,
    input logic reg_we,
    input logic [31:0] write_data,
    output logic [31:0] read_a_data,
    output logic [31:0] read_b_data,
    input logic [3:0] apsr_flag_update,
    input logic apsr_flag_we,
    output logic [3:0] apsr_flag_current,
    output logic spsel_o,
    input logic handler_mode_i,
    input logic msp_we,
    input logic [31:0] msp_wdata,
    input logic psp_we,
    input logic [31:0] psp_wdata,
    input logic spsel_we,
    input logic spsel_wdata,
    output logic [31:0] msp_o,
    output logic [31:0] psp_o,
    output logic [31:0] sp_o,
    output logic sp_is_psp_o
    );

    // picks regs by the numbers from the decoder now, the inst bitfields couldnt reach lr
    
    logic [31:0] registers[15:0];
    logic [15:0] valid;
    logic [3:0] apsr_registers;

    assign apsr_flag_current = apsr_registers;

    always_ff @(posedge clk) begin
        if (reg_we && rd != 4'd13) registers[rd] <= write_data;
    end

    always_ff @(posedge clk) begin
        if (rst_n == '0) valid <= '0;
        else if (reg_we) valid[rd] <= 1'b1;
    end

    // r13 is banked: MSP and PSP, picked by CONTROL.SPSEL (always MSP in Handler mode).
    localparam logic [31:0] SP_RESET = 32'h2000_0400;
    logic [31:0] msp, psp;
    logic spsel;
    logic wb_sp_we;

    assign sp_is_psp_o = spsel && !handler_mode_i;
    assign sp_o        = sp_is_psp_o ? psp : msp;
    assign msp_o       = msp;
    assign psp_o       = psp;
    assign spsel_o     = spsel;
    assign wb_sp_we    = reg_we && (rd == 4'd13);

    always_ff @(posedge clk) begin
        if (rst_n == '0)
            msp <= SP_RESET;
        else if (msp_we)
            msp <= {msp_wdata[31:2], 2'b00};
        else if (wb_sp_we && !sp_is_psp_o)
            msp <= {write_data[31:2], 2'b00};
    end

    always_ff @(posedge clk) begin
        if (rst_n == '0)
            psp <= 32'b0;
        else if (psp_we)
            psp <= {psp_wdata[31:2], 2'b00};
        else if (wb_sp_we && sp_is_psp_o)
            psp <= {write_data[31:2], 2'b00};
    end

    always_ff @(posedge clk) begin
        if (rst_n == '0)
            spsel <= 1'b0;
        else if (spsel_we)
            spsel <= spsel_wdata;
    end

    // An unwritten register reads as 0.
    logic [31:0] bypass_a, bypass_b;
    assign bypass_a = (ra == 4'd13) ? {write_data[31:2], 2'b00} : write_data;
    assign bypass_b = (rb == 4'd13) ? {write_data[31:2], 2'b00} : write_data;

    assign read_a_data = (reg_we && rd == ra) ? bypass_a : (ra == 4'd13) ? sp_o : valid[ra] ? registers[ra] : 32'b0;
    assign read_b_data = (reg_we && rd == rb) ? bypass_b : (rb == 4'd13) ? sp_o : valid[rb] ? registers[rb] : 32'b0;

    // Write to apsr register
    always_ff @(posedge clk) begin
        if (rst_n == '0)
            apsr_registers <= '0;
        else if (apsr_flag_we == '1)
            apsr_registers <= apsr_flag_update;
    end

endmodule
