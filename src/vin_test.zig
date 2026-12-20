const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const vin = @import("vin.zig");
const value = vin.value;

test "DirLoader use dir" {
    const io = testing.io;
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    const dl: vin.DirLoader = .{
        .io = io,
        .root = try std.Io.Dir.cwd().openDir(io, "src/testdata/views", .{}),
        .options = .{
            .suffix = ".htm",
        },
    };

    var env = try vin.Environment.initWithLoader(a, .{}, dl.loader());
    defer env.deinit();

    {
        const out = try env.render("show", .none);
        defer a.free(out);
        try testing.expectEqualStrings("[42]", out);
    }

    {
        const out = try env.render("sub/show1", .none);
        defer a.free(out);
        try testing.expectEqualStrings("[4222]", out);
    }

    {
        const ctx = try vin.valueFrom(a, .{
            .name = "test name",
        });
        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }
}

test "MapLoader render" {
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{
        .{ .name = "base", .source = @embedFile("testdata/views/base.htm") },
        .{ .name = "show", .source = @embedFile("testdata/views/show.htm") },
        .{ .name = "sub/show1", .source = @embedFile("testdata/views/sub/show1.htm") },
        .{ .name = "sub/show2", .source = @embedFile("testdata/views/sub/show2.htm") },
    } };

    var env = try vin.Environment.initWithLoader(a, .{}, map.loader());
    defer env.deinit();

    {
        const out = try env.render("show", .none);
        defer a.free(out);
        try testing.expectEqualStrings("[42]", out);
    }

    {
        const out = try env.render("sub/show1", .none);
        defer a.free(out);
        try testing.expectEqualStrings("[4222]", out);
    }

    {
        const ctx = try vin.valueFrom(a, .{
            .name = "test name",
        });
        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }
}

test "DirLoader with json" {
    const io = testing.io;
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    const dl: vin.DirLoader = .{
        .io = io,
        .root = try std.Io.Dir.cwd().openDir(io, "src/testdata/views", .{}),
        .options = .{
            .suffix = ".htm",
        },
    };

    var env = try vin.Environment.initWithLoader(a, .{}, dl.loader());
    defer env.deinit();

    {
        const text =
            \\{"name": "test name"}
        ;
        const parsed = try std.json.parseFromSlice(std.json.Value, a, text, .{});
        const ctx = try vin.valueFromJson(a, parsed.value);

        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }

    {
        var map: vin.value.Namespace = .{};
        try map.set(a, "name", vin.Value.fromString("test name"));
        const ctx: vin.Value = .fromNamespace(&map);

        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }

    {
        var map: vin.Namespace = try .create(a);
        try map.set(a, "name", .fromString("test name"));
        const ctx: vin.Value = .fromNamespace(&map);

        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }

    {
        const ctx = try vin.valueFrom(a, .{ .name = "test name", .vlans = [_]u16{ 10, 20 } });

        const out = try env.render("sub/show3", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name10,20,]", out);
    }

    {
        const map: vin.Map = try .create(a, &.{
            try .create(a, "name", .fromString("test name")),
        });
        const ctx: vin.Value = .fromMap(map);

        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }
}

test "DirLoader with json 2" {
    const io = testing.io;
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    var env = try vin.Environment.init(a, .{});
    defer env.deinit();

    const dl: vin.DirLoader = .{
        .io = io,
        .root = try std.Io.Dir.cwd().openDir(io, "src/testdata/views", .{}),
        .options = .{
            .suffix = ".htm",
        },
    };

    env.withLoader(dl.loader());

    {
        const text =
            \\{"name": "test name"}
        ;
        const parsed = try std.json.parseFromSlice(std.json.Value, a, text, .{});
        const ctx = try vin.valueFromJson(a, parsed.value);

        const out = try env.render("sub/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }
}

test "DirLoader create" {
    const io = testing.io;
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    const dl: *vin.DirLoader = try .create(
        a,
        io,
        try std.Io.Dir.cwd().openDir(io, "src/testdata/views", .{}),
        .{
            .suffix = ".htm",
        },
    );

    var env = try vin.Environment.initWithLoader(a, .{}, dl.loader());
    defer env.deinit();

    {
        const ctx = try vin.valueFrom(a, .{ .name = "test name", .vlans = [_]u16{ 10, 20 } });

        const out = try env.render("sub/show3", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name10,20,]", out);
    }
}

test "MapLoader render 2" {
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    var map: *vin.MapLoader = try .create(a, &.{
        .{ .name = "base1", .source = @embedFile("testdata/views/base1.htm") },
        .{ .name = "sub/show5", .source = @embedFile("testdata/views/sub/show5.htm") },
    });

    var env = try vin.Environment.initWithLoader(a, .{}, map.loader());
    defer env.deinit();

    {
        const ctx = try vin.valueFrom(a, .{
            .name = "test name",
        });
        const out = try env.render("sub/show5", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }
}

test "DirLoader create with Value create" {
    const io = testing.io;
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const dl: *vin.DirLoader = try .create(
        a,
        io,
        try std.Io.Dir.cwd().openDir(io, "src/testdata/views", .{}),
        .{
            .suffix = ".htm",
        },
    );

    var env = try vin.Environment.initWithLoader(a, .{}, dl.loader());
    defer env.deinit();

    {
        const ctx = try vin.valueFrom(a, .{
            .name = try vin.Value.create(a, .fromString("test name")),
            .vlans = [_]u16{ 10, 20 },
        });

        const out = try env.render("sub/show3", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name10,20,]", out);
    }
}

fn greet_fn(ctx: *vin.Ctx, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.get(0, "name") orelse return error.BadArgument;
    const s = ctx.toStr(name_val) catch return error.BadArgument;
    const out = try ctx.arena.dupe(u8, s);
    return .{ .string = .{ .bytes = out, .safe = false } };
}

fn greet2_fn(ctx: *vin.Ctx, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.get(0, "name") orelse return error.BadArgument;
    const tul_val = args.get(1, "tul") orelse return error.BadArgument;

    const s = ctx.toStr(name_val) catch return error.BadArgument;
    const t = ctx.toStr(tul_val) catch return error.BadArgument;

    const out = try ctx.arena.print("fn2: {s},{s}", .{ s, t });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

fn greet3_fn(ctx: *vin.Ctx, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.byName("name") orelse return error.BadArgument;
    const tul_val = args.byName("tul") orelse return error.BadArgument;

    const s = ctx.toStr(name_val) catch return error.BadArgument;
    const t = ctx.toStr(tul_val) catch return error.BadArgument;

    const out = try ctx.arena.print("fn2: {s},{s}", .{ s, t });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

test "Env addGlobal" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("greet", greet_fn);
    try env.addGlobal("greet2", greet2_fn);

    var tpl = try env.parse("\\{{ greet('Alice') }}={{ greet2('Blue', 33) }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("\\Alice=fn2: Blue,33", out);
}

test "Env addGlobal 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("greet3", greet3_fn);

    var tpl = try env.parse("<{{ greet3(tul=23678, name='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<fn2: Text,23678", out);
}

test "Env addGlobal fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("greet3", greet3_fn);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<{{ greet31(tul=23678, name='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.NotCallable, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: 'greet31' is not callable", msg);
}

test "Env addGlobal fail 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("greet3", greet3_fn);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<{{ greet3(tulu=23678, name='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.BadArgument, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: 'greet3' call fail", msg);
}

fn greet_io_fn(ctx: *vin.Ctx, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.byName("name") orelse return error.BadArgument;
    const tul_val = args.byName("tul") orelse return error.BadArgument;

    const s = ctx.toStr(name_val) catch return error.BadArgument;
    const t = ctx.toStr(tul_val) catch return error.BadArgument;

    const io = ctx.io;
    const ts = std.Io.Timestamp.now(io, .real).toSeconds();
    const ts2 = @divTrunc(ts, 100000000);

    const out = try ctx.arena.print("fn2: {s},{s},{d}", .{ s, t, ts2 });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

test "Env addGlobal with io" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    env.withIo(testing.io);

    try env.addGlobal("greet_io", greet_io_fn);

    var tpl = try env.parse("<{{ greet_io(tul=23678, name='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<fn2: Text,23678,17", out);
}

