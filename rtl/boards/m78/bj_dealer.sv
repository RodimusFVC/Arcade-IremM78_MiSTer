//============================================================================
//  bj_dealer.sv - Black Jack dealer stand-in for one M78 satellite (board logic, no CPU)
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
//  The cabinet's dealer unit was never dumped. This module answers the satellite's dealer link (main CPU I/O $4000)
//  the way the mapped protocol needs (Claude/iremm78_core_2026-12-10.md, "Dealer protocol"):
//    link byte = {unit id[2:0], strobe, nibble[3:0]}; the satellite acknowledges each byte by moving bit 4 of its own
//    $4000 writes, and this module then presents the next byte (one link byte per acknowledge).
//    A command frame = 12 link bytes: command high / low nibble, three data chunks (3 + 3 + 2 bits), end marker $8.
//    "r" frames carry a byte to the satellite; "s" frames read one back (the dealer echoes each nibble written).
//  Rules: one 52-card deck per hand, dealer stands on 17 or more (soft 17 stands), ace 1 or 11. The satellite program
//  does every display, payout, meter and sound itself; it settles from the dealer total sent with $E0.
//============================================================================

module bj_dealer
(
    input  logic        clk,
    input  logic        reset,
    input  logic        frame,          // one clock at vblank start (pacing, timeouts)
    input  logic  [2:0] unit,           // satellite ID number (DSW1 bits 7-5); 0 = service mode: dealer stays idle
    input  logic        link_wr,        // one clock per main CPU write to $4000
    input  logic  [7:0] link_wd,
    output logic  [7:0] link_q,         // what the main CPU reads at $4000

    output logic  [4:0] dealer_total,   // for the dealer view (not used by the satellite program)
    output logic        round_live,
    output logic  [3:0] view_n,         // dealer view: cards in the dealer's hand (0 = empty table)
    output logic [63:0] view_cards,     // card i = bits 8i+7..8i (byte as sent to the satellite)
    output logic        view_hole,      // card 1 is still face down
    output logic        view_total      // dealer_total is final: show it
);

/////////////////////////////  Transaction engine  /////////////////////////////

logic [3:0] te_k;                       // 0 = idle, 1-12 = link byte being presented
logic [7:0] te_cmd, te_dat, te_last, te_echo, te_res;
logic       te_rd;                      // 1 = "s" frame (read a byte from the satellite)
logic [1:0] te_age;                     // frames since the last acknowledge
logic       te_start, te_done, te_fail;
logic [7:0] st_cmd, st_dat;
logic       st_rd;

wire  [7:0] uid = {unit, 5'd0};

logic [7:0] te_byte;
always_comb begin
    case (te_k)
        4'd1:    te_byte = uid | 8'h10 | {4'd0, te_cmd[7:4]};
        4'd3:    te_byte = uid | 8'h10 | {4'd0, te_cmd[3:0]};
        4'd5:    te_byte = te_rd ? (uid | 8'h10) : (uid | 8'h10 | {5'd0, te_dat[2:0]});
        4'd7:    te_byte = te_rd ? (uid | 8'h10) : (uid | 8'h10 | {5'd0, te_dat[5:3]});
        4'd9:    te_byte = te_rd ? (uid | 8'h10) : (uid | 8'h10 | {6'd0, te_dat[7:6]});
        4'd6, 4'd8, 4'd10: te_byte = te_rd ? te_echo : uid;
        4'd11:   te_byte = uid | 8'h18;
        4'd2, 4'd4, 4'd12: te_byte = uid;
        default: te_byte = 8'h00;
    endcase
end
assign link_q = te_byte;

