const std = @import("std");
const uci = @import("uci.zig");

pub fn main() !void {
    var stdin_buffer: [4096]u8 = undefined;
    var stdout_buffer: [4096]u8 = undefined;

    var stdin_reader = std.fs.File.stdin().reader(&stdin_buffer);
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);

    try uci.run(
        &stdin_reader.interface,
        &stdout_writer.interface,
    );
}
