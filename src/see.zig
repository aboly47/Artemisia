const Board = @import("third_party/water/board/board.zig").Board;
const Move = @import("third_party/water/core/move.zig").Move;
const MoveType = @import("third_party/water/core/move.zig").MoveType;
const Piece = @import("third_party/water/core/piece.zig").Piece;
const PieceType = @import("third_party/water/core/piece.zig").PieceType;
const movegen = @import("third_party/water/movegen/movegen.zig");
const water_uci = @import("third_party/water/core/uci.zig");

const constants = @import("constants.zig");

const std = @import("std");

pub fn see(board: *Board, move: Move) i32 {}
