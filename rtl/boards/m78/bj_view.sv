//============================================================================
//  bj_view.sv - dealer screen painter for the M78 Black Jack board (board logic)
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
//  The cabinet's dealer screen was never dumped. This module draws one from the satellite's own tiles into a third
//  64 x 64 tile map (tile / attribute / colour bytes, same layout as the satellite's layers: cell = column * 64 + row):
//  felt, "DEALER", the dealer's cards (the hole card face down until the dealer plays) and the final total.
//  Card cells follow the satellite program's card drawing (frame, corner glyphs, pip layouts, picture cards, the
//  A of spades emblem; Claude/iremm78_core_2026-12-10.md "Card tile structure"). The hole card's back is own design
//  (frame filled with the betting-spot tile). Whenever the hand changes, all 4096 cells are rewritten (~0.1 ms).
//============================================================================

module bj_view
(
    input  logic        clk,
    input  logic        reset,
    input  logic  [3:0] n,              // cards in the dealer's hand
    input  logic [63:0] cards,          // card i = bits 8i+7..8i: {suit[1:0] at 5-4, rank 1-13}
    input  logic        hole,           // card 1 face down
    input  logic        show_total,
    input  logic  [4:0] total,

    output logic [11:0] wa,             // map pos (column * 64 + row)
    output logic  [7:0] w_tile,
    output logic  [7:0] w_attr,         // tile code bits 12-8
    output logic  [7:0] w_col,          // colour (bits 3-0), flip x (4), flip y (5)
    output logic        we
);

/////////////////////////////  Repaint trigger  /////////////////////////////

wire  [74:0] state = {n, cards, hole, show_total, total};
logic [74:0] drawn_state;
logic        busy;
logic [12:0] pos;                      // 0-4095 = pos being computed, bit 12 = done

/////////////////////////////  Card pos  /////////////////////////////
// one pos of a 28 x 19 card: cc = column 0-27 (native x), rr = row 0-18 (native y)

function automatic logic [8:0] sbase(input logic [1:0] s);        // small corner suit: S H C D
    case (s)
        2'd0: sbase = 9'h100;
        2'd1: sbase = 9'h106;
        2'd2: sbase = 9'h112;
        default: sbase = 9'h10C;
    endcase
endfunction

function automatic logic [8:0] pbase(input logic [1:0] s);        // 6 x 5 pip: S H (C: shaped) D
    case (s)
        2'd0: pbase = 9'h154;
        2'd1: pbase = 9'h172;
        2'd2: pbase = 9'h1AE;
        default: pbase = 9'h190;
    endcase
endfunction

