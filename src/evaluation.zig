// The evaluation of the Artemisia engine lives here.
// For now, it's HCE, but I will use this to generate cheap training data for an NNUE.

const Board = @import("third_party/water/board/board.zig").Board;
const PieceType = @import("third_party/water/core/piece.zig").PieceType;
const Square = @import("third_party/water/core/types.zig").Square;
const attacks = @import("third_party/water/movegen/attacks.zig");

const constants = @import("constants.zig");

// Piece-square tables are stored rank 8 to rank 1, with files a to h.
// Water's square indices run from a1=0 to h8=63. White's squares are vertically flipped to
// match the table orientation; black's are not.
// All values are centipawns from the perspective of the side owning the piece.

// Accumulates all intermediate evaluation data in a single pass over the mailbox.
const EvalState = struct {
    score: i32 = 0,
    phase: i32 = 0,
    minors: u32 = 0,
    has_pawn_or_major: bool = false,
    bishops: [2]i32 = .{ 0, 0 },
    king_table_index: [2]usize = .{ 0, 0 },
    king_square: [2]usize = .{ 0, 0 },
    pawn_count: [2][8]i32 = .{ [_]i32{0} ** 8, [_]i32{0} ** 8 },
    pawn_max_rank: [2][8]i32 = .{ [_]i32{-1} ** 8, [_]i32{-1} ** 8 },
    pawn_min_rank: [2][8]i32 = .{ [_]i32{8} ** 8, [_]i32{8} ** 8 },
    pawn_squares: [2][8]u8 = .{ [_]u8{0} ** 8, [_]u8{0} ** 8 },
    pawn_total: [2]usize = .{ 0, 0 },
    attacked: [2]u64 = .{ 0, 0 },
    attackers: [2]i32 = .{ 0, 0 },
    attack_units: [2]i32 = .{ 0, 0 },
    heavy_pieces: [2]i32 = .{ 0, 0 },
    undeveloped: [2]i32 = .{ 0, 0 },
    queen_out: [2]bool = .{ false, false },
};

