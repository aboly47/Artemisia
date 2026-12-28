const std = @import("std");

const Board = @import("third_party/water/board/board.zig").Board;
const movegen = @import("third_party/water/movegen/movegen.zig");
const water_uci = @import("third_party/water/core/uci.zig");
const search = @import("search.zig");
const constants = @import("constants.zig");
const evaluation = @import("evaluation.zig");

const TimeControl = struct {
    wtime: ?u64 = null,
    btime: ?u64 = null,
    winc: ?u64 = null,
    binc: ?u64 = null,
    movestogo: ?u64 = null,
    movetime: ?u64 = null,
    depth: ?u8 = null,
};

const ActiveSearch = struct {
    stop: std.atomic.Value(bool),
    thread: std.Thread,
    board: *Board,
    depth: u8,
    time_ms: u64,
    writer: *std.Io.Writer,
    output_mutex: *std.Thread.Mutex,
};

fn writeLocked(writer: *std.Io.Writer, mutex: *std.Thread.Mutex, bytes: []const u8) !void {
    mutex.lock();
    defer mutex.unlock();
    try writer.writeAll(bytes);
    try writer.flush();
}

fn searchThread(job: *ActiveSearch) void {
    const result = search.search(
        job.board,
        job.depth,
        job.time_ms,
        job.writer,
        &job.stop,
        job.output_mutex,
    );

    const allocator = std.heap.page_allocator;
    if (result.best_move) |best_move| {
        const uci_str = water_uci.moveToUci(allocator, best_move, false) catch {
            _ = writeLocked(job.writer, job.output_mutex, "bestmove 0000\n") catch {};
            return;
        };
        defer allocator.free(uci_str);

        var move_buf: [64]u8 = undefined;
        const line = std.fmt.bufPrint(&move_buf, "bestmove {s}\n", .{uci_str}) catch return;
        _ = writeLocked(job.writer, job.output_mutex, line) catch {};
    } else {
        _ = writeLocked(job.writer, job.output_mutex, "bestmove 0000\n") catch {};
    }
}

fn stopSearch(active: *ActiveSearch, is_active: *bool) void {
    if (!is_active.*) return;
    active.stop.store(true, .release);
    active.thread.join();
    is_active.* = false;
}

pub fn run(reader: *std.Io.Reader, writer: *std.Io.Writer) !void {
    const allocator = std.heap.page_allocator;
    var board = try Board.init(allocator, .{});
    defer board.deinit();

    var output_mutex = std.Thread.Mutex{};
    var active_search: ActiveSearch = undefined;
    var is_searching = false;

    while (try reader.takeDelimiter('\n')) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");

        if (std.mem.eql(u8, line, "stop")) {
            stopSearch(&active_search, &is_searching);
            continue;
        }
        if (std.mem.eql(u8, line, "quit")) {
            stopSearch(&active_search, &is_searching);
            return;
        }
        if (std.mem.eql(u8, line, "go") or std.mem.startsWith(u8, line, "go ")) {
            stopSearch(&active_search, &is_searching);
            if (try startGo(line, board, writer, &output_mutex, &active_search)) {
                is_searching = true;
            }
            continue;
        }

        // These commands can change the board or search state, so finish any
        // active search before applying them. isready/uci remain responsive.
        if (std.mem.startsWith(u8, line, "position ") or
            std.mem.startsWith(u8, line, "setoption ") or
            std.mem.eql(u8, line, "ucinewgame"))
        {
            stopSearch(&active_search, &is_searching);
        }

        const should_quit = dispatch(line, board, writer, &output_mutex) catch |err| blk: {
            std.log.err("command '{s}' failed: {s}", .{ line, @errorName(err) });
            break :blk false;
        };
        if (should_quit) {
            stopSearch(&active_search, &is_searching);
            return;
        }
    }

    stopSearch(&active_search, &is_searching);
}

fn dispatch(line: []const u8, board: *Board, writer: *std.Io.Writer, output_mutex: *std.Thread.Mutex) !bool {
    if (std.mem.eql(u8, line, "uci")) {
        try writeLocked(
            writer,
            output_mutex,
            "id name " ++ constants.ENGINE_NAME ++ "\n" ++
                "id author " ++ constants.ENGINE_AUTHOR ++ "\n" ++
                std.fmt.comptimePrint(
                    "option name Hash type spin default {d} min {d} max {d}\n",
                    .{ constants.DEFAULT_HASH_MB, constants.MIN_HASH_MB, constants.MAX_HASH_MB },
                ) ++
                "option name Clear Hash type button\n" ++
                "uciok\n",
        );
    } else if (std.mem.eql(u8, line, "isready")) {
        try writeLocked(writer, output_mutex, "readyok\n");
    } else if (std.mem.eql(u8, line, "ucinewgame")) {
        search.newGame();
    } else if (std.mem.startsWith(u8, line, "position ")) {
        try handlePosition(line, board);
    } else if (std.mem.startsWith(u8, line, "setoption ")) {
        try handleSetOption(line);
    } else if (std.mem.eql(u8, line, "evalbench")) {
        var timer = try std.time.Timer.start();
        for (0..10_000_000) |_| {
            std.mem.doNotOptimizeAway(board);
            std.mem.doNotOptimizeAway(evaluation.evaluate(board));
        }
        std.debug.print("eval: {d} ns\n", .{timer.read() / 10_000_000});
    }
    return false;
}

