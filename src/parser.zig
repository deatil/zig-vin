const std = @import("std");
const Allocator = std.mem.Allocator;
const mem = std.mem;

const lex = @import("lexer.zig");
const ast = @import("ast.zig");
const value = @import("value.zig");
const errors = @import("errors.zig");
const consts = @import("consts.zig");

const Token = lex.Token;
const Expr = ast.Expr;
const Node = ast.Node;
const Value = value.Value;

pub const Error = errors.Error;
pub const Diagnostic = lex.Diagnostic;

/// Bounds the parser enforces on the *shape* of one template's source.
///
/// Three unbounded recursions live behind the one number here, and every one of
/// them is decided entirely by bytes the module does not control:
///
///   * the parser's own stack on **expressions** — the grammar is recursive
///     descent, so every `(`, `[`, `{`, subscript, argument list, `not`/unary
///     link and `else` arm pushes about a dozen frames;
///   * the parser's own stack on **block bodies** — `{% if %}` inside `{% if %}`
///     recurses through `parseBody`, and an `{% elif %}` chain recurses through
///     `parseIfTail`;
///   * the **depth of the tree it builds**, which `Renderer.eval`,
///     `renderNodes` and `exprMentions` all walk recursively later. A
///     left-nested chain (`1+1+1+…`, `x|f|g|h`, `a.b.c.d`) costs the parser no
///     stack at all, because those loops are iterative — but it is one tree
///     level per link, and the evaluator descends every one of them.
///
/// Nothing else bounded any of it: `max_template_depth` bounds composition,
/// `max_call_depth` bounds macros, and neither is consulted while an expression
/// or a block body is parsed or evaluated. Measured on this host, in Debug:
/// 8 000 `(` overflow the parser's stack, 8 000 `|string` links overflow the
/// *evaluator's*, and 16 000 nested `{% if %}` overflow the parser's again —
/// each a segfault, not a diagnostic, in a module whose own fuzz harness says
/// templates arrive from config repos, UI fields and fleet APIs.
pub const Limits = struct {
    max_nesting_depth: usize = 256,
};

pub const TagFn = consts.TagFn;

/// How the parser asks the environment whether a filter/test name exists.
pub const Registry = struct {
    ctx: *const anyopaque,
    hasFilter: *const fn (ctx: *const anyopaque, name: []const u8) bool,
    hasTest: *const fn (ctx: *const anyopaque, name: []const u8) bool,
    hasGlobal: *const fn (ctx: *const anyopaque, name: []const u8) bool,
    hasGlobalValue: *const fn (ctx: *const anyopaque, name: []const u8) bool,
    hasMethod: *const fn (ctx: *const anyopaque, name: []const u8) bool,
    hasTag: *const fn (ctx: *const anyopaque, name: []const u8) bool,
    tag: *const fn (ctx: *const anyopaque, name: []const u8) ?TagFn,
};

pub fn parse(
    arena: Allocator,
    pieces: []const lex.Piece,
    registry: Registry,
    limits: Limits,
    diag: *Diagnostic,
) Error!ast.Parsed {
    var p: Parser = .{
        .arena = arena,
        .pieces = pieces,
        .registry = registry,
        .limits = limits,
        .diag = diag,
    };
    const body = try p.parseBody(&.{});
    if (p.idx < pieces.len) return p.failAt(pieces[p.idx].line, "unexpected end tag");
    return .{ .nodes = body.nodes, .blocks = p.blocks.items, .extends = p.extends };
}

pub const Body = struct {
    nodes: []const Node,
    /// The `{% end… %}`/`{% else %}`/`{% elif %}` keyword that closed it.
    ended_with: []const u8,
    end_toks: []const Token,
    end_line: usize,
};

