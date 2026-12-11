// m72audio on the fleet pool bus types (chip_pool_pkg::m72audio_i_t / _o_t), 24 address bits.
// Fields are assigned one by one (Quartus 17: no whole-struct outputs driven from a sub-instance).
// Copyright (C) 2026 Rodimus

module m72audio_fleet (
    input  logic                       clk,
    input  chip_pool_pkg::m72audio_i_t i,
    output chip_pool_pkg::m72audio_o_t o
);

logic [23:0] rom_a;
logic  [7:0] dout, dac;
logic        ready, dac_wr;
logic signed [15:0] sample;

m72audio #(.AW(24)) u (
    .clk(clk), .rst(i.rst), .mode(i.mode), .addr_wr(i.addr_wr), .offs(i.offs), .start_wr(i.start_wr), .start(i.start),
    .data_wr(i.data_wr), .din(i.din), .rom_a(rom_a), .rom_d(i.rom_d), .rom_ok(i.rom_ok), .dout(dout), .ready(ready),
    .dac(dac), .dac_wr(dac_wr), .sample(sample)
);

assign o.rom_a  = rom_a;
assign o.dout   = dout;
assign o.ready  = ready;
assign o.dac    = dac;
assign o.dac_wr = dac_wr;
assign o.sample = sample;

endmodule
