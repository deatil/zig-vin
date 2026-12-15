const std = @import("std");
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

pub const Diagnostic = struct {
    /// 1-based line in the template source; 0 when unknown.
    line: usize = 0,
    buf: [512]u8 = undefined,
    len: usize = 0,

    pub fn set(self: *Diagnostic, line: usize, comptime fmt: []const u8, args: anytype) void {
        self.line = line;
        const s = std.fmt.bufPrint(&self.buf, fmt, args) catch blk: {
            break :blk self.buf[0..self.buf.len];
        };
        self.len = s.len;
    }

    pub fn message(self: *const Diagnostic) []const u8 {
        const len: usize = if (self.len < 512) self.len else 511;
        return self.buf[0..len];
    }

    pub fn format(self: *const Diagnostic, writer: *Writer) Writer.Error!void {
        try writer.print("line {d}: {s}", .{ self.line, self.message() });
    }

    pub fn getMessage(self: *const Diagnostic, arena: Allocator) Allocator.Error![]const u8 {
        return try arena.print("{s}", .{self.message()});
    }

    pub fn getAllMessage(self: *const Diagnostic, arena: Allocator) Allocator.Error![]const u8 {
        return try arena.print("{f}", .{self});
    }
};