pub const Parser = struct {
    arena: Allocator,
    pieces: []const lex.Piece,
    idx: usize = 0,
    registry: Registry,
    limits: Limits = .{},
    diag: *Diagnostic,
    /// How many syntactic levels are open right now — see `Limits`.
    depth: usize = 0,
    /// Every `{% block %}` seen, at any nesting depth.
    blocks: std.ArrayList(ast.BlockDef) = .empty,
    /// The first top-level `{% extends %}`.
    extends: ?*const Expr = null,
    autoescape_depth: usize = 0,

    pub fn fail(self: *Parser, line: usize, comptime fmt: []const u8, args: anytype) Error {
        self.diag.set(line, fmt, args);
        return error.TemplateSyntaxError;
    }

    pub fn failAt(self: *Parser, line: usize, msg: []const u8) Error {
        return self.fail(line, "{s}", .{msg});
    }

    pub fn failAtCol(self: *Parser, line: usize, col: usize, msg: []const u8) Error {
        return self.fail(line, "column {d}: {s}", .{ col, msg });
    }

    pub fn dupe(self: *Parser, e: Expr) Error!*const Expr {
        const p = try self.arena.create(Expr);
        p.* = e;
        return p;
    }

    /// Called immediately before descending one more syntactic level, paired
    /// with `defer unnest()`. Refusing *before* the frame is pushed is the
    /// point: once the stack is gone there is no error left to return.
    pub fn nest(self: *Parser, line: usize) Error!void {
        if (self.depth >= self.limits.max_nesting_depth) {
            self.diag.set(line, "template nested deeper than {d}", .{self.limits.max_nesting_depth});
            return error.TooDeep;
        }
        self.depth += 1;
    }

    pub fn unnest(self: *Parser) void {
        self.depth -= 1;
    }

    pub fn release(self: *Parser, held: usize) void {
        self.depth -= held;
    }

    pub fn parseBody(self: *Parser, stop: []const []const u8) Error!Body {
        try self.nest(if (self.idx < self.pieces.len) self.pieces[self.idx].line else 0);
        defer self.unnest();
        var nodes: std.ArrayList(Node) = .empty;
        while (self.idx < self.pieces.len) {
            const piece = self.pieces[self.idx];
            switch (piece.chunk) {
                .text => |t| {
                    self.idx += 1;
                    if (t.len != 0) try nodes.append(self.arena, .{ .text = t });
                },
                .output => |toks| {
                    self.idx += 1;
                    var ts: Stream = .{ .toks = toks, .p = self };
                    const e = try ts.parseTupleTop(piece.line);
                    try ts.expectEnd(piece.line);
                    try nodes.append(self.arena, .{ .output = .{ .expr = e, .line = piece.line } });
                },
                .stmt => |toks| {
                    if (toks.len == 0) return self.failAt(piece.line, "empty statement tag");
                    const kw = toks[0];
                    if (kw.kind != .name) return self.failAt(piece.line, "statement must start with a tag name");
                    for (stop) |s| if (mem.eql(u8, s, kw.text)) {
                        self.idx += 1;
                        return .{
                            .nodes = nodes.items,
                            .ended_with = kw.text,
                            .end_toks = toks[1..],
                            .end_line = piece.line,
                        };
                    };
                    self.idx += 1;
                    try self.parseStatement(kw, toks, piece.line, &nodes);
                },
            }
        }
        if (stop.len != 0) {
            const line = if (self.pieces.len > 0) self.pieces[self.pieces.len - 1].line else 1;
            return self.failAt(line, "unclosed block at end of template");
        }
        return .{ .nodes = nodes.items, .ended_with = "", .end_toks = &.{}, .end_line = 0 };
    }

    pub fn parseStatement(
        self: *Parser,
        kw: Token,
        toks: []const Token,
        line: usize,
        out: *std.ArrayList(Node),
    ) Error!void {
        const rest = toks[1..];

        if (self.registry.tag(self.registry.ctx, kw.text)) |fn_ptr| {
            const ptr_node = fn_ptr(self, kw, rest) catch {
                if (self.diag.len > 0) {
                    const msg = try self.diag.getMessage(self.arena);
                    return self.fail(line, "compile invalid tag `{s}`: {s}", .{ kw.text, msg });
                }

                return self.fail(line, "compile invalid tag `{s}`", .{kw.text});
            };
            try out.append(self.arena, ptr_node);
            return;
        }

        if (mem.eql(u8, kw.text, "if")) return self.parseIf(rest, line, out);
        if (mem.eql(u8, kw.text, "unless")) return self.parseUnless(rest, line, out);
        if (mem.eql(u8, kw.text, "case")) return self.parseCase(rest, line, out);
        if (mem.eql(u8, kw.text, "for")) return self.parseFor(rest, line, out);
        if (mem.eql(u8, kw.text, "while")) return self.parseWhile(rest, line, out);
        if (mem.eql(u8, kw.text, "continue")) return self.parseContinue(rest, line, out);
        if (mem.eql(u8, kw.text, "break")) return self.parseBreak(rest, line, out);
        if (mem.eql(u8, kw.text, "set")) return self.parseSet(rest, line, out);
        if (mem.eql(u8, kw.text, "filter")) return self.parseFilterBlock(rest, line, out);
        if (mem.eql(u8, kw.text, "with")) return self.parseWith(rest, line, out);
        if (mem.eql(u8, kw.text, "autoescape")) return self.parseAutoescape(rest, line, out);
        if (mem.eql(u8, kw.text, "extends")) return self.parseExtends(rest, line, out);
        if (mem.eql(u8, kw.text, "block")) return self.parseBlock(rest, line, out);
        if (mem.eql(u8, kw.text, "include")) return self.parseInclude(rest, line, out);
        if (mem.eql(u8, kw.text, "includes")) return self.parseIncludes(rest, line, out);
        if (mem.eql(u8, kw.text, "import")) return self.parseImport(rest, line, out);
        if (mem.eql(u8, kw.text, "from")) return self.parseFromImport(rest, line, out);
        if (mem.eql(u8, kw.text, "render")) return self.parseRender(rest, line, out);
        if (mem.eql(u8, kw.text, "macro")) return self.parseMacro(rest, line, out);
        if (mem.eql(u8, kw.text, "call")) return self.parseCallBlock(rest, line, out);

        if (mem.eql(u8, kw.text, "do")) {
            var ts: Stream = .{ .toks = rest, .p = self };
            const e = try ts.parseExpression(line, true);
            try ts.expectEnd(line);
            try out.append(self.arena, .{ .do = .{ .expr = e, .line = line } });
            return;
        }

        return self.fail(line, "unknown tag `{s}`", .{kw.text});
    }

    pub fn parseIf(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const cond = try ts.parseExpression(line, true);
        try ts.expectEnd(line);
        const node = try self.parseIfTail(cond);
        try out.append(self.arena, node);
    }

    /// `{% elif %}` is the same node type as `{% if %}`, nested in `orelse_`.
    pub fn parseIfTail(self: *Parser, cond: *const Expr) Error!Node {
        // An `{% elif %}` chain is a chain, not a nesting: each link recurses
        // into `parseIfTail` and produces one more `.if_` node in `orelse_`,
        // which the renderer then descends. Charged per link, released when the
        // whole chain returns.
        try self.nest(0);
        defer self.unnest();
        const body = try self.parseBody(&.{ "elif", "else", "endif" });
        if (mem.eql(u8, body.ended_with, "endif")) {
            return .{ .if_ = .{ .cond = cond, .body = body.nodes, .orelse_ = &.{} } };
        }

        if (mem.eql(u8, body.ended_with, "else")) {
            const else_body = try self.parseBody(&.{"endif"});
            return .{ .if_ = .{ .cond = cond, .body = body.nodes, .orelse_ = else_body.nodes } };
        }

        // elif
        var ts: Stream = .{ .toks = body.end_toks, .p = self };
        const sub_cond = try ts.parseExpression(body.end_line, true);
        try ts.expectEnd(body.end_line);
        const nested = try self.parseIfTail(sub_cond);
        const chain = try self.arena.alloc(Node, 1);
        chain[0] = nested;
        return .{ .if_ = .{ .cond = cond, .body = body.nodes, .orelse_ = chain } };
    }

    pub fn parseUnless(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const cond = try ts.parseExpression(line, true);
        try ts.expectEnd(line);
        const node = try self.parseUnlessTail(cond);
        try out.append(self.arena, node);
    }

    pub fn parseUnlessTail(self: *Parser, cond: *const Expr) Error!Node {
        try self.nest(0);
        defer self.unnest();

        const negated = try self.dupe(.{ .not = cond });
        const body = try self.parseBody(&.{ "elif", "else", "endunless" });

        if (mem.eql(u8, body.ended_with, "endunless")) {
            return .{ .if_ = .{ .cond = negated, .body = body.nodes, .orelse_ = &.{} } };
        }

        if (mem.eql(u8, body.ended_with, "else")) {
            const else_body = try self.parseBody(&.{"endunless"});
            return .{ .if_ = .{
                .cond = negated,
                .body = body.nodes,
                .orelse_ = else_body.nodes,
            } };
        }

        // {% elif ... %} inside unless
        var ts: Stream = .{ .toks = body.end_toks, .p = self };
        const sub_cond = try ts.parseExpression(body.end_line, true);
        try ts.expectEnd(body.end_line);

        const nested = try self.parseUnlessTail(sub_cond);
        const chain = try self.arena.alloc(Node, 1);
        chain[0] = nested;

        return .{ .if_ = .{
            .cond = negated,
            .body = body.nodes,
            .orelse_ = chain,
        } };
    }

    pub fn parseCase(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const expr = try ts.parseExpression(line, true);
        try ts.expectEnd(line);

        var branches: std.ArrayList(ast.CaseWhen) = .empty;
        var else_body: []const Node = &.{};

        var state = try self.parseBody(&.{ "when", "else", "endcase" });

        while (true) {
            if (mem.eql(u8, state.ended_with, "when")) {
                var values_ts: Stream = .{ .toks = state.end_toks, .p = self };
                var values: std.ArrayList(*const Expr) = .empty;

                while (values_ts.peek() != null) {
                    try values.append(self.arena, try values_ts.parseExpression(state.end_line, true));
                    if (!values_ts.eat(.comma)) break;
                }
                try values_ts.expectEnd(state.end_line);

                const branch_body = try self.parseBody(&.{ "when", "else", "endcase" });
                try branches.append(self.arena, .{
                    .values = values.items,
                    .body = branch_body.nodes,
                });
                state = branch_body;
                continue;
            }

            if (mem.eql(u8, state.ended_with, "else")) {
                const else_state = try self.parseBody(&.{"endcase"});
                else_body = else_state.nodes;
                break;
            }

            if (mem.eql(u8, state.ended_with, "endcase")) {
                break;
            }

            if (state.ended_with.len == 0) break;

            return self.failAt(line, "expected `when`, `else`, or `endcase` in case-tag");
        }

        try out.append(self.arena, .{
            .case_ = .{
                .expr = expr,
                .branches = branches.items,
                .else_body = else_body,
                .line = line,
            },
        });
    }

    pub fn parseFor(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const target = try ts.parseTarget(line, false);
        if (!ts.eatName("in")) return self.failAt(line, "expected `in` in for-tag");
        const iterable = try ts.parseExpression(line, false);
        var cond: ?*const Expr = null;
        if (ts.eatName("if")) cond = try ts.parseExpression(line, false);
        const recursive = ts.eatName("recursive");
        try ts.expectEnd(line);

        const body = try self.parseBody(&.{ "else", "endfor" });
        var empty: []const Node = &.{};
        if (mem.eql(u8, body.ended_with, "else")) {
            const eb = try self.parseBody(&.{"endfor"});
            empty = eb.nodes;
        }
        try out.append(self.arena, .{ .for_ = .{
            .target = target,
            .iterable = iterable,
            .cond = cond,
            .body = body.nodes,
            .empty = empty,
            .recursive = recursive,
        } });
    }

    pub fn parseWhile(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const cond = try ts.parseExpression(line, true);
        try ts.expectEnd(line);

        const body = try self.parseBody(&.{"endwhile"});
        try out.append(self.arena, .{ .while_ = .{
            .cond = cond,
            .body = body.nodes,
            .line = line,
        } });
    }

    pub fn parseContinue(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        try ts.expectEnd(line);
        try out.append(self.arena, .{ .continue_ = .{ .line = line } });
    }

    pub fn parseBreak(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        try ts.expectEnd(line);
        try out.append(self.arena, .{ .break_ = .{ .line = line } });
    }

    pub fn parseSet(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const target = try ts.parseTarget(line, true);
        if (ts.peek()) |t| {
            if (t.kind == .assign) {
                _ = ts.next();
                const e = try ts.parseTupleTop(line);
                try ts.expectEnd(line);
                try out.append(self.arena, .{ .set = .{ .target = target, .expr = e } });
                return;
            }
        }

        // Block form: `{% set x %}…{% endset %}`, optionally filtered.
        var filter: ?*const Expr = null;
        if (ts.peek() != null and ts.peek().?.kind == .pipe) {
            filter = try ts.parseFilterChain(&ast.filter_block_input, line);
        }
        try ts.expectEnd(line);
        const body = try self.parseBody(&.{"endset"});
        try out.append(self.arena, .{ .set_block = .{
            .target = target,
            .body = body.nodes,
            .filter = filter,
        } });
    }

    pub fn parseFilterBlock(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const chain = try ts.parseFilterChainBare(&ast.filter_block_input, line);
        try ts.expectEnd(line);
        const body = try self.parseBody(&.{"endfilter"});
        try out.append(self.arena, .{ .filter_block = .{ .filter = chain, .body = body.nodes } });
    }

    pub fn parseWith(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        var assigns: std.ArrayList(ast.Set) = .empty;
        while (ts.peek() != null) {
            const target = try ts.parseTarget(line, true);
            if (ts.peek() == null or ts.peek().?.kind != .assign)
                return self.failAt(line, "expected `=` in with-tag");
            _ = ts.next();
            const e = try ts.parseExpression(line, true);
            try assigns.append(self.arena, .{ .target = target, .expr = e });
            if (ts.peek() != null and ts.peek().?.kind == .comma) {
                _ = ts.next();
                continue;
            }
            break;
        }
        try ts.expectEnd(line);
        const body = try self.parseBody(&.{"endwith"});
        try out.append(self.arena, .{ .with = .{ .assignments = assigns.items, .body = body.nodes } });
    }

    pub fn parseExtends(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const name = try ts.parseExpression(line, true);
        try ts.expectEnd(line);
        if (self.extends != null) return self.failAt(line, "a template may only extend once");
        self.extends = name;
        try out.append(self.arena, .{ .extends = .{ .name = name, .line = line } });
    }

    pub fn parseBlock(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const name_tok = try ts.expect(.name, line, "expected a block name");
        var scoped = false;
        var required = false;
        while (ts.peek() != null) {
            if (ts.eatName("scoped")) {
                scoped = true;
            } else if (ts.eatName("required")) {
                required = true;
            } else break;
        }
        try ts.expectEnd(line);

        for (self.blocks.items) |b| if (mem.eql(u8, b.name, name_tok.text))
            return self.failAt(line, "block defined twice in the same template");

        // Reserve the slot before parsing the body so a nested block of the
        // same name is caught, and so nested blocks keep source order.
        const slot = self.blocks.items.len;
        try self.blocks.append(self.arena, .{
            .name = name_tok.text,
            .body = &.{},
            .scoped = scoped,
            .required = required,
            .line = line,
        });

        const body = try self.parseBody(&.{"endblock"});
        // `{% endblock name %}` may repeat the name; if it does, it must match.
        var end: Stream = .{ .toks = body.end_toks, .p = self };
        if (end.peek()) |t| {
            if (t.kind == .name) {
                _ = end.next();
                if (!mem.eql(u8, t.text, name_tok.text))
                    return self.failAt(body.end_line, "endblock name does not match the block");
            }
        }
        try end.expectEnd(body.end_line);

        if (required and body.nodes.len != 0)
            return self.failAt(line, "a `required` block must have an empty body");

        self.blocks.items[slot].body = body.nodes;
        try out.append(self.arena, .{ .block = .{ .name = name_tok.text, .line = line } });
    }

    /// Shared tail of include/import/from: `[with|without] context`.
    pub fn parseContextModifier(self: *Parser, ts: *Stream, dflt: bool) bool {
        _ = self;
        if (ts.peek()) |t| {
            if (t.isName("with") and ts.peekAt(1) != null and ts.peekAt(1).?.isName("context")) {
                ts.i += 2;
                return true;
            }
            if (t.isName("without") and ts.peekAt(1) != null and ts.peekAt(1).?.isName("context")) {
                ts.i += 2;
                return false;
            }
        }
        return dflt;
    }

    pub fn parseInclude(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const names = try ts.parseExpression(line, true);
        var ignore_missing = false;
        if (ts.peek() != null and ts.peek().?.isName("ignore")) {
            if (ts.peekAt(1) == null or !ts.peekAt(1).?.isName("missing"))
                return self.failAt(line, "expected `missing` after `ignore`");
            ts.i += 2;
            ignore_missing = true;
        }
        const with_context = self.parseContextModifier(&ts, true);
        try ts.expectEnd(line);
        try out.append(self.arena, .{ .include = .{
            .names = names,
            .ignore_missing = ignore_missing,
            .with_context = with_context,
            .line = line,
        } });
    }

    pub fn parseIncludes(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const names = try ts.parseExpression(line, true);

        var ignore_missing = false;
        if (ts.peek() != null and ts.peek().?.isName("ignore")) {
            if (ts.peekAt(1) == null or !ts.peekAt(1).?.isName("missing"))
                return self.failAt(line, "expected `missing` after `ignore`");
            ts.i += 2;
            ignore_missing = true;
        }

        const with_context = self.parseContextModifier(&ts, true);
        try ts.expectEnd(line);

        const saved_blocks = self.blocks;
        defer self.blocks = saved_blocks;

        self.blocks = .empty;

        const body = try self.parseBody(&.{"endincludes"});

        var slots: std.ArrayList(ast.BlockDef) = .empty;

        for (body.nodes) |node| switch (node) {
            .text => |text| {
                if (mem.trim(u8, text, " \t\r\n").len != 0)
                    return self.failAt(line, "an includes body may only contain blocks and whitespace");
            },
            .block => |position| {
                var found: ?ast.BlockDef = null;

                for (self.blocks.items) |definition| {
                    if (mem.eql(u8, definition.name, position.name)) {
                        found = definition;
                        break;
                    }
                }

                const definition = found orelse
                    return self.failAt(line, "includes block definition was not found");
                try slots.append(self.arena, definition);
            },
            else => return self.failAt(line, "an includes body may only contain blocks and whitespace"),
        };

        try out.append(self.arena, .{ .includes = .{
            .names = names,
            .blocks = slots.items,
            .ignore_missing = ignore_missing,
            .with_context = with_context,
            .line = line,
        } });
    }

    pub fn parseImport(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const name = try ts.parseExpression(line, true);
        if (!ts.eatName("as")) return self.failAt(line, "expected `as` in import-tag");
        const target = try ts.expect(.name, line, "expected a name after `as`");
        const with_context = self.parseContextModifier(&ts, false);
        try ts.expectEnd(line);
        try out.append(self.arena, .{ .import = .{
            .name = name,
            .target = target.text,
            .with_context = with_context,
            .line = line,
        } });
    }

    pub fn parseFromImport(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const template = try ts.parseExpression(line, true);
        if (!ts.eatName("import")) return self.failAt(line, "expected `import` in from-tag");
        var names: std.ArrayList(ast.FromImport.Alias) = .empty;
        while (true) {
            if (ts.peek() == null) break;
            if (ts.peek().?.isName("with") or ts.peek().?.isName("without")) break;
            const n = try ts.expect(.name, line, "expected an imported name");
            var as = n.text;
            if (ts.eatName("as")) as = (try ts.expect(.name, line, "expected a name after `as`")).text;
            try names.append(self.arena, .{ .name = n.text, .as = as });
            if (!ts.eat(.comma)) break;
        }
        if (names.items.len == 0) return self.failAt(line, "from-tag imports nothing");
        const with_context = self.parseContextModifier(&ts, false);
        try ts.expectEnd(line);
        try out.append(self.arena, .{ .from_import = .{
            .template = template,
            .names = names.items,
            .with_context = with_context,
            .line = line,
        } });
    }

    pub fn parseRender(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };

        const name = try ts.parseExpression(line, true);
        var assignments: std.ArrayList(ast.Set) = .empty;
        var loop: ?ast.RenderLoop = null;
        var ignore_missing = false;

        if (ts.peek() != null and ts.peek().?.isName("ignore")) {
            if (ts.peekAt(1) == null or !ts.peekAt(1).?.isName("missing"))
                return self.failAt(line, "expected `missing` after `ignore`");
            ts.i += 2;
            ignore_missing = true;
        }

        if (ts.eatName("set")) {
            while (true) {
                const key = try ts.expect(.name, line, "expected a variable name after `set`");
                _ = try ts.expect(.assign, line, "expected `=` after render variable name");
                const expr = try ts.parseExpression(line, true);

                try assignments.append(self.arena, .{
                    .target = .{ .name = key.text },
                    .expr = expr,
                });

                if (!ts.eat(.comma)) break;
                if (ts.peek() == null) {
                    return self.failAt(line, "expected another variable assignment after `,`");
                }
            }
        } else if (ts.eatName("with")) {
            // {% render 'tpl' with item %}
            // {% render 'tpl' with item as val %}
            while (true) {
                const source = try ts.expect(.name, line, "expected a variable name after `set`");

                var target_name = source.text;
                if (ts.eatName("as")) {
                    target_name = (try ts.expect(.name, line, "expected a variable name after `as`")).text;
                }

                const expr = try ts.dupe(.{ .name = source.text });
                try assignments.append(self.arena, .{
                    .target = .{ .name = target_name },
                    .expr = expr,
                });

                if (!ts.eat(.comma)) break;
                if (ts.peek() == null) {
                    return self.failAt(line, "expected another variable after `,`");
                }
            }
        } else if (ts.eatName("for")) {
            const iterable = try ts.parseExpression(line, true);

            if (!ts.eatName("as")) {
                return self.failAt(line, "expected `as` after render loop expression");
            }

            const target = try ts.expect(.name, line, "expected a variable name after `as`");

            loop = .{
                .iterable = iterable,
                .target = target.text,
            };
        }

        if (ts.peek() != null and ts.peek().?.isName("ignore")) {
            if (ts.peekAt(1) == null or !ts.peekAt(1).?.isName("missing"))
                return self.failAt(line, "expected `missing` after `ignore`");
            ts.i += 2;
            ignore_missing = true;
        }

        try ts.expectEnd(line);

        try out.append(self.arena, .{
            .render = .{
                .name = name,
                .assignments = assignments.items,
                .loop = loop,
                .ignore_missing = ignore_missing,
                .line = line,
            },
        });
    }

    pub fn parseParams(self: *Parser, ts: *Stream, line: usize) Error![]const ast.Param {
        var params: std.ArrayList(ast.Param) = .empty;
        _ = try ts.expect(.lparen, line, "expected `(`");
        while (!ts.eat(.rparen)) {
            if (params.items.len != 0) _ = try ts.expect(.comma, line, "expected `,` between parameters");
            if (ts.eat(.rparen)) break;
            const n = try ts.expect(.name, line, "expected a parameter name");
            var default: ?*const Expr = null;
            if (ts.eat(.assign)) default = try ts.parseExpression(line, true);
            try params.append(self.arena, .{ .name = n.text, .default = default });
        }
        return params.items;
    }

    pub fn parseMacro(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        const name = try ts.expect(.name, line, "expected a macro name");
        const params = try self.parseParams(&ts, line);
        try ts.expectEnd(line);
        const body = try self.parseBody(&.{"endmacro"});

        const def = try self.arena.create(ast.MacroDef);
        def.* = .{
            .name = name.text,
            .params = params,
            .body = body.nodes,
            .catch_varargs = mentionsName(body.nodes, "varargs"),
            .catch_kwargs = mentionsName(body.nodes, "kwargs"),
            .uses_caller = mentionsName(body.nodes, "caller"),
            .in_autoescape_region = self.autoescape_depth != 0,
            .line = line,
        };
        try out.append(self.arena, .{ .macro = .{ .def = def, .line = line } });
    }

    pub fn parseCallBlock(self: *Parser, rest: []const Token, line: usize, out: *std.ArrayList(Node)) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };
        var params: []const ast.Param = &.{};
        if (ts.peek() != null and ts.peek().?.kind == .lparen) params = try self.parseParams(&ts, line);
        const call = try ts.parseExpression(line, true);
        try ts.expectEnd(line);
        if (call.* != .call and call.* != .method)
            return self.failAt(line, "a call-tag must invoke a macro");
        const body = try self.parseBody(&.{"endcall"});
        try out.append(self.arena, .{ .call_block = .{
            .call = call,
            .caller = .{
                .name = "caller",
                .params = params,
                .body = body.nodes,
                .catch_varargs = mentionsName(body.nodes, "varargs"),
                .catch_kwargs = mentionsName(body.nodes, "kwargs"),
                .line = line,
            },
            .line = line,
        } });
    }

    pub fn parseAutoescape(
        self: *Parser,
        rest: []const Token,
        line: usize,
        out: *std.ArrayList(Node),
    ) Error!void {
        var ts: Stream = .{ .toks = rest, .p = self };

        const enabled = if (ts.peek()) |t| blk: {
            if (t.kind == .name and mem.eql(u8, t.text, "on")) {
                _ = ts.next();
                break :blk try self.dupe(.{ .literal = .{ .boolean = true } });
            }
            if (t.kind == .name and mem.eql(u8, t.text, "off")) {
                _ = ts.next();
                break :blk try self.dupe(.{ .literal = .{ .boolean = false } });
            }
            break :blk try ts.parseExpression(line, true);
        } else {
            return self.failAt(line, "autoescape-tag requires true or false");
        };

        try ts.expectEnd(line);

        self.autoescape_depth += 1;
        defer self.autoescape_depth -= 1;

        const body = try self.parseBody(&.{"endautoescape"});
        if (body.end_toks.len != 0)
            return self.failAt(body.end_line, "endautoescape-tag takes no arguments");

        try out.append(self.arena, .{
            .autoescape = .{
                .enabled = enabled,
                .body = body.nodes,
                .line = line,
            },
        });
    }
};

