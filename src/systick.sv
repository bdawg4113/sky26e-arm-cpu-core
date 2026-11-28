`timescale 1ns/1ps
`default_nettype none

module systick(
    input logic clk,
    input logic rst_n,
    input logic sel,
    input logic write,
    input logic [1:0] addr, // address bits [3:2]: 00 CSR, 01 RVR, 10 CVR, 11 CALIB
    input logic [31:0] wdata,
    output logic [31:0] rdata,
    output logic tick_irq
);

    logic enable;
    logic tickint;
    logic countflag;
    logic [23:0] reload;
    logic [23:0] current;

    logic csr_read, csr_write, rvr_write, cvr_write;
    assign csr_read  = sel && !write && (addr == 2'b00);
    assign csr_write = sel &&  write && (addr == 2'b00);
    assign rvr_write = sel &&  write && (addr == 2'b01);
    assign cvr_write = sel &&  write && (addr == 2'b10);
    always_ff @( posedge clk ) begin
        if (rst_n == '0) begin
            enable <= '0;
            tickint <= '0;
            reload <= '0;
        end else begin
            if (csr_write) begin
                enable  <= wdata[0];
                tickint <= wdata[1];
            end
            if (rvr_write) reload <= wdata[23:0];
        end
    end

    always_ff @( posedge clk ) begin
        if (rst_n == '0) begin
            current <= '0;
            countflag <= '0;
        end else if (cvr_write) begin
            current <= '0;
            countflag <= '0;
        end else begin
            if (csr_read) countflag <= '0;
            if (enable) begin
                if (current == '0) begin
                    current <= reload;
                end else begin
                    current <= current - 24'd1;
                    if (current == 24'd1) countflag <= 1'b1;
                end
            end
        end
    end

    assign tick_irq = enable && tickint && !cvr_write && (current == 24'd1);

    always_comb begin
        case(addr)
            2'b00: begin : CSR
                rdata = {15'b0, countflag, 13'b0, 1'b1, tickint, enable};
            end
            2'b01: begin : RVR
                rdata = {8'b0, reload};
            end
            2'b10: begin : CVR
                rdata = {8'b0, current};
            end
            2'b11: begin : CALIB
                rdata = '0;
            end
        endcase
    end

endmodule
`default_nettype wire
