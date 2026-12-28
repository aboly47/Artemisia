const Board = @import("../third_party/water/board/board.zig").Board;
const Move = @import("../third_party/water/core/move.zig").Move;
const MoveType = @import("../third_party/water/core/move.zig").MoveType;
const Piece = @import("../third_party/water/core/piece.zig").Piece;
const PieceType = @import("../third_party/water/core/piece.zig").PieceType;
const movegen = @import("../third_party/water/movegen/movegen.zig");
const water_uci = @import("../third_party/water/core/uci.zig");

const constants = @import("../constants.zig");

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
