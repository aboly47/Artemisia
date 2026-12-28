const Board = @import("../third_party/water/board/board.zig").Board;
const Move = @import("../third_party/water/core/move.zig").Move;
const MoveType = @import("../third_party/water/core/move.zig").MoveType;
const Piece = @import("../third_party/water/core/piece.zig").Piece;
const PieceType = @import("../third_party/water/core/piece.zig").PieceType;
const movegen = @import("../third_party/water/movegen/movegen.zig");
const water_uci = @import("../third_party/water/core/uci.zig");

const constants = @import("../constants.zig");

const std = @import("std");

pub fn victimValue(board: *const Board, move: Move) i32 {
    if (move.typeOf(MoveType) == .en_passant) {
        return constants.PIECE_VALUES[PieceType.pawn.index()];
    }

    const victim = board.at(Piece, move.to());
    if (victim == .none) return 0;
    return constants.PIECE_VALUES[victim.asType().index()];
}

pub fn mvvLvaScore(board: *const Board, move: Move) i32 {
    const victim_type: PieceType = if (move.typeOf(MoveType) == .en_passant)
        .pawn
    else blk: {
        const victim = board.at(Piece, move.to());
        if (victim == .none) return 0;
        break :blk victim.asType();
    };

    const attacker_type = board.at(Piece, move.from()).asType();
    return constants.PIECE_VALUES[victim_type.index()] * 10 - constants.PIECE_VALUES[attacker_type.index()];
}