pub fn mentionsName(nodes: []const Node, name: []const u8) bool {
    for (nodes) |n| if (nodeMentions(n, name)) return true;
    return false;
}

pub fn nodeMentions(n: Node, name: []const u8) bool {
    return switch (n) {
        .text => false,
        .output => |o| exprMentions(o.expr, name),
        .do => |d| exprMentions(d.expr, name),
        .if_ => |b| exprMentions(b.cond, name) or mentionsName(b.body, name) or mentionsName(b.orelse_, name),
        .case_ => |b| blk: {
            for (b.branches) |a| {
                if (mentionsName(a.body, name)) break :blk true;
                for (a.values) |v| if (exprMentions(v, name)) break :blk true;
            }
            break :blk (exprMentions(b.expr, name) or mentionsName(b.else_body, name));
        },
        .for_ => |f| exprMentions(f.iterable, name) or
            (f.cond != null and exprMentions(f.cond.?, name)) or
            mentionsName(f.body, name) or mentionsName(f.empty, name),
        .while_ => |w| exprMentions(w.cond, name) or mentionsName(w.body, name),
        .continue_ => false,
        .break_ => false,
        .set => |st| exprMentions(st.expr, name),
        .set_block => |sb| mentionsName(sb.body, name) or (sb.filter != null and exprMentions(sb.filter.?, name)),
        .filter_block => |fb| exprMentions(fb.filter, name) or mentionsName(fb.body, name),
        .with => |w| blk: {
            for (w.assignments) |a| if (exprMentions(a.expr, name)) break :blk true;
            break :blk mentionsName(w.body, name);
        },
        .autoescape => |a| exprMentions(a.enabled, name) or mentionsName(a.body, name),
        .extends => |e| exprMentions(e.name, name),
        .include => |i| exprMentions(i.names, name),
        .includes => |i| blk: {
            if (exprMentions(i.names, name)) break :blk true;
            for (i.blocks) |block| {
                if (mentionsName(block.body, name)) break :blk true;
            }
            break :blk false;
        },
        .import => |i| exprMentions(i.name, name),
        .from_import => |i| exprMentions(i.template, name),
        .render => |r| exprMentions(r.name, name),
        .call_block => |c| exprMentions(c.call, name),
        else => false,
    };
}

