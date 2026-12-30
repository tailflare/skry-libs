//! Just enough XML for the Khronos registries.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Attr = struct { name: []const u8, value: []const u8 };

pub const Child = union(enum) { text: []const u8, node: *const Node };

pub const Node = struct {
    tag: []const u8,
    attrs: []const Attr = &.{},
    children: []const Child = &.{},

    pub fn attr(n: *const Node, name: []const u8) ?[]const u8 {
        for (n.attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
        return null;
    }

    /// The first child called `tag`.
    pub fn child(n: *const Node, tag: []const u8) ?*const Node {
        for (n.children) |c| if (c == .node and std.mem.eql(u8, c.node.tag, tag)) return c.node;
        return null;
    }

    /// Every child called `tag`.
    pub fn all(n: *const Node, a: Allocator, tag: []const u8) ![]const *const Node {
        var out: std.ArrayList(*const Node) = .empty;
        for (n.children) |c| if (c == .node and std.mem.eql(u8, c.node.tag, tag)) try out.append(a, c.node);
        return out.items;
    }

    /// All the text inside, including in its children.
    pub fn text(n: *const Node, a: Allocator) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try n.textInto(a, &out);
        return out.items;
    }

    fn textInto(n: *const Node, a: Allocator, out: *std.ArrayList(u8)) !void {
        for (n.children) |c| switch (c) {
            .text => |t| try out.appendSlice(a, t),
            .node => |k| try k.textInto(a, out),
        };
    }
};

pub const Error = error{ BadXml, OutOfMemory };

/// The document's root. Points into `source` apart from text with entities.
pub fn parse(a: Allocator, source: []const u8) Error!*const Node {
    var p: Parser = .{ .a = a, .s = source };
    while (true) {
        p.skipSpace();
        if (p.starts("<?")) try p.skipPast("?>") else if (p.starts("<!--")) try p.skipPast("-->") else if (p.starts("<!")) try p.skipPast(">") else break;
    }
    return p.element();
}

const Parser = struct {
    a: Allocator,
    s: []const u8,
    i: usize = 0,

    fn starts(p: *Parser, prefix: []const u8) bool {
        return std.mem.startsWith(u8, p.s[p.i..], prefix);
    }

    fn skipPast(p: *Parser, end: []const u8) Error!void {
        const at = std.mem.indexOfPos(u8, p.s, p.i, end) orelse return error.BadXml;
        p.i = at + end.len;
    }

    fn skipSpace(p: *Parser) void {
        while (p.i < p.s.len and std.ascii.isWhitespace(p.s[p.i])) p.i += 1;
    }

    fn name(p: *Parser) Error![]const u8 {
        const from = p.i;
        while (p.i < p.s.len and !std.ascii.isWhitespace(p.s[p.i]) and std.mem.indexOfScalar(u8, "=/>", p.s[p.i]) == null) p.i += 1;
        if (p.i == from) return error.BadXml;
        return p.s[from..p.i];
    }

    fn element(p: *Parser) Error!*const Node {
        if (!p.starts("<")) return error.BadXml;
        p.i += 1;
        const node = try p.a.create(Node);
        node.* = .{ .tag = try p.name() };
        var attrs: std.ArrayList(Attr) = .empty;
        while (true) {
            p.skipSpace();
            if (p.starts("/>")) {
                p.i += 2;
                node.attrs = attrs.items;
                return node;
            }
            if (p.starts(">")) break;
            const key = try p.name();
            p.skipSpace();
            if (!p.starts("=")) return error.BadXml;
            p.i += 1;
            p.skipSpace();
            if (p.i >= p.s.len) return error.BadXml;
            const quote = p.s[p.i];
            if (quote != '"' and quote != '\'') return error.BadXml;
            const end = std.mem.indexOfScalarPos(u8, p.s, p.i + 1, quote) orelse return error.BadXml;
            try attrs.append(p.a, .{ .name = key, .value = try unescape(p.a, p.s[p.i + 1 .. end]) });
            p.i = end + 1;
        }
        p.i += 1;
        node.attrs = attrs.items;
        var children: std.ArrayList(Child) = .empty;
        while (true) {
            if (p.i >= p.s.len) return error.BadXml;
            if (p.starts("</")) {
                p.i += 2;
                if (!std.mem.eql(u8, try p.name(), node.tag)) return error.BadXml;
                p.skipSpace();
                if (!p.starts(">")) return error.BadXml;
                p.i += 1;
                node.children = children.items;
                return node;
            }
            if (p.starts("<!--")) {
                try p.skipPast("-->");
            } else if (p.starts("<![CDATA[")) {
                const from = p.i + 9;
                try p.skipPast("]]>");
                try children.append(p.a, .{ .text = p.s[from .. p.i - 3] });
            } else if (p.starts("<")) {
                try children.append(p.a, .{ .node = try p.element() });
            } else {
                const end = std.mem.indexOfScalarPos(u8, p.s, p.i, '<') orelse return error.BadXml;
                try children.append(p.a, .{ .text = try unescape(p.a, p.s[p.i..end]) });
                p.i = end;
            }
        }
    }
};

fn unescape(a: Allocator, s: []const u8) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, s, '&') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] != '&') {
            try out.append(a, s[i]);
            i += 1;
            continue;
        }
        const end = std.mem.indexOfScalarPos(u8, s, i, ';') orelse return error.BadXml;
        const e = s[i + 1 .. end];
        if (std.mem.eql(u8, e, "lt")) try out.append(a, '<') else if (std.mem.eql(u8, e, "gt")) try out.append(a, '>') else if (std.mem.eql(u8, e, "amp")) try out.append(a, '&') else if (std.mem.eql(u8, e, "quot")) try out.append(a, '"') else if (std.mem.eql(u8, e, "apos")) try out.append(a, '\'') else if (e.len > 1 and e[0] == '#') {
            const code = (if (e[1] == 'x') std.fmt.parseInt(u21, e[2..], 16) else std.fmt.parseInt(u21, e[1..], 10)) catch return error.BadXml;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(code, &buf) catch return error.BadXml;
            try out.appendSlice(a, buf[0..n]);
        } else return error.BadXml;
        i = end + 1;
    }
    return out.items;
}

const tests = struct {
    test "elements, attributes, mixed text and entities" {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const root = try parse(a, "<?xml version=\"1.0\"?>\n<!-- c --><r k='1 &amp; 2'><m>const <type>void</type>* <name>p</name></m><e/></r>");
        try std.testing.expectEqualStrings("r", root.tag);
        try std.testing.expectEqualStrings("1 & 2", root.attr("k").?);
        const m = root.child("m").?;
        try std.testing.expectEqualStrings("const void* p", try m.text(a));
        try std.testing.expectEqualStrings("p", try m.child("name").?.text(a));
        try std.testing.expectEqual(1, (try root.all(a, "e")).len);
    }
};

test {
    _ = tests;
}