fn addString_fn(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.byName("name") orelse return error.BadArgument;
    const n = ctx.toStr(name_val) catch return error.BadArgument;

    const in = ctx.toStr(input) catch return error.BadArgument;

    const out = try ctx.arena.print("addstr: {s},{s}", .{ n, in });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

test "Env addMethod" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addMethod("addString", addString_fn);

    var tpl = try env.parse("<>{{ str.addString(name='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>addstr: Text,user", out);
}

test "Env addMethod fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addMethod("addString", addString_fn);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<>{{ str.addString(nameh='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = tpl.render(ctx);

    try testing.expectError(error.BadArgument, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: 'addString' method call fail", msg);
}

fn addString_fn2(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.byName("name") orelse return error.BadArgument;
    const n = ctx.toStr(name_val) catch return error.BadArgument;

    const in = ctx.toStr(input) catch return error.BadArgument;

    if (!std.mem.eql(u8, in, "cycle")) {
        ctx.diag.set(0, "input error: {s}", .{in});
        return error.InvalidTemplateSyntax;
    }

    const out = try ctx.arena.print("addstr: {s},{s}", .{ n, in });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

test "Env addMethod fail 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addMethod("addString", addString_fn2);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<>{{ str.addString(name='Text') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = tpl.render(ctx);

    try testing.expectError(error.InvalidTemplateSyntax, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: 'addString' method call fail: input error: user", msg);
}

fn cy_set_fn(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.byName("name") orelse return error.BadArgument;

    if (input != .namespace) return error.TypeMismatch;

    const ns = input.namespace;
    try ns.set(ctx.arena, "foo", name_val);
    return .empty_string;
}

test "Env addMethod set" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addMethod("cy_set", cy_set_fn);

    var tpl = try env.parse("{{ data.cy_set(name='Text') }}<>{{data}}");
    defer tpl.deinit();

    var map: vin.value.Namespace = .{};
    try map.set(alloc, "foo", .fromString("val"));

    const data: vin.Value = .fromNamespace(&map);

    const ctx = try vin.valueFrom(alloc, .{
        .data = data,
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>{'foo': 'Text'}", out);
}

test "DynMapLoader render" {
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    var map: *vin.DynMapLoader = try .create(a);
    try map.add("base2", @embedFile("testdata/views/base2.htm"));
    try map.add("sub/show6", @embedFile("testdata/views/sub/show6.htm"));

    var env = try vin.Environment.initWithLoader(a, .{}, map.loader());
    defer env.deinit();

    {
        const ctx = try vin.valueFrom(a, .{
            .name = "test name",
        });
        const out = try env.render("sub/show6", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("[4222==test name]", out);
    }
}

const TestH = struct {
    line: usize,
    name: []const u8,
    data: []const vin.Node,

    pub fn test_fn(ctx: *const anyopaque, render_ctx: *vin.Ctx, writer: *vin.TemplateWriter) vin.Error!void {
        const self: *const TestH = @ptrCast(@alignCast(ctx));
        var r: *vin.Renderer = @ptrCast(@alignCast(render_ctx.user));

        writer.writeAll(self.name) catch return error.TemplateSyntaxError;
        r.renderNodes(self.data) catch return error.TemplateSyntaxError;
    }
};

fn tag_addstrings_fn(parser: *vin.Parser, kw: vin.Token, rest: []const vin.Token) vin.Error!vin.Node {
    const line = kw.line;
    var ts: vin.Stream = .{ .toks = rest, .p = parser };
    const name = try ts.expect(.name, line, "expected a addstrings name");
    const body = try parser.parseBody(&.{"endaddstrings"});

    const ctx = try parser.arena.create(TestH);
    ctx.* = .{
        .line = line,
        .name = name.text,
        .data = body.nodes,
    };

    const def = try parser.arena.create(vin.ast.Generic);
    def.* = .{
        .ctx = ctx,
        .render = TestH.test_fn,
        .name = "addstrings",
        .line = line,
    };

    return .{ .generic = def.* };
}

test "Env addTag" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings_fn);

    var tpl = try env.parse("<>{% addstrings title %}123{% endaddstrings %}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>title123", out);
}

test "Env addTag fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings_fn);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    const tpl = env.parse("<>{% addstrings title %}123{% endaddstring %}");

    try testing.expectError(error.TemplateSyntaxError, tpl);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: compile invalid tag `addstrings`: unknown tag `endaddstring`", msg);
}

test "Env unknown tag fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings_fn);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    const tpl = env.parse("<>{% addstring title %}123{% endaddstring %}");

    try testing.expectError(error.TemplateSyntaxError, tpl);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: unknown tag `addstring`", msg);
}

test "Env unknown tag fail 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings_fn);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    const tpl = env.parse("<>{% addstring title %}123{% endaddstring %}");

    try testing.expectError(error.TemplateSyntaxError, tpl);

    const msg = try env.getError();
    try testing.expectEqualStrings("line 1: unknown tag `addstring`", msg);
}

const TestH2 = struct {
    line: usize,
    name: []const u8,
    data: []const vin.Node,

    pub fn test_fn(ctx: *const anyopaque, _: *vin.Ctx, _: *vin.TemplateWriter) vin.Error!void {
        _ = ctx;

        return error.TemplateSyntaxError;
    }
};

fn tag_addstrings_fn2(parser: *vin.Parser, kw: vin.Token, rest: []const vin.Token) vin.Error!vin.Node {
    const line = kw.line;
    var ts: vin.Stream = .{ .toks = rest, .p = parser };
    const name = try ts.expect(.name, line, "expected a addstrings name");
    const body = try parser.parseBody(&.{"endaddstrings"});

    var h = TestH2{
        .line = line,
        .name = name.text,
        .data = body.nodes,
    };

    const def = try parser.arena.create(vin.ast.Generic);
    def.* = .{
        .ctx = &h,
        .render = TestH2.test_fn,
        .name = "addstrings",
        .line = line,
    };

    return .{ .generic = def.* };
}

test "Env addTag fail 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings_fn2);

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<>{% addstrings title %}123{% endaddstrings %}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = tpl.render(ctx);

    try testing.expectError(error.TemplateSyntaxError, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: render invalid tag `addstrings`", msg);
}

test "Env addTag fail 3" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings_fn2);

    var tpl = try env.parse("<>{% addstrings title %}123{% endaddstrings %}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = tpl.render(ctx);

    try testing.expectError(error.TemplateSyntaxError, out);

    const msg = try tpl.getError();
    try testing.expectEqualStrings("line 1: render invalid tag `addstrings`", msg);
}