pub fn argsMention(a: ast.Args, name: []const u8) bool {
    for (a.positional) |p| if (exprMentions(p, name)) return true;
    for (a.keyword) |k| if (exprMentions(k.value, name)) return true;
    if (a.star) |e| if (exprMentions(e, name)) return true;
    if (a.dstar) |e| if (exprMentions(e, name)) return true;
    return false;
}

pub fn exprMentions(e: *const Expr, name: []const u8) bool {
    return switch (e.*) {
        .literal => false,
        .name => |n| mem.eql(u8, n, name),
        .list, .tuple => |items| blk: {
            for (items) |i| if (exprMentions(i, name)) break :blk true;
            break :blk false;
        },
        .dict => |entries| blk: {
            for (entries) |en| if (exprMentions(en.key, name) or exprMentions(en.value, name)) break :blk true;
            break :blk false;
        },
        .getattr => |g| exprMentions(g.obj, name),
        .getitem => |g| exprMentions(g.obj, name) or exprMentions(g.index, name),
        .slice => |s| exprMentions(s.obj, name) or
            (s.start != null and exprMentions(s.start.?, name)) or
            (s.stop != null and exprMentions(s.stop.?, name)) or
            (s.step != null and exprMentions(s.step.?, name)),
        .binop => |b| exprMentions(b.lhs, name) or exprMentions(b.rhs, name),
        .neg, .pos, .not => |inner| exprMentions(inner, name),
        .compare => |c| blk: {
            if (exprMentions(c.first, name)) break :blk true;
            for (c.links) |l| if (exprMentions(l.right, name)) break :blk true;
            break :blk false;
        },
        .logical => |l| exprMentions(l.lhs, name) or exprMentions(l.rhs, name),
        .cond => |c| exprMentions(c.then, name) or exprMentions(c.cond, name) or
            (c.otherwise != null and exprMentions(c.otherwise.?, name)),
        .filter => |f| exprMentions(f.input, name) or argsMention(f.args, name),
        .do_test => |t| exprMentions(t.input, name) or argsMention(t.args, name),
        .call => |c| exprMentions(c.callee, name) or argsMention(c.args, name),
        .method => |m| exprMentions(m.obj, name) or argsMention(m.args, name),
    };
}

