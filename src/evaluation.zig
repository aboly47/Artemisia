// The evaluation of the artemisia engine lives here
// for now, its HCE, but I will use this to generate cheap training data for an nnue.

const Board = @import("third_party/water/board/board.zig").Board;
const Piece = @import("third_party/water/core/piece.zig").Piece;
const PieceType = @import("third_party/water/core/piece.zig").PieceType;
const Square = @import("third_party/water/core/types.zig").Square;

// I should really start writing my own chess logic. i feel like such a cuck using water.

const std = @import("std");

// this is a little confusing even to me, so correct me if I'm wrong on this, but:
// Piece-square tables are stored rank 8 to rank 1, with files a to h.
// Water'ssquare indices run from a1=0 to h8=63. white's sqiares are vertically flipped to
// match the table orientation; black's are not.
// All values are centipawns from the perspective of the side owning the piece.

const PST_PAWN = [64]i32{
    0,  0,  0,   0,   0,   0,   0,  0,
    50, 50, 50,  50,  50,  50,  50, 50,
    10, 10, 20,  30,  30,  20,  10, 10,
    5,  5,  10,  25,  25,  10,  5,  5,
    0,  0,  0,   20,  20,  0,   0,  0,
    5,  -5, -10, 0,   0,   -10, -5, 5,
    5,  10, 10,  -20, -20, 10,  10, 5,
    0,  0,  0,   0,   0,   0,   0,  0,
};

const PST_KNIGHT = [64]i32{
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0,   0,   0,   0,   -20, -40,
    -30, 0,   10,  15,  15,  10,  0,   -30,
    -30, 5,   15,  20,  20,  15,  5,   -30,
    -30, 0,   15,  20,  20,  15,  0,   -30,
    -30, 5,   10,  15,  15,  10,  5,   -30,
    -40, -20, 0,   5,   5,   0,   -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50,
};

const PST_BISHOP = [64]i32{
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 0,   0,   0,   0,   0,   0,   -10,
    -10, 0,   5,   10,  10,  5,   0,   -10,
    -10, 5,   5,   10,  10,  5,   5,   -10,
    -10, 0,   10,  10,  10,  10,  0,   -10,
    -10, 10,  10,  10,  10,  10,  10,  -10,
    -10, 5,   0,   0,   0,   0,   5,   -10,
    -20, -10, -10, -10, -10, -10, -10, -20,
};

const PST_ROOK = [64]i32{
    0,  0,  0,  0,  0,  0,  0,  0,
    5,  10, 10, 10, 10, 10, 10, 5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    0,  0,  0,  5,  5,  0,  0,  0,
};

const PST_QUEEN = [64]i32{
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0,   0,   0,  0,  0,   0,   -10,
    -10, 0,   5,   5,  5,  5,   0,   -10,
    -5,  0,   5,   5,  5,  5,   0,   -5,
    0,   0,   5,   5,  5,  5,   0,   -5,
    -10, 5,   5,   5,  5,  5,   0,   -10,
    -10, 0,   5,   0,  0,  0,   0,   -10,
    -20, -10, -10, -5, -5, -10, -10, -20,
};

const PST_KING_MG = [64]i32{
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    20,  20,  0,   0,   0,   0,   20,  20,
    20,  30,  10,  0,   0,   10,  30,  20,
};

const PST_KING_EG = [64]i32{
    -50, -40, -30, -20, -20, -30, -40, -50,
    -30, -20, -10, 0,   0,   -10, -20, -30,
    -30, -10, 20,  30,  30,  20,  -10, -30,
    -30, -10, 30,  40,  40,  30,  -10, -30,
    -30, -10, 30,  40,  40,  30,  -10, -30,
    -30, -10, 20,  30,  30,  20,  -10, -30,
    -30, -30, 0,   0,   0,   0,   -30, -30,
    -50, -30, -30, -30, -30, -30, -30, -50,
};

const PASSED_PAWN_BONUS = [8]i32{
    0, // Rank 1
    0,
    10,
    20,
    35,
    60,
    100,
    0, // Rank 8
};

// bonuses for stuff.

const BISHOP_PAIR_BONUS: i32 = 30;
const DOUBLED_PAWN_PENALTY: i32 = 12;
const ISOLATED_PAWN_PENALTY: i32 = 10;

const MAX_GAME_PHASE: i32 = 24;