test "Value is and to" {
    const alloc = testing.allocator;

    {
        const v = vin.Value.fromBool(true);
        try testing.expectEqual(true, v.isBool());
        try testing.expectEqual(false, v.isNumber());
        try testing.expectEqual(true, v.toBool().?);
    }
    {
        const v = vin.Value.fromInt(6);
        try testing.expectEqual(true, v.isInt());
        try testing.expectEqual(true, v.isNumber());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(false, v.isBool());
        try testing.expectEqual(6, v.toInt().?);
    }
    {
        const v = vin.Value.fromFloat(7.6);
        try testing.expectEqual(true, v.isFloat());
        try testing.expectEqual(true, v.isNumber());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(0, v.len());
        try testing.expectEqual(7.6, v.toFloat().?);
    }
    {
        const v = vin.Value.fromString("test-data");
        try testing.expectEqual(true, v.isString());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual("test-data", v.toString().?.bytes);
    }
    {
        const v = vin.Value.fromString("test-data");
        try testing.expectEqual(true, v.isString());
        try testing.expectEqual(9, v.len());
        try testing.expectEqual("test-data", v.toStrings().?);
    }
    {
        const v = vin.Value.fromMarkup("test-data2");
        try testing.expectEqual(true, v.isString());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual("test-data2", v.toString().?.bytes);
    }
    {
        const list: []const vin.Value = &.{
            .fromInt(8),
            .fromString("test"),
        };
        const v = vin.Value.fromList(list);
        try testing.expectEqual(true, v.isArray());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(2, v.len());
        try testing.expectEqual(list, v.toArray().?);
    }
    {
        const list: []const vin.Value = &.{
            .fromInt(8),
            .fromString("test"),
        };
        const v = vin.Value.fromTuple(list);
        try testing.expectEqual(true, v.isArray());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(list, v.toArray().?);
    }
    {
        const m: vin.Map = .empty;
        const v = vin.Value.fromMap(m);
        try testing.expectEqual(true, v.isMap());
        try testing.expectEqual(false, v.isTrue());
        try testing.expectEqual(0, v.len());
        try testing.expectEqual(m.pairs, v.toMap(alloc).?);
    }
    {
        var m: vin.Namespace = .empty;
        const v = vin.Value.fromNamespace(&m);
        try testing.expectEqual(true, v.isMap());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(0, v.len());
        try testing.expectEqual(m.pairs.toOwnedSlice(alloc) catch &.{}, v.toMap(alloc).?);
    }
    {
        var m: vin.value.Loop = .{
            .items = &.{
                .fromInt(8),
                .fromString("test"),
            },
        };
        const v = vin.Value.fromLoop(&m);
        try testing.expectEqual(true, v.isLoop());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(m.items, v.toLoop().?.items);
    }
    {
        const m: vin.value.MacroRef = .{
            .name = "test",
            .impl = &.{
                vin.Value.fromInt(8),
            },
        };
        const v: vin.Value = .fromMacro(m);
        try testing.expectEqual(true, v.isMacro());
        try testing.expectEqual(true, v.isTrue());
        try testing.expectEqual(m, v.toMacro().?);
    }
    {
        const v: vin.Value = .{ .undef = .{ .name = "test" } };
        try testing.expectEqual(true, v.isUndefined());
        try testing.expectEqual(true, v.isNil());
        try testing.expectEqual(false, v.isTrue());
    }
    {
        const v: vin.Value = .none;
        try testing.expectEqual(true, v.isNone());
        try testing.expectEqual(true, v.isNil());
        try testing.expectEqual(false, v.isTrue());
        try testing.expectEqual(0, v.len());
    }
}

const TestBA = struct {
    name: []const u8,

    pub fn test_fn(ctx: *anyopaque, fctx: *vin.Ctx, method: []const u8, args: vin.Args) vin.ValueError!vin.Value {
        _ = fctx;

        var self: *TestBA = @ptrCast(@alignCast(ctx));

        if (std.mem.eql(u8, method, "update")) {
            self.name = "test-name1";
            return .fromString(self.name);
        }
        if (std.mem.eql(u8, method, "vget")) {
            return .fromString(self.name);
        }
        if (std.mem.eql(u8, method, "reset")) {
            self.name = "test-data";
        }
        if (std.mem.eql(u8, method, "put")) {
            const name_val = args.get(0, "name") orelse return error.BadArgument;
            const n = name_val.toStrings() orelse "";
            return .fromString(n);
        }
        if (std.mem.eql(u8, method, "errors")) {
            return error.InvalidMethod;
        }

        return .empty_string;
    }
};

test "value callable" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse("<>{{ data.vget() }},{{ data.update() }},{{ data.vget() }},{{ data.reset() }}{{ data.vget() }},{{ data.put('pikef') }}");
    defer tpl.deinit();

    var ba: TestBA = .{
        .name = "test-data",
    };
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .callMethod = TestBA.test_fn,
    });

    try testing.expectEqual(true, val.isCallable());

    const ctx = try vin.valueFrom(alloc, .{
        .data = val,
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>test-data,test-name1,test-name1,test-data,pikef", out);
}

test "value callable error" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<>{{ data.errors() }}");
    defer tpl.deinit();

    var ba: TestBA = .{
        .name = "test-data",
    };
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .callMethod = TestBA.test_fn,
    });

    try testing.expectEqual(true, val.isCallable());

    const ctx = try vin.valueFrom(alloc, .{
        .data = val,
    });
    const out = tpl.render(ctx);

    try testing.expectError(error.InvalidMethod, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: 'errors' method invalid call", msg);
}

