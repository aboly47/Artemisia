// This is the search implementation for artemisia.
// artemisia uses negamax search with alpha-beta pruning (PVS), quiescence search,
// move ordering (TT move, MVV-LVA, killers, history), late move reductions,
// check extensions, aspiration windows, a persistent transposition table,
// repetition / fifty-move detection, iterative deepening,
// cooperative time control

const Board = @import("third_party/water/board/board.zig").Board;
const Move = @import("third_party/water/core/move.zig").Move;
const MoveType = @import("third_party/water/core/move.zig").MoveType;
const Piece = @import("third_party/water/core/piece.zig").Piece;
const PieceType = @import("third_party/water/core/piece.zig").PieceType;
const movegen = @import("third_party/water/movegen/movegen.zig");
const water_uci = @import("third_party/water/core/uci.zig");

const evaluation = @import("evaluation.zig");

const std = @import("std");

// I should add all of these variables below to a seperate file since they're used everywhere.

const INFINITE: i32 = 30_000;
const MATE_SCORE: i32 = 29_000;
const MAX_PLY: u8 = 128;
const DELTA_MARGIN: i32 = 200;
pub const DEFAULT_HASH_MB: usize = 16;
pub const MIN_HASH_MB: usize = 1;
pub const MAX_HASH_MB: usize = 4096;
const TIME_CHECK_INTERVAL: u64 = 1024;
const ASPIRATION_START_DEPTH: u8 = 5;
const ASPIRATION_DELTA: i32 = 50;
const MAX_PV_LENGTH: usize = 32;

// history_keys[i] is the position key after the i-th move since the last
// resetHistory(); history_hm[i] is the halfmove clock in that position.
// The UCI layer feeds the game moves in; the search pushes/pops below that.
// pretty smart, huh? probably not.

const HISTORY_CAP: usize = 4096;
const HISTORY_KEEP: usize = 1024;
const HISTORY_SLACK: usize = 400;

var history_keys: [HISTORY_CAP]u64 = undefined;
var history_hm: [HISTORY_CAP]u16 = undefined;
var history_len: usize = 0;

const HISTORY_LIMIT: i32 = 16_384;

var killers: [MAX_PLY][2]Move = @splat(@splat(Move.init()));
// Indexed [side to move][from square][to square].
var history: [2][64][64]i32 = @splat(@splat(@splat(0)));

// Score tiers: TT move > promotions > captures > killers > history.
const SCORE_TT: i32 = 2_000_000;
const SCORE_PROMOTION: i32 = 1_500_000;
const SCORE_CAPTURE: i32 = 1_000_000;
const SCORE_KILLER_1: i32 = 900_000;
const SCORE_KILLER_2: i32 = 800_000;

const Bound = enum(u2) {
    exact = 0,
    lower = 1,
    upper = 2,
};

const TTEntry = struct {
    key: u64 = 0,
    depth: u8 = 0,
    score: i32 = 0,
    bound: Bound = .exact,
    best_move: Move = Move.init(),
    used: bool = false,
};

var tt: []TTEntry = &.{};
var tt_mask: usize = 0;

var nodes: u64 = 0;

const PIECE_VALUES = [_]i32{ 100, 320, 330, 500, 900, 0, 0 }; // The second zero is for the none piecetype of empty squares.

const SearchControl = struct {
    timer: ?std.time.Timer,
    deadline_ns: u64,
    external_stop: ?*const std.atomic.Value(bool) = null,
    stopped: bool = false,

    fn checkTime(self: *SearchControl) bool {
        if (self.stopped) return true;
        if (self.external_stop) |flag| {
            if (flag.load(.acquire)) {
                self.stopped = true;
                return true;
            }
        }
        if (self.deadline_ns == 0) return false;

        if (self.timer) |*timer| {
            if (timer.read() >= self.deadline_ns) self.stopped = true;
        }
        return self.stopped;
    }

    fn elapsedns(self: *SearchControl) u64 {
        if (self.timer) |*timer| return timer.read();
        return 0;
    }
};

pub const SearchResult = struct {
    best_move: ?Move,
    score: i32,
    depth: u8 = 0,
    nodes: u64 = 0,
    elapsed_ns: u64 = 0,

    pub fn nps(self: SearchResult) u64 {
        if (self.elapsed_ns == 0) return 0;
        const node_count: u128 = self.nodes;
        return @intCast(node_count * std.time.ns_per_s / self.elapsed_ns);
    }
};

