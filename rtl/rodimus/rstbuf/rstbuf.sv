//============================================================================
//  rstbuf.sv - RST interrupt buffer (8080 / Z80 IM 0 vector from three request lines)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME devices/machine/rstbuf.cpp (AJR, BSD-3-Clause)
//
//  Three request lines in[0..2] set / clear bits 0x08 / 0x10 / 0x20 of the buffer, one clock after the line changes
//  (the buffer latches the lines). int_o = any bit set. vec = the opcode driven on the data bus at INTA:
//    pos = 0 (negative modification, e.g. Irem M72 / M75 / M80): 0xFF ^ buffer  (in[2] RST 18, in[1] RST 28, in[0] RST 30)
//    pos = 1 (positive modification):                            0xC7 | buffer  (in[0] RST 08, in[1] RST 10, in[2] RST 20)
//  Both lines at once give the OR of the bits (RST 08 on the negative buffer for RST 18 + RST 28).
//============================================================================

module rstbuf
(
    input  logic       clk,
    input  logic       rst,         // synchronous, high: buffer cleared
    input  logic       pos,         // 0 = negative modification, 1 = positive
    input  logic [2:0] in,          // request lines, high = asserted
    output logic       int_o,       // interrupt request, high = asserted
    output logic [7:0] vec
);

logic [2:0] buf_q;

always_ff @(posedge clk) buf_q <= rst ? 3'd0 : in;

assign int_o  = buf_q != 3'd0;
assign vec    = pos ? (8'hC7 | {2'b00, buf_q, 3'b000}) : (8'hFF ^ {2'b00, buf_q, 3'b000});

endmodule