test "MultiLoader" {
    const io = testing.io;
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    var map: *vin.DynMapLoader = try .create(a);
    try map.add("sub/show1", @embedFile("testdata/views/sub2/show1.htm"));

    const dl: *vin.DirLoader = try .create(
        a,
        io,
        try std.Io.Dir.cwd().openDir(io, "src/testdata/views", .{}),
        .{
            .suffix = ".htm",
        },
    );

    var ml: *vin.MultiLoader = try .create(a);
    try ml.add(map.loader());
    try ml.add(dl.loader());

    var env = try vin.Environment.initWithLoader(a, .{}, ml.loader());
    defer env.deinit();

    const ctx = try vin.valueFrom(alloc, .{});

    {
        const out = try env.render("sub2/show1", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("show1", out);
    }
    {
        const out = try env.render("sub2/show2", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("show2", out);
    }
    {
        const out = try env.render("sub2/show3", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("show3", out);
    }
    {
        const out = env.render("sub2/show5", ctx);
        try testing.expectError(error.LoaderFailed, out);
    }
}

test "for loop with continue and break" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse("{% for i in [1, 2, 3, 4, 5] %}{% if i == 2 %}{% continue %}{% endif %}{% if i == 4 %}{% break %}{% endif %}{{ i }}{% endfor %}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("13", out);
}

test "for loop with continue and break fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    {
        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        var tpl = try env.parse("{% continue %}{% for i in [1, 2, 3, 4, 5] %}{% if i == 2 %}{% continue %}{% endif %}{% if i == 4 %}{% break %}{% endif %}{{ i }}{% endfor %}");
        defer tpl.deinit();

        const ctx = try vin.valueFrom(alloc, .{});
        const out = tpl.render(ctx);

        try testing.expectError(error.TemplateSyntaxError, out);

        const msg = try alloc.print("{f}", .{diag});
        try testing.expectEqualStrings("line 1: continue outside of a loop", msg);
    }

    {
        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        var tpl = try env.parse("{% break %}{% for i in [1, 2, 3, 4, 5] %}{% if i == 2 %}{% continue %}{% endif %}{% if i == 4 %}{% break %}{% endif %}{{ i }}{% endfor %}");
        defer tpl.deinit();

        const ctx = try vin.valueFrom(alloc, .{});
        const out = tpl.render(ctx);

        try testing.expectError(error.TemplateSyntaxError, out);

        const msg = try alloc.print("{f}", .{diag});
        try testing.expectEqualStrings("line 1: break outside of a loop", msg);
    }
}

fn fLength_test_fn(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.Error!vin.Value {
    _ = ctx;
    _ = args;
    return .{ .integer = @intCast(try value.length(input)) };
}

fn tOdd_test_fn(ctx: *vin.Ctx, input: vin.Value, args: vin.Args) vin.Error!bool {
    _ = ctx;
    _ = args;
    if (input != .integer) return error.TypeMismatch;
    return @mod(input.integer, 2) != 0;
}

test "env bans" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    {
        try testing.expectEqual(false, env.filters.contains("test_filter"));
        try env.addFilter("test_filter", fLength_test_fn);
        try testing.expectEqual(true, env.filters.contains("test_filter"));
        try testing.expectEqual(true, env.banFilter("test_filter"));
        try testing.expectEqual(false, env.filters.contains("test_filter"));
    }

    {
        try testing.expectEqual(false, env.tests.contains("test_tests"));
        try env.addTest("test_tests", tOdd_test_fn);
        try testing.expectEqual(true, env.tests.contains("test_tests"));
        try testing.expectEqual(true, env.banTest("test_tests"));
        try testing.expectEqual(false, env.tests.contains("test_tests"));
    }

    {
        try testing.expectEqual(false, env.globals.contains("test_global"));
        try env.addGlobal("test_global", greet3_fn);
        try testing.expectEqual(true, env.globals.contains("test_global"));
        try testing.expectEqual(true, env.banGlobal("test_global"));
        try testing.expectEqual(false, env.globals.contains("test_global"));
    }

    {
        try testing.expectEqual(false, env.methods.contains("test_methods"));
        try env.addMethod("test_methods", cy_set_fn);
        try testing.expectEqual(true, env.methods.contains("test_methods"));
        try testing.expectEqual(true, env.banMethod("test_methods"));
        try testing.expectEqual(false, env.methods.contains("test_methods"));
    }

    {
        try testing.expectEqual(false, env.tags.contains("test_tags"));
        try env.addTag("test_tags", tag_addstrings_fn);
        try testing.expectEqual(true, env.tags.contains("test_tags"));
        try testing.expectEqual(true, env.banTag("test_tags"));
        try testing.expectEqual(false, env.tags.contains("test_tags"));
    }

    {
        try testing.expectEqual(false, env.global_values.contains("test_values"));
        try env.addGlobalValue("test_values", .fromString("uuuu"));
        try testing.expectEqual(true, env.global_values.contains("test_values"));
        try testing.expectEqual(true, env.banGlobalValue("test_values"));
        try testing.expectEqual(false, env.global_values.contains("test_values"));
    }
}

const TestCaller = struct {
    pub fn test_fn(ctx: *anyopaque, fctx: *vin.Ctx, args: vin.Args) vin.ValueError!vin.Value {
        _ = ctx;
        _ = fctx;

        const name_val = args.get(0, "name") orelse return error.BadArgument;
        const n = name_val.toStrings() orelse "";
        return .fromString(n);
    }
};

test "value caller" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse("<>{{ data('test-data') }}");
    defer tpl.deinit();

    var ba: TestCaller = .{};
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .call = TestCaller.test_fn,
    });

    try testing.expectEqual(true, val.isCallable());

    const ctx = try vin.valueFrom(alloc, .{
        .data = val,
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>test-data", out);
}

fn test_caller_fn(ctx: *vin.Ctx, args: vin.Args) vin.ValueError!vin.Value {
    _ = ctx;

    const name_val = args.get(0, "name") orelse return error.BadArgument;
    const n = name_val.toStrings() orelse "";
    return .fromString(n);
}

test "value caller 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addFunction("data", test_caller_fn);

    var tpl = try env.parse("<>{{ data('test-data') }}|{{ data2('test-nnn') }}");
    defer tpl.deinit();

    const val: vin.Value = .fromCaller(.{
        .call = test_caller_fn,
    });

    try testing.expectEqual(true, val.isCaller());

    const ctx = try vin.valueFrom(alloc, .{
        .data2 = val,
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>test-data|test-nnn", out);
}

test "value caller fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("<>{{ data() }}");
    defer tpl.deinit();

    var ba: TestCaller = .{};
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .call = TestCaller.test_fn,
    });

    try testing.expectEqual(true, val.isCallable());

    const ctx = try vin.valueFrom(alloc, .{
        .data = val,
    });
    const out = tpl.render(ctx);

    try testing.expectError(error.BadArgument, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: 'data' function call fail", msg);
}

const TestBA2 = struct {
    name: []const u8,

    pub fn setAttr(ctx: *anyopaque, fctx: *vin.Ctx, name: []const u8, val: vin.Value) vin.ValueError!void {
        _ = fctx;

        var self: *TestBA2 = @ptrCast(@alignCast(ctx));

        if (std.mem.eql(u8, name, "abc")) {
            const v = val.toStrings() orelse "";
            self.name = v;
            return;
        }

        return error.BadArgument;
    }

    pub fn getAttr(ctx: *anyopaque, fctx: *vin.Ctx, name: []const u8) vin.ValueError!vin.Value {
        _ = fctx;

        const self: *TestBA2 = @ptrCast(@alignCast(ctx));

        if (std.mem.eql(u8, name, "abc")) {
            return .fromString(self.name);
        }

        return error.BadArgument;
    }
};

test "value callable getAttr" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse("<>{{ data.abc }},{% set data.abc = 'ddddddd' %}{{ data.abc }}");
    defer tpl.deinit();

    var ba: TestBA2 = .{
        .name = "test-data",
    };
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .setAttr = TestBA2.setAttr,
        .getAttr = TestBA2.getAttr,
    });

    try testing.expectEqual(true, val.isCallable());

    const ctx = try vin.valueFrom(alloc, .{
        .data = val,
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>test-data,ddddddd", out);
}

const TestBA3 = struct {
    name: []const u8,
    name2: []const u8,
    iv: i64,
    fv: f64,

    pub fn setItem(ctx: *anyopaque, fctx: *vin.Ctx, idx: vin.Value, val: vin.Value) vin.ValueError!void {
        _ = fctx;

        var self: *TestBA3 = @ptrCast(@alignCast(ctx));

        const name: vin.Value = .fromString("abb");
        if (vin.value.valueEql(name, idx)) {
            const v = val.toStrings() orelse "";
            self.name = v;
            return;
        }

        const index: vin.Value = .fromInt(1);
        if (vin.value.valueEql(index, idx)) {
            const v = val.toInt() orelse 0;
            self.iv = v;
            return;
        }

        const q2: vin.Value = .fromString("qqq");
        if (vin.value.valueEql(q2, idx)) {
            const v = val.toStrings() orelse "";
            self.name2 = v;
            return;
        }

        const index2: vin.Value = .fromFloat(3.2);
        if (vin.value.valueEql(index2, idx)) {
            const v = val.toFloat() orelse 0.0;
            self.fv = v;
            return;
        }

        return error.BadArgument;
    }

    pub fn getItem(ctx: *anyopaque, fctx: *vin.Ctx, idx: vin.Value) vin.ValueError!vin.Value {
        _ = fctx;

        const self: *TestBA3 = @ptrCast(@alignCast(ctx));

        const name: vin.Value = .fromString("abb");
        if (vin.value.valueEql(name, idx)) {
            return .fromString(self.name);
        }

        const index: vin.Value = .fromInt(1);
        if (vin.value.valueEql(index, idx)) {
            return .fromInt(self.iv);
        }

        const q2: vin.Value = .fromString("qqq");
        if (vin.value.valueEql(q2, idx)) {
            return .fromString(self.name2);
        }

        const index2: vin.Value = .fromFloat(3.2);
        if (vin.value.valueEql(index2, idx)) {
            return .fromFloat(self.fv);
        }

        return error.BadArgument;
    }
};

test "value callable getItem" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    const src = "<>{{ data['abb'] }},{% set data['abb'] = 'ddddddd6' %}{{ data['abb'] }}" ++
        "|{{ data[qqq] }},{% set data[qqq] = 'ddddddd7' %}{{ data[qqq] }}" ++
        "|{{ data[1] }},{% set data[1] = 7 %}{{ data[1] }}" ++
        "|{{ data[3.2] }},{% set data[3.2] = 9.5 %}{{ data[3.2] }}";

    var tpl = try env.parse(src);
    defer tpl.deinit();

    var ba: TestBA3 = .{
        .name = "test-data",
        .name2 = "test-data2",
        .iv = 12,
        .fv = 3.5,
    };
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .setItem = TestBA3.setItem,
        .getItem = TestBA3.getItem,
    });

    try testing.expectEqual(true, val.isCallable());

    const ctx = try vin.valueFrom(alloc, .{
        .data = val,
    });
    const out = try tpl.render(ctx);

    const expect = "<>test-data,ddddddd6" ++
        "|test-data2,ddddddd7" ++
        "|12,7" ++
        "|3.5,9.5";
    try testing.expectEqualStrings(expect, out);
}