const RootResult = struct {
    score: i32,
    best_move: Move,
    stopped: bool,
};

pub fn resetHistory(key: u64, halfmove: u16) void {
    history_keys[0] = key;
    history_hm[0] = halfmove;
    history_len = 1;
}

pub fn pushToHistory(key: u64, irreversible: bool) void {
    if (history_len == 0) {
        resetHistory(key, 0);
        return;
    }

    // search will push its own history, so we keep headroom for it by discarding old history
    if (history_len >= HISTORY_CAP - HISTORY_SLACK) {
        const start = history_len - HISTORY_KEEP;
        std.mem.copyForwards(u64, history_keys[0..HISTORY_KEEP], history_keys[start..history_len]);
        std.mem.copyForwards(u16, history_hm, history_hm[start..history_len]);
        history_len = HISTORY_KEEP;
    }

    const hm: u16 = if (irreversible) 0 else history_hm[history_len - 1] +| 1;
    history_keys[history_len] = key;
    history_hm[history_len] = hm;
    history_len += 1;
}

pub fn isIrreversible(board: *const Board, move: Move) bool {
    if (isCapture(board, move)) return true;
    return board.at(Piece, move.from()).asType() == .pawn;
}

fn isCapture(board: *const Board, move: Move) bool {
    const move_type = move.typeOf(MoveType);
    if (move_type == .en_passant) return true;
    if (move_type == .castling) return false;
    return board.at(Piece, move.to()) != .none;
}

fn isPromotion(move: Move) bool {
    return move.typeOf(MoveType) == .promotion;
}

fn isRepetition(ply: u8) bool {
    const len = history_len;
    if (len < 5) return false;

    const key = history_keys[len - 1];
    const reach: usize = history_hm[len - 1];
    var occur: u8 = 0;

    var distance: usize = 2;
    while (distance <= reach and distance < len) : (distance += 2) {
        if (history_keys[len - 1 - distance] == key) {
            if (distance <= ply) return true;
            occur += 1;
            if (occur == 2) return true;
        }
    }

    return false;
}

fn doMove(board: *Board, move: Move) void {
    const irreversible = isIrreversible(board, move);
    board.makeMove(move, .{});
    const hm: u16 = if (irreversible) 0 else history_hm[history_len - 1] +| 1;
    history_keys[history_len] = board.key;
    history_hm[history_len] = hm;
    history_len += 1;
}

fn undoMove(board: *Board, move: Move) void {
    history_len -= 1;
    board.unmakeMove(move);
}

fn ttClear() void {
    @memset(tt, TTEntry);
}

pub fn setHashSize(mb: usize) !void {
    const clamped = std.math.clamp(mb, MIN_HASH_MB, MAX_HASH_MB);
    const bytes = clamped * 1024 * 1024;
    const entries = std.math.floorPowerOfTwo(usize, @max(1, bytes / @sizeOf(TTEntry)));

    if (tt.len == entries) {
        ttClear();
        return;
    }

    const allocator = std.heap.page_allocator;
    const new_table = try allocator.alloc(TTEntry, entries);
    @memset(new_table, TTEntry{});

    if (tt.len != 0) allocator.free(tt);
    tt = new_table;
    tt_mask = entries - 1;
}

fn ensureTable() void {
    if (tt.len != 0) return;
    setHashSize(DEFAULT_HASH_MB) catch {};
}

fn ttProbe(key: u64, depth: u8, alpha: i32, beta: i32, ply: u8) ?struct {
    score: i32,
    best_move: ?Move,
    cutoff: bool,
} {
    if (tt.len == 0) return null;
    const entry = &tt[key & tt_mask];
    if (!entry.used or entry.key != key) return null;

    const best_move: ?Move = if (entry.best_move.valid()) entry.best_move else null;

    if (entry.depth < depth) {
        return .{ .score = 0, .best_move = best_move, .cutoff = false };
    }

    var score = entry.score;
    if (score > MATE_SCORE - MAX_PLY) {
        score -= @as(i32, ply);
    } else if (score < -MATE_SCORE + MAX_PLY) {
        score += @as(i32, ply);
    }

    switch (entry.bound) {
        .exact => return .{ .score = score, .best_move = best_move, .cutoff = true },
        .lower => if (score >= beta) return .{ .score = score, .best_move = best_move, .cutoff = true },
        .upper => if (score <= alpha) return .{ .score = score, .best_move = best_move, .cutoff = true },
    }

    return .{ .score = score, .best_move = best_move, .cutoff = false };
}

