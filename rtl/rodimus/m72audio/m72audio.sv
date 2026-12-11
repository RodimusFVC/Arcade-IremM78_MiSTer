//============================================================================
//  m72audio.sv - Irem M72-family sample counter (sound CPU -> sample ROM -> 8-bit DAC)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME irem/m72_a.cpp (Nicola Salmoria, BSD-3-Clause)
//
//  The sound CPU loads a sample address, reads the ROM byte at it (sample_r) and writes the byte back to the DAC
//  (sample_w), which also advances the address. The address port lands on different address bits per board (mode):
//    0  vigilant / kikcubic : addr = {hi, lo}                (vigilant_sample_addr_w)
//    1  shisen / m80        : addr = {hi, lo} << 2           (shisen_sample_addr_w)
//    2  rtype2 / m84        : addr = {hi, lo} << 5           (rtype2_sample_addr_w)
//    3  poundfor            : addr = {hi, lo} << 4, offs 2-3 (end address) ignored   (poundfor_sample_addr_w)
//  addr_wr with offs = 1 loads the high byte, any other offs the low byte; the other byte is the current address
//  shifted down and kept to its 8 bits, so bits above the 16-bit field are dropped. start_wr loads start directly
//  (set_sample_start, for boards whose MCU stand-in sets the address).
//  ROM read: rom_a = the address, rom_d / rom_ok come back from the board (block RAM, ddr_rom byte port, a cached
//  rom_rows client...). dout = rom_d and ready = rom_ok: the board holds the CPU's read (WAIT) until ready.
//============================================================================

module m72audio #(parameter int AW = 24)       // address bits kept (MAME 32; the board masks rom_a to its ROM)
(
    input  logic          clk,
    input  logic          rst,                  // synchronous, high: address and DAC cleared (power-on)
    input  logic  [1:0]   mode,
    input  logic          addr_wr,              // one-clock strobe
    input  logic  [1:0]   offs,
    input  logic          start_wr,             // one-clock strobe
    input  logic [AW-1:0] start,
    input  logic          data_wr,              // one-clock strobe: sample_w (DAC <= din, address + 1)
    input  logic  [7:0]   din,
    output logic [AW-1:0] rom_a,
    input  logic  [7:0]   rom_d,
    input  logic          rom_ok,               // rom_d is the byte at rom_a
    output logic  [7:0]   dout,                 // sample_r
    output logic          ready,
    output logic  [7:0]   dac,                  // DAC input (unsigned)
    output logic          dac_wr,               // one clock after a DAC write
    output logic signed [15:0] sample           // DAC as signed 16-bit, 0x80 = 0
);

logic [AW-1:0] addr;

wire [2:0]     sh   = mode == 2'd1 ? 3'd2 : mode == 2'd2 ? 3'd5 : mode == 2'd3 ? 3'd4 : 3'd0;
/* verilator lint_off UNUSED */
wire [AW-1:0]  down_w = addr >> sh;               // bits above the field are dropped by the write
/* verilator lint_on UNUSED */
wire [15:0]    down   = down_w[15:0];                 // the 16-bit field the port writes into
wire [15:0]    fld    = offs == 2'd1 ? {din, down[7:0]} : {down[15:8], din};
wire [AW-1:0]  up   = {{(AW-16){1'b0}}, fld} << sh;

always_ff @(posedge clk) begin
    dac_wr <= 1'b0;
    if (rst) begin
        addr <= '0;
        dac  <= 8'h00;
    end else begin
        if (addr_wr && !(mode == 2'd3 && offs[1])) addr <= up;
        if (start_wr) addr <= start;
        if (data_wr) begin
            dac    <= din;
            dac_wr <= 1'b1;
            addr   <= addr + 1'b1;
        end
    end
end

assign rom_a  = addr;
assign dout   = rom_d;
assign ready  = rom_ok;
assign sample = {~dac[7], dac[6:0], 8'h00};

endmodule
