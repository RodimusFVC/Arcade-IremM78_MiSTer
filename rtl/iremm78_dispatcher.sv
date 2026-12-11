//============================================================================
//  iremm78_dispatcher - IremM78 shared pools and board select
//  Copyright (C) 2026 Rodimus
//============================================================================

module iremm78_dispatcher
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] variant,
    input  logic  [7:0] core_byte,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [47:0] in_ports,

    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    input  logic        ioctl_wr0,

    input  logic        crt_flip,
    input  logic        pal_alt,           // M78 palette decode (Game Options)
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,
    output logic  [7:0] dealer_r,          // dealer screen (same raster as video_*, Screen Layout picks what is shown)
    output logic  [7:0] dealer_g,
    output logic  [7:0] dealer_b,

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write
);

wire is_tc  = variant == 8'd0;
wire is_m78 = variant == 8'd1;

/////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

//   idle bus values: reset asserted, no bus strobes
localparam chip_pool_pkg::z80r_i_t     Z80_IDLE      = '0;
localparam chip_pool_pkg::ym2151_i_t   YM2151_IDLE   = {1'b1, 1'b0, 1'b1, 1'b1, 1'b1, 1'b0, 8'd0, 1'b1};
localparam chip_pool_pkg::rstbuf_i_t   RSTBUF_IDLE   = {1'b1, 1'b0, 3'd0};
localparam chip_pool_pkg::m72audio_i_t M72AUDIO_IDLE = {1'b1, 48'd0};

chip_pool_pkg::z80r_i_t     z80_0_i, z80_1_i, m78_z80_0_i, m78_z80_1_i;
chip_pool_pkg::z80r_o_t     z80_0_o, z80_1_o;
chip_pool_pkg::ym2151_i_t   ym2151_0_i, m78_ym2151_0_i;
chip_pool_pkg::ym2151_o_t   ym2151_0_o;
chip_pool_pkg::rstbuf_i_t   rstbuf_0_i, m78_rstbuf_0_i;
chip_pool_pkg::rstbuf_o_t   rstbuf_0_o;
chip_pool_pkg::m72audio_i_t m72audio_0_i, m78_m72audio_0_i;
chip_pool_pkg::m72audio_o_t m72audio_0_o;

//   z80_0: Z80 main CPU 3.579545 MHz. Users: m78 (bj92)
t80sv_z80r z80_0 (.clk(clk), .i(z80_0_i), .o(z80_0_o));

//   z80_1: Z80 sound CPU 3.579545 MHz, IM 0 vector from rstbuf_0. Users: m78 (bj92)
t80sv_z80r z80_1 (.clk(clk), .i(z80_1_i), .o(z80_1_o));

//   ym2151_0: YM2151 3.579545 MHz, sound CPU ports 00-01, IRQ = rstbuf_0 RST 28. Users: m78 (bj92)
ym2151sv_fleet ym2151_0 (.clk(clk), .i(ym2151_0_i), .o(ym2151_0_o));

//   rstbuf_0: RST interrupt buffer, negative (RST 18 sound latch, RST 28 YM2151). Users: m78 (bj92)
rstbuf_fleet rstbuf_0 (.clk(clk), .i(rstbuf_0_i), .o(rstbuf_0_o));

//   m72audio_0: sample counter + 8-bit DAC, mode 1 (shisen); sample ROMs not dumped, reads 00. Users: m78 (bj92)
m72audio_fleet m72audio_0 (.clk(clk), .i(m72audio_0_i), .o(m72audio_0_o));

assign z80_0_i      = is_m78 ? m78_z80_0_i      : Z80_IDLE;
assign z80_1_i      = is_m78 ? m78_z80_1_i      : Z80_IDLE;
assign ym2151_0_i   = is_m78 ? m78_ym2151_0_i   : YM2151_IDLE;
assign rstbuf_0_i   = is_m78 ? m78_rstbuf_0_i   : RSTBUF_IDLE;
assign m72audio_0_i = is_m78 ? m78_m72audio_0_i : M72AUDIO_IDLE;

/////////////////////////////  Shared ROM blocks  /////////////////////////////

//   index 0, address-only load decode (same for every variant):
//   00000-2FFFF tiles (3 x 64K planes)  30000-37FFF main CPU  38000-3BFFF sound CPU  = packed store, banks 128K / 64K / 32K / 16K
//   3C000-3C1FF palette PROMs (ic67, ic69) = own block, read every pixel
//   rom0 = store port B, rom1 = store port A (read; the load owns it while ioctl_wr0), rom2 = PROM block
localparam int ROM_AW = 18;

logic [ROM_AW-1:0] tc_rom0_a, m78_rom0_a, m78_rom1_a, rom0_a, rom1_a, rom_pa;
logic        [8:0] m78_rom2_a, rom2_a, m78_rom3_a;
logic        [7:0] rom0_d, rom1_d, rom2_d, rom3_d;

assign rom0_a = is_tc ? tc_rom0_a : is_m78 ? m78_rom0_a : '0;
assign rom1_a = is_m78 ? m78_rom1_a : '0;
assign rom2_a = is_m78 ? m78_rom2_a : '0;

wire rom_ld = ioctl_wr0 && ioctl_addr[24:ROM_AW] == '0;
assign rom_pa = ioctl_wr0 ? ioctl_addr[ROM_AW-1:0] : rom1_a;

wire [3:0] ld_bank = {ioctl_addr[17] == 1'b0, ioctl_addr[17:16] == 2'b10, ioctl_addr[17:15] == 3'b110, ioctl_addr[17:14] == 4'b1110};
logic [7:0] ra0, ra1, ra2, ra3, rb0, rb1, rb2, rb3;
logic [3:0] rom0_hi, rom1_hi;

always_ff @(posedge clk) begin
    rom0_hi <= rom0_a[17:14];
    rom1_hi <= rom_pa[17:14];
end

dpram_dc #(.widthad_a(17)) rom_bank0
(
    .clock_a(clk), .address_a(rom_pa[16:0]), .data_a(ioctl_dout), .wren_a(rom_ld && ld_bank[3]), .q_a(ra0),
    .clock_b(clk), .address_b(rom0_a[16:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(rb0)
);

dpram_dc #(.widthad_a(16)) rom_bank1
(
    .clock_a(clk), .address_a(rom_pa[15:0]), .data_a(ioctl_dout), .wren_a(rom_ld && ld_bank[2]), .q_a(ra1),
    .clock_b(clk), .address_b(rom0_a[15:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(rb1)
);

dpram_dc #(.widthad_a(15)) rom_bank2
(
    .clock_a(clk), .address_a(rom_pa[14:0]), .data_a(ioctl_dout), .wren_a(rom_ld && ld_bank[1]), .q_a(ra2),
    .clock_b(clk), .address_b(rom0_a[14:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(rb2)
);

dpram_dc #(.widthad_a(14)) rom_bank3
(
    .clock_a(clk), .address_a(rom_pa[13:0]), .data_a(ioctl_dout), .wren_a(rom_ld && ld_bank[0]), .q_a(ra3),
    .clock_b(clk), .address_b(rom0_a[13:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(rb3)
);

assign rom0_d = ~rom0_hi[3] ? rb0 : ~rom0_hi[2] ? rb1 : ~rom0_hi[1] ? rb2 : ~rom0_hi[0] ? rb3 : 8'd0;
assign rom1_d = ~rom1_hi[3] ? ra0 : ~rom1_hi[2] ? ra1 : ~rom1_hi[1] ? ra2 : ~rom1_hi[0] ? ra3 : 8'd0;

//   rom3 = PROM block port A (read when not loading): the dealer screen's palette lookups
dpram_dc #(.widthad_a(9)) rom_prom
(
    .clock_a(clk), .address_a(ioctl_wr0 ? ioctl_addr[8:0] : m78_rom3_a), .data_a(ioctl_dout),
    .wren_a(ioctl_wr0 && ioctl_addr[24:9] == 16'h01E0),
    .q_a(rom3_d),
    .clock_b(clk), .address_b(rom2_a), .data_b(8'd0), .wren_b(1'b0), .q_b(rom2_d)
);

/////////////////////////////  Shared RAM pool  /////////////////////////////

//   block | m78 (bj92)                                          | test card
//   0 2K  | main CPU work RAM E000-E7FF (battery); B = NVRAM / hiscore | work RAM, B = hiscore
//   1 1K  | sound CPU RAM FD00-FFFF (768 bytes)                 | -
//   2 4K  | layer 0 tile code RAM, I/O C000-CFFF                | -
//   3 4K  | layer 0 attribute RAM, I/O D000-DFFF                | -
//   4 4K  | layer 0 colour RAM, I/O E000-EFFF                   | -
//   5 4K  | layer 1 tile code RAM, I/O 8000-8FFF                | -
//   6 4K  | layer 1 attribute RAM, I/O 9000-9FFF                | -
//   7 4K  | layer 1 colour RAM, I/O A000-AFFF                   | -
//   8 1K  | line buffer, 2 x 512 (A = render writes, B = display) | -
//   9 4K  | dealer screen tile code map (A = bj_view, B = render)  | -
//  10 4K  | dealer screen attribute map                          | -
//  11 4K  | dealer screen colour map                             | -
//  12 1K  | dealer screen line buffer, 2 x 512                   | -
//   port A = CPU side, port B = video / NVRAM side; all 8 bits wide
localparam int RAM_BLOCKS = 13;

ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] tc_pr_i, m78_pr_i, pool_i;
ram_pool_pkg::pram_o_t [RAM_BLOCKS-1:0] pool_o;

assign tc_pr_i[RAM_BLOCKS-1:1] = '0;
assign pool_i = is_tc ? tc_pr_i : is_m78 ? m78_pr_i : '0;

function automatic int ram_aw(input int n);
    ram_aw = n == 0 ? 11 : (n == 1 || n == 8 || n == 12) ? 10 : 12;
endfunction

genvar pn;
generate
    for (pn = 0; pn < RAM_BLOCKS; pn = pn + 1) begin : rpool
        localparam int AW = ram_aw(pn);
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(pool_i[pn].a_addr[AW-1:0]), .data_a(pool_i[pn].a_d), .wren_a(pool_i[pn].a_we),
            .q_a(pool_o[pn].a_q),
            .clock_b(clk), .address_b(pool_i[pn].b_addr[AW-1:0]), .data_b(pool_i[pn].b_d), .wren_b(pool_i[pn].b_we),
            .q_b(pool_o[pn].b_q)
        );
    end
endgenerate

/////////////////////////////  Boards  /////////////////////////////

logic        tc_ce, tc_hs, tc_vs, tc_hb, tc_vb;
logic  [7:0] tc_r, tc_g, tc_b, tc_hs_d;
logic signed [15:0] tc_audio;
logic [11:0] tc_rom_a;

assign tc_rom0_a = {6'd0, tc_rom_a};

testcard_board testcard
(
    .clk(clk),
    .reset(reset | ~is_tc),
    .pause(pause),
    .ce_pix(tc_ce),
    .in_ports(in_ports),
    .rom_a(tc_rom_a),
    .rom_d(rom0_d),
    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),
    .video_r(tc_r),
    .video_g(tc_g),
    .video_b(tc_b),
    .video_hs(tc_hs),
    .video_vs(tc_vs),
    .video_hblank(tc_hb),
    .video_vblank(tc_vb),
    .audio(tc_audio),
    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(tc_hs_d),
    .hs_write(hs_write),
    .pr_i(tc_pr_i[0:0]),
    .pr_o(pool_o[0:0])
);

//   m78 board (variant 1): Black Jack satellite unit (bj92), dealer stand-in inside the board
logic        m78_ce, m78_hs, m78_vs, m78_hb, m78_vb;
logic  [7:0] m78_r, m78_g, m78_b, m78_hs_d;
logic signed [15:0] m78_audio_l, m78_audio_r;
logic  [7:0] m78_dr, m78_dg, m78_db;

m78_board m78
(
    .clk(clk), .reset(reset | ~is_m78), .pause(pause), .ce_pix(m78_ce), .in_ports(in_ports),
    .z80_0_i(m78_z80_0_i), .z80_0_o(z80_0_o), .z80_1_i(m78_z80_1_i), .z80_1_o(z80_1_o),
    .ym2151_0_i(m78_ym2151_0_i), .ym2151_0_o(ym2151_0_o), .rstbuf_0_i(m78_rstbuf_0_i), .rstbuf_0_o(rstbuf_0_o),
    .m72audio_0_i(m78_m72audio_0_i), .m72audio_0_o(m72audio_0_o),
    .rom0_a(m78_rom0_a), .rom0_d(rom0_d), .rom1_a(m78_rom1_a), .rom1_d(rom1_d), .rom2_a(m78_rom2_a), .rom2_d(rom2_d),
    .rom3_a(m78_rom3_a), .rom3_d(rom3_d), .dealer_r(m78_dr), .dealer_g(m78_dg), .dealer_b(m78_db),
    .pr_i(m78_pr_i), .pr_o(pool_o),
    .crt_flip(crt_flip), .pal_alt(pal_alt), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(m78_r), .video_g(m78_g), .video_b(m78_b), .video_hs(m78_hs), .video_vs(m78_vs),
    .video_hblank(m78_hb), .video_vblank(m78_vb), .audio_l(m78_audio_l), .audio_r(m78_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(m78_hs_d), .hs_write(hs_write)
);

assign ce_pix       = is_tc ? tc_ce    : is_m78 ? m78_ce      : 1'b0;
assign video_r      = is_tc ? tc_r     : is_m78 ? m78_r       : 8'd0;
assign video_g      = is_tc ? tc_g     : is_m78 ? m78_g       : 8'd0;
assign video_b      = is_tc ? tc_b     : is_m78 ? m78_b       : 8'd0;
assign video_hs     = is_tc ? tc_hs    : is_m78 ? m78_hs      : 1'b0;
assign video_vs     = is_tc ? tc_vs    : is_m78 ? m78_vs      : 1'b0;
assign video_hblank = is_tc ? tc_hb    : is_m78 ? m78_hb      : 1'b1;
assign video_vblank = is_tc ? tc_vb    : is_m78 ? m78_vb      : 1'b1;
assign audio_l      = is_tc ? tc_audio : is_m78 ? m78_audio_l : 16'sd0;
assign audio_r      = is_tc ? tc_audio : is_m78 ? m78_audio_r : 16'sd0;
assign hs_data_out  = is_tc ? tc_hs_d  : is_m78 ? m78_hs_d    : 8'd0;
assign dealer_r     = is_m78 ? m78_dr : 8'd0;
assign dealer_g     = is_m78 ? m78_dg : 8'd0;
assign dealer_b     = is_m78 ? m78_db : 8'd0;

endmodule
