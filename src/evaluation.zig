// The evaluation of the artemisia engine lives here
// for now, its HCE, but I will use this to generate cheap training data for an nnue.

const Board = @import("third_party/water/board/board.zig").Board;
const Piece = @import("third_party/water/core/piece.zig").Piece;
const PieceType = @import("third_party/water/core/piece.zig").PieceType;
const Square = @import("third_party/water/core/types.zig").Square;
const attacks = @import("third_party/water/movegen/attacks.zig");

// I should really start writing my own chess logic. i feel like such a cuck using water.

const constants = @import("constants.zig");

// this is a little confusing even to me, so correct me if I'm wrong on this, but:
// Piece-square tables are stored rank 8 to rank 1, with files a to h.
// Water's square indices run from a1=0 to h8=63. white's sqiares are vertically flipped to
// match the table orientation; black's are not.
// All values are centipawns from the perspective of the side owning the piece.

fn piecePst(piece_type: PieceType) *const [64]i32 {
    return switch (piece_type) {
        .pawn => &constants.PST_PAWN,
        .knight => &constants.PST_KNIGHT,
        .bishop => &constants.PST_BISHOP,
        .rook => &constants.PST_ROOK,
        .queen => &constants.PST_QUEEN,
        .king => &constants.PST_KING_MG,
        .none => unreachable,
    };
}

fn flipRank(square: Square) usize {
    return square.index() ^ 56;
}

// calculating the gamephase. starting position phase: 24, queens are worth 4, rooks 2, and bishops/knights 1.
// pawns and kings don't count.

fn gamePhase(board: *const Board) i32 {
    var phase: i32 = 0;

    for (board.mailbox) |piece| {
        if (piece == .none) continue;
        phase += switch (piece.asType()) {
            .pawn, .king, .none => 0,
            .knight, .bishop => 1,
            .rook => 2,
            .queen => 4,
        };
    }

    return @min(phase, constants.MAX_GAME_PHASE);
}

// returns eval from white's perspective, computed in a single pass over the mailbox according to the below terms:
// material, piece-square tables (with the king tapered by the game phase),
// passed pawns, doubled and isolated pawns, the almighty bishop pair,
// development, tempo, king safety, mobility and piece activity.
// also returns 0 for dead-drawn material (K vs K, or K + a single minor piece vs K).

