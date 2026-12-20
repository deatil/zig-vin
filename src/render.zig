const std = @import("std");
const Io = std.Io;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const mem = std.mem;

const consts = @import("consts.zig");
const ast = @import("ast.zig");
const value = @import("value.zig");
const args_mod = @import("args.zig");
const diags = @import("diag.zig");
const errors = @import("errors.zig");
const loader_mod = @import("loader.zig");
const parser = @import("parser.zig");

const Value = value.Value;
const Expr = ast.Expr;
const Node = ast.Node;
const Diagnostic = diags.Diagnostic;

pub const Error = errors.Error;

pub const UndefinedPolicy = enum {
    /// Any *use* of an undefined value is an error, including rendering it.
    /// The default here, and a deliberate divergence from the reference
    strict,
    /// The reference implementation's default `Undefined`: renders as the empty
    /// string and is falsey, but errors on attribute access, iteration and
    /// arithmetic.
    lenient,
};

/// How the renderer reaches the environment's filter/test registries without
/// this file depending on the environment.
pub const Lookup = struct {
    ctx: *const anyopaque,
    filter: *const fn (ctx: *const anyopaque, name: []const u8) ?consts.FilterFn,
    test_fn: *const fn (ctx: *const anyopaque, name: []const u8) ?consts.TestFn,
    global: *const fn (ctx: *const anyopaque, name: []const u8) ?consts.GlobalFn,
    method: *const fn (ctx: *const anyopaque, name: []const u8) ?consts.MethodFn,
    global_value: *const fn (ctx: *const anyopaque, name: []const u8) ?Value,
    /// Where `{% extends %}`/`{% include %}`/`{% import %}` get their bytes.
    /// `null` makes every composition tag `error.NoLoader` — a template that
    /// names another template on an environment with no loader is a mistake
    /// worth reporting, not something to render around.
    loader: ?loader_mod.Loader = null,
    /// Compiles loaded source into a tree using the render arena. Owned by the
    /// environment so this file never has to know about filter registries.
    compile: *const fn (
        ctx: *const anyopaque,
        arena: Allocator,
        source: []const u8,
        diag: *Diagnostic,
    ) parser.Error!ast.Parsed,
};

/// A scope. Held by POINTER everywhere (`[]const *Frame`), never by value: a
/// macro closes over the frames it was defined in, and a hash map copied by
/// value would be left pointing at freed storage the moment the original grew.
pub const Frame = std.StringArrayHashMapUnmanaged(Value);

/// One loaded, compiled template.
pub const Unit = struct {
    name: []const u8,
    parsed: ast.Parsed,
};

/// The templates whose blocks resolve together, most derived first.
pub const Chain = std.ArrayList(*Unit);
pub const empty_chain: Chain = .empty;

/// The scope a macro carries with it, allocated in the render arena so it
/// outlives the statement that created it. `render.zig` owns every cast of
/// `value.MacroRef.impl` to this type.
pub const MacroImpl = struct {
    def: *const ast.MacroDef,
    /// The frame stack visible to the body, innermost last.
    captured: []const *Frame,
    /// Whether the render context is still visible. `{% import %}` without
    /// context hides it; a locally defined macro keeps it.
    keep_context: bool,
    /// The chain of the template the macro is written in: `self` in its body
    /// is that template's, not the caller's.
    chain: *const Chain,
    /// A block rendered through `self.name()` — it must not be re-entered as a
    /// chain block, and it has no parameters.
    block: ?BlockFrame = null,
    block_body: ?[]const Node = null,
    /// Which template defined this macro.
    template_name: []const u8 = "",
};

/// The state a `{% for … recursive %}` body needs so `loop()` can re-enter it.
pub const RecursiveLoop = struct {
    def: ast.For,
    captured: []const *Frame,
    keep_context: bool,
    ae: bool,
    chain: *const Chain,
    prelude: bool,
};

/// A macro with no parameters and no body of its own — the shape `self.x()`
/// needs, where the body comes from `MacroImpl.block_body`.
pub const empty_macro_def: ast.MacroDef = .{ .name = "block", .params = &.{}, .body = &.{} };

/// One entry of the block-resolution stack, so `{{ super() }}` knows which
/// definition it is standing on.
pub const BlockFrame = struct {
    name: []const u8,
    /// Index into `chain` of the definition currently rendering.
    chain_index: usize,
};

pub const Options = struct {
    /// HTML-escape every rendered value that is not marked safe. Explicit in
    /// both directions; there is no per-extension guessing.
    autoescape: bool = false,
    undefined_policy: UndefinedPolicy = .strict,
    /// A ceiling on rendered bytes, so a runaway loop fails loudly rather than
    /// eating the machine.
    max_output_bytes: usize = 64 << 20,
    /// How deeply templates may nest through `{% extends %}`, `{% include %}`
    /// and `{% import %}` combined. A cycle in the inheritance chain is caught
    /// exactly by its names; this bounds everything else.
    max_template_depth: usize = 32,
    /// How deeply macros (and `{% call %}` bodies, and `loop()`) may nest.
    max_call_depth: usize = 64,
    /// How many distinct templates one render may load.
    max_templates: usize = 256,
    /// Maximum number of iterations for one `{% while %}` tag.
    max_while_iterations: usize = 1_000_000,
    /// Set a template name
    template_name: []const u8 = "<string>",
};

pub fn render(
    arena: Allocator,
    io: Io,
    parsed: ast.Parsed,
    context: Value,
    opts: Options,
    lookup: Lookup,
    out: *Writer,
    diag: *Diagnostic,
) Error!void {
    var tw: TemplateWriter = .{ .inner = out, .limit = opts.max_output_bytes };
    var r: Renderer = .{
        .arena = arena,
        .io = io,
        .ae = opts.autoescape,
        .opts = opts,
        .lookup = lookup,
        .out = &tw,
        .diag = diag,
        .context = context,
    };

    const entry = try arena.create(Unit);
    entry.* = .{ .name = opts.template_name, .parsed = parsed };
    try r.pushFrame();
    try r.renderUnit(entry);
}

/// Enforces `max_output_bytes`. Not a `std.Io.Writer` implementation — the
/// renderer only ever appends whole slices, so a two-method shim is enough and
/// avoids a vtable in the hot path.
pub const TemplateWriter = args_mod.TemplateWriter;