fn buildEvalState(board: *const Board) EvalState {
    var state: EvalState = .{};

    const occupied = board.occ();
    const own = [2]u64{ board.us(.white).bits, board.us(.black).bits };
    const pawns = [2]u64{ board.pieces(.white, .pawn).bits, board.pieces(.black, .pawn).bits };
    const king_bb = [2]u64{ board.pieces(.white, .king).bits, board.pieces(.black, .king).bits };

    const file_a: u64 = 0x0101010101010101;
    const file_h: u64 = file_a << 7;
    const light_squares: u64 = 0x55AA55AA55AA55AA;

    const pawn_attacks = [2]u64{
        ((pawns[0] << 7) & ~file_h) | ((pawns[0] << 9) & ~file_a),
        ((pawns[1] >> 7) & ~file_a) | ((pawns[1] >> 9) & ~file_h),
    };

    // Pawn attacks must be included in the attack map.
    state.attacked[0] |= pawn_attacks[0];
    state.attacked[1] |= pawn_attacks[1];

    var king_zone: [2]u64 = undefined;
    for (0..2) |c| {
        const ring = attacks.king(board.kingSq(if (c == 0) .white else .black)).bits | king_bb[c];
        king_zone[c] = ring | (if (c == 0) ring << 8 else ring >> 8);
    }

    for (board.mailbox, 0..) |piece, index| {
        if (piece == .none) continue;

        const c: usize = if (piece.color() == .white) 0 else 1;
        const sign: i32 = if (c == 0) 1 else -1;
        const ti: usize = if (c == 1) index else index ^ 56;

        const enemy: usize = 1 - c;
        const square = Square.fromInt(usize, index);
        const home: usize = if (c == 0) 0 else 56;
        const rel_rank: usize = if (c == 0) index >> 3 else 7 - (index >> 3);
        const file_mask = file_a << @intCast(index & 7);

        switch (piece.asType()) {
            .pawn => {
                state.has_pawn_or_major = true;
                state.score += sign * (constants.PIECE_VALUES[PieceType.pawn.index()] + constants.PST_PAWN[ti]);

                const file: usize = index & 7;
                const rank: i32 = @intCast(index >> 3);
                state.pawn_count[c][file] += 1;
                state.pawn_max_rank[c][file] = @max(state.pawn_max_rank[c][file], rank);
                state.pawn_min_rank[c][file] = @min(state.pawn_min_rank[c][file], rank);
                if (state.pawn_total[c] < 8) {
                    state.pawn_squares[c][state.pawn_total[c]] = @intCast(index);
                    state.pawn_total[c] += 1;
                }
            },
            .knight => {
                state.phase += 1;
                state.minors += 1;
                state.score += sign * (constants.PIECE_VALUES[PieceType.knight.index()] + constants.PST_KNIGHT[ti]);

                const moves = attacks.knight(square).bits;
                state.attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                state.score += sign * (mobility - 4) * constants.KNIGHT_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    state.attackers[enemy] += 1;
                    state.attack_units[enemy] += 2;
                }

                if (index == home + 1 or index == home + 6) state.undeveloped[c] += 1;

                if (rel_rank >= 3 and rel_rank <= 5 and pawn_attacks[c] & (@as(u64, 1) << @intCast(index)) != 0) {
                    const adjacent = ((file_mask << 1) & ~file_a) | ((file_mask >> 1) & ~file_h);
                    const ahead = if (c == 0)
                        ~@as(u64, 0) << @intCast((index | 7) + 1)
                    else
                        (@as(u64, 1) << @intCast(index & 56)) - 1;
                    if (pawns[enemy] & adjacent & ahead == 0) state.score += sign * constants.KNIGHT_OUTPOST_BONUS;
                }
            },
            .bishop => {
                state.phase += 1;
                state.minors += 1;
                state.bishops[c] += 1;
                state.score += sign * (constants.PIECE_VALUES[PieceType.bishop.index()] + constants.PST_BISHOP[ti]);

                const moves = attacks.bishop(square, occupied).bits;
                state.attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                state.score += sign * (mobility - 6) * constants.BISHOP_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    state.attackers[enemy] += 1;
                    state.attack_units[enemy] += 2;
                }

                if (index == home + 2 or index == home + 5) state.undeveloped[c] += 1;

                const same_color = if (light_squares & (@as(u64, 1) << @intCast(index)) != 0) light_squares else ~light_squares;
                const blocking: i32 = @popCount(pawns[c] & same_color);
                state.score -= sign * blocking * constants.BAD_BISHOP_PENALTY;
            },
            .rook => {
                state.phase += 2;
                state.has_pawn_or_major = true;
                state.heavy_pieces[c] += 1;
                state.score += sign * (constants.PIECE_VALUES[PieceType.rook.index()] + constants.PST_ROOK[ti]);

                const moves = attacks.rook(square, occupied).bits;
                state.attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                state.score += sign * (mobility - 7) * constants.ROOK_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    state.attackers[enemy] += 1;
                    state.attack_units[enemy] += 3;
                }

                if (pawns[c] & file_mask == 0) {
                    state.score += sign * if (pawns[enemy] & file_mask == 0)
                        constants.ROOK_OPEN_FILE_BONUS
                    else
                        constants.ROOK_SEMI_OPEN_FILE_BONUS;
                }
                if (rel_rank == 6) state.score += sign * constants.ROOK_SEVENTH_BONUS;
            },
            .queen => {
                state.phase += 4;
                state.has_pawn_or_major = true;
                state.heavy_pieces[c] += 1;
                state.score += sign * (constants.PIECE_VALUES[PieceType.queen.index()] + constants.PST_QUEEN[ti]);

                const moves = attacks.queen(square, occupied).bits;
                state.attacked[c] |= moves;
                const mobility: i32 = @popCount(moves & ~own[c] & ~pawn_attacks[enemy]);
                state.score += sign * (mobility - 13) * constants.QUEEN_MOBILITY;
                if (moves & king_zone[enemy] != 0) {
                    state.attackers[enemy] += 1;
                    state.attack_units[enemy] += 5;
                }

                if (index != home + 3) state.queen_out[c] = true;
            },
            .king => {
                state.king_table_index[c] = ti;
                state.king_square[c] = index;
                state.attacked[c] |= attacks.king(square).bits;
            },
            .none => {},
        }
    }

    return state;
}

fn evaluateKingPlacement(state: *const EvalState) i32 {
    var king_score: i32 = 0;
    const phase = @min(state.phase, constants.MAX_GAME_PHASE);
    for (0..2) |c| {
        const ti = state.king_table_index[c];
        const value = @divTrunc(
            constants.PST_KING_MG[ti] * phase + constants.PST_KING_EG[ti] * (constants.MAX_GAME_PHASE - phase),
            constants.MAX_GAME_PHASE,
        );
        king_score += if (c == 0) value else -value;
    }
    return king_score;
}

fn evaluateDevelopment(state: *const EvalState) i32 {
    var dev_score: i32 = 0;
    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        var penalty = state.undeveloped[c] * constants.UNDEVELOPED_PENALTY;
        if (state.queen_out[c] and state.undeveloped[c] >= 2) penalty += constants.EARLY_QUEEN_PENALTY;

        dev_score -= sign * @divTrunc(penalty * state.phase, constants.MAX_GAME_PHASE);
    }
    return dev_score;
}