pub fn evaluateWhite(board: *const Board) i32 {
    var score: i32 = 0;
    var phase: i32 = 0;
    var minors: u32 = 0;
    var has_pawn_or_major_piece = false;

    var bishops = [2]i32{ 0, 0 };
    var king_table_index = [2]usize{ 0, 0 };
    var king_square = [2]usize{ 0, 0 };

    var pawn_count = [2][8]i32{ [_]i32{0} ** 8, [_]i32{0} ** 8 };
    var pawn_max_rank = [2][8]i32{ [_]i32{-1} ** 8, [_]i32{-1} ** 8 };
    var pawn_min_rank = [2][8]i32{ [_]i32{8} ** 8, [_]i32{8} ** 8 };
    var pawn_squares: [2][8]u8 = undefined;
    var pawn_total = [2]usize{ 0, 0 };

    const occupied = board.occ();
    const own = [2]u64{ board.us(.white).bits, board.us(.black).bits };
    const pawns = [2]u64{ board.pieces(.white, .pawn).bits, board.pieces(.black, .pawn).bits };
    const bishop_bb = [2]u64{ board.pieces(.white, .bishop).bits, board.pieces(.black, .bishop).bits };
    const king_bb = [2]u64{ board.pieces(.white, .king).bits, board.pieces(.black, .king).bits };

    const file_a: u64 = 0x0101010101010101;
    const file_h: u64 = file_a << 7;
    const light_squares: u64 = 0x55AA55AA55AA55AA;

    const pawn_attacks = [2]u64{
        ((pawns[0] << 7) & ~file_h) | ((pawns[0] << 9) & ~file_a),
        ((pawns[1] >> 7) & ~file_a) | ((pawns[1] >> 9) & ~file_h),
    };

    // the king ring, stretched one rank forward.
    var king_zone: [2]u64 = undefined;
    for (0..2) |c| {
        const ring = attacks.king(board.kingSq(if (c == 0) .white else .black)).bits | king_bb[c];
        king_zone[c] = ring | (if (c == 0) ring << 8 else ring >> 8);
    }

    var attacked = pawn_attacks;
    var attackers = [2]i32{ 0, 0 };
    var attack_units = [2]i32{ 0, 0 };
    var heavy_pieces = [2]i32{ 0, 0 };
    var undeveloped = [2]i32{ 0, 0 };
    var queen_out = [2]bool{ false, false };

    for (board.mailbox, 0..) |piece, index| {
        if (piece == .none) continue;

        const c: usize = if (piece.color() == .white) 0 else 1;
        const sign: i32 = if (c == 0) 1 else -1;
        // white squares are flipped vertically to match the table layout.
        const ti: usize = if (c == 1) index else index ^ 56;

        const enemy: usize = 1 - c;
        const square = Square.fromInt(usize, index);
        const home: usize = if (c == 0) 0 else 56;
        const rel_rank: usize = if (c == 0) index >> 3 else 7 - (index >> 3);
        const file_mask = file_a << @intCast(index & 7);

        switch (piece.asType()) {
            .pawn => {
                has_pawn_or_major_piece = true;
                score += sign * (constants.PIECE_VALUES[PieceType.pawn.index()] + constants.PST_PAWN[ti]);

                const file: usize = index & 7;
                const rank: i32 = @intCast(index >> 3);
                pawn_count[c][file] += 1;
                pawn_max_rank[c][file] = @max(pawn_max_rank[c][file], rank);
                pawn_min_rank[c][file] = @min(pawn_min_rank[c][file], rank);
                if (pawn_total[c] < 8) {
                    pawn_squares[c][pawn_total[c]] = @intCast(index);
                    pawn_total[c] += 1;
                }
            },
            .knight => {
                phase += 1;
                minors += 1;
                score += sign * (constants.PIECE_VALUES[PieceType.knight.index()] + constants.PST_KNIGHT[ti]);

                const moves = attacks.knight(square).bits;
                attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                score += sign * (mobility - 4) * constants.KNIGHT_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    attackers[enemy] += 1;
                    attack_units[enemy] += 2;
                }

                if (index == home + 1 or index == home + 6) undeveloped[c] += 1;

                // outpost: pawn defended, and no enemy pawn can ever chase it away.
                if (rel_rank >= 3 and rel_rank <= 5 and pawn_attacks[c] & (@as(u64, 1) << @intCast(index)) != 0) {
                    const adjacent = ((file_mask << 1) & ~file_a) | ((file_mask >> 1) & ~file_h);
                    const ahead = if (c == 0)
                        ~@as(u64, 0) << @intCast((index | 7) + 1)
                    else
                        (@as(u64, 1) << @intCast(index & 56)) - 1;
                    if (pawns[enemy] & adjacent & ahead == 0) score += sign * constants.KNIGHT_OUTPOST_BONUS;
                }
            },
            .bishop => {
                phase += 1;
                minors += 1;
                bishops[c] += 1;
                score += sign * (constants.PIECE_VALUES[PieceType.bishop.index()] + constants.PST_BISHOP[ti]);

                const moves = attacks.bishop(square, occupied).bits;
                attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                score += sign * (mobility - 6) * constants.BISHOP_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    attackers[enemy] += 1;
                    attack_units[enemy] += 2;
                }

                if (index == home + 2 or index == home + 5) undeveloped[c] += 1;

                // bad bishop: own pawns stuck on its color.
                const same_color = if (light_squares & (@as(u64, 1) << @intCast(index)) != 0) light_squares else ~light_squares;
                const blocking: i32 = @popCount(pawns[c] & same_color);
                score -= sign * blocking * constants.BAD_BISHOP_PENALTY;
            },
            .rook => {
                phase += 2;
                has_pawn_or_major_piece = true;
                heavy_pieces[c] += 1;
                score += sign * (constants.PIECE_VALUES[PieceType.rook.index()] + constants.PST_ROOK[ti]);

                const moves = attacks.rook(square, occupied).bits;
                attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                score += sign * (mobility - 7) * constants.ROOK_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    attackers[enemy] += 1;
                    attack_units[enemy] += 3;
                }

                if (pawns[c] & file_mask == 0) {
                    score += sign * if (pawns[enemy] & file_mask == 0)
                        constants.ROOK_OPEN_FILE_BONUS
                    else
                        constants.ROOK_SEMI_OPEN_FILE_BONUS;
                }
                if (rel_rank == 6) score += sign * constants.ROOK_SEVENTH_BONUS;
            },
            .queen => {
                phase += 4;
                has_pawn_or_major_piece = true;
                heavy_pieces[c] += 1;
                score += sign * (constants.PIECE_VALUES[PieceType.queen.index()] + constants.PST_QUEEN[ti]);

                const moves = attacks.queen(square, occupied).bits;
                attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                score += sign * (mobility - 13) * constants.QUEEN_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    attackers[enemy] += 1;
                    attack_units[enemy] += 5;
                }

                if (index != home + 3) queen_out[c] = true;
            },
            .king => {
                king_table_index[c] = ti;
                king_square[c] = index;
                attacked[c] |= attacks.king(square).bits;
            },
            .none => {},
        }
    }

    // insufficient material check: no pawns/rooks/queens and at most one minor.
    if (!has_pawn_or_major_piece and minors <= 1) return 0;

    // Tapered king placement.
    phase = @min(phase, constants.MAX_GAME_PHASE);
    for (0..2) |c| {
        const ti = king_table_index[c];
        const value = @divTrunc(
            constants.PST_KING_MG[ti] * phase + constants.PST_KING_EG[ti] * (constants.MAX_GAME_PHASE - phase),
            constants.MAX_GAME_PHASE,
        );
        score += if (c == 0) value else -value;
    }

    // development, which only really matters while pieces are still on the board.
    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        var penalty = undeveloped[c] * constants.UNDEVELOPED_PENALTY;
        if (queen_out[c] and undeveloped[c] >= 2) penalty += constants.EARLY_QUEEN_PENALTY;

        score -= sign * @divTrunc(penalty * phase, constants.MAX_GAME_PHASE);
    }

    // king safety.
    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        const enemy: usize = 1 - c;

        const ksq = king_square[c];
        const king_file = ksq & 7;
        const king_rank = ksq >> 3;
        const rel_rank: usize = if (c == 0) king_rank else 7 - king_rank;

        var safety: i32 = 0;

        const files = [_]?usize{
            if (king_file > 0) king_file - 1 else null,
            king_file,
            if (king_file < 7) king_file + 1 else null,
        };

        for (files) |maybe_file| {
            const file = maybe_file orelse continue;
            const file_mask = file_a << @intCast(file);

            // open and semi-open files next to the king.
            if (pawns[c] & file_mask == 0) {
                safety -= constants.KING_SEMI_OPEN_FILE_PENALTY;
                if (pawns[enemy] & file_mask == 0) safety -= constants.KING_OPEN_FILE_PENALTY;
            }

            if (rel_rank > 1) continue;

            const close_rank = if (c == 0) king_rank + 1 else king_rank - 1;
            const far_rank = if (c == 0) king_rank + 2 else king_rank - 2;
            const close = @as(u64, 1) << @intCast(close_rank * 8 + file);
            const far = @as(u64, 1) << @intCast(far_rank * 8 + file);

            // fianchetto: g3 + Bg2 (or b3 + Bb2) counts as an intact shield.
            const home_second: usize = if (c == 0) 8 else 48;
            const home_third: usize = if (c == 0) 16 else 40;
            const fianchetto = (file == 1 or file == 6) and
                pawns[c] & (@as(u64, 1) << @intCast(home_third + file)) != 0 and
                bishop_bb[c] & (@as(u64, 1) << @intCast(home_second + file)) != 0;

            if (fianchetto) {
                safety += constants.SHIELD_PAWN_CLOSE + constants.FIANCHETTO_BONUS;
            } else if (pawns[c] & close != 0) {
                safety += constants.SHIELD_PAWN_CLOSE;
            } else if (pawns[c] & far != 0) {
                safety += constants.SHIELD_PAWN_FAR;
            }
        }

        // a king that wandered up the board.
        if (rel_rank > 1) safety -= @as(i32, @intCast(rel_rank - 1)) * constants.EXPOSED_KING_PENALTY;

        // luft: a castled king with a safe square off the back rank.
        if (rel_rank == 0 and (king_file <= 2 or king_file >= 5) and heavy_pieces[enemy] > 0) {
            const second_rank: u64 = if (c == 0) 0x000000000000FF00 else 0x00FF000000000000;
            const escapes = attacks.king(Square.fromInt(usize, ksq)).bits & second_rank & ~own[c] & ~attacked[enemy];
            if (escapes != 0) safety += constants.LUFT_BONUS;
        }

        // one attacker alone isn't much of an attack. two or more ramps up quadratically.
        if (attackers[c] >= 2) {
            safety -= @min(attack_units[c] * attack_units[c], constants.KING_ATTACK_MAX);
        }

        score += sign * @divTrunc(safety * phase, constants.MAX_GAME_PHASE);
    }

    // checking for the bishop pair.
    if (bishops[0] >= 2) score += constants.BISHOP_PAIR_BONUS;
    if (bishops[1] >= 2) score -= constants.BISHOP_PAIR_BONUS;

    // checking the pawn structure.
    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        const enemy: usize = 1 - c;

        // doubled pawns are penalized for each extra pawn on a file.
        for (0..8) |file| {
            if (pawn_count[c][file] > 1) {
                score -= sign * constants.DOUBLED_PAWN_PENALTY * (pawn_count[c][file] - 1);
            }
        }

        for (pawn_squares[c][0..pawn_total[c]]) |sq| {
            const file: usize = sq & 7;
            const rank: i32 = @intCast(sq >> 3);

            const left_file: ?usize = if (file > 0) file - 1 else null;
            const right_file: ?usize = if (file < 7) file + 1 else null;

            // Isolated: no friendly pawns on adjacent files.
            var has_neighbor = false;
            if (left_file) |f| {
                if (pawn_count[c][f] > 0) has_neighbor = true;
            }
            if (right_file) |f| {
                if (pawn_count[c][f] > 0) has_neighbor = true;
            }
            if (!has_neighbor) score -= sign * constants.ISOLATED_PAWN_PENALTY;

            // Passed: no enemy pawn ahead on this or an adjacent file.
            var blocked = false;
            const files = [3]?usize{ left_file, file, right_file };
            for (files) |maybe_file| {
                const f = maybe_file orelse continue;
                if (pawn_count[enemy][f] == 0) continue;
                if (c == 0) {
                    if (pawn_max_rank[enemy][f] > rank) blocked = true;
                } else {
                    if (pawn_min_rank[enemy][f] < rank) blocked = true;
                }
            }
            if (!blocked) {
                const relative_rank: usize = @intCast(if (c == 0) rank else 7 - rank);
                score += sign * constants.PASSED_PAWN_BONUS[relative_rank];
            }
        }
    }

    score += if (board.side_to_move == .white) constants.TEMPO_BONUS else -constants.TEMPO_BONUS;

    return score;
}

// since the negamax function needs it,
// this function will return evaluation from side-to-move's perspective.
pub fn evaluate(board: *const Board) i32 {
    const score = evaluateWhite(board);
    return if (board.side_to_move == .black) -score else score;
}