fn handleSetOption(line: []const u8) !void {
    const name_marker = " name ";
    const value_marker = " value ";

    const name_pos = std.mem.indexOf(u8, line, name_marker) orelse return;
    const rest = line[name_pos + name_marker.len ..];

    const value_pos = std.mem.indexOf(u8, rest, value_marker);
    const name = std.mem.trim(u8, if (value_pos) |i| rest[0..i] else rest, " \t");
    const value: ?[]const u8 = if (value_pos) |i|
        std.mem.trim(u8, rest[i + value_marker.len ..], " \t")
    else
        null;

    if (std.ascii.eqlIgnoreCase(name, "Hash")) {
        const text = value orelse return;
        const mb = std.fmt.parseInt(usize, text, 10) catch {
            std.log.err("invalid Hash value: '{s}'", .{text});
            return;
        };
        search.setHashSize(mb) catch |err| {
            std.log.err("failed to resize hash to {d} MB: {s}", .{ mb, @errorName(err) });
        };
    } else if (std.ascii.eqlIgnoreCase(name, "Clear Hash")) {
        search.newGame();
    }
}

fn startGo(
    line: []const u8,
    board: *Board,
    writer: *std.Io.Writer,
    output_mutex: *std.Thread.Mutex,
    active: *ActiveSearch,
) !bool {
    var tokens = std.mem.tokenizeScalar(u8, line, ' ');
    _ = tokens.next(); // "go"

    if (tokens.peek()) |kind| {
        if (std.mem.eql(u8, kind, "perft")) {
            _ = tokens.next();
            const depth_str = tokens.next() orelse return error.MissingPerftDepth;
            const perft_depth = try std.fmt.parseInt(u8, depth_str, 10);
            try handlePerft(perft_depth, board, writer);
            return false;
        }
    }

    var tc = TimeControl{};
    var infinite = false;

    while (tokens.next()) |tok| {
        if (std.mem.eql(u8, tok, "infinite")) {
            infinite = true;
        } else if (std.mem.eql(u8, tok, "depth")) {
            if (tokens.next()) |s| {
                if (std.fmt.parseInt(u8, s, 10)) |parsed| {
                    tc.depth = @max(1, @min(constants.MAX_SEARCH_DEPTH, parsed));
                } else |_| {
                    tc.depth = null;
                }
            }
        } else if (std.mem.eql(u8, tok, "wtime")) {
            if (tokens.next()) |s| tc.wtime = std.fmt.parseInt(u64, s, 10) catch null;
        } else if (std.mem.eql(u8, tok, "btime")) {
            if (tokens.next()) |s| tc.btime = std.fmt.parseInt(u64, s, 10) catch null;
        } else if (std.mem.eql(u8, tok, "winc")) {
            if (tokens.next()) |s| tc.winc = std.fmt.parseInt(u64, s, 10) catch null;
        } else if (std.mem.eql(u8, tok, "binc")) {
            if (tokens.next()) |s| tc.binc = std.fmt.parseInt(u64, s, 10) catch null;
        } else if (std.mem.eql(u8, tok, "movestogo")) {
            if (tokens.next()) |s| tc.movestogo = std.fmt.parseInt(u64, s, 10) catch null;
        } else if (std.mem.eql(u8, tok, "movetime")) {
            if (tokens.next()) |s| tc.movetime = std.fmt.parseInt(u64, s, 10) catch null;
        }
    }

    const is_white = board.side_to_move == .white;
    const has_clock_for_side = if (is_white) tc.wtime != null else tc.btime != null;
    const has_time_control = has_clock_for_side or tc.movetime != null;
    const max_depth: u8 = if (infinite) constants.INFINITE_DEPTH else tc.depth orelse if (has_time_control) constants.MAX_SEARCH_DEPTH else constants.DEFAULT_DEPTH;
    const allocated_ms = if (infinite) 0 else computeTimeMs(tc, board);

    active.* = .{
        .stop = std.atomic.Value(bool).init(false),
        .thread = undefined,
        .board = board,
        .depth = max_depth,
        .time_ms = allocated_ms,
        .writer = writer,
        .output_mutex = output_mutex,
    };
    active.thread = try std.Thread.spawn(.{}, searchThread, .{active});
    return true;
}