/// A cursor over one tag's tokens plus the whole expression grammar.
pub const Stream = struct {
    toks: []const Token,
    i: usize = 0,
    p: *Parser,

    pub fn peek(self: *Stream) ?Token {
        return if (self.i < self.toks.len) self.toks[self.i] else null;
    }

    pub fn peekAt(self: *Stream, n: usize) ?Token {
        return if (self.i + n < self.toks.len) self.toks[self.i + n] else null;
    }

    pub fn next(self: *Stream) ?Token {
        if (self.i >= self.toks.len) return null;
        defer self.i += 1;
        return self.toks[self.i];
    }

    pub fn eat(self: *Stream, k: lex.Kind) bool {
        if (self.peek()) |t| if (t.kind == k) {
            self.i += 1;
            return true;
        };
        return false;
    }

    pub fn eatName(self: *Stream, n: []const u8) bool {
        if (self.peek()) |t| if (t.isName(n)) {
            self.i += 1;
            return true;
        };
        return false;
    }

    pub fn expect(self: *Stream, k: lex.Kind, line: usize, comptime msg: []const u8) Error!Token {
        if (self.peek()) |t| {
            if (t.kind == k) {
                self.i += 1;
                return t;
            }
            return self.p.failAtCol(t.line, t.col, msg);
        }
        return self.p.failAt(line, msg);
    }

    pub fn expects(self: *Stream, ks: []const lex.Kind, line: usize, comptime msg: []const u8) Error!Token {
        if (self.peek()) |t| {
            for (ks) |k| if (t.kind == k) {
                self.i += 1;
                return t;
            };

            return self.p.failAtCol(t.line, t.col, msg);
        }

        return self.p.failAt(line, msg);
    }

    pub fn expectEnd(self: *Stream, line: usize) Error!void {
        if (self.i != self.toks.len) {
            const t = self.toks[self.i];
            return self.p.failAtCol(line, t.col, "trailing tokens in tag");
        }
    }

    pub fn dupe(self: *Stream, e: Expr) Error!*const Expr {
        return self.p.dupe(e);
    }

    pub fn nest(self: *Stream, line: usize) Error!void {
        return self.p.nest(line);
    }

    pub fn unnest(self: *Stream) void {
        self.p.unnest();
    }

    /// A left-nested *chain* — `a|f|g|h`, `1+1+1+1`, `a.b.c.d` — costs the
    /// parser no stack at all, because the loops that build it are iterative.
    /// It still costs one level of **tree** per link, and the tree is what
    /// `Renderer.eval` and `exprMentions` descend recursively. So each link is
    /// charged a level here and every level a chain took is released together
    /// when the function that built it returns: siblings do not accumulate,
    /// but a path from the root does.
    pub fn nestLink(self: *Stream, held: *usize, line: usize) Error!void {
        try self.nest(line);
        held.* += 1;
    }

    pub fn release(self: *Stream, held: usize) void {
        self.p.release(held);
    }

    pub fn parseTarget(self: *Stream, line: usize, allow_attr_or_item: bool) Error!ast.Target {
        const paren = self.eat(.lparen);
        var names: std.ArrayList([]const u8) = .empty;
        while (true) {
            const t = self.peek() orelse return self.p.failAt(line, "expected an assignment target");
            if (t.kind != .name) return self.p.failAt(line, "assignment target must be a name");
            _ = self.next();

            if (allow_attr_or_item and names.items.len == 0) {
                if (self.peek()) |sk| {
                    // for attr set
                    if (sk.kind == .dot) {
                        _ = self.next();

                        const attr = try self.expect(.name, line, "expected an attribute name after `.`");
                        if (paren) _ = self.eat(.rparen);

                        return .{ .attr = .{ .object = t.text, .name = attr.text } };
                    }

                    // for item set, {% set a['x'] = .. %}
                    if (sk.kind == .lbracket) {
                        _ = self.next();

                        const item = try self.expects(&.{
                            .name,    .string,
                            .integer, .float,
                        }, line, "expected an item name after `[`");

                        if (!self.eat(.rbracket)) {
                            return self.p.failAt(line, "right bracket must set");
                        }

                        var name_val: ast.ItemName = .none;
                        switch (item.kind) {
                            .name, .string => {
                                name_val = .{ .text = item.text };
                            },
                            .integer => {
                                name_val = .{ .int = item.int };
                            },
                            .float => {
                                name_val = .{ .float = item.float };
                            },
                            else => {},
                        }

                        if (paren) _ = self.eat(.rparen);
                        return .{ .item = .{ .object = t.text, .name = name_val } };
                    }
                }
            }

            try names.append(self.p.arena, t.text);
            if (self.eat(.comma)) continue;
            break;
        }
        if (paren) _ = try self.expect(.rparen, line, "expected `)` closing the target list");
        if (names.items.len == 1) return .{ .name = names.items[0] };
        return .{ .tuple = names.items };
    }

    /// Top level of `{{ … }}` and of `{% set x = … %}`: a bare comma list is a
    /// tuple here, unlike inside a subexpression.
    pub fn parseTupleTop(self: *Stream, line: usize) Error!*const Expr {
        const first = try self.parseExpression(line, true);
        if (self.peek() == null or self.peek().?.kind != .comma) return first;
        var items: std.ArrayList(*const Expr) = .empty;
        try items.append(self.p.arena, first);
        while (self.eat(.comma)) {
            if (self.peek() == null) break;
            try items.append(self.p.arena, try self.parseExpression(line, true));
        }
        return self.dupe(.{ .tuple = items.items });
    }

    pub fn parseExpression(self: *Stream, line: usize, with_condexpr: bool) Error!*const Expr {
        if (with_condexpr) return self.parseCondExpr(line);
        return self.parseOr(line);
    }

    pub fn parseCondExpr(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var e = try self.parseOr(line);
        while (self.eatName("if")) {
            try self.nestLink(&held, line);
            const cond = try self.parseOr(line);
            var otherwise: ?*const Expr = null;
            if (self.eatName("else")) otherwise = try self.parseCondExpr(line);
            e = try self.dupe(.{ .cond = .{ .then = e, .cond = cond, .otherwise = otherwise } });
        }
        return e;
    }

    pub fn parseOr(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var lhs = try self.parseAnd(line);
        while (self.eatName("or")) {
            try self.nestLink(&held, line);
            const rhs = try self.parseAnd(line);
            lhs = try self.dupe(.{ .logical = .{ .op = .@"or", .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    pub fn parseAnd(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var lhs = try self.parseNot(line);
        while (self.eatName("and")) {
            try self.nestLink(&held, line);
            const rhs = try self.parseNot(line);
            lhs = try self.dupe(.{ .logical = .{ .op = .@"and", .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    pub fn parseNot(self: *Stream, line: usize) Error!*const Expr {
        if (self.eatName("not")) {
            try self.nest(line);
            defer self.unnest();
            const inner = try self.parseNot(line);
            return self.dupe(.{ .not = inner });
        }
        return self.parseCompare(line);
    }

    pub fn parseCompare(self: *Stream, line: usize) Error!*const Expr {
        const first = try self.parseMath1(line);
        var links: std.ArrayList(ast.CompareLink) = .empty;
        while (true) {
            const t = self.peek() orelse break;
            var op: value.CmpOp = undefined;
            if (t.kind == .eq) {
                op = .eq;
            } else if (t.kind == .ne) {
                op = .ne;
            } else if (t.kind == .lt) {
                op = .lt;
            } else if (t.kind == .le) {
                op = .le;
            } else if (t.kind == .gt) {
                op = .gt;
            } else if (t.kind == .ge) {
                op = .ge;
            } else if (t.isName("in")) {
                op = .in;
            } else if (t.isName("not") and self.peekAt(1) != null and self.peekAt(1).?.isName("in")) {
                op = .not_in;
                self.i += 1;
            } else break;
            self.i += 1;
            const right = try self.parseMath1(line);
            try links.append(self.p.arena, .{ .op = op, .right = right });
        }
        if (links.items.len == 0) return first;
        return self.dupe(.{ .compare = .{ .first = first, .links = links.items } });
    }

    pub fn parseMath1(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var lhs = try self.parseConcat(line);
        while (self.peek()) |t| {
            const op: value.BinOp = switch (t.kind) {
                .add => .add,
                .sub => .sub,
                else => break,
            };
            self.i += 1;
            try self.nestLink(&held, line);
            const rhs = try self.parseConcat(line);
            lhs = try self.dupe(.{ .binop = .{ .op = op, .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    pub fn parseConcat(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var lhs = try self.parseMath2(line);
        while (self.eat(.tilde)) {
            try self.nestLink(&held, line);
            const rhs = try self.parseMath2(line);
            lhs = try self.dupe(.{ .binop = .{ .op = .concat, .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    pub fn parseMath2(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var lhs = try self.parsePow(line);
        while (self.peek()) |t| {
            const op: value.BinOp = switch (t.kind) {
                .mul => .mul,
                .div => .div,
                .floordiv => .floordiv,
                .mod => .mod,
                else => break,
            };
            self.i += 1;
            try self.nestLink(&held, line);
            const rhs = try self.parsePow(line);
            lhs = try self.dupe(.{ .binop = .{ .op = op, .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    pub fn parsePow(self: *Stream, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var lhs = try self.parseUnary(line, true);
        while (self.eat(.pow)) {
            try self.nestLink(&held, line);
            const rhs = try self.parseUnary(line, true);
            lhs = try self.dupe(.{ .binop = .{ .op = .pow, .lhs = lhs, .rhs = rhs } });
        }
        return lhs;
    }

    pub fn parseUnary(self: *Stream, line: usize, with_filter: bool) Error!*const Expr {
        var node: *const Expr = undefined;
        if (self.eat(.sub)) {
            try self.nest(line);
            defer self.unnest();
            node = try self.dupe(.{ .neg = try self.parseUnary(line, false) });
        } else if (self.eat(.add)) {
            try self.nest(line);
            defer self.unnest();
            node = try self.dupe(.{ .pos = try self.parseUnary(line, false) });
        } else {
            node = try self.parsePrimary(line);
        }
        node = try self.parsePostfix(node, line);
        if (with_filter) node = try self.parseFilterExpr(node, line);
        return node;
    }

    pub fn parsePrimary(self: *Stream, line: usize) Error!*const Expr {
        const t = self.peek() orelse return self.p.failAt(line, "unexpected end of expression");
        switch (t.kind) {
            .name => {
                self.i += 1;
                if (mem.eql(u8, t.text, "true") or mem.eql(u8, t.text, "True"))
                    return self.dupe(.{ .literal = .{ .boolean = true } });
                if (mem.eql(u8, t.text, "false") or mem.eql(u8, t.text, "False"))
                    return self.dupe(.{ .literal = .{ .boolean = false } });
                if (mem.eql(u8, t.text, "none") or mem.eql(u8, t.text, "None"))
                    return self.dupe(.{ .literal = .none });
                return self.dupe(.{ .name = t.text });
            },
            .string => {
                // Adjacent string literals concatenate, as in Python.
                var buf: std.ArrayList(u8) = .empty;
                try buf.appendSlice(self.p.arena, t.text);
                self.i += 1;
                while (self.peek()) |n| {
                    if (n.kind != .string) break;
                    try buf.appendSlice(self.p.arena, n.text);
                    self.i += 1;
                }
                return self.dupe(.{ .literal = Value.fromString(buf.items) });
            },
            .integer => {
                self.i += 1;
                return self.dupe(.{ .literal = .{ .integer = t.int } });
            },
            .float => {
                self.i += 1;
                return self.dupe(.{ .literal = .{ .float = t.float } });
            },
            .lparen => {
                self.i += 1;
                if (self.eat(.rparen)) return self.dupe(.{ .tuple = &.{} });
                try self.nest(line);
                defer self.unnest();
                const inner = try self.parseParenTuple(line);
                _ = try self.expect(.rparen, line, "expected `)`");
                return inner;
            },
            .lbracket => {
                self.i += 1;
                try self.nest(line);
                defer self.unnest();
                var items: std.ArrayList(*const Expr) = .empty;
                while (!self.eat(.rbracket)) {
                    if (items.items.len != 0) _ = try self.expect(.comma, line, "expected `,` in list literal");
                    if (self.eat(.rbracket)) break;
                    try items.append(self.p.arena, try self.parseExpression(line, true));
                }
                return self.dupe(.{ .list = items.items });
            },
            .lbrace => {
                self.i += 1;
                try self.nest(line);
                defer self.unnest();
                var entries: std.ArrayList(ast.DictEntry) = .empty;
                while (!self.eat(.rbrace)) {
                    if (entries.items.len != 0) _ = try self.expect(.comma, line, "expected `,` in dict literal");
                    if (self.eat(.rbrace)) break;
                    const k = try self.parseExpression(line, true);
                    _ = try self.expect(.colon, line, "expected `:` in dict literal");
                    const v = try self.parseExpression(line, true);
                    try entries.append(self.p.arena, .{ .key = k, .value = v });
                }
                return self.dupe(.{ .dict = entries.items });
            },
            else => return self.p.failAt(line, "unexpected token in expression"),
        }
    }

    /// Inside `(` `)`: a comma makes a tuple, a lone expression stays itself.
    pub fn parseParenTuple(self: *Stream, line: usize) Error!*const Expr {
        const first = try self.parseExpression(line, true);
        if (self.peek() == null or self.peek().?.kind != .comma) return first;
        var items: std.ArrayList(*const Expr) = .empty;
        try items.append(self.p.arena, first);
        while (self.eat(.comma)) {
            if (self.peek() != null and self.peek().?.kind == .rparen) break;
            try items.append(self.p.arena, try self.parseExpression(line, true));
        }
        return self.dupe(.{ .tuple = items.items });
    }

    pub fn parsePostfix(self: *Stream, start: *const Expr, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var node = start;
        while (self.peek()) |t| {
            switch (t.kind) {
                .dot => {
                    self.i += 1;
                    try self.nestLink(&held, line);
                    const n = self.next() orelse return self.p.failAt(line, "expected a name after `.`");
                    const attr: []const u8 = switch (n.kind) {
                        .name => n.text,
                        // `a.0` is legal and means `a[0]`.
                        .integer => blk: {
                            const idx = try self.dupe(.{ .literal = .{ .integer = n.int } });
                            node = try self.dupe(.{ .getitem = .{ .obj = node, .index = idx } });
                            break :blk "";
                        },
                        else => return self.p.failAt(line, "expected a name after `.`"),
                    };
                    if (attr.len == 0) continue;
                    if (self.peek() != null and self.peek().?.kind == .lparen) {
                        const args = try self.parseCallArgs(line);
                        node = try self.dupe(.{ .method = .{ .obj = node, .name = attr, .args = args, .line = line } });
                    } else {
                        node = try self.dupe(.{ .getattr = .{ .obj = node, .name = attr } });
                    }
                },
                .lbracket => {
                    self.i += 1;
                    try self.nestLink(&held, line);
                    node = try self.parseSubscript(node, line);
                },
                .lparen => {
                    try self.nestLink(&held, line);
                    const args = try self.parseCallArgs(line);
                    node = try self.dupe(.{ .call = .{ .callee = node, .args = args, .line = line } });
                },
                else => break,
            }
        }
        return node;
    }

    pub fn parseSubscript(self: *Stream, obj: *const Expr, line: usize) Error!*const Expr {
        try self.nest(line);
        defer self.unnest();
        var start: ?*const Expr = null;
        if (self.peek() != null and self.peek().?.kind != .colon)
            start = try self.parseExpression(line, true);
        if (self.eat(.rbracket)) {
            if (start) |s| return self.dupe(.{ .getitem = .{ .obj = obj, .index = s } });
            return self.p.failAt(line, "empty subscript");
        }
        _ = try self.expect(.colon, line, "expected `:` or `]` in subscript");
        var stop: ?*const Expr = null;
        var step: ?*const Expr = null;
        if (self.peek() != null and self.peek().?.kind != .colon and self.peek().?.kind != .rbracket)
            stop = try self.parseExpression(line, true);
        if (self.eat(.colon)) {
            if (self.peek() != null and self.peek().?.kind != .rbracket)
                step = try self.parseExpression(line, true);
        }
        _ = try self.expect(.rbracket, line, "expected `]` closing the slice");
        return self.dupe(.{ .slice = .{ .obj = obj, .start = start, .stop = stop, .step = step } });
    }

    pub fn parseCallArgs(self: *Stream, line: usize) Error!ast.Args {
        _ = try self.expect(.lparen, line, "expected `(`");
        try self.nest(line);
        defer self.unnest();
        var positional: std.ArrayList(*const Expr) = .empty;
        var keyword: std.ArrayList(ast.Kwarg) = .empty;
        var star: ?*const Expr = null;
        var dstar: ?*const Expr = null;
        const bad = "invalid syntax for function call expression";
        while (!self.eat(.rparen)) {
            if (positional.items.len + keyword.items.len != 0 or star != null or dstar != null)
                _ = try self.expect(.comma, line, "expected `,` between arguments");
            if (self.eat(.rparen)) break;
            const t = self.peek() orelse return self.p.failAt(line, "unterminated argument list");
            // Jinja2's parse_call_args: one `*` (before any `**`), one `**`
            // (last); keywords may follow `*xs`, positionals may not.
            if (t.kind == .mul) {
                if (star != null or dstar != null) return self.p.failAt(line, bad);
                self.i += 1;
                star = try self.parseExpression(line, true);
            } else if (t.kind == .pow) {
                if (dstar != null) return self.p.failAt(line, bad);
                self.i += 1;
                dstar = try self.parseExpression(line, true);
            } else if (t.kind == .name and self.peekAt(1) != null and self.peekAt(1).?.kind == .assign) {
                if (dstar != null) return self.p.failAt(line, bad);
                for (keyword.items) |k|
                    if (std.mem.eql(u8, k.name, t.text)) return self.p.failAt(line, "keyword argument repeated");
                self.i += 2;
                const v = try self.parseExpression(line, true);
                try keyword.append(self.p.arena, .{ .name = t.text, .value = v });
            } else {
                if (keyword.items.len != 0)
                    return self.p.failAt(line, "positional argument after a keyword argument");
                if (star != null or dstar != null) return self.p.failAt(line, bad);
                try positional.append(self.p.arena, try self.parseExpression(line, true));
            }
        }
        return .{ .positional = positional.items, .keyword = keyword.items, .star = star, .dstar = dstar };
    }

    /// `| filter` and `is test`, the tightest-binding postfix layer.
    pub fn parseFilterExpr(self: *Stream, start: *const Expr, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var node = start;
        while (self.peek()) |t| {
            if (t.kind == .pipe) {
                try self.nestLink(&held, line);
                node = try self.parseOneFilter(node, line);
            } else if (t.isName("is")) {
                self.i += 1;
                try self.nestLink(&held, line);
                node = try self.parseTest(node, line);
            } else if (t.kind == .lparen) {
                try self.nestLink(&held, line);
                const args = try self.parseCallArgs(line);
                node = try self.dupe(.{ .call = .{ .callee = node, .args = args, .line = line } });
            } else break;
        }
        return node;
    }

    pub fn parseFilterChain(self: *Stream, start: *const Expr, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        var node = start;
        while (self.peek() != null and self.peek().?.kind == .pipe) {
            try self.nestLink(&held, line);
            node = try self.parseOneFilter(node, line);
        }
        return node;
    }

    /// `{% filter name(…) | other %}` — the leading `|` is implicit.
    pub fn parseFilterChainBare(self: *Stream, start: *const Expr, line: usize) Error!*const Expr {
        var held: usize = 0;
        defer self.release(held);
        const name = try self.expect(.name, line, "expected a filter name");
        try self.nestLink(&held, line);
        var node = try self.finishFilter(start, name, line);
        while (self.peek() != null and self.peek().?.kind == .pipe) {
            try self.nestLink(&held, line);
            node = try self.parseOneFilter(node, line);
        }
        return node;
    }

    pub fn parseOneFilter(self: *Stream, input: *const Expr, line: usize) Error!*const Expr {
        _ = try self.expect(.pipe, line, "expected `|`");
        const name = try self.expect(.name, line, "expected a filter name after `|`");
        return self.finishFilter(input, name, line);
    }

    pub fn finishFilter(self: *Stream, input: *const Expr, name: Token, line: usize) Error!*const Expr {
        if (!self.p.registry.hasFilter(self.p.registry.ctx, name.text))
            return self.p.failAt(line, "unknown filter — every filter name is resolved at compile time (see README's filter table)");
        var args: ast.Args = .{};
        if (self.peek() != null and self.peek().?.kind == .lparen) args = try self.parseCallArgs(line);
        return self.dupe(.{ .filter = .{ .input = input, .name = name.text, .args = args, .line = line } });
    }

    pub fn parseTest(self: *Stream, input: *const Expr, line: usize) Error!*const Expr {
        const negated = self.eatName("not");
        const name_tok = self.next() orelse return self.p.failAt(line, "expected a test name after `is`");
        if (name_tok.kind != .name) return self.p.failAt(line, "expected a test name type after `is`");
        var name = name_tok.text;
        // `is not none` reads as the `none` test, negated; `x is none` as itself.
        if (!self.p.registry.hasTest(self.p.registry.ctx, name)) {
            if (mem.eql(u8, name, "None")) {
                name = "none";
            } else {
                return self.p.failAt(line, "unknown test — every test name is resolved at compile time");
            }
        }
        var args: ast.Args = .{};
        if (self.peek() != null and self.peek().?.kind == .lparen) {
            args = try self.parseCallArgs(line);
        } else if (self.peek()) |t| {
            const takes_arg = switch (t.kind) {
                .name => !(t.isName("else") or t.isName("or") or t.isName("and") or t.isName("if") or t.isName("is")),
                .string, .integer, .float, .lbracket, .lbrace => true,
                else => false,
            };
            if (takes_arg) {
                const arg = try self.parsePrimary(line);
                const full = try self.parsePostfix(arg, line);
                const one = try self.p.arena.alloc(*const Expr, 1);
                one[0] = full;
                args = .{ .positional = one };
            }
        }
        return self.dupe(.{ .do_test = .{
            .input = input,
            .name = name,
            .args = args,
            .negated = negated,
            .line = line,
        } });
    }
};