fn ttStore(key: u64, depth: u8, score_in: i32, bound: Bound, best_move: Move, ply: u8) void {
    if (tt.len == 0) return;
    const entry = &tt[key & tt_mask];
    if (entry.used and entry.key == key and entry.depth > depth) return;

    var score = score_in;
    if (score > MATE_SCORE - MAX_PLY) {
        score += @as(i32, ply);
    } else if (score < -MATE_SCORE + MAX_PLY) {
        score -= @as(i32, ply);
    }

    entry.* = .{
        .key = key,
        .depth = depth,
        .score = score,
        .bound = bound,
        .best_move = best_move,
        .used = true,
    };
}

pub fn newGame() void {
    ttClear();
    history = @splat(@splat(@splat(0)));
    killers = @splat(@splat(Move.init()));
    history_len = 0;
}

fn sameMove(a: Move, b: Move) bool {
    return a.order(b, .mv) == .eq;
}

fn sideIndex(board: *const Board) usize {
    return if (board.side_to_move == .white) 0 else 1;
}

fn updateHistory(side: usize, move: Move, delta: i32) void {
    const slot = &history[side][move.from().index()][move.to().index()];
    const magnitude: i32 = if (delta < 0) -delta else delta;
    slot.* += delta - @divTrunc(slot.* * magnitude, HISTORY_LIMIT);
}

fn recordQuietCutoff(
    board: *const Board,
    ply: u8,
    depth: u8,
    best: Move,
    tried: []const Move,
) void {
    if (!sameMove(best, killers[ply][0])) {
        killers[ply][1] = killers[ply][0];
        killers[ply][0] = best;
    }

    const side = sideIndex(board);
    const bonus: i32 = @min(@as(i32, depth) * @as(i32, depth), 1600);
    updateHistory(side, best, bonus);
    for (tried) |quiet| {
        if (sameMove(quiet, best)) continue;
        updateHistory(side, quiet, -bonus);
    }
}

fn evaluate(board: *const Board) i32 {
    return evaluation.evaluate(board);
}

fn victimValue(board: *const Board, move: Move) i32 {
    if (move.typeOf(MoveType) == .en_passant) {
        return PIECE_VALUES[PieceType.pawn.index()];
    }

    const victim = board.at(Piece, move.to());
    if (victim == .none) return 0;
    return PIECE_VALUES[victim.asType().index()];
}

fn mvvLvaScore(board: *const Board, move: Move) i32 {
    const victim_type: PieceType = if (move.typeOf(MoveType) == .en_passant)
        .pawn
    else blk: {
        const victim = board.at(Piece, move.to());
        if (victim == .none) return 0;
        break :blk victim.asType();
    };

    const attacker_type = board.at(Piece, move.from()).asType();
    return PIECE_VALUES[victim_type.index()] * 10 - PIECE_VALUES[attacker_type.index()];
}

fn scoreMoves(board: *const Board, moves: []Move, tt_move: ?Move, ply: u8) void {
    const side = sideIndex(board);

    for (moves) |*move| {
        if (tt_move) |transposition_move| {
            if (sameMove(move.*, transposition_move)) {
                move.score = SCORE_TT;
                continue;
            }
        }

        if (isPromotion(move.*)) {
            move.score = SCORE_PROMOTION + mvvLvaScore(board, move.*);
        } else if (isCapture(board, move.*)) {
            move.score = SCORE_CAPTURE + mvvLvaScore(board, move.*);
        } else if (sameMove(move.*, killers[ply][0])) {
            move.score = SCORE_KILLER_1;
        } else if (sameMove(move.*, killers[ply][1])) {
            move.score = SCORE_KILLER_2;
        } else {
            move.score = history[side][move.from().index()][move.to().index()];
        }
    }
}

fn scoreCaptures(board: *const Board, moves: []Move) void {
    for (moves) |*move| {
        move.score = mvvLvaScore(board, move.*);
    }
}

fn pickMove(moves: []Move, start: usize) Move {
    var best = start;
    var i = start + 1;
    while (i < moves.len) : (i += 1) {
        if (moves[i].score > moves[best].score) best = i;
    }
    if (best != start) std.mem.swap(Move, &moves[start], &moves[best]);
    return moves[start];
}