const TestBA5 = struct {
    arena: Allocator,

    pub fn toString(ctx: *anyopaque) vin.ValueError![]const u8 {
        const self: *TestBA5 = @ptrCast(@alignCast(ctx));

        const v = vin.valueFrom(self.arena, .{
            .a = "aaa",
            .b = "bbb",
        }) catch return error.BadArgument;
        const str = value.strAlloc(self.arena, v) catch return error.BadArgument;

        return str;
    }
};

test "value callable toString" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var ba: TestBA5 = .{
        .arena = alloc,
    };

    {
        const val: vin.Value = .fromCallable(.{
            .ctx = &ba,
            .toString = TestBA5.toString,
        });

        try testing.expectEqual(true, val.isCallable());

        const out = try value.strAlloc(alloc, val);

        const expect = "{'a': 'aaa', 'b': 'bbb'}";
        try testing.expectEqualStrings(expect, out);
    }

    {
        const val: vin.Value = .fromCallable(.{
            .ctx = &ba,
        });

        try testing.expectEqual(true, val.isCallable());

        const out = try value.strAlloc(alloc, val);

        const expect = "<callable>";
        try testing.expectEqualStrings(expect, out);
    }
}

test "env range fail" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("{% for i in range() %}{{ i }}{% endfor %}|{% for i in range(2, 8, 3) %}{{ i }}{% endfor %}|{% for i in range(3, 0, -1) %}{{ i }}{% endfor %}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.BadArgument, out);

    const msg = try alloc.print("{f}", .{diag});
    try testing.expectEqualStrings("line 1: range() args invalid length", msg);
}

test "env addGlobalValue" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var ba: TestCaller = .{};
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .call = TestCaller.test_fn,
    });

    try env.addGlobalValue("tests", .fromString("test-vv"));
    try env.addGlobalValue("call_val", val);

    var tpl = try env.parse("<>{{ tests }}|{{ data }}|{{ call_val('opikl') }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .data = "yyy",
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>test-vv|yyy|opikl", out);
}

test "render with data" {
    const alloc = testing.allocator;

    var arena: std.heap.ArenaAllocator = .init(alloc);
    defer arena.deinit();

    const a = arena.allocator();

    var map: *vin.MapLoader = try .create(a, &.{
        .{ .name = "base3", .source = @embedFile("testdata/views/base3.htm") },
        .{ .name = "renders/tpl", .source = @embedFile("testdata/views/renders/tpl.htm") },
        .{ .name = "renders/tpl2", .source = @embedFile("testdata/views/renders/tpl2.htm") },
        .{ .name = "renders/tpl3", .source = @embedFile("testdata/views/renders/tpl3.htm") },
        .{ .name = "renders/tpl31", .source = @embedFile("testdata/views/renders/tpl31.htm") },
        .{ .name = "renders/base1", .source = @embedFile("testdata/views/renders/base1.htm") },
        .{ .name = "renders/base2", .source = @embedFile("testdata/views/renders/base2.htm") },
        .{ .name = "renders/tpl5", .source = @embedFile("testdata/views/renders/tpl5.htm") },
        .{ .name = "renders/tpl6", .source = @embedFile("testdata/views/renders/tpl6.htm") },
    });

    var env = try vin.Environment.initWithLoader(a, .{}, map.loader());
    defer env.deinit();

    {
        const ctx = try vin.valueFrom(a, .{
            .name = "test-name",
        });
        const out = try env.render("renders/tpl", ctx);
        defer a.free(out);
        try testing.expectEqualStrings("tpl, test-name=base, Admin|name: test-name=base2, name: test-name", out);
    }
    {
        const ctx = try vin.valueFrom(a, .{
            .name = "test-name",
        });

        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const out = env.render("renders/tpl3", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try a.print("{f}", .{diag});
        try testing.expectEqualStrings("line 1: in template 'base3': 'name1' is undefined", msg);
    }
    {
        const ctx = try vin.valueFrom(a, .{
            .name1 = "test-name",
        });

        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const out = env.render("renders/tpl31", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try a.print("{f}", .{diag});
        try testing.expectEqualStrings("line 1: in template 'renders/tpl2': 'name' is undefined", msg);
    }

    {
        const ctx = try vin.valueFrom(a, .{
            .name1 = "test-name",
        });

        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const out = env.render("renders/tpl5", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try a.print("{f}", .{diag});
        try testing.expectEqualStrings("line 5: 'name2' is undefined", msg);
    }
    {
        const ctx = try vin.valueFrom(a, .{
            .name2 = "test-name",
        });

        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const out = env.render("renders/tpl5", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try a.print("{f}", .{diag});
        try testing.expectEqualStrings("line 3: in template 'renders/base1': 'name1' is undefined", msg);
    }

    {
        const ctx = try vin.valueFrom(a, .{
            .name1 = "test-name",
        });

        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const out = env.render("renders/tpl6", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try a.print("{f}", .{diag});
        try testing.expectEqualStrings("line 6: in template 'renders/tpl6': 'name2' is undefined", msg);
    }
    {
        const ctx = try vin.valueFrom(a, .{
            .name2 = "test-name",
        });

        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const out = env.render("renders/tpl6", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try a.print("{f}", .{diag});
        try testing.expectEqualStrings("line 7: in template 'renders/base2': 'name1' is undefined", msg);
    }
    {
        const ctx = try vin.valueFrom(a, .{
            .name2 = "test-name",
        });

        env.resetDiag();

        const out = env.render("renders/tpl6", ctx);

        try testing.expectError(error.UndefinedValue, out);

        const msg = try env.getError();
        try testing.expectEqualStrings("line 7: in template 'renders/base2': 'name1' is undefined", msg);
    }
}

test "macro template name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse("{% macro foo() %}OK{% endmacro %}{{ foo.template_name }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<string>", out);
}

test "include and includes are isolated and nested includes work" {
    const gpa = testing.allocator;

    var map: vin.MapLoader = .{ .entries = &.{
        .{
            .name = "modal",
            .source = "<{% block header %}H{% endblock %}|{% block body %}B{% endblock %}>",
        },
        .{
            .name = "inner",
            .source = "[{% block body %}inner-default{% endblock %}]",
        },
    } };

    var env = try vin.Environment.initWithLoader(gpa, .{}, map.loader());
    defer env.deinit();

    const context: vin.Value = .{ .map = .{ .pairs = &.{} } };

    const regular = try env.execute("{% include 'modal' %}", context);
    defer gpa.free(regular);
    try testing.expectEqualStrings("<H|B>", regular);

    const with_slots = try env.execute(
        "{% includes 'modal' %}" ++
            "{% block header %}head{% endblock %}" ++
            "{% block body %}x" ++
            "{% includes 'inner' %}" ++
            "{% block body %}nested{% endblock %}" ++
            "{% endincludes %}" ++
            "y{% endblock %}" ++
            "{% endincludes %}",
        context,
    );
    defer gpa.free(with_slots);
    try testing.expectEqualStrings("<head|x[nested]y>", with_slots);

    const with_slots2 = try env.renderTemplateString(
        "{% includes 'modal' %}" ++
            "{% block body %}x" ++
            "{% includes 'inner' %}" ++
            "{% endincludes %}" ++
            "y{% endblock %}" ++
            "{% endincludes %}",
        context,
    );
    defer gpa.free(with_slots2);
    try testing.expectEqualStrings("<H|x[inner-default]y>", with_slots2);
}

test "use delimiters options to render template" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{
        .delimiters = .{
            .output_left = "<<",
            .output_right = ">>",
            .statement_left = "[%",
            .statement_right = "%]",
            .comment_left = "[#",
            .comment_right = "#]",
        },
    });
    defer env.deinit();

    var tpl = try env.parse("[% set items = ['oo', 'pp'] %]Hello << name >>|[# comment data #]|[% for item in items %]- << item >>[% endfor %]");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .name = "test-yyy",
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("Hello test-yyy||- oo- pp", out);
}

test "while loop with break and continue" {
    const alloc = testing.allocator;

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse(
        "{% set i = 0 %}{% while i < 5 %}{% set i = i + 1 %}{% if i == 2 %}{% continue %}{% endif %}{% if i == 4 %}{% break %}{% endif %}{{ i }}{% endwhile %}",
    );
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);
    defer alloc.free(out);

    try testing.expectEqualStrings("13", out);
}

test "while loop iteration limit" {
    const alloc = testing.allocator;

    var env = try vin.Environment.init(alloc, .{
        .max_while_iterations = 3,
    });
    defer env.deinit();

    var tpl = try env.parse("{% while true %}{% endwhile %}");
    defer tpl.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.LoopLimitExceeded, out);
}

test "value escapedBytes" {
    const alloc = testing.allocator;

    {
        const v: value.Value = .fromString("<b>");
        const out = try value.escapedBytes(alloc, v);
        defer alloc.free(out);

        try testing.expectEqualStrings("&lt;b&gt;", out);
    }
    {
        const v: value.Value = .fromString("abc123");
        const out = try value.escapedBytes(alloc, v);
        defer alloc.free(out);

        try testing.expectEqualStrings("abc123", out);
    }
    {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        const v = try value.from(a, .{
            .a = "abc123",
            .yy = 98,
        });
        const out = try value.escapedBytes(a, v);
        try testing.expectEqualStrings("{'a': 'abc123', 'yy': 98}", out);
    }
}

test "include expression supports arguments and options" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{
        .{
            .name = "partial",
            .source = "{{ name }}|{{ outer }}",
        },
    } };

    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .outer = "visible",
    });

    const out = try env.execute(
        "{% set result = include('partial', {'name': 'abs'}, with_context=true) %}{{ result }}",
        ctx,
    );
    defer alloc.free(out);

    try testing.expectEqualStrings("abs|visible", out);
}

