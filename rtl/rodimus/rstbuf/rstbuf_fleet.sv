// rstbuf on the fleet pool bus types (chip_pool_pkg::rstbuf_i_t / _o_t).
// Fields are assigned one by one (Quartus 17: no whole-struct outputs driven from a sub-instance).
// Copyright (C) 2026 Rodimus

module rstbuf_fleet (
    input  logic                     clk,
    input  chip_pool_pkg::rstbuf_i_t i,
    output chip_pool_pkg::rstbuf_o_t o
);

logic       int_o;
logic [7:0] vec;

rstbuf u (.clk(clk), .rst(i.rst), .pos(i.pos), .in(i.in), .int_o(int_o), .vec(vec));

assign o.int_o  = int_o;
assign o.vec = vec;

endmodule
