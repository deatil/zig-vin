const std = @import("std");
const testing = std.testing;

const vin = @import("vin.zig");

fn renderWith(gpa: std.mem.Allocator, opts: vin.Options, src: []const u8, ctx: vin.Value) ![]u8 {
    var env = try vin.Environment.init(gpa, opts);
    defer env.deinit();

    var diag: vin.Diagnostic = .{};
    env.withDiag(&diag);

    return env.renderTemplateString(src, ctx) catch |err| {
        std.debug.print("error: {f} \n", .{diag});
        return err;
    };
}

const Case = struct { 
    tpl: []const u8, 
    opts: vin.Options = .{}, 
    t: []const u8 = "", 
    r: []const u8 = "", 
    want: []const u8, 
};

fn runCases(cases: []const Case) !void {
    const gpa = testing.allocator;
    var failed: usize = 0;
    for (cases) |c| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const ctx = try vin.valueFrom(arena.allocator(), .{ .t = c.t, .r = c.r });
        const out = renderWith(gpa, c.opts, c.tpl, ctx) catch |e| {
            std.debug.print("case failed with {s}: {s}\n", .{ @errorName(e), c.tpl });
            failed += 1;
            continue;
        };
        defer gpa.free(out);

        if (!std.mem.eql(u8, c.want, out)) {
            std.debug.print("case: {s}\n  want: {s}\n  got:  {s}\n", .{ c.tpl, c.want, out });
            failed += 1;
        }
    }

    try testing.expectEqual(@as(usize, 0), failed);
}

fn expectAnyError(env: *vin.Environment, src: []const u8) !void {
    if (env.renderTemplateString(src, .{ .map = .{ .pairs = &.{} } })) |o| {
        testing.allocator.free(o);
        return error.TestUnexpectedResult;
    } else |_| {}
}