test "include expression can ignore a missing template" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{} };
    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();

    const ctx = try vin.valueFrom(alloc, .{});

    const out = try env.execute(
        "[{% set result = include('missing', ignore_missing=true) %}{{ result }}]",
        ctx,
    );
    defer alloc.free(out);

    try testing.expectEqualStrings("[]", out);
}

test "include expression returns an empty string for missing candidates" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{} };
    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();

    const out = try env.execute(
        "{{ include(['one', 'two'], ignore_missing=true) }}",
        try vin.valueFrom(alloc, .{}),
    );
    defer alloc.free(out);

    try testing.expectEqualStrings("", out);
}

test "block() renders named block" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse(
        \\A
        \\{% block header %}HEADER{% endblock %}
        \\B={{ block("header") }}
        \\C
    );
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("A\nHEADER\nB=HEADER\nC", out);
}

test "block() can be called repeatedly" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse(
        \\{% block item %}[item]{% endblock %}
        \\{{ block("item") }}|{{ block("item") }}
    );
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("[item]\n[item]|[item]", out);
}

test "block() rejects missing arguments" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("{{ block() }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.BadArgument, out);
    try testing.expectEqualStrings(
        "line 1: block() takes exactly one positional argument",
        try alloc.print("{f}", .{diag}),
    );
}

test "block() rejects non-string names" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse("{{ block(42) }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.TypeMismatch, out);
    try testing.expectEqualStrings(
        "line 1: block() name must be a string",
        try alloc.print("{f}", .{diag}),
    );
}

test "block() missing block returns empty string" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse("before{{ block(\"missing\") }}after");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("beforeafter", out);
}

test "block() rejects recursive calls" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    var tpl = try env.parse(
        \\{% block loop %}{{ block("loop") }}{% endblock %}
    );
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = tpl.render(ctx);

    try testing.expectError(error.BlockError, out);
    try testing.expectEqualStrings(
        "line 1: in template '<string>': recursive block('loop') call",
        try alloc.print("{f}", .{diag}),
    );
}

test "block() uses inheritance block chain" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{
        .{
            .name = "base",
            .source =
            \\BASE[{% block header %}base header{% endblock %}][{{ block("header") }}]
            ,
        },
        .{
            .name = "child",
            .source =
            \\{% extends "base" %}
            \\{% block header %}child header{% endblock %}
            ,
        },
    } };

    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();

    var tpl = try env.parse(
        \\{% extends "base" %}
        \\{% block header %}child header{% endblock %}
    );
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings(
        "BASE[child header][child header]",
        out,
    );
}

test "block() uses repeated inheritance overrides" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{
        .{
            .name = "base",
            .source =
            \\{% block header %}base{% endblock %}|{{ block("header") }}
            ,
        },
        .{
            .name = "child",
            .source =
            \\{% extends "base" %}
            \\{% block header %}child{% endblock %}
            ,
        },
    } };

    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try env.render("child", ctx);

    try testing.expectEqualStrings("child|child", out);
}

test "block() respects super() in inheritance" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{
        .{
            .name = "base",
            .source =
            \\{% block header %}base{% endblock %}
            ,
        },
        .{
            .name = "child",
            .source =
            \\{% extends "base" %}
            \\{% block header %}child+{{ super() }}{% endblock %}
            ,
        },
    } };

    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try env.render("child", ctx);

    try testing.expectEqualStrings("child+base", out);
}

test "use set item to for tag" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const data = "{\"users\": [{\"name\": \"emma\", \"city\": \"NYC\"}, {\"name\": \"smith\", \"city\": \"WA\"}, {\"name\": \"john\", \"city\": \"NYC\"}]}";
    var jsons = try std.json.parseFromSlice(std.json.Value, alloc, data, .{});
    defer jsons.deinit();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse(
        \\{% for items in users|groupby('city') %}{% set items[1] = [{'name': 'emma22', 'city': 'NYC'}] %}{{ items[0] }}: {% for u in items[1] %}{{ u.name }}{% if not loop.last %}, {% endif %}{% endfor %};{% endfor %}
    );
    defer tpl.deinit();

    const ctx = try vin.valueFromJson(alloc, jsons.value);
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("NYC: emma22;WA: emma22;", out);
}

test "use set item to for tag attr" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const data = "{\"users\": [{\"name\": \"emma\", \"city\": \"NYC\"}, {\"name\": \"smith\", \"city\": \"WA\"}, {\"name\": \"john\", \"city\": \"NYC\"}]}";
    var jsons = try std.json.parseFromSlice(std.json.Value, alloc, data, .{});
    defer jsons.deinit();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.parse(
        \\{% for items in users|groupby('city') %}{% set items.list = [{'name': 'emma22', 'city': 'NYC'}] %}{{ items.grouper }}: {% for u in items.list %}{{ u.name }}{% if not loop.last %}, {% endif %}{% endfor %};{% endfor %}
    );
    defer tpl.deinit();

    const ctx = try vin.valueFromJson(alloc, jsons.value);
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("NYC: emma22;WA: emma22;", out);
}

test "use set item to for tag attr with fromString" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const data = "{\"users\": [{\"name\": \"emma\", \"city\": \"NYC\"}, {\"name\": \"smith\", \"city\": \"WA\"}, {\"name\": \"john\", \"city\": \"NYC\"}]}";
    var jsons = try std.json.parseFromSlice(std.json.Value, alloc, data, .{});
    defer jsons.deinit();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var tpl = try env.fromString(
        \\{% for items in users|groupby('city') %}{% set items.list = [{'name': 'emma22', 'city': 'NYC'}] %}{{ items.grouper }}: {% for u in items.list %}{{ u.name }}{% if not loop.last %}, {% endif %}{% endfor %};{% endfor %}
    );
    defer tpl.deinit();

    const ctx = try vin.valueFromJson(alloc, jsons.value);
    const out = try tpl.execute(ctx);

    try testing.expectEqualStrings("NYC: emma22;WA: emma22;", out);
}