pub const Renderer = struct {
    arena: Allocator,
    io: Io,
    ae: bool,
    opts: Options,
    lookup: Lookup,
    out: *TemplateWriter,
    diag: *Diagnostic,
    context: Value,
    frames: std.ArrayList(*Frame) = .empty,
    /// Bound while a `{% filter %}`/`{% set %}` block's chain is evaluated.
    block_input: ?Value = null,
    /// The inheritance chain, most-derived first. Empty until a unit renders.
    chain: *const Chain = &empty_chain,
    /// Which block definitions are currently on the stack, for `super()`.
    block_stack: std.ArrayList(BlockFrame) = .empty,
    /// How many loop scopes are currently active for break/continue.
    loop_depth: usize = 0,
    /// Per-render template cache: a name is loaded and compiled at most once.
    cache: std.StringHashMapUnmanaged(*Unit) = .empty,
    template_depth: usize = 0,
    call_depth: usize = 0,
    loads: usize = 0,
    /// Set while a child template's top-level nodes run for their side effects
    /// only — output goes nowhere and block positions are skipped.
    prelude: bool = false,
    /// Lazily built `self` object.
    self_ns: ?*value.Namespace = null,
    /// Set by an `{% extends %}` node during a prelude pass.
    pending_parent: ?[]const u8 = null,
    /// The `{% call %}` body waiting to be handed to the macro being invoked.
    pending_caller: ?Value = null,
    /// True while an `{% import %}`ed template runs, so macros defined there
    /// do not capture the importing render's context.
    in_module: bool = false,
    /// for set context value
    environments: std.StringHashMapUnmanaged(Value) = .empty,
    /// The template currently being rendered, used to stamp macro origin.
    current_template: ?*Unit = null,
    /// Slot overrides active for the current `{% includes %}` render.
    include_blocks: []const ast.BlockDef = &.{},
    /// Tracks active block() calls so recursive calls fail instead of looping forever.
    block_call_stack: std.ArrayList([]const u8) = .empty,

    pub fn fail(self: *Renderer, line: usize, comptime fmt: []const u8, args: anytype, e: Error) Error {
        self.diag.set(line, fmt, args);
        return e;
    }

    pub fn failInTemplate(self: *Renderer, template_name: []const u8, err: Error) Error {
        const info = self.diag.message();
        if (mem.startsWith(u8, info, "in template")) return err;

        const msg = try self.arena.dupe(u8, info);
        self.diag.set(self.diag.line, "in template '{s}': {s}", .{ template_name, msg });
        return err;
    }

    pub fn newFrame(self: *Renderer) Error!*Frame {
        const f = try self.arena.create(Frame);
        f.* = .empty;
        return f;
    }

    pub fn pushFrame(self: *Renderer) Error!void {
        try self.frames.append(self.arena, try self.newFrame());
    }

    pub fn pop(self: *Renderer) void {
        _ = self.frames.pop();
    }

    pub fn define(self: *Renderer, name: []const u8, v: Value) Error!void {
        try self.frames.items[self.frames.items.len - 1].put(self.arena, name, v);
    }

    pub fn resolve(self: *Renderer, name: []const u8) Value {
        var i = self.frames.items.len;
        while (i > 0) {
            i -= 1;
            if (self.frames.items[i].get(name)) |v| return v;
        }

        switch (self.context) {
            .map => |m| if (m.get(name)) |v| return v,
            .namespace => |ns| if (ns.get(name)) |v| return v,
            else => {},
        }

        // Get setting global value
        if (self.lookup.global_value(self.lookup.ctx, name)) |v| {
            return v;
        }

        if (mem.eql(u8, name, "self")) {
            if (self.selfObject()) |ns| return .{ .namespace = ns } else |_| {}
        }

        return .{ .undef = .{ .name = name } };
    }

    /// Swap in a whole new scope stack — what a macro call, an `{% import %}`
    /// and a non-`scoped` block all need. The caller restores.
    pub fn swapFrames(self: *Renderer, frames: std.ArrayList(*Frame)) std.ArrayList(*Frame) {
        const old = self.frames;
        self.frames = frames;
        return old;
    }

    pub fn framesFrom(self: *Renderer, captured: []const *Frame) Error!std.ArrayList(*Frame) {
        var list: std.ArrayList(*Frame) = .empty;
        try list.appendSlice(self.arena, captured);
        try list.append(self.arena, try self.newFrame());
        return list;
    }

    pub fn renderNodes(self: *Renderer, nodes: []const Node) Error!void {
        for (nodes) |n| try self.renderNode(n);
    }

    pub fn renderNode(self: *Renderer, n: Node) Error!void {
        switch (n) {
            .text => |t| if (!self.prelude) try self.out.writeAll(t),
            .output => |o| {
                // In a child template's prelude, output is suppressed and the
                // expression is not evaluated at all — the reference discards
                // everything outside a block, and evaluating it anyway would
                // invent errors a real render never sees.
                if (self.prelude) return;
                const v = try self.eval(o.expr, o.line);
                try self.emit(v, o.line);
            },
            .if_ => |b| {
                if (try self.truthy(b.cond, 0)) try self.renderNodes(b.body) else try self.renderNodes(b.orelse_);
            },
            .case_ => |c| try self.renderCase(c),
            .for_ => |f| try self.renderFor(f),
            .while_ => |w| try self.renderWhile(w),
            .continue_ => |c| {
                if (self.loop_depth == 0) {
                    return self.fail(c.line, "continue outside of a loop", .{}, error.TemplateSyntaxError);
                }

                return error.LoopContinue;
            },
            .break_ => |c| {
                if (self.loop_depth == 0) {
                    return self.fail(c.line, "break outside of a loop", .{}, error.TemplateSyntaxError);
                }

                return error.LoopBreak;
            },
            .set => |s| {
                const v = try self.eval(s.expr, 0);
                try self.assign(s.target, v, 0);
            },
            .set_block => |s| {
                const v = blk: {
                    // Its text is wanted even where the top level prints nothing.
                    const saved_prelude = self.prelude;
                    self.prelude = false;
                    defer self.prelude = saved_prelude;
                    break :blk try self.captureBlock(s.body, s.filter);
                };
                try self.assign(s.target, v, 0);
            },
            .filter_block => |fb| {
                const v = try self.captureBlock(fb.body, fb.filter);
                try self.emit(v, 0);
            },
            .with => |wth| {
                try self.pushFrame();
                defer self.pop();
                for (wth.assignments) |a| {
                    const v = try self.eval(a.expr, 0);
                    try self.assign(a.target, v, 0);
                }
                try self.renderNodes(wth.body);
            },
            .do => |d| _ = try self.eval(d.expr, d.line),
            .extends => |e| {
                const name = try self.eval(e.name, e.line);
                self.pending_parent = try self.templateName(name, e.line);
                self.prelude = true;
            },
            .block => |b| {
                if (self.prelude) return;
                try self.renderBlockNamed(b.name, b.line);
            },
            .include => |i| try self.renderInclude(i),
            .includes => |i| try self.renderIncludes(i),
            .import => |i| {
                const ns = try self.importModule(i.name, i.with_context, i.line);
                try self.define(i.target, .{ .namespace = ns });
            },
            .from_import => |i| {
                const ns = try self.importModule(i.template, i.with_context, i.line);
                for (i.names) |alias| {
                    // A name the module does not define is undefined, not an
                    // error — verified against the reference.
                    try self.define(alias.as, ns.get(alias.name) orelse .{ .undef = .{ .name = alias.name } });
                }
            },
            .render => |r| try self.renderRender(r),
            .macro => |m| try self.define(m.def.name, try self.makeMacro(m.def, null)),
            .call_block => |c| try self.renderCallBlock(c),
            .generic => |g| try self.renderGeneric(g),
            .autoescape => |a| {
                const enabled = try self.truthy(a.enabled, a.line);
                const saved = self.ae;
                self.ae = enabled;
                defer self.ae = saved;
                try self.pushFrame();
                defer self.pop();
                try self.renderNodes(a.body);
            },
        }
    }

    pub fn templateName(self: *Renderer, v: Value, line: usize) Error![]const u8 {
        if (v == .undef) return self.fail(line, "template name '{s}' is undefined", .{v.undef.name}, error.UndefinedValue);
        if (v != .string) return self.fail(line, "a template name must be a string, not {s}", .{v.typeName()}, error.TypeMismatch);
        return v.string.bytes;
    }

    /// Load + compile `name`, or null when the loader has no such template.
    /// Cached for the whole render, so a template included in a loop compiles
    /// once and a diamond inheritance graph loads each side once.
    pub fn loadUnit(self: *Renderer, name: []const u8, line: usize) Error!?*Unit {
        if (self.cache.get(name)) |u| return u;
        const ldr = self.lookup.loader orelse
            return self.fail(line, "'{s}' cannot be loaded: this environment has no loader", .{name}, error.NoLoader);
        if (self.loads >= self.opts.max_templates)
            return self.fail(line, "this render has already loaded {d} templates", .{self.loads}, error.TooDeep);

        const source = ldr.load(ldr.ctx, self.arena, name) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.LoaderFailed => return self.fail(line, "the loader refused or failed on '{s}'", .{name}, error.LoaderFailed),
        } orelse return null;

        self.loads += 1;
        const parsed = self.lookup.compile(self.lookup.ctx, self.arena, source, self.diag) catch {
            return self.failInTemplate(name, error.TemplateSyntaxError);
        };

        const u = try self.arena.create(Unit);
        u.* = .{ .name = try self.arena.dupe(u8, name), .parsed = parsed };
        try self.cache.put(self.arena, u.name, u);
        return u;
    }

    pub fn requireUnit(self: *Renderer, name: []const u8, line: usize) Error!*Unit {
        return (try self.loadUnit(name, line)) orelse
            self.fail(line, "template '{s}' not found", .{name}, error.TemplateNotFound);
    }

    /// Render one template as the entry of its own inheritance chain.
    ///
    /// A template that extends does not render its own body: its top-level
    /// nodes run once for their side effects (a `{% set %}` there IS visible to
    /// the blocks — verified against the reference), output suppressed, and the
    /// chain's ROOT-most template is what actually produces bytes, with block
    /// positions resolving to the most derived definition.
    pub fn renderUnit(self: *Renderer, entry: *Unit) Error!void {
        if (self.template_depth >= self.opts.max_template_depth)
            return self.fail(0, "template nesting deeper than {d}", .{self.opts.max_template_depth}, error.TooDeep);
        self.template_depth += 1;
        defer self.template_depth -= 1;

        const saved_chain = self.chain;
        const saved_template = self.current_template;
        const saved_prelude = self.prelude;
        const saved_parent = self.pending_parent;

        self.prelude = false;
        defer {
            self.chain = saved_chain;
            self.current_template = saved_template;
            self.prelude = saved_prelude;
            self.pending_parent = saved_parent;
        }

        if (entry.parsed.extends == null) {
            const one = try self.arena.create(Chain);
            one.* = .empty;
            try one.append(self.arena, entry);
            self.chain = one;
            self.current_template = entry;
            return self.renderNodes(entry.parsed.nodes);
        }

        const chain = try self.arena.create(Chain);
        chain.* = .empty;
        try chain.append(self.arena, entry);
        self.chain = chain;

        var cur = entry;
        while (cur.parsed.extends != null) {
            self.prelude = false;
            self.current_template = cur;
            self.pending_parent = null;
            self.renderNodes(cur.parsed.nodes) catch |err| {
                return self.failInTemplate(cur.name, err);
            };

            const parent_name = self.pending_parent orelse return;
            self.pending_parent = null;

            for (chain.items) |seen| if (mem.eql(u8, seen.name, parent_name))
                return self.fail(0, "inheritance cycle: '{s}' is already in the chain", .{parent_name}, error.TemplateCycle);
            if (chain.items.len >= self.opts.max_template_depth)
                return self.fail(0, "inheritance chain longer than {d}", .{self.opts.max_template_depth}, error.TooDeep);

            const parent = try self.requireUnit(parent_name, 0);
            try chain.append(self.arena, parent);
            cur = parent;
        }

        self.prelude = false;
        self.current_template = cur;
        self.renderNodes(cur.parsed.nodes) catch |err| {
            return self.failInTemplate(cur.name, err);
        };
    }

    /// The most derived definition of `name`, as an index into `chain`.
    pub fn resolveBlock(self: *Renderer, name: []const u8, from: usize) ?struct { idx: usize, def: ast.BlockDef } {
        var i = from;
        while (i < self.chain.items.len) : (i += 1) {
            for (self.chain.items[i].parsed.blocks) |b| {
                if (mem.eql(u8, b.name, name)) return .{ .idx = i, .def = b };
            }
        }
        return null;
    }

    pub fn renderBlockNamed(self: *Renderer, name: []const u8, line: usize) Error!void {
        for (self.include_blocks) |block| {
            if (mem.eql(u8, block.name, name))
                return self.renderNodes(block.body);
        }

        const found = self.resolveBlock(name, 0) orelse return;
        try self.renderBlockDef(name, found.idx, found.def, line);
    }

    pub fn renderBlockDef(self: *Renderer, name: []const u8, idx: usize, def: ast.BlockDef, line: usize) Error!void {
        if (def.required)
            return self.fail(line, "required block '{s}' was not overridden by a derived template", .{name}, error.BlockError);

        try self.block_stack.append(self.arena, .{ .name = name, .chain_index = idx });
        defer _ = self.block_stack.pop();

        if (def.scoped) {
            // `scoped` is the opt-in that lets the body see the enclosing
            // loop's variables.
            try self.pushFrame();
            defer self.pop();
            return self.renderNodes(def.body) catch |err| {
                return self.failInTemplate(self.chain.items[idx].name, err);
            };
        }

        // Without it a block sees only template-level names — which is why a
        // block inside a `{% for %}` cannot read the loop variable.
        var sub: std.ArrayList(*Frame) = .empty;
        try sub.append(self.arena, self.frames.items[0]);
        try sub.append(self.arena, try self.newFrame());
        const saved = self.swapFrames(sub);
        defer _ = self.swapFrames(saved);

        self.renderNodes(def.body) catch |err| {
            return self.failInTemplate(self.chain.items[idx].name, err);
        };
    }

    /// `{{ super() }}` — the next definition of the block currently rendering.
    pub fn doSuper(self: *Renderer, line: usize) Error!Value {
        return self.doSuperN(1, line);
    }

    /// `levels` definitions up: 1 is `super()`, 2 is `super.super()`.
    pub fn doSuperN(self: *Renderer, levels: usize, line: usize) Error!Value {
        if (self.block_stack.items.len == 0)
            return self.fail(line, "super() outside a block", .{}, error.BlockError);
        const top = self.block_stack.items[self.block_stack.items.len - 1];
        var found = self.resolveBlock(top.name, top.chain_index + 1) orelse
            return self.fail(line, "super() in block '{s}' has no parent definition", .{top.name}, error.BlockError);
        for (1..levels) |_| {
            found = self.resolveBlock(top.name, found.idx + 1) orelse
                return self.fail(line, "super.super() in block '{s}' has no definition that far up", .{top.name}, error.BlockError);
        }

        var aw: std.Io.Writer.Allocating = .init(self.arena);
        var sub: TemplateWriter = .{ .inner = &aw.writer, .limit = self.out.limit, .written = self.out.written };
        const saved = self.out;
        self.out = &sub;
        self.renderBlockDef(top.name, found.idx, found.def, line) catch |e| {
            self.out = saved;
            return e;
        };
        self.out = saved;
        self.out.written = sub.written;
        return .{ .string = .{ .bytes = aw.written(), .safe = self.ae } };
    }

    /// `self` — every block of the current chain as a callable, resolved the
    /// same way a block position resolves.
    pub fn selfObject(self: *Renderer) Error!*value.Namespace {
        if (self.self_ns) |ns| return ns;
        const ns = try self.arena.create(value.Namespace);
        ns.* = .{};
        for (self.chain.items) |u| {
            for (u.parsed.blocks) |b| {
                if (ns.get(b.name) != null) continue;
                const found = self.resolveBlock(b.name, 0) orelse continue;
                const impl = try self.arena.create(MacroImpl);
                impl.* = .{
                    .def = &empty_macro_def,
                    .captured = try self.arena.dupe(*Frame, self.frames.items[0..1]),
                    .keep_context = true,
                    .chain = self.chain,
                    .block = .{ .name = b.name, .chain_index = found.idx },
                    .block_body = found.def.body,
                };
                try ns.set(self.arena, b.name, .{ .macro = .{ .name = b.name, .impl = impl } });
            }
        }
        self.self_ns = ns;
        return ns;
    }

    pub fn loadIncludedUnit(
        self: *Renderer,
        names_expr: *const Expr,
        ignore_missing: bool,
        line: usize,
    ) Error!?*Unit {
        const v = try self.eval(names_expr, line);
        const candidates: []const Value = switch (v) {
            .list, .tuple => |items| items,
            else => blk: {
                const one = try self.arena.alloc(Value, 1);
                one[0] = v;
                break :blk one;
            },
        };

        for (candidates) |candidate| {
            const name = try self.templateName(candidate, line);
            if (try self.loadUnit(name, line)) |unit| return unit;
        }

        if (ignore_missing) return null;
        return self.fail(line, "none of the included templates could be loaded", .{}, error.TemplateNotFound);
    }

    /// `{% include %}` keeps its original behavior and never applies slots.
    pub fn renderInclude(self: *Renderer, i: ast.Include) Error!void {
        const unit = (try self.loadIncludedUnit(
            i.names,
            i.ignore_missing,
            i.line,
        )) orelse return;

        const saved_blocks = self.include_blocks;
        self.include_blocks = &.{};
        defer self.include_blocks = saved_blocks;

        try self.renderNested(unit, i.with_context);
    }

    /// `{% includes %}` renders with its own block-slot overrides.
    pub fn renderIncludes(self: *Renderer, i: ast.Includes) Error!void {
        const unit = (try self.loadIncludedUnit(
            i.names,
            i.ignore_missing,
            i.line,
        )) orelse return;

        const saved_blocks = self.include_blocks;
        self.include_blocks = i.blocks;
        defer self.include_blocks = saved_blocks;

        try self.renderNested(unit, i.with_context);
    }

    /// Render `unit` inside the current render. With context it sees everything
    /// currently in scope (including loop variables) but its own `{% set %}`s
    /// do not leak back; without context it starts from nothing at all — not
    /// even the render context, which the reference also hides.
    pub fn renderNested(self: *Renderer, unit: *Unit, with_context: bool) Error!void {
        const saved_ctx = self.context;
        const saved_self = self.self_ns;
        const saved_ae = self.ae;
        defer {
            self.context = saved_ctx;
            self.self_ns = saved_self;
            self.ae = saved_ae;
        }
        self.self_ns = null;
        self.ae = self.opts.autoescape;

        var frames: std.ArrayList(*Frame) = .empty;
        if (with_context) {
            try frames.appendSlice(self.arena, self.frames.items);
        } else {
            self.context = .{ .map = .{ .pairs = &.{} } };
        }
        try frames.append(self.arena, try self.newFrame());
        const saved = self.swapFrames(frames);
        defer _ = self.swapFrames(saved);

        self.renderUnit(unit) catch |err| return self.failInTemplate(unit.name, err);
    }

    /// `{% import %}` / `{% from … import … %}` — run a template for its
    /// definitions, discard its output, and hand back its namespace.
    pub fn importModule(self: *Renderer, name_expr: *const Expr, with_context: bool, line: usize) Error!*value.Namespace {
        const name = try self.templateName(try self.eval(name_expr, line), line);
        const unit = try self.requireUnit(name, line);

        const module_frame = try self.newFrame();
        if (with_context) {
            // A snapshot, not a live view: the reference passes the context at
            // import time, so a `{% set %}` after the import is not visible.
            switch (self.context) {
                .map => |m| for (m.pairs) |pr| switch (pr.key) {
                    .string => |k| try module_frame.put(self.arena, k.bytes, pr.value),
                    else => {},
                },
                .namespace => |ns| for (ns.pairs.items) |pr| switch (pr.key) {
                    .string => |k| try module_frame.put(self.arena, k.bytes, pr.value),
                    else => {},
                },
                else => {},
            }
            for (self.frames.items) |f| {
                var it = f.iterator();
                while (it.next()) |e| try module_frame.put(self.arena, e.key_ptr.*, e.value_ptr.*);
            }
        }

        var frames: std.ArrayList(*Frame) = .empty;
        try frames.append(self.arena, module_frame);

        const saved_ctx = self.context;
        const saved_module = self.in_module;
        const saved_self = self.self_ns;
        self.context = .{ .map = .{ .pairs = &.{} } };
        self.in_module = true;
        self.self_ns = null;
        const saved_frames = self.swapFrames(frames);

        var aw: Writer.Allocating = .init(self.arena);
        var sink: TemplateWriter = .{ .inner = &aw.writer, .limit = self.out.limit };
        const saved_out = self.out;
        self.out = &sink;

        const result = self.renderUnit(unit);

        self.out = saved_out;
        _ = self.swapFrames(saved_frames);
        self.context = saved_ctx;
        self.in_module = saved_module;
        self.self_ns = saved_self;
        result catch |err| return self.failInTemplate(unit.name, err);

        const ns = try self.arena.create(value.Namespace);
        ns.* = .{};
        var it = module_frame.iterator();
        while (it.next()) |e| try ns.set(self.arena, e.key_ptr.*, e.value_ptr.*);
        return ns;
    }

    pub fn renderRender(self: *Renderer, r: ast.Render) Error!void {
        const name_value = try self.eval(r.name, r.line);
        const name = try self.templateName(name_value, r.line);

        const unit = try self.loadUnit(name, r.line) orelse {
            if (r.ignore_missing) return;
            return self.fail(r.line, "template '{s}' not found", .{name}, error.TemplateNotFound);
        };

        const passed_values = try self.arena.alloc(Value, r.assignments.len);
        for (r.assignments, 0..) |assignment, i| {
            passed_values[i] = try self.eval(assignment.expr, r.line);
        }

        if (r.loop) |loop| {
            const iterable = try self.eval(loop.iterable, r.line);
            const items = try value.iterate(self.arena, iterable);

            for (items) |item| {
                try self.renderRenderOnce(
                    unit,
                    r,
                    passed_values,
                    loop.target,
                    item,
                );
            }
        } else {
            try self.renderRenderOnce(unit, r, passed_values, null, null);
        }
    }

    pub fn renderRenderOnce(
        self: *Renderer,
        unit: *Unit,
        r: ast.Render,
        passed_values: []const Value,
        loop_target: ?[]const u8,
        loop_item: ?Value,
    ) Error!void {
        const saved_ctx = self.context;
        const saved_self = self.self_ns;
        const saved_ae = self.ae;
        defer {
            self.context = saved_ctx;
            self.self_ns = saved_self;
            self.ae = saved_ae;
        }

        self.context = .{ .map = .{ .pairs = &.{} } };
        self.self_ns = null;
        self.ae = self.opts.autoescape;

        const child_frame = try self.newFrame();

        if (loop_target) |target| {
            try child_frame.put(self.arena, target, loop_item.?);
        }

        for (r.assignments, passed_values) |assignment, passed_value| {
            switch (assignment.target) {
                .name => |key| try child_frame.put(self.arena, key, passed_value),
                else => return self.fail(r.line, "render `with` arguments must be variable names", .{}, error.BadArgument),
            }
        }

        var child_frames: std.ArrayList(*Frame) = .empty;
        try child_frames.append(self.arena, child_frame);

        const saved_frames = self.swapFrames(child_frames);
        defer _ = self.swapFrames(saved_frames);

        self.renderUnit(unit) catch |err| return self.failInTemplate(unit.name, err);
    }

    pub fn makeMacro(self: *Renderer, def: *const ast.MacroDef, block_body: ?[]const Node) Error!Value {
        const impl = try self.arena.create(MacroImpl);
        const template_name = if (self.current_template) |ct| ct.name else "<string>";
        impl.* = .{
            .def = def,
            // The frames are captured by POINTER, so a macro defined before a
            // later `{% set %}` still sees it — which is what the reference
            // does.
            .captured = try self.arena.dupe(*Frame, self.frames.items),
            .keep_context = !self.in_module,
            .chain = self.chain,
            .block_body = block_body,
            .template_name = template_name,
        };
        return .{ .macro = .{ .name = def.name, .impl = impl } };
    }

    pub fn callMacro(self: *Renderer, ref: value.MacroRef, args: args_mod.Args, line: usize) Error!Value {
        const impl: *const MacroImpl = @ptrCast(@alignCast(ref.impl));
        const def = impl.def;

        if (self.call_depth >= self.opts.max_call_depth)
            return self.fail(line, "macro/loop recursion deeper than {d} — '{s}'", .{ self.opts.max_call_depth, ref.name }, error.TooDeep);
        self.call_depth += 1;
        defer self.call_depth -= 1;

        const supplied_caller = self.pending_caller;
        self.pending_caller = null;
        if (supplied_caller != null and !def.uses_caller and impl.block_body == null)
            return self.fail(line, "macro '{s}' does not use caller(), so it cannot take a {{% call %}} body", .{ref.name}, error.BadCall);

        const frames = try self.framesFrom(impl.captured);
        const params_frame = frames.items[frames.items.len - 1];
        if (impl.block) |b| try self.block_stack.append(self.arena, b);

        const saved_ctx = self.context;
        const saved_chain = self.chain;
        const saved_prelude = self.prelude;
        const saved_self = self.self_ns;
        const saved_ae = self.ae;

        if (!def.in_autoescape_region) self.ae = self.opts.autoescape;
        if (!impl.keep_context) self.context = .{ .map = .{ .pairs = &.{} } };
        self.chain = impl.chain;
        self.prelude = false;
        self.self_ns = null;

        const saved_frames = self.swapFrames(frames);

        defer {
            _ = self.swapFrames(saved_frames);
            if (impl.block != null) _ = self.block_stack.pop();
            self.context = saved_ctx;
            self.chain = saved_chain;
            self.prelude = saved_prelude;
            self.self_ns = saved_self;
            self.ae = saved_ae;
        }

        if (impl.block_body == null) try self.bindMacroArgs(def, params_frame, args, ref.name, line);
        if (supplied_caller) |c| try params_frame.put(self.arena, "caller", c);

        var aw: Writer.Allocating = .init(self.arena);
        var sink: TemplateWriter = .{ .inner = &aw.writer, .limit = self.out.limit, .written = self.out.written };
        const saved_out = self.out;
        self.out = &sink;
        const body = impl.block_body orelse def.body;
        const result = self.renderNodes(body);
        self.out = saved_out;
        self.out.written = sink.written;
        result catch |err| return self.failInTemplate(impl.template_name, err);

        return .{ .string = .{ .bytes = aw.written(), .safe = saved_ae } };
    }

    pub fn bindMacroArgs(
        self: *Renderer,
        def: *const ast.MacroDef,
        frame: *Frame,
        args: args_mod.Args,
        name: []const u8,
        line: usize,
    ) Error!void {
        const used_kw = try self.arena.alloc(bool, args.kw.len);
        @memset(used_kw, false);

        for (def.params, 0..) |p, i| {
            var bound: ?Value = null;
            if (i < args.pos.len) {
                bound = args.pos[i];
            } else {
                for (args.kw, 0..) |k, ki| {
                    if (mem.eql(u8, k.name, p.name)) {
                        bound = k.value;
                        used_kw[ki] = true;
                        break;
                    }
                }
            }
            if (bound == null and p.default != null) bound = try self.eval(p.default.?, line);
            // A parameter with no argument and no default is undefined, not an
            // error — the reference renders it as empty under its default
            // policy rather than refusing the call.
            try frame.put(self.arena, p.name, bound orelse .{ .undef = .{ .name = p.name } });
        }

        if (args.pos.len > def.params.len) {
            if (!def.catch_varargs)
                return self.fail(line, "macro '{s}' takes at most {d} positional argument(s)", .{ name, def.params.len }, error.BadCall);
            try frame.put(self.arena, "varargs", .{ .tuple = args.pos[def.params.len..] });
        } else if (def.catch_varargs) {
            try frame.put(self.arena, "varargs", .{ .tuple = &.{} });
        }

        var extra: std.ArrayList(value.Pair) = .empty;
        for (args.kw, 0..) |k, ki| {
            if (used_kw[ki]) continue;
            try extra.append(self.arena, .{ .key = Value.fromString(k.name), .value = k.value });
        }
        if (extra.items.len != 0 and !def.catch_kwargs)
            return self.fail(line, "macro '{s}' got an unexpected keyword argument '{s}'", .{ name, extra.items[0].key.string.bytes }, error.BadCall);
        if (def.catch_kwargs) try frame.put(self.arena, "kwargs", .{ .map = .{ .pairs = extra.items } });
    }

    pub fn renderCallBlock(self: *Renderer, c: ast.CallBlock) Error!void {
        const caller_macro = try self.makeMacro(&c.caller, null);
        const saved = self.pending_caller;
        self.pending_caller = caller_macro;
        defer self.pending_caller = saved;
        const v = try self.eval(c.call, c.line);
        try self.emit(v, c.line);
    }

    /// The text of `body` as a value, passed through `filter`. The body has a
    /// scope of its own, which the filter's arguments still see.
    pub fn captureBlock(self: *Renderer, body: []const Node, filter: ?*const Expr) Error!Value {
        try self.pushFrame();
        defer self.pop();
        
        var aw: std.Io.Writer.Allocating = .init(self.arena);
        var sub: TemplateWriter = .{ .inner = &aw.writer, .limit = self.out.limit };
        const saved = self.out;
        self.out = &sub;
        const result = self.renderNodes(body);
        self.out = saved;
        try result;
        const text: Value = .{ .string = .{ .bytes = aw.written(), .safe = self.ae } };
        return if (filter) |f| self.evalWithBlockInput(f, text) else text;
    }

    pub fn evalWithBlockInput(self: *Renderer, chain: *const Expr, input: Value) Error!Value {
        const saved = self.block_input;
        self.block_input = input;
        defer self.block_input = saved;
        return self.eval(chain, 0);
    }

    pub fn renderGeneric(self: *Renderer, g: ast.Generic) Error!void {
        var ctx = self.newCtx();
        g.render(g.ctx, &ctx, self.out) catch |err| {
            if (self.diag.len > 0) {
                const msg = try self.diag.getMessage(self.arena);
                return self.fail(g.line, "render invalid tag `{s}`: {s}", .{ g.name, msg }, err);
            }

            return self.fail(g.line, "render invalid tag `{s}`", .{g.name}, err);
        };
    }

    pub fn renderCase(self: *Renderer, c: ast.Case) Error!void {
        const target = try self.eval(c.expr, c.line);

        for (c.branches) |branch| {
            for (branch.values) |value_expr| {
                const v = try self.eval(value_expr, c.line);
                if (value.valueEql(target, v)) {
                    try self.renderNodes(branch.body);
                    return;
                }
            }
        }

        if (c.else_body.len != 0) {
            try self.renderNodes(c.else_body);
        }
    }

    pub fn renderFor(self: *Renderer, f: ast.For) Error!void {
        const seq_val = try self.eval(f.iterable, 0);
        if (seq_val == .undef and self.opts.undefined_policy == .strict)
            return self.fail(0, "'{s}' is undefined", .{seq_val.undef.name}, error.UndefinedValue);
        // Verified against the reference: its default `Undefined` iterates as
        // EMPTY rather than raising, unlike attribute access on it.
        const raw: []const Value = if (seq_val == .undef) &.{} else try value.iterate(self.arena, seq_val);

        try self.pushFrame();
        defer self.pop();

        var items: []const Value = raw;
        if (f.cond) |c| {
            var kept: std.ArrayList(Value) = .empty;
            for (raw) |item| {
                try self.bindTarget(f.target, item);
                if (try self.truthy(c, 0)) try kept.append(self.arena, item);
            }
            items = kept.items;
        }

        if (items.len == 0) {
            try self.renderNodes(f.empty);
            return;
        }
        try self.runLoop(f, items, 0);
    }

    pub fn renderWhile(self: *Renderer, w: ast.While) Error!void {
        const saved_loop_depth = self.loop_depth;
        self.loop_depth += 1;
        defer self.loop_depth = saved_loop_depth;

        var iterations: usize = 0;
        while (true) {
            if (!try self.truthy(w.cond, w.line)) return;
            if (iterations >= self.opts.max_while_iterations) {
                return self.fail(w.line, "`while` loop exceeded {d} iterations", .{
                    self.opts.max_while_iterations,
                }, error.LoopLimitExceeded);
            }
            iterations += 1;

            self.renderNodes(w.body) catch |err| switch (err) {
                error.LoopContinue => continue,
                error.LoopBreak => return,
                else => return err,
            };
        }
    }

    /// One level of a loop. `depth` is non-zero only for a `recursive` loop
    /// re-entered through `loop()`.
    pub fn runLoop(self: *Renderer, f: ast.For, items: []const Value, depth: usize) Error!void {
        const loop = try self.arena.create(value.Loop);
        loop.* = .{ .items = items, .depth0 = depth };

        if (f.recursive) {
            const rec = try self.arena.create(RecursiveLoop);
            rec.* = .{
                .def = f,
                .captured = try self.arena.dupe(*Frame, self.frames.items),
                .keep_context = !self.in_module,
                .ae = self.ae,
                .chain = self.chain,
                .prelude = self.prelude,
            };
            loop.rec = rec;
        }

        try self.define("loop", .{ .loop = loop });

        const saved_loop_depth = self.loop_depth;
        self.loop_depth += 1;
        defer self.loop_depth = saved_loop_depth;

        for (items, 0..) |item, i| {
            loop.index0 = i;
            try self.bindTarget(f.target, item);
            self.renderNodes(f.body) catch |err| switch (err) {
                error.LoopContinue => continue,
                error.LoopBreak => break,
                else => return err,
            };
        }
    }

    /// `{{ loop(children) }}` inside a `{% for … recursive %}` body.
    pub fn recurseLoop(self: *Renderer, l: *value.Loop, args: args_mod.Args, line: usize) Error!Value {
        const rec_def: *const RecursiveLoop = @ptrCast(@alignCast(l.rec orelse
            return self.fail(line, "loop() is only callable inside a `{{% for … recursive %}}` body", .{}, error.NotCallable)));
        if (args.pos.len != 1) return self.fail(line, "loop() takes exactly one sequence", .{}, error.BadCall);
        if (self.call_depth >= self.opts.max_call_depth)
            return self.fail(line, "recursive loop deeper than {d}", .{self.opts.max_call_depth}, error.TooDeep);
        self.call_depth += 1;
        defer self.call_depth -= 1;

        const items = try value.iterate(self.arena, args.pos[0]);

        const frames = try self.framesFrom(rec_def.captured);
        const saved_ctx = self.context;
        const saved_ae = self.ae;
        const saved_self = self.self_ns;
        const saved_chain = self.chain;
        const saved_prelude = self.prelude;
        if (!rec_def.keep_context) self.context = .{ .map = .{ .pairs = &.{} } };
        self.ae = rec_def.ae;
        self.chain = rec_def.chain;
        self.prelude = rec_def.prelude;
        self.self_ns = null;
        const saved_frames = self.swapFrames(frames);
        defer {
            _ = self.swapFrames(saved_frames);
            self.context = saved_ctx;
            self.ae = saved_ae;
            self.self_ns = saved_self;
            self.chain = saved_chain;
            self.prelude = saved_prelude;
        }

        var aw: Writer.Allocating = .init(self.arena);
        var sink: TemplateWriter = .{ .inner = &aw.writer, .limit = self.out.limit, .written = self.out.written };
        const saved_out = self.out;
        self.out = &sink;

        const result = if (items.len == 0)
            self.renderNodes(rec_def.def.empty)
        else
            self.runLoop(rec_def.def, items, l.depth0 + 1);

        self.out = saved_out;
        self.out.written = sink.written;
        try result;
        return .{ .string = .{ .bytes = aw.written(), .safe = self.ae } };
    }

    pub fn bindTarget(self: *Renderer, t: ast.Target, item: Value) Error!void {
        switch (t) {
            .name => |n| try self.define(n, item),
            .tuple => |names| {
                const parts = value.iterate(self.arena, item) catch return error.TypeMismatch;
                if (parts.len != names.len) return error.BadArgument;
                for (names, parts) |n, p| try self.define(n, p);
            },
            .attr => return error.BadArgument,
            .item => return error.BadArgument,
        }
    }

    pub fn assign(self: *Renderer, t: ast.Target, v: Value, line: usize) Error!void {
        switch (t) {
            .name, .tuple => try self.bindTarget(t, v),
            .attr => |a| {
                const obj = self.resolve(a.object);
                switch (obj) {
                    .namespace => |n| {
                        try n.set(self.arena, a.name, v);
                    },
                    .callable => |c| {
                        var ctx = self.newCtx();
                        if (c.setAttr) |fn_ptr| {
                            return fn_ptr(c.ctx, &ctx, a.name, v) catch |err| {
                                return self.fail(line, "'{s}' set attr fail", .{a.name}, err);
                            };
                        }
                    },
                    else => {
                        return self.fail(line, "`{s}.{s} = …` needs `{s}` to be a namespace() or setAttr method", .{ a.object, a.name, a.object }, error.TypeMismatch);
                    },
                }
            },
            .item => |i| {
                var idx: Value = undefined;
                switch (i.name) {
                    .text => |new_t| idx = .fromString(new_t),
                    .int => |new_i| idx = .fromInt(new_i),
                    .float => |new_f| idx = .fromFloat(new_f),
                    else => idx = .empty_string,
                }

                const obj = self.resolve(i.object);
                switch (obj) {
                    .namespace => |n| {
                        const idx_str = try value.strAlloc(self.arena, idx);
                        try n.set(self.arena, idx_str, v);
                    },
                    .callable => |c| {
                        var ctx = self.newCtx();
                        if (c.setItem) |fn_ptr| {
                            return fn_ptr(c.ctx, &ctx, idx, v) catch |err| {
                                const idx_str = try value.strAlloc(self.arena, idx);
                                return self.fail(line, "'{s}' set item fail", .{idx_str}, err);
                            };
                        }
                    },
                    else => {
                        const idx_str = try value.strAlloc(self.arena, idx);
                        return self.fail(line, "`{s}.{s} = …` needs `{s}` to be a namespace() or setAttr method", .{ i.object, idx_str, i.object }, error.TypeMismatch);
                    },
                }
            },
        }
    }

    pub fn emit(self: *Renderer, v: Value, line: usize) Error!void {
        if (v == .undef) {
            if (self.opts.undefined_policy == .strict)
                return self.fail(line, "'{s}' is undefined", .{v.undef.name}, error.UndefinedValue);
            return;
        }

        if (!self.ae or (v == .string and v.string.safe)) {
            // A plain string needs no formatting at all — write it straight
            // through, the same short-circuit `value.strAlloc` already takes,
            // instead of copying it into a throwaway arena buffer first.
            if (v == .string) return self.out.writeAll(v.string.bytes);
            var aw: Writer.Allocating = .init(self.arena);
            try value.strTo(&aw.writer, v);
            return self.out.writeAll(aw.written());
        }
        var raw: Writer.Allocating = .init(self.arena);
        try value.strTo(&raw.writer, v);
        var esc: Writer.Allocating = .init(self.arena);
        try value.escapeTo(&esc.writer, raw.written());
        try self.out.writeAll(esc.written());
    }

    pub fn truthy(self: *Renderer, e: *const Expr, line: usize) Error!bool {
        const v = try self.eval(e, line);
        if (v == .undef and self.opts.undefined_policy == .strict)
            return self.fail(line, "'{s}' is undefined", .{v.undef.name}, error.UndefinedValue);
        return v.truthy();
    }

    pub fn eval(self: *Renderer, e: *const Expr, line: usize) Error!Value {
        switch (e.*) {
            .literal => |v| return v,
            .name => |n| {
                if (self.block_input) |bi| {
                    if (mem.eql(u8, n, ast.filter_block_input.name)) return bi;
                }
                return self.resolve(n);
            },
            .list => |items| {
                const out = try self.arena.alloc(Value, items.len);
                for (items, 0..) |it, i| out[i] = try self.eval(it, line);
                return .{ .list = out };
            },
            .tuple => |items| {
                const out = try self.arena.alloc(Value, items.len);
                for (items, 0..) |it, i| out[i] = try self.eval(it, line);
                return .{ .tuple = out };
            },
            .dict => |entries| {
                const pairs = try self.arena.alloc(value.Pair, entries.len);
                for (entries, 0..) |en, i| {
                    pairs[i] = .{ .key = try self.eval(en.key, line), .value = try self.eval(en.value, line) };
                }
                return .{ .map = .{ .pairs = pairs } };
            },
            .getattr => |g| {
                const obj = try self.eval(g.obj, line);
                return self.getAttr(obj, g.name, line);
            },
            .getitem => |g| {
                const obj = try self.eval(g.obj, line);
                const idx = try self.eval(g.index, line);
                return self.getItem(obj, idx, line);
            },
            .slice => |s| return self.evalSlice(s, line),
            .binop => |b| {
                const lhs = try self.eval(b.lhs, line);
                const rhs = try self.eval(b.rhs, line);
                if (b.op == .concat) return value.concat(self.arena, &.{ lhs, rhs }, self.ae);
                return value.binary(self.arena, b.op, lhs, rhs) catch |err| return self.opError(line, err);
            },
            .neg => |inner| {
                const v = try self.eval(inner, line);
                return switch (v) {
                    .integer => |i| .{ .integer = std.math.negate(i) catch return error.OutOfRange },
                    .float => |f| .{ .float = -f },
                    .boolean => |b| .{ .integer = if (b) -1 else 0 },
                    .undef => self.fail(line, "'{s}' is undefined", .{v.undef.name}, error.UndefinedValue),
                    else => error.TypeMismatch,
                };
            },
            .pos => |inner| {
                const v = try self.eval(inner, line);
                return switch (v) {
                    .integer, .float => v,
                    .boolean => |b| .{ .integer = @intFromBool(b) },
                    else => error.TypeMismatch,
                };
            },
            .not => |inner| return .{ .boolean = !(try self.truthy(inner, line)) },
            .compare => |c| {
                var left = try self.eval(c.first, line);
                for (c.links) |lnk| {
                    const right = try self.eval(lnk.right, line);
                    const ok = value.compare(lnk.op, left, right) catch |err| return self.opError(line, err);
                    if (!ok) return .{ .boolean = false };
                    left = right;
                }
                return .{ .boolean = true };
            },
            .logical => |l| {
                // Python semantics: the operand is the result, not a bool.
                const lhs = try self.eval(l.lhs, line);
                const lhs_true = blk: {
                    if (lhs == .undef and self.opts.undefined_policy == .strict)
                        return self.fail(line, "'{s}' is undefined", .{lhs.undef.name}, error.UndefinedValue);
                    break :blk lhs.truthy();
                };
                if (l.op == .@"and") return if (!lhs_true) lhs else self.eval(l.rhs, line);
                return if (lhs_true) lhs else self.eval(l.rhs, line);
            },
            .cond => |c| {
                if (try self.truthy(c.cond, line)) return self.eval(c.then, line);
                if (c.otherwise) |o| return self.eval(o, line);
                return .{ .undef = .{ .name = "the else-less conditional expression" } };
            },
            .filter => |f| {
                const input = try self.eval(f.input, f.line);
                const args = try self.evalArgs(f.args, f.line);
                return self.applyFilter(f.name, input, args, f.line);
            },
            .do_test => |t| {
                const input = try self.eval(t.input, t.line);
                const args = try self.evalArgs(t.args, t.line);
                const fn_ptr = self.lookup.test_fn(self.lookup.ctx, t.name) orelse
                    return self.fail(t.line, "unknown test '{s}'", .{t.name}, error.UnknownFilter);
                var ctx = self.newCtx();
                const res = fn_ptr(&ctx, input, args) catch |err| return self.opError(t.line, err);
                return .{ .boolean = if (t.negated) !res else res };
            },
            .call => |c| return self.evalCall(c),
            .method => |m| {
                // `super.super()`: the receiver chain is `super` itself.
                if (m.args.positional.len == 0 and 
                    m.args.keyword.len == 0 and 
                    m.args.star == null and 
                    m.args.dstar == null and 
                    std.mem.eql(u8, m.name, "super") and
                    self.block_stack.items.len != 0
                ) {
                    if (superDepth(m.obj)) |d| return self.doSuperN(d + 1, m.line);
                }

                const pending = self.pending_caller;
                self.pending_caller = null;

                const obj = try self.eval(m.obj, m.line);
                const args = try self.evalArgs(m.args, m.line);

                self.pending_caller = pending;

                return self.callMethod(obj, m.name, args, m.line);
            },
        }
    }

    pub fn opError(self: *Renderer, line: usize, err: Error) Error {
        if (self.diag.len == 0) self.diag.set(line, "{s}", .{@errorName(err)});
        return err;
    }

    pub fn superDepth(e: *const Expr) ?usize {
        return switch (e.*) {
            .name => |n| if (std.mem.eql(u8, n, "super")) 1 else null,
            .getattr => |g| if (std.mem.eql(u8, g.name, "super")) (superDepth(g.obj) orelse return null) + 1 else null,
            else => null,
        };
    }

    pub fn evalArgs(self: *Renderer, a: ast.Args, line: usize) Error!args_mod.Args {
        var pos: std.ArrayList(Value) = .empty;
        for (a.positional) |p| try pos.append(self.arena, try self.eval(p, line));
        if (a.star) |e| {
            const v = try self.eval(e, line);
            const items: []const Value = if (v == .undef and self.opts.undefined_policy != .strict)
                &.{}
            else
                value.iterate(self.arena, v) catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    else => return self.fail(line, "value after * must be an iterable", .{}, error.BadCall),
                };
            try pos.appendSlice(self.arena, items);
        }
        var kw: std.ArrayList(args_mod.Kwarg) = .empty;
        for (a.keyword) |k| try kw.append(self.arena, .{ .name = k.name, .value = try self.eval(k.value, line) });
        if (a.dstar) |e| {
            const v = try self.eval(e, line);
            if (v != .map) return self.fail(line, "argument after ** must be a mapping", .{}, error.BadCall);
            for (v.map.pairs) |p| {
                if (p.key != .string) return self.fail(line, "keywords must be strings", .{}, error.BadCall);
                const name = p.key.string.bytes;
                for (kw.items) |k| if (std.mem.eql(u8, k.name, name))
                    return self.fail(line, "got multiple values for keyword argument '{s}'", .{name}, error.BadCall);
                try kw.append(self.arena, .{ .name = name, .value = p.value });
            }
        }
        return .{ .pos = pos.items, .kw = kw.items };
    }

    // Execute node to writer
    pub fn executeNode(self: *Renderer, nodes: []const Node, writer: *Writer) Error!void {
        var capture: TemplateWriter = .{
            .inner = writer,
            .limit = self.out.limit,
        };

        const previous_out = self.out;
        self.out = &capture;

        self.renderNodes(nodes) catch {
            self.out = previous_out;
            return error.TemplateSyntaxError;
        };

        self.out = previous_out;
    }

    pub fn newCtx(self: *Renderer) args_mod.Ctx {
        return .{
            .arena = self.arena,
            .io = self.io,
            .autoescape = self.ae,
            .diag = self.diag,
            .strict = self.opts.undefined_policy == .strict,
            .user = self,
            .callFilter = callFilterThunk,
            .callTest = callTestThunk,
            .callGlobal = callGlobalThunk,
            .callValue = callValueThunk,
            .hasFilter = hasFilterThunk,
            .hasTest = hasTestThunk,
            .hasGlobal = hasGlobalThunk,
        };
    }

    pub fn callFilterThunk(ctx: *args_mod.Ctx, name: []const u8, input: Value, args: args_mod.Args) Error!Value {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        return self.applyFilter(name, input, args, 0) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UndefinedValue => error.UndefinedValue,
            error.TypeMismatch => error.TypeMismatch,
            error.DivisionByZero => error.DivisionByZero,
            error.OutOfRange => error.OutOfRange,
            error.BadArgument => error.BadArgument,
            error.Unsupported => error.Unsupported,
            // Everything a nested filter can raise that the filter ABI has no
            // word for collapses to BadArgument; the diagnostic already carries
            // the real reason.
            else => error.BadArgument,
        };
    }

    pub fn callTestThunk(ctx: *args_mod.Ctx, name: []const u8, input: Value, args: args_mod.Args) Error!bool {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        const fn_ptr = self.lookup.test_fn(self.lookup.ctx, name) orelse return error.BadArgument;
        var sub = self.newCtx();
        return fn_ptr(&sub, input, args);
    }

    pub fn callGlobalThunk(ctx: *args_mod.Ctx, name: []const u8, args: args_mod.Args) Error!Value {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        const fn_ptr = self.lookup.global(self.lookup.ctx, name) orelse return error.BadArgument;
        var sub = self.newCtx();
        return fn_ptr(&sub, args);
    }

    pub fn hasFilterThunk(ctx: *args_mod.Ctx, name: []const u8) bool {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        return self.lookup.filter(self.lookup.ctx, name) != null;
    }

    pub fn hasTestThunk(ctx: *args_mod.Ctx, name: []const u8) bool {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        return self.lookup.test_fn(self.lookup.ctx, name) != null;
    }

    pub fn hasGlobalThunk(ctx: *args_mod.Ctx, name: []const u8) bool {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        return self.lookup.global(self.lookup.ctx, name) != null;
    }

    pub fn callValueThunk(ctx: *args_mod.Ctx, input: Value, args: args_mod.Args) Error!Value {
        const self: *Renderer = @ptrCast(@alignCast(@constCast(ctx.user)));
        return self.callValue(input, args, 0) catch |e| narrowError(e);
    }

    pub fn applyFilter(self: *Renderer, name: []const u8, input: Value, args: args_mod.Args, line: usize) Error!Value {
        const fn_ptr = self.lookup.filter(self.lookup.ctx, name) orelse
            return self.fail(line, "unknown filter '{s}'", .{name}, error.UnknownFilter);
        var ctx = self.newCtx();
        return fn_ptr(&ctx, input, args) catch |err| {
            if (self.diag.len == 0) self.diag.set(line, "filter '{s}': {s}", .{ name, @errorName(err) });
            return err;
        };
    }

    pub fn evalCall(self: *Renderer, c: anytype) Error!Value {
        const pending = self.pending_caller;
        self.pending_caller = null;

        if (c.callee.* == .name) {
            const name = c.callee.name;
            const args = try self.evalArgs(c.args, c.line);
            self.pending_caller = pending;

            if (self.lookup.global(self.lookup.ctx, name)) |fn_ptr| {
                var ctx = self.newCtx();
                return fn_ptr(&ctx, args) catch |err| {
                    if (self.diag.len > 0) {
                        const msg = try self.diag.getMessage(self.arena);
                        return self.fail(c.line, "'{s}' call fail: {s}", .{ name, msg }, err);
                    }

                    return self.fail(c.line, "'{s}' call fail", .{name}, err);
                };
            }

            if (mem.eql(u8, name, "block")) {
                return self.doBlock(args, c.line);
            }
            if (mem.eql(u8, name, "super") and self.block_stack.items.len != 0) {
                return self.doSuper(c.line);
            }

            const bound = self.resolve(name);
            if (bound == .macro) return self.callMacro(bound.macro, args, c.line);
            if (bound == .callable) {
                const callable = bound.callable;
                var ctx = self.newCtx();

                if (callable.call) |callFn| {
                    return callFn(callable.ctx, &ctx, args) catch |err| {
                        return self.fail(c.line, "'{s}' function call fail", .{name}, err);
                    };
                }
            }
            if (bound == .caller) {
                var ctx = self.newCtx();
                return bound.caller.call(&ctx, args) catch |err| {
                    return self.fail(c.line, "'{s}' function caller fail", .{name}, err);
                };
            }

            if (mem.eql(u8, name, "loop")) return self.recurseLoop(bound.loop, args, c.line);
            if (mem.eql(u8, name, "range")) return self.globalRange(args, c.line);

            return self.fail(c.line, "'{s}' is not callable", .{name}, error.NotCallable);
        }

        // Any other callee expression: `fns[0](1)`, `m['f'](1)`, `(f)(1)`.
        const callee = try self.eval(c.callee, c.line);
        const args = try self.evalArgs(c.args, c.line);
        self.pending_caller = pending;
        return self.callValue(callee, args, c.line);
    }

    /// Call a macro, anything else is not callable.
    pub fn callValue(self: *Renderer, input: Value, args: args_mod.Args, line: usize) Error!Value {
        switch (input) {
            .macro => |m| return self.callMacro(m, args, line),
            .loop => |l| return self.recurseLoop(l, args, line),
            .callable => |c| return self.callCallable(c, args, line),
            .caller => |c| return self.callCaller(c, args, line),
            else => return self.fail(line, "'{s}' object is not callable", .{input.typeName()}, error.NotCallable),
        }
    }

    pub fn callCallable(self: *Renderer, callable: value.Callable, args: args_mod.Args, line: usize) Error!Value {
        if (callable.call) |call_fn| {
            var ctx = self.newCtx();
            return call_fn(callable.ctx, &ctx, args) catch |err| {
                return self.fail(line, "value function call fail", .{}, err);
            };
        }

        return self.fail(line, "value not callable", .{}, error.NotCallable);
    }

    pub fn callCaller(self: *Renderer, caller: value.Caller, args: args_mod.Args, line: usize) Error!Value {
        var ctx = self.newCtx();
        return caller.call(&ctx, args) catch |err| {
            return self.fail(line, "value function caller fail", .{}, err);
        };
    }

    pub fn narrowError(e: Error) Error {
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.UndefinedValue => error.UndefinedValue,
            error.TypeMismatch => error.TypeMismatch,
            error.DivisionByZero => error.DivisionByZero,
            error.OutOfRange => error.OutOfRange,
            error.BadArgument => error.BadArgument,
            error.Unsupported => error.Unsupported,
            error.TooDeep => error.TooDeep,
            error.RenderBudgetExceeded => error.RenderBudgetExceeded,
            error.NotCallable => error.NotCallable,
            else => error.BadArgument,
        };
    }

    pub fn doBlock(self: *Renderer, args: args_mod.Args, line: usize) Error!Value {
        if (args.pos.len != 1 or args.kw.len != 0) {
            return self.fail(line, "block() takes exactly one positional argument", .{}, error.BadArgument);
        }

        if (args.pos[0] != .string) {
            return self.fail(line, "block() name must be a string", .{}, error.TypeMismatch);
        }

        const block_name = args.pos[0].string.bytes;
        for (self.block_call_stack.items) |active_name| {
            if (mem.eql(u8, active_name, block_name)) {
                return self.fail(line, "recursive block('{s}') call", .{block_name}, error.BlockError);
            }
        }

        try self.block_call_stack.append(self.arena, block_name);
        defer _ = self.block_call_stack.pop();

        var aw: Writer.Allocating = .init(self.arena);
        var sink: TemplateWriter = .{
            .inner = &aw.writer,
            .limit = self.out.limit,
            .written = self.out.written,
        };

        const saved_out = self.out;
        self.out = &sink;
        const result = self.renderBlockNamed(block_name, line);
        self.out = saved_out;
        self.out.written = sink.written;

        try result;
        return .{ .string = .{
            .bytes = aw.written(),
            .safe = self.ae,
        } };
    }

    pub fn globalRange(self: *Renderer, args: args_mod.Args, line: usize) Error!Value {
        if (args.pos.len == 0 or args.pos.len > 3) {
            return self.fail(line, "range() args invalid length", .{}, error.BadArgument);
        }
        var start: i64 = 0;
        var stop: i64 = 0;
        var step: i64 = 1;
        const nums = args.pos;
        if (nums.len == 1) {
            stop = try intOf(nums[0]);
        } else {
            start = try intOf(nums[0]);
            stop = try intOf(nums[1]);
            if (nums.len == 3) step = try intOf(nums[2]);
        }
        if (step == 0) {
            return self.fail(line, "range() args invalid run", .{}, error.BadArgument);
        }
        // `stop - start` is a subtraction of two numbers the template or the
        // context supplied, so it is done in `i128`: `range(-2^63, 2^63-1)`
        // overflows `i64` here and the count never reaches the cap below.
        // (The reference raises `OverflowError` on the same input.)
        const span: i128 = @as(i128, stop) - @as(i128, start);
        const st: i128 = step;
        const wanted: i128 = if (step > 0 and span > 0)
            @divTrunc(span + st - 1, st)
        else if (step < 0 and span < 0)
            @divTrunc(-span - st - 1, -st)
        else
            0;
        if (wanted > value.max_items)
            return self.fail(line, "range() of {d} items exceeds the {d}-item cap", .{ wanted, value.max_items }, error.OutOfRange);
        const count: usize = @intCast(wanted);
        const out = try self.arena.alloc(Value, count);
        var v = start;
        for (out) |*slot| {
            slot.* = .{ .integer = v };
            // Saturating for the same reason as `pySlice`: the *last* increment
            // walks one step past the final element, and with `start` near an
            // `i64` end and a large `step` that step leaves the range. No
            // earlier increment can, because `count` proves they land inside.
            v +|= step;
        }
        return .{ .list = out };
    }

    pub fn getAttr(self: *Renderer, obj: Value, name: []const u8, line: usize) Error!Value {
        switch (obj) {
            .undef => return self.fail(line, "'{s}' is undefined, so '.{s}' cannot be read", .{ obj.undef.name, name }, error.UndefinedValue),
            .map => |m| return m.get(name) orelse .{ .undef = .{ .name = name } },
            .namespace => |ns| return ns.get(name) orelse .{ .undef = .{ .name = name } },
            .callable => |c| {
                if (c.getAttr) |fn_ptr| {
                    var ctx = self.newCtx();
                    return fn_ptr(c.ctx, &ctx, name) catch |err| {
                        return self.fail(line, "'{s}' get attr fail", .{name}, err);
                    };
                }

                return .{ .undef = .{ .name = name } };
            },
            .loop => |l| return self.loopAttr(l, name),
            .macro => |m| return self.macroAttr(m, name),
            else => return .{ .undef = .{ .name = name } },
        }
    }

    pub fn macroAttr(self: *Renderer, m: value.MacroRef, name: []const u8) Error!Value {
        const impl: *const MacroImpl = @ptrCast(@alignCast(m.impl));

        if (mem.eql(u8, name, "name")) return Value.fromString(m.name);
        if (mem.eql(u8, name, "template")) return Value.fromString(impl.template_name);
        if (mem.eql(u8, name, "template_name")) return Value.fromString(impl.template_name);

        if (mem.eql(u8, name, "arguments")) {
            const out = try self.arena.alloc(Value, impl.def.params.len);
            for (impl.def.params, 0..) |p, i| out[i] = Value.fromString(p.name);
            return .{ .tuple = out };
        }
        if (mem.eql(u8, name, "catch_varargs")) return .{ .boolean = impl.def.catch_varargs };
        if (mem.eql(u8, name, "catch_kwargs")) return .{ .boolean = impl.def.catch_kwargs };
        if (mem.eql(u8, name, "caller")) return .{ .boolean = impl.def.uses_caller };

        return .{ .undef = .{ .name = name } };
    }

    pub fn loopAttr(self: *Renderer, l: *value.Loop, name: []const u8) Error!Value {
        const len = l.items.len;
        if (mem.eql(u8, name, "index")) return .{ .integer = @intCast(l.index0 + 1) };
        if (mem.eql(u8, name, "index0")) return .{ .integer = @intCast(l.index0) };
        if (mem.eql(u8, name, "revindex")) return .{ .integer = @intCast(len - l.index0) };
        if (mem.eql(u8, name, "revindex0")) return .{ .integer = @intCast(len - l.index0 - 1) };
        if (mem.eql(u8, name, "first")) return .{ .boolean = l.index0 == 0 };
        if (mem.eql(u8, name, "last")) return .{ .boolean = l.index0 + 1 == len };
        if (mem.eql(u8, name, "length")) return .{ .integer = @intCast(len) };
        if (mem.eql(u8, name, "depth")) return .{ .integer = @intCast(l.depth0 + 1) };
        if (mem.eql(u8, name, "depth0")) return .{ .integer = @intCast(l.depth0) };
        if (mem.eql(u8, name, "previtem"))
            return if (l.index0 == 0) .{ .undef = .{ .name = "previtem" } } else l.items[l.index0 - 1];
        if (mem.eql(u8, name, "nextitem"))
            return if (l.index0 + 1 >= len) .{ .undef = .{ .name = "nextitem" } } else l.items[l.index0 + 1];
        _ = self;
        return .{ .undef = .{ .name = name } };
    }

    pub fn getItem(self: *Renderer, obj: Value, idx: Value, line: usize) Error!Value {
        switch (obj) {
            .undef => return self.fail(line, "'{s}' is undefined, so it cannot be subscripted", .{obj.undef.name}, error.UndefinedValue),
            .list, .tuple => |items| {
                const i = pyIndex(idx, items.len) orelse return .{ .undef = .{ .name = "index" } };
                return items[i];
            },
            .string => |s| {
                const cs = try value.chars(self.arena, s);
                const i = pyIndex(idx, cs.len) orelse return .{ .undef = .{ .name = "index" } };
                return cs[i];
            },
            .map => |m| {
                for (m.pairs) |p| if (value.valueEql(p.key, idx)) return p.value;
                return .{ .undef = .{ .name = "key" } };
            },
            .namespace => |ns| {
                for (ns.pairs.items) |p| if (value.valueEql(p.key, idx)) return p.value;
                return .{ .undef = .{ .name = "key" } };
            },
            .loop => |l| {
                if (idx == .string) return self.loopAttr(l, idx.string.bytes);
                return .{ .undef = .{ .name = "key" } };
            },
            .callable => |c| {
                if (c.getItem) |fn_ptr| {
                    var ctx = self.newCtx();

                    var new_idx: Value = undefined;
                    if (idx == .undef) {
                        new_idx = .fromString(idx.undef.name);
                    } else {
                        new_idx = idx;
                    }

                    return fn_ptr(c.ctx, &ctx, new_idx) catch |err| {
                        return self.fail(line, "get item fail", .{}, err);
                    };
                }

                return .{ .undef = .{ .name = "item" } };
            },
            else => return .{ .undef = .{ .name = "item" } },
        }
    }

    pub fn evalSlice(self: *Renderer, s: anytype, line: usize) Error!Value {
        const obj = try self.eval(s.obj, line);
        const start = if (s.start) |e| try self.eval(e, line) else Value.none;
        const stop = if (s.stop) |e| try self.eval(e, line) else Value.none;
        const step = if (s.step) |e| try self.eval(e, line) else Value.none;
        const items: []const Value = switch (obj) {
            .list, .tuple => |l| l,
            .string => |str| try value.chars(self.arena, str),
            .callable => |c| {
                if (c.toSlice) |fn_ptr| {
                    const val = try fn_ptr(c.ctx);
                    return .{ .list = val };
                }

                return Value.none;
            },
            .undef => return self.fail(line, "'{s}' is undefined, so it cannot be sliced", .{obj.undef.name}, error.UndefinedValue),
            else => return error.TypeMismatch,
        };
        const picked = try pySlice(self.arena, items, start, stop, step);
        if (obj == .tuple) return .{ .tuple = picked };
        if (obj == .string) {
            var aw: Writer.Allocating = .init(self.arena);
            for (picked) |c| aw.writer.writeAll(c.string.bytes) catch return error.OutOfMemory;
            return .{ .string = .{ .bytes = aw.written(), .safe = obj.string.safe } };
        }
        return .{ .list = picked };
    }

    pub fn callMethod(self: *Renderer, obj: Value, name: []const u8, args: args_mod.Args, line: usize) Error!Value {
        // `{% import 'm' as m %}{{ m.hello() }}` — the attribute IS the macro.
        switch (obj) {
            .namespace => |ns| if (ns.get(name)) |v| {
                if (v == .macro) return self.callMacro(v.macro, args, line);
            },
            .map => |m| if (m.get(name)) |v| {
                if (v == .macro) return self.callMacro(v.macro, args, line);
            },
            else => {},
        }

        if (obj == .loop) {
            const l = obj.loop;
            if (mem.eql(u8, name, "cycle")) {
                if (args.pos.len == 0) {
                    return self.fail(line, "'{s}' method bad argument", .{name}, error.BadArgument);
                }
                return args.pos[l.index0 % args.pos.len];
            }

            if (mem.eql(u8, name, "join")) {
                if (args.pos.len == 0) {
                    return self.fail(line, "'{s}' method bad argument", .{name}, error.BadArgument);
                }
                if (l.index0 == 0) return Value.empty_string;
                const sep_v = args.get(0, "sep") orelse Value.empty_string;
                return sep_v;
            }

            if (mem.eql(u8, name, "changed")) {
                const prev = l.last_changed;
                const now = try self.arena.dupe(Value, args.pos);
                l.last_changed = now;
                if (prev == null) return .{ .boolean = true };
                if (prev.?.len != now.len) return .{ .boolean = true };
                for (prev.?, now) |a, b| if (!value.valueEql(a, b)) return .{ .boolean = true };
                return .{ .boolean = false };
            }
        }

        if (obj == .callable) {
            const c = obj.callable;

            if (c.callMethod) |call_method| {
                var ctx = self.newCtx();
                return call_method(c.ctx, &ctx, name, args) catch |err| {
                    return self.fail(line, "'{s}' method invalid call", .{name}, err);
                };
            }
        }

        if (self.lookup.method(self.lookup.ctx, name)) |fn_ptr| {
            var ctx = self.newCtx();
            return fn_ptr(&ctx, obj, args) catch |err| {
                if (self.diag.len > 0) {
                    const msg = try self.diag.getMessage(self.arena);
                    return self.fail(line, "'{s}' method call fail: {s}", .{ name, msg }, err);
                }

                return self.fail(line, "'{s}' method call fail", .{name}, err);
            };
        }

        switch (obj) {
            .undef => return error.UndefinedValue,
            .map, .namespace => {
                const pairs: []const value.Pair = switch (obj) {
                    .map => |m| m.pairs,
                    .namespace => |ns| ns.pairs.items,
                    else => unreachable,
                };

                var ctx = self.newCtx();
                if (mem.eql(u8, name, "items")) return args_mod.pairsToList(&ctx, pairs);
                if (mem.eql(u8, name, "keys")) {
                    const out = try self.arena.alloc(Value, pairs.len);
                    for (pairs, 0..) |p, i| out[i] = p.key;
                    return .{ .list = out };
                }
                if (mem.eql(u8, name, "values")) {
                    const out = try self.arena.alloc(Value, pairs.len);
                    for (pairs, 0..) |p, i| out[i] = p.value;
                    return .{ .list = out };
                }
                if (mem.eql(u8, name, "get")) {
                    const key = args.get(0, "key") orelse return error.BadArgument;
                    for (pairs) |p| if (value.valueEql(p.key, key)) return p.value;
                    return args.get(1, "default") orelse .none;
                }
                return error.Unsupported;
            },
            else => {},
        }

        return self.fail(line, "'{s}' objects have no method '{s}' in this module", .{ obj.typeName(), name }, error.NotCallable);
    }
};