fn quiesce(
    board: *Board,
    alpha_in: i32,
    beta: i32,
    ply: u8,
    control: *SearchControl,
) i32 {
    nodes += 1;
    if (control.stopped or (nodes % TIME_CHECK_INTERVAL == 0 and control.checkTime())) return 0;

    if (ply >= MAX_PLY) return evaluate(board);

    var alpha = alpha_in;
    const in_check = board.inCheck(.{});

    var best_score: i32 = -INFINITE;
    if (!in_check) {
        const stand_pat = evaluate(board);
        if (stand_pat >= beta) return stand_pat;

        best_score = stand_pat;
        alpha = @max(alpha, stand_pat);

        const max_capture_gain = PIECE_VALUES[PieceType.queen.index()] + DELTA_MARGIN;
        if (stand_pat + max_capture_gain < alpha) return stand_pat;
    }

    var moves = movegen.Movelist{};
    movegen.legalmoves(board, &moves, .{});
    if (moves.size == 0) {
        if (in_check) return -MATE_SCORE + @as(i32, ply);
        return 0;
    }

    const move_slice = moves.moves[0..moves.size];
    scoreCaptures(board, move_slice);

    var index: usize = 0;
    while (index < move_slice.len) : (index += 1) {
        const move = pickMove(move_slice, index);

        if (!in_check and !isCapture(board, move)) continue;

        if (!in_check) {
            const victim = victimValue(board, move);
            if (best_score + victim + DELTA_MARGIN < alpha) continue;
        }

        board.makeMove(move, .{});
        const score = -quiesce(board, -beta, -alpha, ply + 1, control);
        board.unmakeMove(move);

        if (control.stopped) return 0;

        best_score = @max(best_score, score);
        alpha = @max(alpha, best_score);
        if (alpha >= beta) break;
    }

    return best_score;
}

fn negamax(
    board: *Board,
    depth_in: u8,
    alpha_in: i32,
    beta_in: i32,
    ply: u8,
    control: *SearchControl,
) i32 {
    if (ply >= MAX_PLY) return evaluate(board);

    const in_check = board.inCheck(.{});

    if (isRepetition(ply)) return 0;
    const fifty_move_draw = history_hm[history_len - 1] >= 100;
    if (fifty_move_draw and !in_check) return 0;

    var depth = depth_in;
    if (in_check and depth < 250) depth += 1;

    if (depth == 0) return quiesce(board, alpha_in, beta_in, ply, control);

    nodes += 1;
    if (control.stopped or (nodes % TIME_CHECK_INTERVAL == 0 and control.checkTime())) return 0;

    var alpha = alpha_in;
    const beta = beta_in;

    var tt_move: ?Move = null;
    if (!fifty_move_draw) {
        if (ttProbe(board.key, depth, alpha, beta, ply)) |probe| {
            tt_move = probe.best_move;
            if (probe.cutoff) return probe.score;
        }
    }

    var moves = movegen.Movelist{};
    movegen.legalmoves(board, &moves, .{});
    if (moves.size == 0) {
        if (in_check) return -MATE_SCORE + @as(i32, ply);
        return 0;
    }
    if (fifty_move_draw) return 0;

    const move_slice = moves.moves[0..moves.size];
    scoreMoves(board, move_slice, tt_move, ply);

    var best_score: i32 = -INFINITE;
    var best_move: Move = Move.init();
    const original_alpha = alpha;

    var quiets: [64]Move = undefined;
    var quiet_count: usize = 0;

    var move_index: usize = 0;
    while (move_index < move_slice.len) : (move_index += 1) {
        const move = pickMove(move_slice, move_index);
        const quiet = !isCapture(board, move) and !isPromotion(move);

        doMove(board, move);
        const gives_check = board.inCheck(.{});

        var score: i32 = undefined;
        if (move_index == 0) {
            score = -negamax(board, depth - 1, -beta, -alpha, ply + 1, control);
        } else {
            var reduction: u8 = 0;
            if (depth >= 3 and move_index >= 3 and quiet and !in_check and !gives_check) {
                reduction = if (move_index >= 8 and depth >= 5) 2 else 1;
            }

            score = -negamax(board, depth - 1 - reduction, -alpha - 1, -alpha, ply + 1, control);
            if (score > alpha and reduction > 0) {
                score = -negamax(board, depth - 1, -alpha - 1, -alpha, ply + 1, control);
            }
            if (score > alpha and score < beta) {
                score = -negamax(board, depth - 1, -beta, -alpha, ply + 1, control);
            }
        }

        undoMove(board, move);

        if (control.stopped) return 0;

        if (quiet and quiet_count < quiets.len) {
            quiets[quiet_count] = move;
            quiet_count += 1;
        }

        if (score > best_score) {
            best_score = score;
            best_move = move;
        }
        alpha = @max(alpha, best_score);
        if (alpha >= beta) {
            if (quiet) recordQuietCutoff(board, ply, depth, move, quiets[0..quiet_count]);
            break;
        }
    }

    const bound: Bound = if (best_score >= beta)
        .lower
    else if (best_score > original_alpha)
        .exact
    else
        .upper;

    ttStore(board.key, depth, best_score, bound, best_move, ply);
    return best_score;
}

