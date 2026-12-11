//============================================================================
//  m78_layout.sv - Screen Layout for the M78 Black Jack core: dealer screen + player screen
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
//  The board gives two 512 x 384 screens on one raster (top = dealer, bottom = player; the game is turned 90 degrees
//  clockwise for viewing). Layout (same eight settings as the PunchOut core):
//    0 Vert. Top/Bottom   HDMI: dealer above player (framebuffer 384 x 1024)   CRT: player
//    1 Horz. Top|Bottom   HDMI: dealer left of player (768 x 512)               CRT: player
//    2 Horz. Bottom|Top   HDMI: player left of dealer                           CRT: player
//    3 Vert. Bottom/Top   HDMI: player above dealer                             CRT: player
//    4 Single Top         dealer only (native; screen_rotate turns it for HDMI)
//    5 Single Bottom      player only (native; screen_rotate)
//    6 Split Top>HDMI     HDMI: dealer (384 x 512)   CRT: player
//    7 Split Top>CRT      HDMI: player               CRT: dealer
//  Framebuffer modes: each screen's lines are kept two at a time, then written turned (native line y = portrait
//  column 383 - y, native x = portrait row), two portrait pixels per 64-bit DDR beat; triple buffered on FB_VBL.
//============================================================================

module m78_layout
(
    input  logic        clk,
    input  logic  [2:0] layout,
    input  logic        direct_video,
    input  logic        ce_pix,
    input  logic        hs_in, vs_in, hblank_in, vblank_in,
    input  logic [23:0] top_rgb,            // dealer {R, G, B}
    input  logic [23:0] bot_rgb,            // player
    output logic [23:0] rgb_out,            // native picture (CRT, and HDMI in modes 4 / 5 via screen_rotate)
    output logic        fb_en,
    output logic [11:0] fb_w,
    output logic [11:0] fb_h,
    output logic [11:0] ar_x,
    output logic [11:0] ar_y,
    output logic [31:0] fb_base,
    input  logic        fb_vbl,
    output logic        DDRAM_CLK,
    input  logic        DDRAM_BUSY,
    output logic  [7:0] DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic  [7:0] DDRAM_BE,
    output logic        DDRAM_WE
);

localparam [28:0] FB0_W  = 29'h06600000;      // 64-bit word address of buffer 0 (byte 0x33000000), 16 MB apart
localparam [13:0] STRIDE = 14'd3072;          // bytes per framebuffer row (768 pixels x 4)

wire nat_top = layout == 3'd4 || layout == 3'd7;
wire fb_on   = layout != 3'd4 && layout != 3'd5 && !direct_video;
wire en_top  = layout != 3'd7;                // dealer goes to the framebuffer
wire en_bot  = layout != 3'd6;                // player goes to the framebuffer
wire horz    = layout == 3'd1 || layout == 3'd2;
wire vert    = layout == 3'd0 || layout == 3'd3;
wire bot_1st = layout == 3'd2 || layout == 3'd3;

assign rgb_out = nat_top ? top_rgb : bot_rgb;
assign fb_w    = horz ? 12'd768 : 12'd384;
assign fb_h    = vert ? 12'd1024 : 12'd512;
assign ar_x    = 12'd3;
assign ar_y    = vert ? 12'd8 : horz ? 12'd2 : 12'd4;

// placement of each screen in the framebuffer (pixels): [0] = dealer, [1] = player
wire [9:0] xo [2];
wire [9:0] yo [2];
assign xo[0] = (horz &&  bot_1st) ? 10'd384 : 10'd0;   assign yo[0] = (vert &&  bot_1st) ? 10'd512 : 10'd0;
assign xo[1] = (horz && !bot_1st) ? 10'd384 : 10'd0;   assign yo[1] = (vert && !bot_1st) ? 10'd512 : 10'd0;

/////////////////////////////  Capture: 4 native lines per screen  /////////////////////////////
// one store per screen and line parity ({half, x}), so one read gives both pixels of a beat

logic  [8:0] cx = 9'd0;
logic  [8:0] cy = 9'd0;
logic        old_hb = 1'b1, old_vb = 1'b1;
logic        pair_req = 1'b0;
logic  [7:0] pair_n;                          // line pair 0-191 (lines 2n, 2n + 1)
logic        pair_h;                          // which half of the stores holds it
wire   [9:0] rd_a;
wire  [23:0] q_t0, q_t1, q_b0, q_b1;          // dealer / player, even / odd line
logic        w_take;

wire cap_we = ce_pix && !hblank_in && !vblank_in;
wire [9:0] cap_a = {cy[1], cx};
dpram_dc #(.widthad_a(10), .width_a(24)) cap_t0
(
    .clock_a(clk), .address_a(cap_a), .data_a(top_rgb), .wren_a(cap_we && !cy[0]), .q_a(),
    .clock_b(clk), .address_b(rd_a), .data_b(24'd0), .wren_b(1'b0), .q_b(q_t0)
);
dpram_dc #(.widthad_a(10), .width_a(24)) cap_t1
(
    .clock_a(clk), .address_a(cap_a), .data_a(top_rgb), .wren_a(cap_we && cy[0]), .q_a(),
    .clock_b(clk), .address_b(rd_a), .data_b(24'd0), .wren_b(1'b0), .q_b(q_t1)
);
dpram_dc #(.widthad_a(10), .width_a(24)) cap_b0
(
    .clock_a(clk), .address_a(cap_a), .data_a(bot_rgb), .wren_a(cap_we && !cy[0]), .q_a(),
    .clock_b(clk), .address_b(rd_a), .data_b(24'd0), .wren_b(1'b0), .q_b(q_b0)
);
dpram_dc #(.widthad_a(10), .width_a(24)) cap_b1
(
    .clock_a(clk), .address_a(cap_a), .data_a(bot_rgb), .wren_a(cap_we && cy[0]), .q_a(),
    .clock_b(clk), .address_b(rd_a), .data_b(24'd0), .wren_b(1'b0), .q_b(q_b1)
);

