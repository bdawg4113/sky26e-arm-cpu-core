`timescale 1ns / 1ps
`default_nettype none

///////////////////////////////////////////////////////////////////////
// DO NOT CHANGE THE MODULE INTERFACE
module cycle_counter (
  input  logic        clock,
  input  logic        reset_n,

  input  logic        psel,
  input  logic        penable,
  input  logic        pwrite,
  input  logic [11:0] paddr,
  input  logic [31:0] pwdata,
  output logic [31:0] prdata,
  output logic        pready,

  // The compare interrupt (IRQ1)
  output logic        irq
);
// DO NOT CHANGE THE MODULE INTERFACE
///////////////////////////////////////////////////////////////////////

///////////////////////////////////////////////////////////////////////
// MODULE IMPLEMENTATION (YOUR EDITS) BEGINS HERE



logic [31:0] count;
logic [31:0] compare;
logic        enable, match;
logic clear_write;
logic compare_write, status_write;
logic count_read, compare_read, status_read;

assign clear_write   = psel && penable && pwrite && (paddr == 12'h004);
assign compare_write = psel && penable && pwrite && (paddr == 12'h008);
assign status_write  = psel && penable && pwrite && (paddr == 12'h00C);

assign count_read   = psel && penable && !pwrite && (paddr == 12'h000);
assign compare_read = psel && penable && !pwrite && (paddr == 12'h008);
assign status_read  = psel && penable && !pwrite && (paddr == 12'h00C);

always_ff @(posedge clock `RESET_EDGE) begin
  if (!reset_n) begin
    count <= 32'h0000_0000;
  end else if (clear_write) begin
    count <= 32'h0000_0000;
  end else begin
    count <= count + 32'd1;
  end
end

always_ff @(posedge clock `RESET_EDGE) begin
  if (!reset_n) begin
    compare <= 32'h0000_0000;
    enable  <= 1'b0;
    match   <= 1'b0;
  end else begin
    if (compare_write) compare <= pwdata;
    if (status_write)  enable  <= pwdata[0];
    if (enable && count == compare)
      match <= 1'b1;
    else if (status_write && pwdata[1])
      match <= 1'b0;
  end
end

assign irq = enable && match;

assign pready = 1'b1; // always 1 in this case 
assign prdata = count_read   ? count :
                compare_read ? compare :
                status_read  ? {30'b0, match, enable} :
                32'h0000_0000;

endmodule : cycle_counter