pub fn perft(board: *Board, depth: u8) u64 {
    if (depth == 0) return 1;

    var moves = movegen.Movelist{};
    movegen.legalmoves(board, &moves, .{});
    if (depth == 1) return @intCast(moves.size);

    var total: u64 = 0;
    for (moves.items()) |move| {
        board.makeMove(move, .{});
        total += perft(board, depth - 1);
        board.unmakeMove(move);
    }

    return total;
}

fn searchRoot(
    board: *Board,
    depth: u8,
    previous_best: ?Move,
    alpha_in: i32,
    beta: i32,
    control: *SearchControl,
) RootResult {
    var moves = movegen.Movelist{};
    movegen.legalmoves(board, &moves, .{});

    if (moves.size == 0) {
        if (board.inCheck(.{})) {
            return .{ .score = -MATE_SCORE, .best_move = Move.init(), .stopped = false };
        }
        return .{ .score = 0, .best_move = Move.init(), .stopped = false };
    }

    const move_slice = moves.moves[0..moves.size];
    scoreMoves(board, move_slice, previous_best, 0);

    var best_move = move_slice[0];
    var best_score = -INFINITE;
    var alpha = alpha_in;

    var index: usize = 0;
    while (index < move_slice.len) : (index += 1) {
        if (control.checkTime()) {
            return .{ .score = best_score, .best_move = best_move, .stopped = true };
        }

        const move = pickMove(move_slice, index);

        doMove(board, move);
        var score: i32 = undefined;
        if (index == 0) {
            score = -negamax(board, depth - 1, -beta, -alpha, 1, control);
        } else {
            score = -negamax(board, depth - 1, -alpha - 1, -alpha, 1, control);
            if (score > alpha and score < beta) {
                score = -negamax(board, depth - 1, -beta, -alpha, 1, control);
            }
        }
        undoMove(board, move);

        if (control.stopped) {
            return .{ .score = best_score, .best_move = best_move, .stopped = true };
        }

        if (score > best_score) {
            best_score = score;
            best_move = move;
        }
        alpha = @max(alpha, best_score);
        if (alpha >= beta) break;
    }

    const bound: Bound = if (best_score >= beta)
        .lower
    else if (best_score > alpha_in)
        .exact
    else
        .upper;
    ttStore(board.key, depth, best_score, bound, best_move, 0);

    return .{ .score = best_score, .best_move = best_move, .stopped = false };
}

fn collectPv(board: *Board, first: Move, out: []Move) usize {
    var count: usize = 0;
    var move = first;

    while (count < out.len) {
        var moves = movegen.Movelist{};
        movegen.legalmoves(board, &moves, .{});

        var legal = false;
        for (moves.items()) |candidate| {
            if (sameMove(candidate, move)) {
                legal = true;
                break;
            }
        }
        if (!legal) break;

        out[count] = move;
        count += 1;
        board.makeMove(move, .{});

        if (tt.len == 0) break;
        const entry = &tt[board.key & tt_mask];
        if (!entry.used or entry.key != board.key or !entry.best_move.valid()) break;
        move = entry.best_move;
    }

    var i = count;
    while (i > 0) {
        i -= 1;
        board.unmakeMove(out[i]);
    }
    return count;
}