test "urlize check" {
    try runCases(&.{
        .{ .tpl = "{{ t|urlize }}", .t = "http://a_b.com", .want = "<a href=\"http://a_b.com\" rel=\"noopener\">http://a_b.com</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://\xc3\x80.com", .want = "<a href=\"http://\xc3\x80.com\" rel=\"noopener\">http://\xc3\x80.com</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a.com\thttp://b.com\rhttp://c.com\x1chttp://d.com\x1fhttp://e.com", .want = "<a href=\"http://a.com\" rel=\"noopener\">http://a.com</a>\t<a href=\"http://b.com\" rel=\"noopener\">http://b.com</a>\r<a href=\"http://c.com\" rel=\"noopener\">http://c.com</a>\x1c<a href=\"http://d.com\" rel=\"noopener\">http://d.com</a>\x1f<a href=\"http://e.com\" rel=\"noopener\">http://e.com</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a%20b.com/x", .want = "<a href=\"http://a%20b.com/x\" rel=\"noopener\">http://a%20b.com/x</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a.com:/x http://a.com:123456 http://a.com:65535/x http://a.com:12345", .want = "http://a.com:/x http://a.com:123456 <a href=\"http://a.com:65535/x\" rel=\"noopener\">http://a.com:65535/x</a> <a href=\"http://a.com:12345\" rel=\"noopener\">http://a.com:12345</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a.com?q=1 http://a.com#f", .want = "<a href=\"http://a.com?q=1\" rel=\"noopener\">http://a.com?q=1</a> <a href=\"http://a.com#f\" rel=\"noopener\">http://a.com#f</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb http://a.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", .want = "http://a.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb <a href=\"http://a.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\" rel=\"noopener\">http://a.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a.xn--a http://a.xn--bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb http://a.xn--bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb http://a.b1c2d3 http://a.xn--ab%c", .want = "http://a.xn--a http://a.xn--bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb <a href=\"http://a.xn--bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\" rel=\"noopener\">http://a.xn--bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb</a> http://a.b1c2d3 <a href=\"http://a.xn--ab%c\" rel=\"noopener\">http://a.xn--ab%c</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a..com", .want = "http://a..com" },
        .{ .tpl = "{{ t|urlize }}", .t = "ab.int ab.edu ab.gov ab.org ab.info ab.mil ab.com ab.net ab.xyz", .want = "<a href=\"http://ab.int\" rel=\"noopener\">ab.int</a> <a href=\"http://ab.edu\" rel=\"noopener\">ab.edu</a> <a href=\"http://ab.gov\" rel=\"noopener\">ab.gov</a> <a href=\"http://ab.org\" rel=\"noopener\">ab.org</a> <a href=\"http://ab.info\" rel=\"noopener\">ab.info</a> <a href=\"http://ab.mil\" rel=\"noopener\">ab.mil</a> <a href=\"http://ab.com\" rel=\"noopener\">ab.com</a> <a href=\"http://ab.net\" rel=\"noopener\">ab.net</a> ab.xyz" },
        .{ .tpl = "{{ t|urlize }}", .t = "ab.com:123456 ab.com:12345 com aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.com aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.com", .want = "ab.com:123456 <a href=\"http://ab.com:12345\" rel=\"noopener\">ab.com:12345</a> com aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.com <a href=\"http://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.com\" rel=\"noopener\">aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.com</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://1234.1.1.1/ http://1..1.1/x http://1.2.3.4/ https://192.168.1.1/x https://[::1]/x", .want = "http://1234.1.1.1/ http://1..1.1/x <a href=\"http://1.2.3.4/\" rel=\"noopener\">http://1.2.3.4/</a> <a href=\"https://192.168.1.1/x\" rel=\"noopener\">https://192.168.1.1/x</a> <a href=\"https://[::1]/x\" rel=\"noopener\">https://[::1]/x</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://1.2.3.4:123456/x http://[::1]:123456/ http://[::111111111111111111111111]/ http://[::1111111111111111111111111]/", .want = "http://1.2.3.4:123456/x http://[::1]:123456/ <a href=\"http://[::111111111111111111111111]/\" rel=\"noopener\">http://[::111111111111111111111111]/</a> http://[::1111111111111111111111111]/" },
        .{ .tpl = "{{ t|urlize }}", .t = "mailto:@x.com mailto:ab.cd mailto:x@ x@ x@-a.com x@a.b.com x@a-b.com www.x@y.com @x@y.com a:b@c.com mailto:q@r.com", .want = "mailto:@x.com mailto:ab.cd mailto:x@ x@ x@-a.com <a href=\"mailto:x@a.b.com\">x@a.b.com</a> <a href=\"mailto:x@a-b.com\">x@a-b.com</a> www.x@y.com @x@y.com a:b@c.com <a href=\"mailto:q@r.com\">q@r.com</a>" },
        .{ .tpl = "{{ t|urlize }}", .t = "http://a.com/(x)y) (http://a.com/((x) www.example.org/some/long/path", .want = "<a href=\"http://a.com/(x)y\" rel=\"noopener\">http://a.com/(x)y</a>) (<a href=\"http://a.com/((x)\" rel=\"noopener\">http://a.com/((x)</a> <a href=\"http://www.example.org/some/long/path\" rel=\"noopener\">www.example.org/some/long/path</a>" },
        .{ .tpl = "{{ (t|safe)|urlize }}", .t = "<http://a.com> http://a.com/<b> (http://a.com/(x>) &lt;http://a.com&gt;", .want = "<<a href=\"http://a.com\" rel=\"noopener\">http://a.com</a>> <a href=\"http://a.com/<b>\" rel=\"noopener\">http://a.com/<b></a> (<a href=\"http://a.com/(x>)\" rel=\"noopener\">http://a.com/(x>)</a> &lt;<a href=\"http://a.com\" rel=\"noopener\">http://a.com</a>&gt;" },
        .{ .tpl = "{{ (t|safe)|urlize }}", .opts = .{ .autoescape = true }, .t = "a<b http://a.com/?x=<y>", .want = "a<b <a href=\"http://a.com/?x=<y>\" rel=\"noopener\">http://a.com/?x=<y></a>" },
        .{ .tpl = "{{ t|urlize }}", .opts = .{ .autoescape = true }, .t = "a<b http://a.com/?x=<y>", .want = "a&lt;b <a href=\"http://a.com/?x=&lt;y&gt;\" rel=\"noopener\">http://a.com/?x=&lt;y&gt;</a>" },
        .{ .tpl = "{% autoescape true %}{{ t|urlize }}{% endautoescape %}", .t = "a<b", .want = "a&lt;b" },
        .{ .tpl = "{{ missing|urlize }}|", .opts = .{ .undefined_policy = .lenient }, .want = "|" },
        .{ .tpl = "{{ t|urlize(none) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(0) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"noopener\">...</a>" },
        .{ .tpl = "{{ t|urlize(12) }}", .t = "www.example.org/long/path http://a.com/\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://www.example.org/long/path\" rel=\"noopener\">www.example....</a> <a href=\"http://a.com/\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\" rel=\"noopener\">http://a.com...</a>" },
        .{ .tpl = "{{ t|urlize(15) }}", .t = "http://a.com/\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\xc3\xa9\" rel=\"noopener\">http://a.com/\xc3\xa9\xc3\xa9...</a>" },
        .{ .tpl = "{{ t|urlize(20, false, none) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(rel=none) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(extra_schemes=none) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(target='a\"b') }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"noopener\" target=\"a&#34;b\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(rel='a\"b') }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"a&#34;b noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(rel='noopener nofollow', nofollow=true) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"nofollow noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(nofollow=true) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"nofollow noopener\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(rel=r) }}", .t = "http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"http://a.com/x\" rel=\"a b c d e noopener z zz\">http://a.com/x</a>" },
        .{ .tpl = "{{ t|urlize(extra_schemes=['a_b.c+d-e:']) }}", .t = "a_b.c+d-e:x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"a_b.c+d-e:x\" rel=\"noopener\">a_b.c+d-e:x</a>" },
        .{ .tpl = "{{ t|urlize(10, false, '_blank', none, ['tel:']) }}", .t = "tel:12345678901234 tel:1 http://a.com/x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"tel:12345678901234\" rel=\"noopener\" target=\"_blank\">tel:12345678901234</a> <a href=\"tel:1\" rel=\"noopener\" target=\"_blank\">tel:1</a> <a href=\"http://a.com/x\" rel=\"noopener\" target=\"_blank\">http://a.c...</a>" },
        .{ .tpl = "{{ t|urlize(extra_schemes=['ab://']) }}", .t = "ab://x ab:// ab:/y", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"ab://x\" rel=\"noopener\">ab://x</a> ab:// ab:/y" },
        .{ .tpl = "{{ (t|safe)|urlize }}", .t = "a<b", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "a<b" },
        .{ .tpl = "{{ t|urlize(extra_schemes=['\xc3\xa91:']) }}", .t = "\xc3\xa91:x", .r = "z\ta\nb\x0bc\x0cd\re  zz", .want = "<a href=\"\xc3\xa91:x\" rel=\"noopener\">\xc3\xa91:x</a>" },
    });
}

test "autoescape regions across macros, loops, includes and super()" {
    try runCases(&.{
        .{ .tpl = "{% autoescape true %}{% filter upper %}<i>{% endfilter %}{% endautoescape %}", .want = "<I>" },
        .{ .tpl = "{% autoescape true %}{{ (t|safe) ~ '<b>' }}{% endautoescape %}", .t = "<i>", .want = "<i>&lt;b&gt;" },
        .{ .tpl = "{% autoescape true %}{% for x in [1, 2] recursive %}<{{ x }}>{% if x == 1 %}{{ loop([2]) }}{% endif %}{% endfor %}{% endautoescape %}", .want = "<1><2><2>" },
        .{ .tpl = "{% autoescape true %}{{ (t|safe).replace('b', '<x>') }}{% endautoescape %}", .t = "<b>", .want = "<&lt;x&gt;>" },
        .{ .tpl = "{% autoescape true %}{{ (t|safe).lstrip() }}{% endautoescape %}", .t = "  <b>", .want = "<b>" },
        .{ .tpl = "{% autoescape true %}{% endautoescape %}{% macro m() %}{{ '<m>' }}{% endmacro %}{% autoescape true %}{{ m() }}{% endautoescape %}", .want = "<m>" },
        .{ .tpl = "{% macro m() %}{% autoescape true %}{{ caller() }}{% endautoescape %}{% endmacro %}{% call m() %}<q>{% endcall %}", .want = "<q>" },
        .{ .tpl = "{% macro m() %}{% autoescape caller() %}x{% endautoescape %}{% endmacro %}{% call m() %}1{% endcall %}", .want = "x" },
        .{ .tpl = "{{ ['<'] | pprint }}", .opts = .{ .autoescape = true }, .want = "[&#39;&lt;&#39;]" },
    });
}

test "super.super() is only the argument-less chain of super inside a block" {
    const gpa = testing.allocator;
    var map: vin.MapLoader = .{ .entries = &.{
        .{ .name = "base", .source = "[{% block b %}A{% endblock %}]" },
        .{ .name = "mid", .source = "{% extends 'base' %}{% block b %}M{{ super() }}{% endblock %}" },
        .{ .name = "mid2", .source = "{% extends 'mid' %}{% block b %}N{{ super() }}{% endblock %}" },
        .{ .name = "ok3", .source = "{% extends 'mid2' %}{% block b %}{{ super.super.super() }}{% endblock %}" },
        .{ .name = "pos", .source = "{% extends 'mid2' %}{% block b %}{{ super.super(1) }}{% endblock %}" },
        .{ .name = "kw", .source = "{% extends 'mid2' %}{% block b %}{{ super.super(a=1) }}{% endblock %}" },
        .{ .name = "star", .source = "{% extends 'mid2' %}{% block b %}{{ super.super(*[1]) }}{% endblock %}" },
        .{ .name = "dstar", .source = "{% extends 'mid2' %}{% block b %}{{ super.super(**{'a': 1}) }}{% endblock %}" },
        .{ .name = "other", .source = "{% extends 'mid2' %}{% block b %}{{ super.foo() }}{% endblock %}" },
        .{ .name = "mid_attr", .source = "{% extends 'mid2' %}{% block b %}{{ super.bar.super() }}{% endblock %}" },
    } };
    var env = try vin.Environment.initWithLoader(gpa, .{}, map.loader());
    defer env.deinit();
    const ctx: vin.Value = .{ .map = .{ .pairs = &.{} } };
    const ok = try env.renderTemplateString("{% extends 'ok3' %}", ctx);
    defer gpa.free(ok);
    try testing.expectEqualStrings("[A]", ok);
    for ([_][]const u8{ "pos", "kw", "star", "dstar", "other", "mid_attr" }) |n| {
        var src_buf: [64]u8 = undefined;
        const src = try std.fmt.bufPrint(&src_buf, "{{% extends '{s}' %}}", .{n});
        try expectAnyError(&env, src);
    }

    var env2 = try vin.Environment.init(gpa, .{});
    defer env2.deinit();
    if (env2.renderTemplateString("{{ super.super() }}", ctx)) |o| {
        gpa.free(o);
        return error.TestUnexpectedResult;
    } else |e| try testing.expect(e != error.BlockError);
}