always_ff @(posedge clk) begin
    if (w_take) pair_req <= 1'b0;
    if (ce_pix) begin
        old_hb <= hblank_in;
        old_vb <= vblank_in;
        if (!hblank_in && !vblank_in) cx <= cx + 9'd1;
        if (hblank_in && !old_hb && !vblank_in) begin
            if (cy[0]) begin pair_req <= 1'b1; pair_n <= cy[8:1]; pair_h <= cy[1]; end
            cy <= cy + 9'd1; cx <= 9'd0;
        end
        if (!vblank_in && old_vb) cy <= 9'd0;                 // cx is already 0 (reset at the last hblank)
    end
end

/////////////////////////////  Framebuffer writer  /////////////////////////////
// per line pair and screen: 512 single-beat writes (one per portrait row), each beat = {pixel of line 2n (higher
// address), pixel of line 2n + 1}: portrait column of the line-(2n + 1) pixel = 382 - 2n (even: 8-byte aligned).
// W_RD: read address out; W_WR: beat offered until accepted, then the next read goes out (2 clocks per beat).

typedef enum logic [1:0] { W_IDLE, W_RD, W_WR } wst_t;
wst_t        wst = W_IDLE;
logic        wscr;                            // 0 = dealer, 1 = player
logic  [8:0] wx;                              // native x = portrait row
logic  [7:0] wn;
logic        wh;
logic [28:0] baddr;
logic  [1:0] i_fb = 2'd0, o_fb = 2'd1, l_fb = 2'd2;
logic        fresh = 1'b0, vbl_pend = 1'b0, old_fbvbl = 1'b0;
logic  [1:0] fb_ready = 2'd0;
logic  [2:0] last_layout = 3'd0;
logic        frame_done;

function automatic logic [31:0] px(input logic [23:0] c);              // framebuffer byte order R, G, B, 0
    px = {8'd0, c[7:0], c[15:8], c[23:16]};
endfunction

wire  [9:0] row  = {1'b0, wx} + (wscr ? yo[1] : yo[0]);
wire  [9:0] col  = 10'd382 - {1'b0, wn, 1'b0} + (wscr ? xo[1] : xo[0]);
wire [19:0] woff = {10'd0, row} * 20'd384 + {11'd0, col[9:1]};        // 64-bit words: row * 3072 / 8 + col * 4 / 8
wire [63:0] beat = wscr ? {px(q_b0), px(q_b1)} : {px(q_t0), px(q_t1)};

assign w_take = wst == W_IDLE && pair_req && fb_on;
assign rd_a   = {wh, wx};                   // read during W_RD, data during W_WR

always_ff @(posedge clk) begin
    frame_done <= 1'b0;
    case (wst)
        W_IDLE: if (w_take) begin wn <= pair_n; wh <= pair_h; wx <= 9'd0; wscr <= !en_top; wst <= W_RD; end
        W_RD:   begin baddr <= FB0_W + {6'd0, i_fb, 21'd0} + {9'd0, woff}; wst <= W_WR; end
        W_WR:   if (!DDRAM_BUSY) begin                                          // accepted this clock
                    if (wx != 9'd511) begin wx <= wx + 9'd1; wst <= W_RD; end
                    else if (!wscr && en_bot) begin wscr <= 1'b1; wx <= 9'd0; wst <= W_RD; end
                    else begin wst <= W_IDLE; if (wn == 8'd191) frame_done <= 1'b1; end
                end
        default: wst <= W_IDLE;
    endcase

    old_fbvbl <= fb_vbl;
    if (fb_vbl && !old_fbvbl) vbl_pend <= 1'b1;
    if (frame_done) begin
        l_fb <= i_fb; i_fb <= 2'd3 - i_fb - o_fb; fresh <= 1'b1;
        if (fb_ready != 2'd3) fb_ready <= fb_ready + 2'd1;
    end else if (vbl_pend) begin
        vbl_pend <= 1'b0;
        if (fresh) begin o_fb <= l_fb; fresh <= 1'b0; end
    end
    last_layout <= layout;
    if (layout != last_layout || !fb_on) fb_ready <= 2'd0;
end

assign DDRAM_CLK      = clk;
assign DDRAM_BURSTCNT = 8'd1;
assign DDRAM_ADDR     = baddr;
assign DDRAM_RD       = 1'b0;
assign DDRAM_DIN      = beat;
assign DDRAM_BE       = 8'hFF;
assign DDRAM_WE       = wst == W_WR;

assign fb_base = {6'b001100, 2'b11, 24'd0} + {6'd0, o_fb, 24'd0};
assign fb_en   = fb_on && fb_ready == 2'd3;

endmodule