fn piecePst(piece_type: PieceType) *const [64]i32 {
    return switch (piece_type) {
        .pawn => &PST_PAWN,
        .knight => &PST_KNIGHT,
        .bishop => &PST_BISHOP,
        .rook => &PST_ROOK,
        .queen => &PST_QUEEN,
        .king => &PST_KING_MG,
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

    return @min(phase, MAX_GAME_PHASE);
}

// returns the combined piece-square score from white's perspective.
// might be redundent.

pub fn evaluatePst(board: *const Board) i32 {
    const phase = gamePhase(board);
    var score: i32 = 0;

    for (board.mailbox, 0..) |piece, index| {
        if (piece == .none) continue;

        const is_black = piece.color() == .black;
        const square = Square.fromInt(usize, index);
        const table_index = if (is_black) square.index() else flipRank(square);
        const piece_type = piece.asType();

        const value = if (piece_type == .king) blk: {
            const middlegame = PST_KING_MG[table_index];
            const endgame = PST_KING_EG[table_index];
            break :blk @divTrunc(
                middlegame * phase + endgame * (MAX_GAME_PHASE - phase),
                MAX_GAME_PHASE,
            );
        } else piecePst(piece_type)[table_index];

        score += if (is_black) -value else value;
    }

    return score;
}

// returns eval from white's perspective, computed in a single pass over the mailbox according to the below terms:
// material, piece-square tables (with the king tapered by the game phase),
// passed pawns, doubled and isolated pawns, and the almighty bishop pair.
// also returns 0 for dead-drawn material (K vs K, or K + a single minor piece vs K).

pub fn evaluateWhite(board: *const Board) i32 {
    var score: i32 = 0;
    var phase: i32 = 0;
    var minors: u32 = 0;
    var has_pawn_or_major_piece = false;

    var bishops = [2]i32{ 0, 0 };
    var king_table_index = [2]usize{ 0, 0 };

    var pawn_count = [2][8]i32{ [_]i32{0} ** 8, [_]i32{0} ** 8 };
    var pawn_max_rank = [2][8]i32{ [_]i32{-1} ** 8, [_]i32{-1} ** 8 };
    var pawn_min_rank = [2][8]i32{ [_]i32{8} ** 8, [_]i32{8} ** 8 };
    var pawn_squares: [2][8]u8 = undefined;
    var pawn_total = [2]usize{ 0, 0 };

    for (board.mailbox, 0..) |piece, index| {
        if (piece == .none) continue;

        const c: usize = if (piece.color() == .white) 0 else 1;
        const sign: i32 = if (c == 0) 1 else -1;
        // white squares are flipped vertically to match the table layout.
        const ti: usize = if (c == 1) index else index ^ 56;

        switch (piece.asType()) {
            .pawn => {
                has_pawn_or_major_piece = true;
                score += sign * (100 + PST_PAWN[ti]);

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
                score += sign * (320 + PST_KNIGHT[ti]);
            },
            .bishop => {
                phase += 1;
                minors += 1;
                bishops[c] += 1;
                score += sign * (330 + PST_BISHOP[ti]);
            },
            .rook => {
                phase += 2;
                has_pawn_or_major_piece = true;
                score += sign * (500 + PST_ROOK[ti]);
            },
            .queen => {
                phase += 4;
                has_pawn_or_major_piece = true;
                score += sign * (900 + PST_QUEEN[ti]);
            },
            .king => king_table_index[c] = ti,
            .none => {},
        }
    }

    // insufficient material check: no pawns/rooks/queens and at most one minor.
    if (!has_pawn_or_major_piece and minors <= 1) return 0;

    // Tapered king placement.
    phase = @min(phase, MAX_GAME_PHASE);
    for (0..2) |c| {
        const ti = king_table_index[c];
        const value = @divTrunc(
            PST_KING_MG[ti] * phase + PST_KING_EG[ti] * (MAX_GAME_PHASE - phase),
            MAX_GAME_PHASE,
        );
        score += if (c == 0) value else -value;
    }

    // checking for the bishop pair.
    if (bishops[0] >= 2) score += BISHOP_PAIR_BONUS;
    if (bishops[1] >= 2) score -= BISHOP_PAIR_BONUS;

    // checking the pawn structure.
    for (0..2) |c| {
        const sign: i32 = if (c == 0) 1 else -1;
        const enemy: usize = 1 - c;

        // doubled pawns are penalized for each extra pawn on a file.
        for (0..8) |file| {
            if (pawn_count[c][file] > 1) {
                score -= sign * DOUBLED_PAWN_PENALTY * (pawn_count[c][file] - 1);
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
            if (!has_neighbor) score -= sign * ISOLATED_PAWN_PENALTY;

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
                score += sign * PASSED_PAWN_BONUS[relative_rank];
            }
        }
    }

    return score;
}

// since the negamax function needs it,
// this function will return evaluation from side-to-move's perspective.
pub fn evaluate(board: *const Board) i32 {
    const score = evaluateWhite(board);
    return if (board.side_to_move == .black) -score else score;
}
