const std = @import("std");
const zmd = @import("zmd");
const vin = @import("zig-vin");

// get zmd pkg:
// zig fetch --save=zmd git+https://github.com/jetzig-framework/zmd#main
//
// try env.addTag("md", tagMd);
// 
// example:
// {% md %}
// # Title
//
// This is **bold** text.
// {% endmd %}
const MdContext = struct {
    body: []const vin.Node,
    source: ?*const vin.Expr,
    line: usize,

    pub fn renderFn(ctx: *anyopaque, render_ctx: *anyopaque) vin.AstError![]const vin.Node {
        const self: *MdContext = @ptrCast(@alignCast(ctx));
        const renderer: *vin.Renderer = @ptrCast(@alignCast(render_ctx));

        const markdown = if (self.source) |source_expr| blk: {
            const value = renderer.eval(source_expr, self.line) catch
                return error.TemplateSyntaxError;

            if (value != .string)
                return error.TemplateSyntaxError;

            break :blk value.string.bytes;
        } else blk: {
            var buffer: std.Io.Writer.Allocating = .init(renderer.arena);
            var capture: vin.renders.Counting = .{
                .inner = &buffer.writer,
                .limit = renderer.out.limit,
            };

            const previous_out = renderer.out;
            renderer.out = &capture;

            renderer.renderNodes(self.body) catch {
                renderer.out = previous_out;
                return error.TemplateSyntaxError;
            };

            renderer.out = previous_out;
            break :blk buffer.written();
        };

        const html = zmd.parseAlloc(renderer.arena, markdown, .{}) catch
            return error.TemplateSyntaxError;

        renderer.emit(.{
            .string = .{
                .bytes = html,
                .safe = true,
            },
        }, self.line) catch return error.TemplateSyntaxError;

        return &.{};
    }
};

pub fn tagMd(
    parser: *vin.Parser,
    rest: []const vin.Token,
    line: usize,
    out: *std.ArrayList(vin.Node),
) vin.CompileError!void {
    var ts: vin.Stream = .{ .toks = rest, .p = parser };

    // {% md article.content %}
    const source: ?*const vin.Expr = if (ts.peek() != null)
        try ts.parseExpression(line, true)
    else
        null;

    try ts.expectEnd(line);

    const body: []const vin.Node = if (source == null) blk: {
        const parsed_body = try parser.parseBody(&.{"endmd"});
        if (parsed_body.end_toks.len != 0)
            return parser.failAt(parsed_body.end_line, "unexpected tokens after `endmd`");
        break :blk parsed_body.nodes;
    } else &.{};

    const ctx = try parser.arena.create(MdContext);
    ctx.* = .{
        .body = body,
        .source = source,
        .line = line,
    };

    const def = try parser.arena.create(vin.ast.Generic);
    def.* = .{
        .ctx = ctx,
        .render = MdContext.renderFn,
        .name = "md",
        .line = line,
    };

    try out.append(parser.arena, .{ .generic = def.* });
}