wire te_edge = link_wr && ((link_wd ^ te_last) & 8'h10) != 8'd0;

always_ff @(posedge clk) begin
    te_done <= 1'b0;
    te_fail <= 1'b0;
    if (link_wr) te_last <= link_wd;
    if (reset) begin
        te_k <= 4'd0; te_last <= 8'h00; te_age <= 2'd0;
    end else if (te_k == 4'd0) begin
        if (te_start) begin
            te_k <= 4'd1; te_cmd <= st_cmd; te_dat <= st_dat; te_rd <= st_rd; te_age <= 2'd0;
        end
    end else begin
        if (te_edge) begin
            te_age <= 2'd0;
            if (te_rd && (te_k == 4'd5 || te_k == 4'd7 || te_k == 4'd9)) begin
                te_echo <= link_wd & 8'hEF;
                case (te_k)
                    4'd5:    te_res[2:0] <= link_wd[2:0];
                    4'd7:    te_res[5:3] <= link_wd[2:0];
                    default: te_res[7:6] <= link_wd[1:0];
                endcase
            end
            if (te_k == 4'd12) begin te_k <= 4'd0; te_done <= 1'b1; end
            else               te_k <= te_k + 4'd1;
        end else if (frame) begin
            if (te_age == 2'd3) begin te_k <= 4'd0; te_fail <= 1'b1; end
            else                te_age <= te_age + 2'd1;
        end
    end
end

/////////////////////////////  Deck  /////////////////////////////

logic [31:0] lfsr = 32'h1;
always_ff @(posedge clk) lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};

logic [51:0] used;
logic        drawing, drawn;
logic  [7:0] card;                      // {suit[1:0] at bits 5-4, rank 1-13}
wire   [5:0] pick = lfsr[13:8];

function automatic logic [7:0] card_byte(input logic [5:0] i);
    logic [1:0] s;
    logic [5:0] r;
    s = (i >= 6'd39) ? 2'd3 : (i >= 6'd26) ? 2'd2 : (i >= 6'd13) ? 2'd1 : 2'd0;
    r = i - 6'd13 * {4'd0, s} + 6'd1;
    card_byte = {2'b00, s, r[3:0]};
endfunction

function automatic logic [3:0] card_val(input logic [7:0] c);     // ace = 1 here, 10-K = 10
    card_val = (c[3:0] > 4'd10) ? 4'd10 : c[3:0];
endfunction

/////////////////////////////  Sequencer  /////////////////////////////
// One link frame at a time. issue() starts a frame and parks in S_WAIT; S_WAIT goes to st_ret when the frame is done
// and re-sends the same frame when it failed (the satellite was not polling: busy screens, interrupts off).
// Polls get a check state after them, so a decision always uses the result of the frame just finished.

typedef enum logic [4:0] {
    S_BOOT, S_D5, S_D5_WAIT, S_OPEN, S_WIN, S_WIN_CHK, S_CLOSE_A6, S_CLOSE_CHK, S_GAP, S_GAP_CHK, S_SYNC, S_SYNC_CHK, S_DEAL_B0, S_DEAL_DRAW, S_DEAL_B2, S_DEAL_C0,
    S_INS_D0, S_INS_D1, S_INS_CHK, S_B4, S_PLAY, S_PLAY_CHK, S_PLAY_CARD, S_DPLAY, S_E0, S_E1, S_E7, S_WAIT
} st_t;

st_t        st, st_ret, st_after;       // st_ret: after S_WAIT; st_after: after a sync point
logic [7:0] bet;
logic [10:0] bet_age, rnd_age;           // frames since the bet last changed / since the window opened (gap: idle time)
logic       had_bet;                    // a bet is on the table in this window
localparam logic [10:0] BET_HOLD = 11'd279;      // ~5 s at 55.8 Hz: close this long after the last bet change
localparam logic [10:0] WINDOW   = 11'd558;      // ~10 s: close a window nobody bet in
localparam logic [10:0] GAP      = 11'd1116;    // ~20 s between a window nobody bet in and the next one
                                                // (own timings, #unverified; owner: lengthen if too short)
logic [7:0] p1, p2, d_up;
logic [4:0] d_hard;                     // dealer hand, aces counted 1
logic       d_ace, d_bj;
logic [2:0] e_n;
logic [5:0] since_poll;
logic       confirm;                    // the next $A6 confirms $D5 (state 1 accepts $A6; a failure = resend $D5)

wire  [4:0] d_best  = (d_ace && d_hard <= 5'd11) ? d_hard + 5'd10 : d_hard;
wire        up_ace  = d_up[3:0] == 4'd1;

task automatic issue(input logic [7:0] c, input logic rd, input logic [7:0] d, input st_t ret);
    st_cmd <= c; st_rd <= rd; st_dat <= d; te_start <= 1'b1; st <= S_WAIT; st_ret <= ret;
    since_poll <= 6'd0;
endtask

always_ff @(posedge clk) begin
    te_start <= 1'b0;
    if (frame && since_poll != 6'd63) since_poll <= since_poll + 6'd1;

    if (reset || unit == 3'd0) begin
        st <= S_BOOT; drawing <= 1'b0; drawn <= 1'b0; used <= 52'd0; round_live <= 1'b0;
        bet <= 8'd0; bet_age <= 11'd0; rnd_age <= 11'd0; had_bet <= 1'b0; since_poll <= 6'd0; dealer_total <= 5'd0; e_n <= 3'd0; confirm <= 1'b0;
        view_n <= 4'd0; view_cards <= 64'd0; view_hole <= 1'b0; view_total <= 1'b0;
    end else if (drawing) begin                                 // draw one card: retry until an unused one comes up
        if (pick < 6'd52 && !used[pick]) begin
            used[pick] <= 1'b1; card <= card_byte(pick); drawing <= 1'b0; drawn <= 1'b1;
        end
    end else if (st == S_WAIT) begin
        if (te_done)                           begin st <= st_ret; if (st_cmd == 8'hA6) confirm <= 1'b0; end
        else if (te_fail && confirm && st_cmd == 8'hA6) st <= S_D5;    // $D5 lost (the $92 handler clears its flag)
        else if (te_fail)                      te_start <= 1'b1;          // same st_cmd / st_rd / st_dat: re-send
    end else if (!te_start) begin
        case (st)
            S_BOOT:     if (since_poll >= 6'd2) issue(8'h92, 1'b0, 8'h00, S_D5);
            S_D5:       if (since_poll >= 6'd4) begin confirm <= 1'b1; issue(8'hD5, 1'b0, 8'h00, S_D5_WAIT); end
            S_D5_WAIT:  if (since_poll >= 6'd32) issue(8'hA6, 1'b1, 8'h00, S_OPEN);    // $A6 = confirm (state 1)

            // betting rounds: $A3 = this seat to screen 3 (felt / INSERT COIN page; bets taken while E221 b5 is clear,
            // betting screen whenever there are credits), `$90` status polls (E101 b3 betting screen up, b5 bet
            // changed, b6 bet placed), close = $A5 (no more bets: E221 b5) then $A6 (read the bet: b6). A bet -> the
            // satellite deals (state 2, parks at the sync point); none -> it runs its own attract cycle (E221 = $80,
            // ~7.4 s per page). Window: ~5 s after the last bet change, or ~10 s with no bet; then a ~20 s gap, cut
            // short as soon as the seat shows credits (a coin during attract opens the next window at once).
            S_OPEN:     begin
                            rnd_age <= 11'd0; bet_age <= 11'd0; had_bet <= 1'b0;
                            issue(8'hA3, 1'b0, 8'h00, S_WIN);
                        end
            S_WIN:      if (since_poll >= 6'd16) issue(8'h90, 1'b1, 8'h00, S_WIN_CHK);
            S_WIN_CHK:  begin
                            if (rnd_age < 11'd1000) rnd_age <= rnd_age + 11'd16;
                            if (te_res[5] || te_res[6] != had_bet) bet_age <= 11'd0;
                            else if (bet_age < 11'd1000) bet_age <= bet_age + 11'd16;
                            had_bet <= te_res[6];
                            if ((had_bet && te_res[6] && !te_res[5] && bet_age >= BET_HOLD) ||
                                (!had_bet && !te_res[6] && rnd_age >= WINDOW))
                                issue(8'hA5, 1'b0, 8'h00, S_CLOSE_A6);
                            else st <= S_WIN;
                        end
            S_CLOSE_A6: if (since_poll >= 6'd4) issue(8'hA6, 1'b1, 8'h00, S_CLOSE_CHK);
            S_CLOSE_CHK: begin
                            bet <= te_res;
                            if (te_res != 8'd0) begin
                                used <= 52'd0; round_live <= 1'b1; st_after <= S_DEAL_B0;
                                view_n <= 4'd0; view_total <= 1'b0; view_hole <= 1'b0;
                                st <= S_SYNC;
                            end else begin rnd_age <= 11'd0; st <= S_GAP; end
                        end
            S_GAP:      if (since_poll >= 6'd16) issue(8'h90, 1'b1, 8'h00, S_GAP_CHK);
            S_GAP_CHK:  begin
                            rnd_age <= rnd_age + 11'd16;
                            st <= (te_res[3] || te_res[6] || rnd_age >= GAP) ? S_OPEN : S_GAP;
                        end

            // sync point: the satellite parks with E22D = $FF until the dealer reads $93
            S_SYNC:     if (since_poll >= 6'd6) issue(8'h93, 1'b1, 8'h00, S_SYNC_CHK);
            S_SYNC_CHK: st <= (te_res == 8'hFF) ? st_after : S_SYNC;

            // deal: player card, dealer up card, player card, dealer hole card
            S_DEAL_B0:  begin e_n <= 3'd0; issue(8'hB0, 1'b0, 8'h00, S_DEAL_DRAW); end
            S_DEAL_DRAW: if (e_n == 3'd4) issue(8'hB1, 1'b0, p1, S_DEAL_B2);
                        else if (!drawn) drawing <= 1'b1;
                        else begin
                            drawn <= 1'b0; e_n <= e_n + 3'd1;
                            case (e_n)
                                3'd0: p1 <= card;
                                3'd1: begin d_up <= card; d_hard <= {1'b0, card_val(card)}; d_ace <= card[3:0] == 4'd1;
                                            view_cards[7:0] <= card; view_n <= 4'd1; view_hole <= 1'b1; end
                                3'd2: p2 <= card;
                                default: begin
                                    view_cards[15:8] <= card; view_n <= 4'd2;
                                    d_hard <= d_hard + {1'b0, card_val(card)};
                                    d_ace  <= d_ace | (card[3:0] == 4'd1);
                                    d_bj   <= (card_val(card) == 4'd1 && card_val(d_up) == 4'd10) ||
                                              (card_val(card) == 4'd10 && card_val(d_up) == 4'd1);
                                end
                            endcase
                        end
            S_DEAL_B2:  begin st_after <= S_DEAL_C0; issue(8'hB2, 1'b0, up_ace ? 8'hFF : 8'h00, S_SYNC); end
            S_DEAL_C0:  begin st_after <= up_ace ? S_INS_D0 : S_B4; issue(8'hC0, 1'b0, p2, S_SYNC); end

            // insurance (dealer shows an ace): poll the player's answer until E229 leaves $A0
            S_INS_D0:   issue(8'hD0, 1'b0, 8'h00, S_INS_D1);
            S_INS_D1:   if (since_poll >= 6'd10) issue(8'hD1, 1'b1, 8'h00, S_INS_CHK);
            S_INS_CHK:  if (te_res == 8'hA0) st <= S_INS_D1;
                        else begin st_after <= S_B4; issue(8'hD2, 1'b0, 8'h00, S_SYNC); end

            // player's turn: answer card requests ($B5 = $FF hit, $E0 double) until the satellite parks at the sync
            S_B4:       begin e_n <= 3'd0; issue(8'hB4, 1'b0, d_bj ? 8'hFF : 8'h00, S_PLAY); end
            S_PLAY:     if (since_poll >= 6'd5) begin
                            e_n <= e_n + 3'd1;
                            if (e_n == 3'd3) issue(8'h93, 1'b1, 8'h00, S_PLAY_CHK);
                            else             issue(8'hB5, 1'b1, 8'h00, S_PLAY_CHK);
                        end
            S_PLAY_CHK: if (st_cmd == 8'h93) begin e_n <= 3'd0; st <= (te_res == 8'hFF) ? S_DPLAY : S_PLAY; end
                        else if (te_res == 8'hFF || te_res == 8'hE0) st <= S_PLAY_CARD;
                        else st <= S_PLAY;
            S_PLAY_CARD: if (!drawn) drawing <= 1'b1;
                        else begin drawn <= 1'b0; issue(8'hB6, 1'b0, card, S_PLAY); end

            // dealer's hand: hit while below 17 (soft 17 stands); a dealer blackjack draws nothing
            S_DPLAY:    begin
                            view_hole <= 1'b0;
                            if (drawn) begin
                                drawn <= 1'b0; d_hard <= d_hard + {1'b0, card_val(card)}; d_ace <= d_ace | (card[3:0] == 4'd1);
                                if (view_n != 4'd8) begin view_cards[{view_n[2:0], 3'b000} +: 8] <= card; view_n <= view_n + 4'd1; end
                            end else if (!d_bj && d_best < 5'd17) drawing <= 1'b1;
                            else begin dealer_total <= d_best; view_total <= 1'b1; st <= S_E0; end
                        end
            S_E0:       begin e_n <= 3'd0; issue(8'hE0, 1'b0, {3'd0, d_best}, S_E1); end
            S_E1:       begin e_n <= e_n + 3'd1; issue(8'hE1 + {5'd0, e_n}, 1'b1, 8'h00, (e_n == 3'd3) ? S_E7 : S_E1); end
            S_E7:       begin round_live <= 1'b0; bet <= 8'd0; bet_age <= 11'd0; rnd_age <= 11'd0; st_after <= S_OPEN; issue(8'hE7, 1'b0, 8'h00, S_SYNC); end
            default:    st <= S_BOOT;
        endcase
    end
end

endmodule