test "value any set" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var array = try vin.valueArray(alloc);
    try array.append(.fromString("uu"));

    var array2 = try vin.valueArray(alloc);
    try array2.append(.fromString("jkl"));
    try array2.append(.fromString("qqw89"));
    try array2.append(.fromString("ytr35"));

    var array3 = try vin.valueArray(alloc);
    try array3.append(vin.valueBool(true));
    try array3.append(vin.valueInt(25));
    try array3.append(vin.valueFloat(3.25));
    try array3.append(vin.valueString("ytr35"));
    try array3.append(vin.valueString("<ytr35"));
    try array3.append(vin.valueMarkup("<ytr35>"));

    const maps = try vin.valueMaps(alloc, &.{
        .{ .key = .fromString("lo"), .value = .fromString("kkk") },
    });

    var ns = try vin.valueNamespaces(alloc);
    try ns.set(alloc, "arr", .fromString("uuu"));
    try ns.set(alloc, "arr2", vin.valueString("<ytr35"));
    try ns.set(alloc, "arr3", vin.valueMarkup("<ytr35>"));
    try ns.set(alloc, "none", vin.valueNone());
    try ns.set(alloc, "undef", vin.valueUndef("<ytr35>"));

    var dict = try vin.valueDict(alloc);
    try dict.set("arr", try array.asValue());
    try dict.set("arr2", try array.asTupleValue());
    try dict.set("tuple", try array2.asTupleValue());
    try dict.set("arr3", try array3.asValue());
    try dict.set("maps", maps.asValue());
    try dict.set("ns", ns.asValue());

    var tpl = try env.parse(
        \\{{ arr }}|{{ arr2 }}|{{ tuple }}|{{ arr3 }}|{{ maps }}|{{ ns }}|{{ ns.arr }}|{{ ns.arr2 }}|{{ ns.arr3 }}
    );
    defer tpl.deinit();

    const ctx = try dict.asValue();
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("['uu']|('uu',)|('jkl', 'qqw89', 'ytr35')|[True, 25, 3.25, 'ytr35', '<ytr35', '<ytr35>']|{'lo': 'kkk'}|{'arr': 'uuu', 'arr2': '<ytr35', 'arr3': '<ytr35>', 'none': None, 'undef': }|uuu|<ytr35|<ytr35>", out);
}

test "env getTemplate and fromFile" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var map: vin.MapLoader = .{ .entries = &.{
        .{
            .name = "base",
            .source =
            \\{% block header %}base{% endblock %}
            ,
        },
        .{
            .name = "child",
            .source =
            \\{% extends "base" %}
            \\{% block header %}child+{{ super() }}{% endblock %}
            ,
        },
    } };

    var env = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
    defer env.deinit();
    env.withIo(testing.io);

    const ctx = try vin.valueFrom(alloc, .{});

    {
        var tpl = try env.getTemplate("child");
        defer tpl.deinit();

        const out = try tpl.render(ctx);

        try testing.expectEqualStrings("child+base", out);
    }
    {
        var tpl = try env.fromFile("child");
        defer tpl.deinit();

        const out = try tpl.execute(ctx);

        try testing.expectEqualStrings("child+base", out);
    }
    {
        var diag: vin.Diagnostic = .{};
        env.withDiag(&diag);

        const tpl = env.fromFile("child2");

        try testing.expectError(error.LoaderFailed, tpl);
        try testing.expectEqualStrings(
            "line 0: Template 'child2' not found",
            try alloc.print("{f}", .{diag}),
        );
    }
    {
        var env2 = try vin.Environment.initWithLoader(alloc, .{}, map.loader());
        defer env2.deinit();

        const tpl = env2.fromFile("child2");

        try testing.expectError(error.LoaderFailed, tpl);
        try testing.expectEqualStrings(
            "line 0: Template 'child2' not found",
            try env2.getError(),
        );
    }
    {
        var tpl = try env.fromCache("child");
        defer tpl.deinit();

        const out = try tpl.execute(ctx);

        try testing.expectEqualStrings("child+base", out);
    }
    {
        var tpl = try env.fromCache("child");
        defer tpl.deinit();

        const out = try tpl.execute(ctx);

        try testing.expectEqualStrings("child+base", out);
    }
    {
        env.cleanCache();
        var tpl = try env.fromCache("child");
        defer tpl.deinit();

        const out = try tpl.execute(ctx);

        try testing.expectEqualStrings("child+base", out);
    }
}

fn greet8_fn(ctx: *vin.Ctx, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.get(0, "name") orelse return error.BadArgument;
    const name1_val = args.get(1, "name1") orelse return error.BadArgument;
    const name2_val = args.get(2, "name2") orelse return error.BadArgument;
    const name3_val = args.get(3, "name3") orelse return error.BadArgument;

    const s = ctx.toStr(name_val) catch return error.BadArgument;
    const d1 = ctx.toInt(name1_val) catch return error.BadArgument;
    const d2 = ctx.toFloat(name2_val) catch return error.BadArgument;
    const d3 = ctx.toBool(name3_val);

    const out = try ctx.arena.print("{s}-{d}-{}-{}", .{ s, d1, d2, d3 });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

test "Env addGlobal args to data" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("greet", greet8_fn);

    var tpl = try env.fromString("\\{{ greet('Alice', 12, 5.7, true) }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("\\Alice-12-5.7-true", out);
}

test "Env addGlobal args to data with compile" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("greet", greet8_fn);

    var tpl = try env.compile("\\{{ greet('Alice', 12, 5.7, true) }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("\\Alice-12-5.7-true", out);
}

test "lipsum function" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    env.withIo(testing.io);

    {
        const out = try env.execute("{{ lipsum() }}", .none);
        try testing.expectEqual(true, out.len > 30);
    }
    {
        const out = try env.execute("{{ lipsum(html=true) }}", .none);
        try testing.expectEqual(true, std.mem.startsWith(u8, out, "<p>"));
        try testing.expectEqual(true, std.mem.endsWith(u8, out, "</p>"));
    }
    {
        const out = try env.execute("{{ lipsum(n=3, html=true) }}", .none);
        try testing.expectEqual(true, (std.mem.find(u8, out, "\n") orelse 0) > 0);
    }
}