fn printInfo(
    writer: *std.Io.Writer,
    board: *Board,
    depth: u8,
    score: i32,
    first_move: Move,
    elapsed_ns: u64,
    output_mutex: ?*std.Thread.Mutex,
) void {
    const allocator = std.heap.page_allocator;

    var score_buf: [32]u8 = undefined;
    const score_result = if (score > MATE_SCORE - MAX_PLY)
        std.fmt.bufPrint(&score_buf, "mate {d}", .{@divTrunc(MATE_SCORE - score + 1, 2)})
    else if (score < -MATE_SCORE + MAX_PLY)
        std.fmt.bufPrint(&score_buf, "mate {d}", .{-@divTrunc(MATE_SCORE + score + 1, 2)})
    else
        std.fmt.bufPrint(&score_buf, "cp {d}", .{score});
    const score_text = score_result catch return;

    const stats = SearchResult{
        .best_move = null,
        .score = score,
        .depth = depth,
        .nodes = nodes,
        .elapsed_ns = elapsed_ns,
    };

    var line: [1024]u8 = undefined;
    const head = std.fmt.bufPrint(
        &line,
        "info depth {d} score {s} nodes {d} nps {d} time {d} pv",
        .{ depth, score_text, nodes, stats.nps(), elapsed_ns / std.time.ns_per_ms },
    ) catch return;
    var len = head.len;

    var pv: [MAX_PV_LENGTH]Move = undefined;
    const pv_len = collectPv(board, first_move, &pv);
    for (pv[0..pv_len]) |pv_move| {
        const text = water_uci.moveToUci(allocator, pv_move, false) catch break;
        defer allocator.free(text);

        if (len + 1 + text.len + 1 > line.len) break;
        line[len] = ' ';
        len += 1;
        @memcpy(line[len..][0..text.len], text);
        len += text.len;
    }

    line[len] = '\n';
    len += 1;
    if (output_mutex) |mutex| {
        mutex.lock();
        defer mutex.unlock();
        writer.writeAll(line[0..len]) catch return;
        writer.flush() catch return;
    } else {
        writer.writeAll(line[0..len]) catch return;
        writer.flush() catch return;
    }
}

pub fn search(
    board: *Board,
    max_depth: u8,
    time_ms: u64,
    writer: ?*std.Io.Writer,
    external_stop: ?*const std.atomic.Value(bool),
    output_mutex: ?*std.Thread.Mutex,
) SearchResult {
    std.debug.assert(max_depth > 0);

    nodes = 0;
    killers = @splat(@splat(Move.init()));
    ensureTable();

    // If nobody told us about the game so far, start history at this position.
    if (history_len == 0 or history_keys[history_len - 1] != board.key) {
        resetHistory(board.key, 0);
    }

    const timer = std.time.Timer.start() catch null;
    const ns_per_ms: u64 = std.time.ns_per_ms;
    const deadline_ns = if (time_ms == 0)
        0
    else if (time_ms > std.math.maxInt(u64) / ns_per_ms)
        std.math.maxInt(u64)
    else
        time_ms * ns_per_ms;

    var control = SearchControl{
        .timer = timer,
        .deadline_ns = deadline_ns,
        .external_stop = external_stop,
    };

    var result = SearchResult{
        .best_move = null,
        .score = 0,
    };

    var root_moves = movegen.Movelist{};
    movegen.legalmoves(board, &root_moves, .{});
    if (root_moves.size == 0) {
        if (board.inCheck(.{})) result.score = -MATE_SCORE;
        result.elapsed_ns = control.elapsedNs();
        return result;
    }
    result.best_move = root_moves.items()[0];

    var previous_best: ?Move = null;
    var depth: u8 = 1;
    iterations: while (true) {
        if (control.checkTime()) break;

        if (depth > 1 and deadline_ns != 0 and control.elapsedNs() > deadline_ns / 2) break;

        var alpha: i32 = -INFINITE;
        var beta: i32 = INFINITE;
        var window: i32 = ASPIRATION_DELTA;
        if (depth >= ASPIRATION_START_DEPTH) {
            alpha = @max(-INFINITE, result.score - window);
            beta = @min(INFINITE, result.score + window);
        }

        var root: RootResult = undefined;
        while (true) {
            root = searchRoot(board, depth, previous_best, alpha, beta, &control);
            if (root.stopped or control.stopped) break :iterations;

            if (root.score <= alpha and alpha > -INFINITE) {
                alpha = if (alpha - window <= -MATE_SCORE) -INFINITE else alpha - window;
                window *= 2;
            } else if (root.score >= beta and beta < INFINITE) {
                beta = if (beta + window >= MATE_SCORE) INFINITE else beta + window;
                window *= 2;
            } else {
                break;
            }
        }

        if (!root.best_move.valid()) {
            result.best_move = null;
            result.score = root.score;
            result.depth = depth;
            break;
        }

        previous_best = root.best_move;
        result.best_move = root.best_move;
        result.score = root.score;
        result.depth = depth;

        if (writer) |w| {
            printInfo(w, board, depth, root.score, root.best_move, control.elapsedNs(), output_mutex);
        }

        if (depth == max_depth) break;
        depth += 1;
    }

    result.nodes = nodes;
    result.elapsed_ns = control.elapsedNs();
    return result;
}