fn computeTimeMs(tc: TimeControl, board: *const Board) u64 {
    // Explicit movetime takes priority over clock-based allocation.
    if (tc.movetime) |movetime| return @max(1, movetime);

    const is_white = board.side_to_move == .white;
    const my_time_opt = if (is_white) tc.wtime else tc.btime;
    const my_inc = (if (is_white) tc.winc else tc.binc) orelse 0;

    // No clock for the side to move: retain depth-only behavior.
    const my_time = my_time_opt orelse return 0;
    if (my_time == 0) return 1;

    const moves_to_go = if (tc.movestogo) |n| (if (n > 0) n else constants.DEFAULT_MOVES_TO_GO) else constants.DEFAULT_MOVES_TO_GO;

    var alloc = my_time / moves_to_go +| my_inc;
    const max_safe = my_time - my_time / constants.TIME_RESERVE_DIVISOR;

    alloc = @max(alloc, @min(constants.MIN_MOVE_TIME_MS, my_time));
    alloc = @min(alloc, constants.MAX_MOVE_TIME_MS);
    alloc = @min(alloc, max_safe);

    return @max(1, alloc);
}

fn handlePerft(depth: u8, board: *Board, writer: *std.Io.Writer) !void {
    if (depth == 0) {
        try writer.writeAll("info string Nodes searched: 1\n");
        try writer.flush();
        return;
    }

    const allocator = std.heap.page_allocator;
    var moves = movegen.Movelist{};
    movegen.legalmoves(board, &moves, .{});

    var total: u64 = 0;
    for (moves.items()) |move| {
        board.makeMove(move, .{});
        const count = search.perft(board, depth - 1);
        board.unmakeMove(move);
        total += count;

        const move_text = try water_uci.moveToUci(allocator, move, false);
        defer allocator.free(move_text);

        var line_buf: [128]u8 = undefined;
        const line_out = try std.fmt.bufPrint(
            &line_buf,
            "info string {s}: {d}\n",
            .{ move_text, count },
        );
        try writer.writeAll(line_out);
    }

    var total_buf: [128]u8 = undefined;
    const total_line = try std.fmt.bufPrint(
        &total_buf,
        "info string Nodes searched: {d}\n",
        .{total},
    );
    try writer.writeAll(total_line);
    try writer.flush();
}

fn handlePosition(line: []const u8, board: *Board) !void {
    var tokens = std.mem.tokenizeScalar(u8, line, ' ');
    _ = tokens.next();

    const mode = tokens.next() orelse return;

    // Halfmove clock of the starting position, for the fifty-move rule.
    var halfmove: u16 = 0;

    if (std.mem.eql(u8, mode, "startpos")) {
        const success = try board.setFen(constants.START_FEN, false);
        if (!success) return error.InvalidFen;
    } else if (std.mem.eql(u8, mode, "fen")) {
        var fen_buf: [256]u8 = undefined;
        var fen_len: usize = 0;

        while (tokens.peek()) |tok| {
            if (std.mem.eql(u8, tok, "moves")) break;
            _ = tokens.next();

            if (fen_len + tok.len + 1 > fen_buf.len) return error.FenTooLong;
            @memcpy(fen_buf[fen_len..][0..tok.len], tok);
            fen_len += tok.len;
            fen_buf[fen_len] = ' ';
            fen_len += 1;
        }

        if (fen_len > 0) fen_len -= 1;
        const fen = fen_buf[0..fen_len];
        const success = try board.setFen(fen, false);
        if (!success) return error.InvalidFen;

        // FEN fields: placement, side, castling, en passant, halfmove, fullmove.
        var fields = std.mem.tokenizeScalar(u8, fen, ' ');
        var field_index: usize = 0;
        while (fields.next()) |field| : (field_index += 1) {
            if (field_index == 4) halfmove = std.fmt.parseInt(u16, field, 10) catch 0;
        }
    } else {
        return;
    }

    search.resetHistory(board.key, halfmove);

    if (tokens.next()) |tok| {
        if (std.mem.eql(u8, tok, "moves")) {
            while (tokens.next()) |uci| try applyMove(board, uci);
        }
    }
}

fn applyMove(board: *Board, uci: []const u8) !void {
    const parsed = water_uci.uciToMove(board, uci);

    var legal_moves = movegen.Movelist{};
    movegen.legalmoves(board, &legal_moves, .{});

    var found = false;
    for (legal_moves.items()) |m| {
        if (m.move == parsed.move) {
            found = true;
            break;
        }
    }

    if (!found) {
        std.log.err("Illegal move: {s}", .{uci});
        return error.IllegalMove;
    }

    const irreversible = search.isIrreversible(board, parsed);
    board.makeMove(parsed, .{});
    search.pushToHistory(board.key, irreversible);
}