test "pprint filter" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var array = try vin.valueArray(alloc);
    try array.append(.fromString("uu"));

    var array2 = try vin.valueArray(alloc);
    try array2.append(.fromString("jkl"));
    try array2.append(.fromString("qqw89"));
    try array2.append(.fromString("ytr35"));

    var array3 = try vin.valueArray(alloc);
    try array3.append(vin.valueBool(true));
    try array3.append(vin.valueInt(25));
    try array3.append(vin.valueFloat(3.25));
    try array3.append(vin.valueString("ytr35"));
    try array3.append(vin.valueString("<ytr35"));
    try array3.append(vin.valueMarkup("<ytr35>"));

    const maps = try vin.valueMaps(alloc, &.{
        .{ .key = .fromString("lo"), .value = .fromString("kkk") },
    });

    var dict = try vin.valueDict(alloc);
    try dict.set("arr", try array.asValue());
    try dict.set("arr2", try array.asTupleValue());
    try dict.set("tuple", try array2.asTupleValue());
    try dict.set("arr3", try array3.asValue());
    try dict.set("maps", maps.asValue());

    var data = try vin.valueDict(alloc);
    try data.set("data2", try dict.asValue());

    {
        const ctx = try data.asValue();
        const out = try env.renderTemplateString(
            \\{{ data2|pprint }}
        , ctx);

        const check = 
            \\{
            \\   'arr': ['uu'],
            \\   'arr2': ('uu',),
            \\   'arr3': [True, 25, 3.25, 'ytr35', '<ytr35', '<ytr35>'],
            \\   'maps': {'lo': 'kkk'},
            \\   'tuple': ('jkl', 'qqw89', 'ytr35')
            \\}
        ;
        try testing.expectEqualStrings(check, out);
    }
    {
        const ctx = try data.asValue();
        const out = try env.renderTemplateString(
            \\{{ data2|pprint(1) }}
        , ctx);

        const check = 
            \\{
            \\  'arr': ['uu'],
            \\  'arr2': ('uu',),
            \\  'arr3': [True, 25, 3.25, 'ytr35', '<ytr35', '<ytr35>'],
            \\  'maps': {'lo': 'kkk'},
            \\  'tuple': ('jkl', 'qqw89', 'ytr35')
            \\}
        ;
        try testing.expectEqualStrings(check, out);
    }
    {
        const ctx = try data.asValue();
        const out = try env.renderTemplateString(
            \\{{ data2|pprint(indent=3) }}
        , ctx);

        const check = 
            \\{
            \\    'arr': ['uu'],
            \\    'arr2': ('uu',),
            \\    'arr3': [True, 25, 3.25, 'ytr35', '<ytr35', '<ytr35>'],
            \\    'maps': {'lo': 'kkk'},
            \\    'tuple': ('jkl', 'qqw89', 'ytr35')
            \\}
        ;
        try testing.expectEqualStrings(check, out);
    }

}

test "pprint filter 2" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    var array = try vin.valueArray(alloc);
    try array.append(.fromString("uu"));

    var array2 = try vin.valueArray(alloc);
    try array2.append(.fromString("jkl"));
    try array2.append(.fromString("qqw89"));
    try array2.append(.fromString("ytr35"));

    var array3 = try vin.valueArray(alloc);
    try array3.append(vin.valueBool(true));
    try array3.append(vin.valueInt(25));
    try array3.append(vin.valueFloat(3.25));
    try array3.append(vin.valueString("ytr35"));
    try array3.append(vin.valueString("<ytr35"));
    try array3.append(vin.valueMarkup("<ytr35>"));

    const maps = try vin.valueMaps(alloc, &.{
        .{ .key = .fromString("lo"), .value = .fromString("kkk") },
    });

    var dict = try vin.valueNamespaces(alloc);
    try dict.set(alloc, "arr", try array.asValue());
    try dict.set(alloc, "arr2", try array.asTupleValue());
    try dict.set(alloc, "tuple", try array2.asTupleValue());
    try dict.set(alloc, "arr3", try array3.asValue());
    try dict.set(alloc, "maps", maps.asValue());

    var data = try vin.valueNamespaces(alloc);
    try data.set(alloc, "data2", dict.asValue());

    {
        const ctx = data.asValue();
        const out = try env.renderTemplateString(
            \\{{ data2|pprint }}
        , ctx);

        const check = 
            \\{
            \\   'arr': ['uu'],
            \\   'arr2': ('uu',),
            \\   'arr3': [True, 25, 3.25, 'ytr35', '<ytr35', '<ytr35>'],
            \\   'maps': {'lo': 'kkk'},
            \\   'tuple': ('jkl', 'qqw89', 'ytr35')
            \\}
        ;
        try testing.expectEqualStrings(check, out);
    }
}

const TestE = struct {
    line: usize,
    name: []const u8,
    data: []const vin.Node,

    pub fn test_fn(ctx: *const anyopaque, render_ctx: *vin.Ctx, writer: *vin.TemplateWriter) vin.Error!void {
        const self: *const TestH = @ptrCast(@alignCast(ctx));
        var r: *vin.Renderer = @ptrCast(@alignCast(render_ctx.user));

        writer.writeAll(self.name) catch return error.TemplateSyntaxError;

        var buffer: std.Io.Writer.Allocating = .init(r.arena);
        r.executeNode(self.data, &buffer.writer) catch return error.TemplateSyntaxError;
        const data = buffer.written();

        writer.print(r.arena, "{s}: {s}", .{ "kkkk", data }) catch return error.TemplateSyntaxError;
    }
};

fn tag_addstrings2_fn(parser: *vin.Parser, kw: vin.Token, rest: []const vin.Token) vin.Error!vin.Node {
    const line = kw.line;
    var ts: vin.Stream = .{ .toks = rest, .p = parser };
    const name = try ts.expect(.name, line, "expected a addstrings name");
    const body = try parser.parseBody(&.{"endaddstrings"});

    const ctx = try parser.arena.create(TestE);
    ctx.* = .{
        .line = line,
        .name = name.text,
        .data = body.nodes,
    };

    const def = try parser.arena.create(vin.ast.Generic);
    def.* = .{
        .ctx = ctx,
        .render = TestE.test_fn,
        .name = "addstrings2",
        .line = line,
    };

    return .{ .generic = def.* };
}

test "Env addTag executeNode" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addTag("addstrings", tag_addstrings2_fn);

    var tpl = try env.parse("<>{% addstrings title %}123{% endaddstrings %}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{
        .str = "user",
    });
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings("<>titlekkkk: 123", out);
}

fn greet_testdata_fn(ctx: *vin.Ctx, args: vin.Args) vin.Error!vin.Value {
    const name_val = args.get(0, "name") orelse return error.BadArgument;
    const s = ctx.toStr(name_val) catch return error.BadArgument;

    const out = try ctx.arena.print("{s}", .{s});
    return .{ .string = .{ .bytes = out, .safe = false } };
}

fn greet_test_fn(ctx: *vin.Ctx, _: vin.Args) vin.Error!vin.Value {
    const r: *vin.Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));

    var ba: TestCaller = .{};
    const val: vin.Value = .fromCallable(.{
        .ctx = &ba,
        .call = TestCaller.test_fn,
    });

    const val2: vin.Value = .fromCaller(.{
        .call = test_caller_fn,
    });

    const bound = r.resolve("m");

    const out = try ctx.arena.print("{},{},{},{},{},{}|{s},{},{s}|{s},{s},{s}", .{ 
        ctx.hasFilter(ctx, "center"), ctx.hasFilter(ctx, "abc"), 
        ctx.hasTest(ctx, "eq"), ctx.hasTest(ctx, "abc"), 
        ctx.hasGlobal(ctx, "cycler"), ctx.hasGlobal(ctx, "abc"), 

        try ctx.toStr(try ctx.callFilter(ctx, "upper", .fromString("test123"), .{})), 
        try ctx.callTest(ctx, "integer", .fromInt(22), .{}), 
        try ctx.toStr(try ctx.callGlobal(ctx, "testdata", .{ .pos = &.{ .fromString("test223") }})), 

        try ctx.toStr(try ctx.call(val, .{ .pos = &.{ .fromString("test223") }})), 
        try ctx.toStr(try ctx.call(val2, .{ .pos = &.{ .fromString("test225") }})), 
        try ctx.toStr(try ctx.call(bound, .{})), 
    });
    return .{ .string = .{ .bytes = out, .safe = false } };
}

test "Env function ctx test" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var env = try vin.Environment.init(alloc, .{});
    defer env.deinit();

    try env.addGlobal("testdata", greet_testdata_fn);
    try env.addGlobal("greet", greet_test_fn);

    var tpl = try env.parse("{% macro m() %}{{ '<m>' }}{% endmacro %}>{{ greet() }}");
    defer tpl.deinit();

    const ctx = try vin.valueFrom(alloc, .{});
    const out = try tpl.render(ctx);

    try testing.expectEqualStrings(">true,false,true,false,true,false|TEST123,true,test223|test223,test225,<m>", out);
}