// pip layout per rank: up to 10 pips {x[4:0], y[3:0], flip}; y 12 = lower pips (clubs: big pips at 11)
function automatic logic [9:0] pip_at(input logic [3:0] rk, input logic [3:0] k);
    logic [9:0] P [0:9];
    logic [3:0] cnt;
    // P: ordered so every rk uses entries 0..cnt-1
    case (rk)
        4'd1:  begin P[0] = {5'd11, 4'd7, 1'b0}; cnt = 4'd1; end
        4'd2:  begin P[0] = {5'd2, 4'd7, 1'b0}; P[1] = {5'd20, 4'd7, 1'b1}; cnt = 4'd2; end
        4'd3:  begin P[0] = {5'd2, 4'd7, 1'b0}; P[1] = {5'd11, 4'd7, 1'b0}; P[2] = {5'd20, 4'd7, 1'b1}; cnt = 4'd3; end
        default: cnt = 4'd0;
    endcase
    if (rk >= 4'd4) begin
        P[0] = {5'd2, 4'd2, 1'b0}; P[1] = {5'd2, 4'd12, 1'b0}; P[2] = {5'd20, 4'd2, 1'b1}; P[3] = {5'd20, 4'd12, 1'b1};
        cnt = 4'd4;
        case (rk)
            4'd5:  begin P[4] = {5'd11, 4'd7, 1'b0}; cnt = 4'd5; end
            4'd6:  begin P[4] = {5'd11, 4'd2, 1'b0}; P[5] = {5'd11, 4'd12, 1'b0}; cnt = 4'd6; end
            4'd7:  begin P[4] = {5'd11, 4'd2, 1'b0}; P[5] = {5'd11, 4'd12, 1'b0}; P[6] = {5'd6, 4'd7, 1'b0}; cnt = 4'd7; end
            4'd8:  begin P[4] = {5'd11, 4'd2, 1'b0}; P[5] = {5'd11, 4'd12, 1'b0}; P[6] = {5'd6, 4'd7, 1'b0};
                         P[7] = {5'd16, 4'd7, 1'b1}; cnt = 4'd8; end
            4'd9:  begin P[4] = {5'd8, 4'd2, 1'b0}; P[5] = {5'd8, 4'd12, 1'b0}; P[6] = {5'd11, 4'd7, 1'b0};
                         P[7] = {5'd14, 4'd2, 1'b1}; P[8] = {5'd14, 4'd12, 1'b1}; cnt = 4'd9; end
            4'd10: begin P[4] = {5'd5, 4'd7, 1'b0}; P[5] = {5'd8, 4'd2, 1'b0}; P[6] = {5'd8, 4'd12, 1'b0};
                         P[7] = {5'd14, 4'd2, 1'b1}; P[8] = {5'd14, 4'd12, 1'b1}; P[9] = {5'd17, 4'd7, 1'b1}; cnt = 4'd10; end
            default: ;
        endcase
    end
    pip_at = (k < cnt) ? P[k] : 10'h3FF;                         // 3FF: no pip (x 31 never covers a card pos)
endfunction

// club pip shapes: per column {row start, height}; small = 5 rows, big = 6 rows
function automatic logic [8:0] club_code(input logic bg, input logic [2:0] c, input logic [2:0] r, output logic ok);
    logic [2:0] r0, h;
    logic [5:0] off;
    if (bg) begin
        r0 = (c == 3'd0 || c == 3'd1 || c == 3'd5) ? 3'd1 : 3'd0;
        h  = (c == 3'd0 || c == 3'd1 || c == 3'd5) ? 3'd4 : 3'd6;
        case (c) 3'd0: off = 6'd0; 3'd1: off = 6'd4; 3'd2: off = 6'd8; 3'd3: off = 6'd14; 3'd4: off = 6'd20; default: off = 6'd26; endcase
    end else begin
        r0 = (c == 3'd0 || c == 3'd1 || c == 3'd5) ? 3'd1 : 3'd0;
        h  = (c == 3'd0 || c == 3'd1 || c == 3'd5) ? 3'd3 : 3'd5;
        case (c) 3'd0: off = 6'd0; 3'd1: off = 6'd3; 3'd2: off = 6'd6; 3'd3: off = 6'd11; 3'd4: off = 6'd16; default: off = 6'd21; endcase
    end
    ok = r >= r0 && r < r0 + h;
    club_code = (bg ? 9'h1C6 : 9'h1AE) + {3'd0, off} + {6'd0, r0 + h - 3'd1 - r};
endfunction

// -> {colour byte, code[12:0]}
function automatic logic [20:0] card_cell(input logic [7:0] cd, input logic down, input logic ovl,
                                          input logic [4:0] cc, input logic [4:0] rr);
    logic [3:0] rank;
    logic [1:0] suit;
    logic       red;
    logic [12:0] code;
    logic [7:0] col;
    logic [8:0] rb;
    logic [9:0] pp;
    logic [4:0] px;
    logic [3:0] py;
    logic       pf, big, hit;
    logic [2:0] lc, lr;
    logic [4:0] dx, dy;
    logic [3:0] fk;
    rank = cd[3:0]; suit = cd[5:4]; red = suit == 2'd1 || suit == 2'd3;
    rb   = 9'h118 + 9'd6 * ({5'd0, rank} - 9'd1);
    code = 13'h1E9; col = 8'h01;
    if (rank >= 4'd11 && !down) begin                            // picture card: 14 x 19 picture, mirrored
        fk = (suit == 2'd0) ? 4'd0 : (suit == 2'd1) ? 4'd3 : (suit == 2'd3) ? 4'd6 : 4'd9;
        fk = fk + rank - 4'd11;
        if (cc <= 5'd13) begin code = 13'h400 + 13'h10A * {9'd0, fk} + {8'd0, cc} * 13'd19 + (13'd18 - {8'd0, rr}); col = 8'h01; end
        else             begin code = 13'h400 + 13'h10A * {9'd0, fk} + (13'd27 - {8'd0, cc}) * 13'd19 + {8'd0, rr}; col = 8'h31; end
    end else if (cc == 5'd0) begin                               // frame
        code = (rr == 5'd0) ? (ovl ? 13'h1F1 : 13'h1E7) : (rr == 5'd18) ? (ovl ? 13'h1F0 : 13'h1E5) : 13'h1E6;
    end else if (cc == 5'd27) begin
        code = (rr == 5'd0) ? 13'h1ED : (rr == 5'd18) ? 13'h1EB : 13'h1EC;
    end else if (down) begin                                     // face-down hole card (own design)
        if (rr == 5'd0)       code = 13'h1EA;
        else if (rr == 5'd18) code = 13'h1E8;
        else begin code = 13'h1804; col = 8'h0F; end
    end else if (rr <= 5'd1 && cc >= 5'd21) begin                // top-right corner (rotated 180)
        if (cc <= 5'd23) begin code = {4'd0, sbase(suit)} + {7'd0, 5'd23 - cc, 1'b0} + {12'd0, rr[0]}; col = 8'h31; end
        else             begin code = {4'd0, rb} + {7'd0, 5'd26 - cc, 1'b0} + {12'd0, rr[0]}; col = red ? 8'h31 : 8'h32; end
    end else if (rr >= 5'd17 && cc <= 5'd6) begin                // bottom-left corner
        if (cc <= 5'd3) begin code = {4'd0, rb} + {7'd0, cc - 5'd1, 1'b0} + {12'd0, rr[0]}; col = red ? 8'h01 : 8'h02; end
        else            begin code = {4'd0, sbase(suit)} + {7'd0, cc - 5'd4, 1'b0} + {12'd0, rr[0]}; col = 8'h01; end
    end else if (rr == 5'd0) code = 13'h1EA;
    else if (rr == 5'd18) code = 13'h1E8;
    else if (rank == 4'd1 && suit == 2'd0) begin                 // A of spades: emblem 24 x 15 at cols 2-25, rows 2-16
        if (cc >= 5'd2 && cc <= 5'd25 && rr >= 5'd2 && rr <= 5'd16)
            code = 13'h1078 + {8'd0, cc - 5'd2} * 13'd15 + (13'd16 - {8'd0, rr});
    end else begin                                               // pips (later pips win)
        for (int k = 0; k < 10; k++) begin
            pp = pip_at(rank, k[3:0]);
            px = pp[9:5]; py = pp[4:1]; pf = pp[0];
            big = suit == 2'd2 && py != 4'd7;
            if (big && py == 4'd12) py = 4'd11;
            dx = cc - px; dy = rr - {1'b0, py};
            if (cc >= px && dx < 5'd6 && rr >= {1'b0, py} && dy < (big ? 5'd6 : 5'd5)) begin
                lc = pf ? 3'd5 - dx[2:0] : dx[2:0];
                lr = pf ? (big ? 3'd5 : 3'd4) - dy[2:0] : dy[2:0];
                if (suit == 2'd2) begin
                    code[8:0] = club_code(big, lc, lr, hit);
                    if (hit) begin code[12:9] = 4'd0; col = pf ? 8'h31 : 8'h01; end
                    else code = 13'h1E9;
                end else begin
                    code = {4'd0, pbase(suit)} + {9'd0, lc} * 13'd5 + {10'd0, 3'd4 - lr};
                    col  = pf ? 8'h31 : 8'h01;
                end
            end
        end
    end
    card_cell = {col, code};
endfunction

/////////////////////////////  Screen pos  /////////////////////////////
// cards: up to 2 side by side (portrait), rows 26-44 and 4-22 at columns 11-38; 3 or more stacked at column 11 + 4i,
// rows 15-33. "DEALER" at columns 2-3 (small font, red), the total at columns 56-57 once final.

wire [5:0] c_col = pos[11:6];
wire [5:0] c_row = pos[5:0];

function automatic logic [7:0] text_ch(input logic [3:0] i, input logic [4:0] t, input logic tot);
    if (tot) text_ch = (i == 4'd0) ? 8'h30 + {7'd0, t >= 5'd20} + {7'd0, t >= 5'd10} - {7'd0, t >= 5'd30} : 8'h30 + {3'd0, t - ((t >= 5'd20) ? 5'd20 : (t >= 5'd10) ? 5'd10 : 5'd0)};
    else case (i)
        4'd0: text_ch = "D"; 4'd1: text_ch = "E"; 4'd2: text_ch = "A"; 4'd3: text_ch = "L"; 4'd4: text_ch = "E"; default: text_ch = "R";
    endcase
endfunction

logic [20:0] cc_q;
logic        cc_v;
logic [11:0] cc_a;
always_ff @(posedge clk) begin
    logic        found, stack;
    logic  [5:0] x0, y0;
    logic  [7:0] ch, base;
    logic  [4:0] tr;
    logic [20:0] v;
    cc_v <= 1'b0;
    if (busy && !pos[12]) begin
        v = {8'h0F, 13'h000};                                    // felt
        stack = n > 4'd2;
        found = 1'b0;
        for (int i = 7; i >= 0; i--) begin
            if (!found && i < n) begin
                x0 = stack ? 6'd11 + 6'(4 * i) : 6'd11;
                y0 = stack ? 6'd15 : (i == 0) ? 6'd26 : 6'd4;
                if (c_col >= x0 && c_col < x0 + 6'd28 && c_row >= y0 && c_row < y0 + 6'd19) begin
                    found = 1'b1;
                    v = card_cell(cards[8*i +: 8], hole && i == 1, stack && i > 0, 5'(c_col - x0), 5'(c_row - y0));
                end
            end
        end
        // text: string chars run toward lower rows, 2 x 2 tiles each (col 0: code+1 over code, col 1: +3 over +2)
        if (!found && (c_col == 6'd2 || c_col == 6'd3) && c_row >= 6'd19 && c_row <= 6'd30) begin
            tr = 5'(6'd30 - c_row);                              // 0-11 from the first char's lower row
            ch = text_ch(4'(tr[4:1]), total, 1'b0);
            base = {ch[5:0], 2'b00};                                      // A-Z: 4 * (ch - "@")
            v = {8'h0D, 5'd0, base + {6'd0, c_col[0], tr[0]}};
        end
        if (!found && show_total && (c_col == 6'd56 || c_col == 6'd57) && c_row >= 6'd23 && c_row <= 6'd26) begin
            tr = 5'(6'd26 - c_row);
            ch = text_ch(4'(tr[4:1]), total, 1'b1);
            base = {ch[5:0], 2'b00};
            v = {8'h00, 5'd0, base + {6'd0, c_col[0], tr[0]}};
        end
        cc_q <= v; cc_v <= 1'b1; cc_a <= pos[11:0];
    end
end

always_ff @(posedge clk) begin
    if (reset) begin
        busy <= 1'b1; pos <= 13'd0; drawn_state <= '0;
    end else if (!busy) begin
        if (state != drawn_state) begin busy <= 1'b1; pos <= 13'd0; drawn_state <= state; end
    end else begin
        if (!pos[12]) pos <= pos + 13'd1;
        else if (!cc_v) busy <= 1'b0;
    end
end

assign wa     = cc_a;
assign w_tile = cc_q[7:0];
assign w_attr = {3'd0, cc_q[12:8]};
assign w_col  = cc_q[20:13];
assign we     = cc_v;

endmodule