fn evaluateKingSafety(state: *const EvalState, board: *const Board, pawns: [2]u64, bishop_bb: [2]u64) i32 {
    var safety_score: i32 = 0;
    const file_a: u64 = 0x0101010101010101;

    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        const enemy: usize = 1 - c;

        const ksq = state.king_square[c];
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

            if (pawns[c] & file_mask == 0) {
                safety -= constants.KING_SEMI_OPEN_FILE_PENALTY;
                if (pawns[enemy] & file_mask == 0) safety -= constants.KING_OPEN_FILE_PENALTY;
            }

            if (rel_rank > 1) continue;

            const close_rank = if (c == 0) king_rank + 1 else king_rank - 1;
            const far_rank = if (c == 0) king_rank + 2 else king_rank - 2;
            const close = @as(u64, 1) << @intCast(close_rank * 8 + file);
            const far = @as(u64, 1) << @intCast(far_rank * 8 + file);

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

        if (rel_rank > 1) safety -= @as(i32, @intCast(rel_rank - 1)) * constants.EXPOSED_KING_PENALTY;

        if (rel_rank == 0 and (king_file <= 2 or king_file >= 5) and state.heavy_pieces[enemy] > 0) {
            const second_rank: u64 = if (c == 0) 0x000000000000FF00 else 0x00FF000000000000;
            const own_bits = board.us(if (c == 0) .white else .black).bits;
            const escapes = attacks.king(Square.fromInt(usize, ksq)).bits & second_rank & ~own_bits & ~state.attacked[enemy];
            if (escapes != 0) safety += constants.LUFT_BONUS;
        }

        if (state.attackers[c] >= 2) {
            safety -= @min(state.attack_units[c] * state.attack_units[c], constants.KING_ATTACK_MAX);
        }

        safety_score += sign * @divTrunc(safety * state.phase, constants.MAX_GAME_PHASE);
    }
    return safety_score;
}

fn evaluateBishopPair(state: *const EvalState) i32 {
    var bishop_score: i32 = 0;
    if (state.bishops[0] >= 2) bishop_score += constants.BISHOP_PAIR_BONUS;
    if (state.bishops[1] >= 2) bishop_score -= constants.BISHOP_PAIR_BONUS;
    return bishop_score;
}

fn evaluatePawnStructure(state: *const EvalState) i32 {
    var pawn_score: i32 = 0;
    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        const enemy: usize = 1 - c;

        for (0..8) |file| {
            if (state.pawn_count[c][file] > 1) {
                pawn_score -= sign * constants.DOUBLED_PAWN_PENALTY * (state.pawn_count[c][file] - 1);
            }
        }

        for (state.pawn_squares[c][0..state.pawn_total[c]]) |sq| {
            const file: usize = sq & 7;
            const rank: i32 = @intCast(sq >> 3);

            const left_file: ?usize = if (file > 0) file - 1 else null;
            const right_file: ?usize = if (file < 7) file + 1 else null;

            var has_neighbor = false;
            if (left_file) |f| {
                if (state.pawn_count[c][f] > 0) has_neighbor = true;
            }
            if (right_file) |f| {
                if (state.pawn_count[c][f] > 0) has_neighbor = true;
            }
            if (!has_neighbor) pawn_score -= sign * constants.ISOLATED_PAWN_PENALTY;

            var blocked = false;
            const files = [3]?usize{ left_file, file, right_file };
            for (files) |maybe_file| {
                const f = maybe_file orelse continue;
                if (state.pawn_count[enemy][f] == 0) continue;
                if (c == 0) {
                    if (state.pawn_max_rank[enemy][f] > rank) blocked = true;
                } else {
                    if (state.pawn_min_rank[enemy][f] < rank) blocked = true;
                }
            }
            if (!blocked) {
                const relative_rank: usize = @intCast(if (c == 0) rank else 7 - rank);
                pawn_score += sign * constants.PASSED_PAWN_BONUS[relative_rank];
            }
        }
    }
    return pawn_score;
}

fn evaluateTempo(board: *const Board) i32 {
    return if (board.side_to_move == .white) constants.TEMPO_BONUS else -constants.TEMPO_BONUS;
}

// Returns eval from white's perspective, computed by aggregating specialized helper functions.
// Also returns 0 for dead-drawn material (K vs K, or K + a single minor piece vs K).
pub fn evaluateWhite(board: *const Board) i32 {
    const state = buildEvalState(board);

    // Insufficient material check: no pawns/rooks/queens and at most one minor.
    if (!state.has_pawn_or_major and state.minors <= 1) return 0;

    var total_score = state.score;

    total_score += evaluateKingPlacement(&state);
    total_score += evaluateDevelopment(&state);

    const pawns = [2]u64{ board.pieces(.white, .pawn).bits, board.pieces(.black, .pawn).bits };
    const bishop_bb = [2]u64{ board.pieces(.white, .bishop).bits, board.pieces(.black, .bishop).bits };
    total_score += evaluateKingSafety(&state, board, pawns, bishop_bb);

    total_score += evaluateBishopPair(&state);
    total_score += evaluatePawnStructure(&state);
    total_score += evaluateTempo(board);

    return total_score;
}

// Since the negamax function needs it,
// this function returns evaluation from side-to-move's perspective.
pub fn evaluate(board: *const Board) i32 {
    const score = evaluateWhite(board);
    return if (board.side_to_move == .black) -score else score;
}
