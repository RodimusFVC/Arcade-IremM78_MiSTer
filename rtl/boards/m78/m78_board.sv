//============================================================================
//  m78_board.sv - Irem M78 Black Jack satellite unit (bj92) with a built-in dealer stand-in
//  Copyright (C) 2026 Rodimus
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
//  documentation files (the "Software"), to deal in the Software without restriction, including without limitation
//  the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
//  permit persons to whom the Software is furnished to do so, subject to the following conditions:
//  The above copyright notice and this permission notice shall be included in all copies or substantial portions of
//  the Software.
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
//  WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
//  TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//
//  Based on MAME m78.cpp (Angelo Salese, BSD-3-Clause)
//  Boards never instantiate a CPU, sound chip, ROM store or board RAM. Drive the pool ports.
//  clk = 48 MHz. Pixel clock 16 MHz (3 clocks), 640 x 448 total, 512 x 384 visible (#unverified: no schematic; the tile RAM the
//  program uses spans 61 x 45 cells). Main and sound Z80 3.579545 MHz, YM2151 3.579545 MHz (fractional enables).
//  Video: two 64 x 64 maps of 8 x 8 3bpp tiles (tile / attribute / colour RAM each), layer 1 opaque, layer 0 over it
//  with pen 0 clear, rendered a line ahead into one line buffer (pool block 8). Layer 0 = the card being dealt, moved
//  by I/O B800 / BC00: E1 / 90 = no offset (the values the program leaves while the card sits in its place; layer 0 is
//  empty otherwise). Layer 1 uses B000 / B400 relative to 01 / 00 (constant). Scroll direction #unverified.
//  Palette = two 4-bit PROMs per entry (index = colour * 8 + pen), BBRRGGII weights (#unverified).
//============================================================================

module m78_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,

    output chip_pool_pkg::z80r_i_t     z80_0_i,
    input  chip_pool_pkg::z80r_o_t     z80_0_o,
    output chip_pool_pkg::z80r_i_t     z80_1_i,
    input  chip_pool_pkg::z80r_o_t     z80_1_o,
    output chip_pool_pkg::ym2151_i_t   ym2151_0_i,
    input  chip_pool_pkg::ym2151_o_t   ym2151_0_o,
    output chip_pool_pkg::rstbuf_i_t   rstbuf_0_i,
    input  chip_pool_pkg::rstbuf_o_t   rstbuf_0_o,
    output chip_pool_pkg::m72audio_i_t m72audio_0_i,
    input  chip_pool_pkg::m72audio_o_t m72audio_0_o,

    output logic [17:0] rom0_a,
    input  logic  [7:0] rom0_d,
    output logic [17:0] rom1_a,
    input  logic  [7:0] rom1_d,
    output logic  [8:0] rom2_a,
    input  logic  [7:0] rom2_d,
    output logic  [8:0] rom3_a,                      // palette PROMs, second read port (dealer screen)
    input  logic  [7:0] rom3_d,

    output ram_pool_pkg::pram_i_t [12:0] pr_i,
    input  ram_pool_pkg::pram_o_t [12:0] pr_o,

    input  logic        crt_flip,
    input  logic        pal_alt,                     // palette decode: 0 = version B (default), 1 = version A
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,
    output logic  [7:0] dealer_r,                    // dealer screen, same raster / blanking as video_*
    output logic  [7:0] dealer_g,
    output logic  [7:0] dealer_b,

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write
);

localparam logic [26:0] CPU_NUM = 27'd3579545;
localparam logic [26:0] CPU_DEN = 27'd48000000;
localparam logic  [7:0] L0X0 = 8'hE1, L0Y0 = 8'h91;   // layer 0 scroll values that place it unshifted

/////////////////////////////  Video timing  /////////////////////////////