pub fn intOf(v: Value) Error!i64 {
    return switch (v) {
        .integer => |i| i,
        .boolean => |b| @intFromBool(b),
        // `range(1e300)` and `[1,2,3][1.0e300:]` reach here. The reference
        // refuses a float in either position (`TypeError`, which `getitem`
        // turns into Undefined for the slice); this module truncates integral
        // floats but names the out-of-range case instead of trapping.
        .float => |f| args_mod.intFromFloatChecked(f),
        else => error.BadArgument,
    };
}

/// Python's negative-index rule; null when out of range (which the caller turns
/// into undefined, as the reference does).
pub fn pyIndex(idx: Value, len: usize) ?usize {
    const i: i64 = switch (idx) {
        .integer => |n| n,
        .boolean => |b| @intFromBool(b),
        else => return null,
    };
    const l: i64 = @intCast(len);
    const eff = if (i < 0) i + l else i;
    if (eff < 0 or eff >= l) return null;
    return @intCast(eff);
}

pub fn clampIndex(i: i64, len: i64) i64 {
    const eff = if (i < 0) i + len else i;
    return @max(0, @min(eff, len));
}

pub fn pySlice(
    arena: Allocator,
    items: []const Value,
    start_v: Value,
    stop_v: Value,
    step_v: Value,
) Error![]const Value {
    const len: i64 = @intCast(items.len);
    const step: i64 = if (step_v == .none) 1 else try intOf(step_v);
    if (step == 0) return error.BadArgument;

    var out: std.ArrayList(Value) = .empty;
    if (step > 0) {
        const start = if (start_v == .none) 0 else clampIndex(try intOf(start_v), len);
        const stop = if (stop_v == .none) len else clampIndex(try intOf(stop_v), len);
        var i = start;
        while (i < stop) : (i +|= step) try out.append(arena, items[@intCast(i)]);
    } else {
        const start = if (start_v == .none) len - 1 else blk: {
            const raw = try intOf(start_v);
            const eff = if (raw < 0) raw + len else raw;
            break :blk @min(eff, len - 1);
        };
        const stop = if (stop_v == .none) @as(i64, -1) else blk: {
            const raw = try intOf(stop_v);
            const eff = if (raw < 0) raw + len else raw;
            break :blk @max(eff, -1);
        };
        var i = start;
        // Plain `+=` is safe here, unlike the forward branch: `i` enters at
        // `<= len - 1` and the body breaks as soon as it goes negative, so
        // `i + step` never leaves `i64` for any `step`.
        while (i > stop) : (i += step) {
            if (i < 0 or i >= len) break;
            try out.append(arena, items[@intCast(i)]);
        }
    }
    return out.items;
}