logic [1:0] ph;                                      // three clocks per pixel
logic [9:0] hcnt;
logic [8:0] vcnt;
always_ff @(posedge clk) begin
    if (reset) begin
        ph <= 2'd0; hcnt <= 10'd0; vcnt <= 9'd0;
    end else begin
        ph <= (ph == 2'd2) ? 2'd0 : ph + 2'd1;
        if (ph == 2'd2) begin
            if (hcnt == 10'd639) begin
                hcnt <= 10'd0;
                vcnt <= (vcnt == 9'd447) ? 9'd0 : vcnt + 9'd1;
            end else hcnt <= hcnt + 10'd1;
        end
    end
end
assign ce_pix = ph == 2'd2;

wire       line_start = ce_pix && hcnt == 10'd639;       // next clock: hcnt 0 of the next line
wire [8:0] vnext      = (vcnt == 9'd447) ? 9'd0 : vcnt + 9'd1;
wire       frame_tick = line_start && vnext == 9'd384;   // vblank begins

/////////////////////////////  Main CPU  /////////////////////////////
// 0000-7FFF ROM (index 0x30000), E000-E7FF RAM (pool 0, battery). I/O (16-bit port, in / out (c)): 2000 r DSW1 /
// w sound latch, 3000 r IN1 / w lamps, 4000 dealer link, 5000 r IN0, 8000-AFFF layer 1 RAMs, B000-BFFF scroll,
// C000-EFFF layer 0 RAMs, F000 w layer control. IRQ (IM 1) from vblank start until acknowledged.

logic [26:0] macc, sacc;
logic        main_ce, snd_ce;
wire  [26:0] macc_n = macc + CPU_NUM;
wire  [26:0] sacc_n = sacc + CPU_NUM;
always_ff @(posedge clk) begin
    if (reset)                  begin macc <= 27'd0; main_ce <= 1'b0; end
    else if (macc_n >= CPU_DEN) begin macc <= macc_n - CPU_DEN; main_ce <= 1'b1; end
    else                        begin macc <= macc_n; main_ce <= 1'b0; end
    if (reset)                  begin sacc <= 27'd13; snd_ce <= 1'b0; end
    else if (sacc_n >= CPU_DEN) begin sacc <= sacc_n - CPU_DEN; snd_ce <= 1'b1; end
    else                        begin sacc <= sacc_n; snd_ce <= 1'b0; end
end

wire [15:0] ma    = z80_0_o.a;
wire  [7:0] mdo   = z80_0_o.dout;
wire        mmreq = ~z80_0_o.mreq_n & z80_0_o.rfsh_n;
wire        mwr   = ~z80_0_o.wr_n;
wire        mio   = ~z80_0_o.iorq_n & z80_0_o.m1_n;
wire        minta = ~z80_0_o.iorq_n & ~z80_0_o.m1_n;

logic mio_wr_d;
always_ff @(posedge clk) mio_wr_d <= mio & mwr;
wire m_iow = mio & mwr & ~mio_wr_d;                  // one clock per I/O write

wire io_l1  = ma[15:12] == 4'h8 || ma[15:12] == 4'h9 || ma[15:12] == 4'hA;
wire io_l0  = ma[15:12] == 4'hC || ma[15:12] == 4'hD || ma[15:12] == 4'hE;
wire m_wram = ma[15:11] == 5'b11100;                 // E000-E7FF

logic [7:0] scr0x, scr0y, scr1x, scr1y, lctl, lamps, snd_latch;
logic       snd_pend, irq;

always_ff @(posedge clk) begin
    if (reset) begin
        scr0x <= 8'h01; scr0y <= 8'hFE; scr1x <= 8'h01; scr1y <= 8'h00; lctl <= 8'd0; lamps <= 8'd0; snd_latch <= 8'd0;
    end else if (m_iow) begin
        case (ma[15:12])
            4'h2: snd_latch <= mdo;
            4'h3: lamps <= mdo;
            4'hB: case (ma[11:10])
                      2'd0: scr1x <= mdo;
                      2'd1: scr1y <= mdo;
                      2'd2: scr0x <= mdo;
                      default: scr0y <= mdo;
                  endcase
            4'hF: lctl <= mdo;
            default: ;
        endcase
    end
end

always_ff @(posedge clk) begin
    if (reset)           irq <= 1'b0;
    else if (frame_tick) irq <= 1'b1;
    else if (minta)      irq <= 1'b0;
end

// coin mech: a Coin press becomes the sequence the program's IRQ handler checks (IN0 bits 4 / 5, one frame each):
// both high, then bit 4 low with bit 5 high, then idle (bit 4 high, bit 5 low)
logic [1:0] coin_ph;
logic       coin_d;
always_ff @(posedge clk) begin
    if (reset) begin coin_ph <= 2'd0; coin_d <= 1'b0; end
    else if (frame_tick) begin
        coin_d <= in_ports[5];
        if (coin_ph != 2'd0)               coin_ph <= coin_ph + 2'd1;
        else if (in_ports[5] && !coin_d)   coin_ph <= 2'd1;
    end
end
wire [1:0] coin_b54 = (coin_ph == 2'd1) ? 2'b11 : (coin_ph == 2'd2) ? 2'b10 : 2'b01;
wire [7:0] in0      = {in_ports[7:6], coin_b54[1], coin_b54[0], in_ports[3:0]};

logic [7:0] link_q;
logic [4:0] dealer_total;
logic       round_live, view_hole, view_total;
logic [3:0] view_n;
logic [63:0] view_cards;
bj_dealer dealer
(
    .clk(clk), .reset(reset), .frame(frame_tick), .unit(in_ports[39:37]),
    .link_wr(m_iow && ma[15:12] == 4'h4), .link_wd(mdo), .link_q(link_q),
    .dealer_total(dealer_total), .round_live(round_live),
    .view_n(view_n), .view_cards(view_cards), .view_hole(view_hole), .view_total(view_total)
);

// dealer screen map (pool blocks 9-11, port A): repainted from the dealer's hand
logic [11:0] dv_a;
logic  [7:0] dv_t, dv_at, dv_c;
logic        dv_we;
bj_view view
(
    .clk(clk), .reset(reset), .n(view_n), .cards(view_cards), .hole(view_hole), .show_total(view_total),
    .total(dealer_total), .wa(dv_a), .w_tile(dv_t), .w_attr(dv_at), .w_col(dv_c), .we(dv_we)
);

logic [7:0] main_rom_q, snd_rom_q;
logic [7:0] mport;
always_comb begin
    case (ma[15:12])
        4'h2: mport = in_ports[39:32];
        4'h3: mport = in_ports[15:8];
        4'h4: mport = link_q;
        4'h5: mport = in0;
        4'h8: mport = pr_o[5].a_q;
        4'h9: mport = pr_o[6].a_q;
        4'hA: mport = pr_o[7].a_q;
        4'hC: mport = pr_o[2].a_q;
        4'hD: mport = pr_o[3].a_q;
        4'hE: mport = pr_o[4].a_q;
        default: mport = 8'hFF;
    endcase
end

logic [7:0] mdi;
always_comb begin
    if (minta)        mdi = 8'hFF;
    else if (mio)     mdi = mport;
    else if (!ma[15]) mdi = main_rom_q;
    else if (m_wram)  mdi = pr_o[0].a_q;
    else              mdi = 8'hFF;
end

assign z80_0_i = {~reset, main_ce & ~pause, 1'b1, ~irq, 1'b1, mdi};

/////////////////////////////  Sound CPU, FM, samples  /////////////////////////////
// Sound Z80: 0000-3FFF ROM (index 0x38000), FD00-FFFF RAM (pool 1). I/O: 00-01 YM2151, 80 r latch / 80-81 w sample
// address, 82 w sample to DAC, 83 w latch acknowledge, 84 r sample ROM byte. IM 0 vector from the RST buffer: RST 18 =
// latch pending, RST 28 = YM2151 /IRQ. NMI on every second line. The sample ROMs were never dumped (read 00).

wire [15:0] sa    = z80_1_o.a;
wire  [7:0] sdo   = z80_1_o.dout;
wire        smreq = ~z80_1_o.mreq_n & z80_1_o.rfsh_n;
wire        srd   = ~z80_1_o.rd_n;
wire        swr   = ~z80_1_o.wr_n;
wire        sio   = ~z80_1_o.iorq_n & z80_1_o.m1_n;
wire        sinta = ~z80_1_o.iorq_n & ~z80_1_o.m1_n;

logic sio_wr_d;
always_ff @(posedge clk) sio_wr_d <= sio & swr;
wire s_wr_io = sio & swr & ~sio_wr_d;

always_ff @(posedge clk) begin
    if (reset)                                     snd_pend <= 1'b0;
    else if (m_iow && ma[15:12] == 4'h2)           snd_pend <= 1'b1;
    else if (s_wr_io && sa[7:0] == 8'h83)          snd_pend <= 1'b0;
end

logic [5:0] nmi_cnt;
always_ff @(posedge clk) begin
    if (reset)                                      nmi_cnt <= 6'd0;
    else if (line_start && vnext[0])                nmi_cnt <= 6'd63;
    else if (nmi_cnt != 6'd0)                       nmi_cnt <= nmi_cnt - 6'd1;
end

wire s_ym   = sio && sa[7:1] == 7'd0;
wire s_rd84 = sio && srd && sa[7:0] == 8'h84;
wire s_ram  = sa[15:8] == 8'hFD || sa[15:8] == 8'hFE || sa[15:8] == 8'hFF;

logic [7:0] sport;
always_comb begin
    if (s_ym)                     sport = ym2151_0_o.dout;
    else if (sa[7:0] == 8'h80)    sport = snd_latch;
    else if (sa[7:0] == 8'h84)    sport = m72audio_0_o.dout;
    else                          sport = 8'hFF;
end

logic [7:0] sdi;
always_comb begin
    if (sinta)                    sdi = rstbuf_0_o.vec;
    else if (sio)                 sdi = sport;
    else if (sa[15:14] == 2'b00)  sdi = snd_rom_q;
    else if (s_ram)               sdi = pr_o[1].a_q;
    else                          sdi = 8'hFF;
end

assign z80_1_i = {~reset, snd_ce & ~pause, ~(s_rd84 & ~m72audio_0_o.ready), ~rstbuf_0_o.int_o, nmi_cnt == 6'd0, sdi};

assign rstbuf_0_i   = {reset, 1'b0, snd_pend, ~ym2151_0_o.irq_n, 1'b0};
assign ym2151_0_i   = {reset, snd_ce, ~s_ym, ~swr, ~srd, sa[0], sdo, 1'b1};
assign m72audio_0_i = {reset, 2'd1, s_wr_io && sa[7:1] == 7'h40, {1'b0, sa[0]}, 1'b0, 24'd0,
                       s_wr_io && sa[7:0] == 8'h82, sdo, 8'h00, 1'b1};

function automatic logic signed [15:0] sat16(input logic signed [17:0] x);
    sat16 = (x > 18'sd32767) ? 16'sh7FFF : (x < -18'sd32768) ? 16'sh8000 : x[15:0];
endfunction
wire signed [17:0] dac18 = {{2{m72audio_0_o.sample[15]}}, m72audio_0_o.sample};
wire signed [17:0] yml18 = {{2{ym2151_0_o.left[15]}},  ym2151_0_o.left};
wire signed [17:0] ymr18 = {{2{ym2151_0_o.right[15]}}, ym2151_0_o.right};
always_ff @(posedge clk) begin                       // YM2151 x 0.5, DAC x 0.25
    audio_l <= sat16((yml18 >>> 1) + (dac18 >>> 2));
    audio_r <= sat16((ymr18 >>> 1) + (dac18 >>> 2));
end

/////////////////////////////  CPU ROM fetch (store port A, shared)  /////////////////////////////
// Even clocks fetch for the main CPU, odd clocks for the sound CPU; each keeps the byte for its last address.

logic rp;
always_ff @(posedge clk) begin
    rp <= ~rp;
    if (rp) main_rom_q <= rom1_d;                    // address presented on the previous (even) clock
    else    snd_rom_q  <= rom1_d;
end
assign rom1_a = rp ? (18'h38000 + {4'd0, sa[13:0]}) : (18'h30000 + {3'd0, ma[14:0]});

/////////////////////////////  Line-ahead render  /////////////////////////////
// For line rnext: pass 0 = layer 1 (opaque), pass 1 = layer 0 (pen 0 clear) -> player line buffer; pass 2 = dealer
// screen map (opaque, no scroll) -> dealer line buffer. 65 tiles each (fine scroll). Per tile:
// map RAMs (pool port B, one clock), three ROM plane bytes (store port B), then 8 line-buffer writes; the fetch of the
// next tile runs during the writes. Map cell = column * 64 + row (column = x / 8).

// line_start = the clock before line vnext begins: render line rnext (the one after it) during line vnext, so the
// display of a line reads a buffer finished a whole line earlier
function automatic logic [8:0] sx9(input logic [7:0] v);   // scroll offset, signed (#unverified)
    sx9 = {v[7], v};
endfunction
wire [8:0] rnext = (vnext == 9'd447) ? 9'd0 : vnext + 9'd1;
wire [8:0] src_y = crt_flip ? 9'd383 - rnext : rnext;

logic        rd_go;
logic  [1:0] rd_pass;
logic  [6:0] rd_t;                                   // tile 0-64 of the pass
logic  [2:0] rd_s;                                   // fetch step
logic  [8:0] ly;                                     // layer line
logic  [8:0] lsx;                                    // layer x scroll
logic [12:0] f_code;
logic  [3:0] f_col;
logic        f_fx, f_fy;
logic  [7:0] f_p2, f_p1;
logic        w_full;                                 // a fetched tile waits in q_* for the writer
logic  [7:0] q_p2, q_p1, q_p0, w_p2, w_p1, w_p0;
logic  [3:0] q_col, w_col;
logic        q_fx, w_fx;
logic  [1:0] q_pass, w_pass;
logic  [9:0] q_x0, w_x0;                             // first pixel x of the tile (signed: -7 .. 512)
logic  [3:0] w_k;                                    // pixel 0-7 being written, 8 = idle
logic        w_buf;

wire  [5:0] tcol   = lsx[8:3] + rd_t[5:0];
wire [11:0] map_a  = {tcol, ly[8:3]};
wire  [2:0] fy     = f_fy ? ~ly[2:0] : ly[2:0];

always_ff @(posedge clk) begin
    if (reset) begin
        rd_go <= 1'b0; w_full <= 1'b0; w_k <= 4'd8;
    end else begin
        if (line_start && rnext < 9'd384) begin      // start the next line's render (the previous one is done)
            rd_go <= 1'b1; rd_pass <= 2'd0; rd_t <= 7'd0; rd_s <= 3'd0; w_buf <= rnext[0];
            ly  <= src_y + sx9(scr1y - 8'h00);
            lsx <= sx9(scr1x - 8'h01);
        end else if (rd_go) begin
            case (rd_s)
                3'd0: rd_s <= 3'd1;                                              // map address out
                3'd1: begin                                                      // map bytes in
                          if (rd_pass == 2'd2) begin
                              f_code <= {pr_o[10].b_q[4:0], pr_o[9].b_q}; f_col <= pr_o[11].b_q[3:0];
                              f_fx <= pr_o[11].b_q[4]; f_fy <= pr_o[11].b_q[5];
                          end else if (rd_pass == 2'd1) begin
                              f_code <= {pr_o[3].b_q[4:0], pr_o[2].b_q}; f_col <= pr_o[4].b_q[3:0];
                              f_fx <= pr_o[4].b_q[4]; f_fy <= pr_o[4].b_q[5];
                          end else begin
                              f_code <= {pr_o[6].b_q[4:0], pr_o[5].b_q}; f_col <= pr_o[7].b_q[3:0];
                              f_fx <= pr_o[7].b_q[4]; f_fy <= pr_o[7].b_q[5];
                          end
                          rd_s <= 3'd2;
                      end
                3'd2: rd_s <= 3'd3;                                              // plane 2 address out
                3'd3: begin f_p2 <= rom0_d; rd_s <= 3'd4; end                    // plane 2 in, plane 1 address out
                3'd4: begin f_p1 <= rom0_d; rd_s <= 3'd5; end                    // plane 1 in, plane 0 address out
                3'd5: if (!w_full) begin                                         // plane 0 in: hand to the writer
                          w_full <= 1'b1; q_p2 <= f_p2; q_p1 <= f_p1; q_p0 <= rom0_d; q_col <= f_col; q_fx <= f_fx;
                          q_pass <= rd_pass; q_x0 <= {3'd0, rd_t} * 10'd8 - {7'd0, lsx[2:0]};
                          rd_s <= 3'd0;
                          if (rd_t == 7'd64) begin
                              rd_t <= 7'd0;
                              if (rd_pass == 2'd2) rd_go <= 1'b0;
                              else if (rd_pass == 2'd1) begin                  // dealer screen: no scroll
                                  rd_pass <= 2'd2; ly <= src_y; lsx <= 9'd0;
                              end else begin
                                  rd_pass <= 2'd1;
                                  ly  <= src_y + sx9(scr0y - L0Y0);
                                  lsx <= sx9(scr0x - L0X0);
                              end
                          end else rd_t <= rd_t + 7'd1;
                      end
                default: rd_s <= 3'd0;
            endcase
        end
        if (w_k == 4'd8 || w_k == 4'd7) begin        // take the waiting tile as the last pixel goes out: 8 clocks / tile
            if (w_full) begin
                w_k <= 4'd0; w_full <= 1'b0;
                w_p2 <= q_p2; w_p1 <= q_p1; w_p0 <= q_p0; w_col <= q_col; w_fx <= q_fx; w_pass <= q_pass; w_x0 <= q_x0;
            end else w_k <= 4'd8;
        end else w_k <= w_k + 4'd1;
    end
end

// the fetch FSM's ROM address: plane 2 (0x20000), plane 1 (0x10000), plane 0 (0x00000) + code * 8 + row
always_comb begin
    case (rd_s)
        3'd2:    rom0_a = {2'b10, f_code, fy};
        3'd3:    rom0_a = {2'b01, f_code, fy};
        default: rom0_a = {2'b00, f_code, fy};
    endcase
end

// writer: pixel k of the tile (flip x reverses), bit 7 of each plane byte = leftmost pixel
logic [7:0] wq2, wq1, wq0;
wire  [2:0] wbit  = w_fx ? w_k[2:0] : ~w_k[2:0];
wire  [2:0] wpen  = {w_p2[wbit], w_p1[wbit], w_p0[wbit]};
wire  [9:0] wx    = w_x0 + {7'd0, w_k[2:0]};
wire        w_on  = w_k != 4'd8 && !wx[9] && (w_pass != 2'd1 || wpen != 3'd0);   // wx 0-511 (wx[9] = off either side)
wire  [8:0] wxs   = crt_flip ? ~wx[8:0] : wx[8:0];

/////////////////////////////  Display  /////////////////////////////

wire  [8:0] dx = hcnt[8:0];
logic [1:0] dly_hb, dly_vb, dly_hs, dly_vs;
wire       hblank = hcnt >= 10'd512;
wire       vblank = vcnt >= 9'd384;
wire [9:0] hs0    = 10'd560 + {{4{h_adj[3]}}, h_adj, 2'b00};
wire [8:0] vs0    = 9'd400 + {{5{v_adj[3]}}, v_adj};
wire       hsync  = hcnt >= hs0 && hcnt < hs0 + 10'd48;
wire       vsync  = vcnt >= vs0 && vcnt < vs0 + 9'd4;

// pixel x: ph 0 line buffer address; ph 1 index in -> PROM high-nibble address; ph 2 high nibble in -> low-nibble
// address; ph 0 of x + 1 low nibble in -> colour; out on the ce edge of x + 1 (player: PROM port B, dealer: port A)
logic [7:0] idx_p, idx_d, hi_p, hi_d;
logic [23:0] rgb_p, rgb_d;
assign rom2_a = (ph == 2'd1) ? {1'b0, pr_o[8].b_q}  : {1'b1, idx_p};
assign rom3_a = (ph == 2'd1) ? {1'b0, pr_o[12].b_q} : {1'b1, idx_d};

// Palette: d = {PROM 1 nibble, PROM 2 nibble}; the colour is PROM 1's nibble alone. Pages are changed by recolouring
// old text to colour $F without rewriting its tiles: PROM 1 gives every pen of colour $F the same green (the felt's
// two pens differ only in PROM 2), so leftovers and blank-tile panels vanish into a plain felt, as on the flyer.
// Every other on-screen colour has equal nibbles. PROM 2's use is unknown (not shown). Version B: bit 0 = R, 1 = G,
// 2 = B, 3 = intensity; version A: bit 3 = R, bit 0 = intensity. Levels own (#unverified): colour 210, intensity +45.
function automatic logic [7:0] lvl(input logic c, input logic i);
    lvl = (c ? 8'd210 : 8'd0) + (i ? 8'd45 : 8'd0);
endfunction
function automatic logic [23:0] pal(input logic [7:0] d, input logic alt);  // {R, G, B}
    if (alt) pal = {lvl(d[7], d[4]), lvl(d[5], d[4]), lvl(d[6], d[4])};
    else     pal = {lvl(d[4], d[7]), lvl(d[5], d[7]), lvl(d[6], d[7])};
endfunction

always_ff @(posedge clk) begin
    case (ph)
        2'd1: begin idx_p <= pr_o[8].b_q; idx_d <= pr_o[12].b_q; end
        2'd2: begin hi_p <= rom2_d; hi_d <= rom3_d; end
        default: begin rgb_p <= pal({hi_p[3:0], rom2_d[3:0]}, pal_alt); rgb_d <= pal({hi_d[3:0], rom3_d[3:0]}, pal_alt); end
    endcase
    if (ce_pix) begin
        {dly_hb, dly_vb, dly_hs, dly_vs} <= {dly_hb[0], hblank, dly_vb[0], vblank, dly_hs[0], hsync, dly_vs[0], vsync};
        video_hblank <= dly_hb[0];                  // colour leaves one pixel after its line buffer read
        video_vblank <= dly_vb[0];
        video_hs     <= dly_hs[0];
        video_vs     <= dly_vs[0];
        if (dly_hb[0] || dly_vb[0]) begin {video_r, video_g, video_b} <= 24'd0; {dealer_r, dealer_g, dealer_b} <= 24'd0; end
        else begin {video_r, video_g, video_b} <= rgb_p; {dealer_r, dealer_g, dealer_b} <= rgb_d; end
    end
end

/////////////////////////////  RAM pool ports  /////////////////////////////
// pram_i_t = {a_addr[15:0], a_d, a_we, b_addr[15:0], b_d, b_we}

wire t_we = mio & mwr;
assign pr_i[0] = {5'd0, ma[10:0], mdo, mmreq & mwr & m_wram,                        // main RAM E000-E7FF
                  5'd0, hs_address[10:0], hs_data_in, hs_write};                    // NVRAM / hiscore
assign pr_i[1] = {6'd0, sa[9:0], sdo, smreq & swr & s_ram,                          // sound RAM FD00-FFFF
                  16'd0, 8'd0, 1'b0};
assign pr_i[2] = {4'd0, ma[11:0], mdo, t_we && ma[15:12] == 4'hC, 4'd0, map_a, 8'd0, 1'b0};   // layer 0 tile
assign pr_i[3] = {4'd0, ma[11:0], mdo, t_we && ma[15:12] == 4'hD, 4'd0, map_a, 8'd0, 1'b0};   // layer 0 attribute
assign pr_i[4] = {4'd0, ma[11:0], mdo, t_we && ma[15:12] == 4'hE, 4'd0, map_a, 8'd0, 1'b0};   // layer 0 colour
assign pr_i[5] = {4'd0, ma[11:0], mdo, t_we && ma[15:12] == 4'h8, 4'd0, map_a, 8'd0, 1'b0};   // layer 1 tile
assign pr_i[6] = {4'd0, ma[11:0], mdo, t_we && ma[15:12] == 4'h9, 4'd0, map_a, 8'd0, 1'b0};   // layer 1 attribute
assign pr_i[7] = {4'd0, ma[11:0], mdo, t_we && ma[15:12] == 4'hA, 4'd0, map_a, 8'd0, 1'b0};   // layer 1 colour
assign pr_i[8] = {6'd0, w_buf, wxs, {1'b0, w_col, wpen}, w_on && w_pass != 2'd2,     // player line buffer: render
                  6'd0, vcnt[0], dx, 8'd0, 1'b0};                                    // display reads (line vcnt)
assign pr_i[9]  = {4'd0, dv_a, dv_t,  dv_we, 4'd0, map_a, 8'd0, 1'b0};               // dealer map: tile
assign pr_i[10] = {4'd0, dv_a, dv_at, dv_we, 4'd0, map_a, 8'd0, 1'b0};               // dealer map: attribute
assign pr_i[11] = {4'd0, dv_a, dv_c,  dv_we, 4'd0, map_a, 8'd0, 1'b0};               // dealer map: colour
assign pr_i[12] = {6'd0, w_buf, wxs, {1'b0, w_col, wpen}, w_on && w_pass == 2'd2,     // dealer line buffer
                  6'd0, vcnt[0], dx, 8'd0, 1'b0};

assign hs_data_out = pr_o[0].b_q;

endmodule
