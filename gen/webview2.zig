//! Makes the `WebView2` library from the SDK's `WebView2.idl`. Windows' types come from `Win32`.

const std = @import("std");
const win32 = @import("win32.zig");

const Allocator = std.mem.Allocator;
const Error = Allocator.Error || std.Io.Writer.Error || error{BadIdl};

/// The IDL's own types in Skry. The rest are its interfaces, enums and structs.
const types = [_][2][]const u8{
    .{ "BOOL", "Win32.Foundation.BOOL" },
    .{ "BYTE", "u8" },
    .{ "DWORD", "u32" },
    .{ "UINT", "u32" },
    .{ "UINT32", "u32" },
    .{ "UINT64", "u64" },
    .{ "INT", "i32" },
    .{ "int", "i32" },
    .{ "INT32", "i32" },
    .{ "INT64", "i64" },
    .{ "double", "f64" },
    .{ "HRESULT", "Win32.Foundation.HRESULT" },
    .{ "HANDLE", "Win32.Foundation.HANDLE" },
    .{ "HWND", "Win32.Foundation.HWND" },
    .{ "HCURSOR", "Win32.UI.WindowsAndMessaging.HCURSOR" },
    .{ "POINT", "Win32.Foundation.POINT" },
    .{ "RECT", "Win32.Foundation.RECT" },
    .{ "EventRegistrationToken", "Win32.System.WinRT.EventRegistrationToken" },
    .{ "VARIANT", "Win32.System.Variant.VARIANT" },
    .{ "IUnknown", "Win32.System.Com.IUnknown" },
    .{ "IStream", "Win32.System.Com.IStream" },
    .{ "IDataObject", "Win32.System.Com.IDataObject" },
};

const Tokens = struct {
    items: []const []const u8,
    at: usize = 0,

    fn peek(t: *Tokens) ?[]const u8 {
        return if (t.at < t.items.len) t.items[t.at] else null;
    }

    fn next(t: *Tokens) Error![]const u8 {
        const s = t.peek() orelse return error.BadIdl;
        t.at += 1;
        return s;
    }

    fn is(t: *Tokens, s: []const u8) bool {
        const p = t.peek() orelse return false;
        return std.mem.eql(u8, p, s);
    }

    fn eat(t: *Tokens, s: []const u8) bool {
        if (!t.is(s)) return false;
        t.at += 1;
        return true;
    }

    fn expect(t: *Tokens, s: []const u8) Error!void {
        if (!t.eat(s)) return error.BadIdl;
    }

    /// Skips to the `close` that matches the `open` just read.
    fn skipTo(t: *Tokens, open: []const u8, close: []const u8) Error!void {
        var depth: usize = 1;
        while (depth > 0) {
            const s = try t.next();
            if (std.mem.eql(u8, s, open)) depth += 1;
            if (std.mem.eql(u8, s, close)) depth -= 1;
        }
    }
};

/// Splits text into names, numbers, strings and punctuation, without comments.
fn tokenize(a: Allocator, src: []const u8) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < src.len) {
        const c = src[i];
        if (std.ascii.isWhitespace(c)) {
            i += 1;
        } else if (std.mem.startsWith(u8, src[i..], "//")) {
            i = std.mem.indexOfScalarPos(u8, src, i, '\n') orelse src.len;
        } else if (std.mem.startsWith(u8, src[i..], "/*")) {
            i = (std.mem.indexOfPos(u8, src, i + 2, "*/") orelse return error.BadIdl) + 2;
        } else if (c == '"') {
            var j = i + 1;
            while (j < src.len and src[j] != '"') : (j += 1) if (src[j] == '\\') {
                j += 1;
            };
            try out.append(a, src[i .. j + 1]);
            i = j + 1;
        } else if (std.ascii.isAlphanumeric(c) or c == '_') {
            var j = i;
            while (j < src.len and (std.ascii.isAlphanumeric(src[j]) or src[j] == '_' or src[j] == '-')) j += 1;
            // Dashes are part of a uuid, but not of other names
            if (std.mem.indexOfScalar(u8, src[i..j], '-') != null and j - i != 36) j = i + std.mem.indexOfScalar(u8, src[i..j], '-').?;
            try out.append(a, src[i..j]);
            i = j;
        } else {
            try out.append(a, src[i .. i + 1]);
            i += 1;
        }
    }
    return out.items;
}

const Enum = struct { name: []const u8, values: []const struct { name: []const u8, value: i64 } };
const Field = struct { name: []const u8, ty: []const u8, stars: usize };
const Struct = struct { name: []const u8, fields: []const Field };
const Param = struct { name: []const u8, ty: []const u8, stars: usize, out: bool };
const Method = struct { name: []const u8, params: []const Param };
const Interface = struct { name: []const u8, base: []const u8, iid: []const u8, methods: []const Method };
const Export = struct { name: []const u8, params: []const Param };

const Idl = struct {
    enums: std.ArrayList(Enum) = .empty,
    structs: std.ArrayList(Struct) = .empty,
    interfaces: std.ArrayList(Interface) = .empty,
    exports: std.ArrayList(Export) = .empty,
    /// Enums with `DEFINE_ENUM_FLAG_OPERATORS`.
    flags: std.hash_map.String(void) = .empty,
};

fn parse(a: Allocator, src: []const u8) Error!Idl {
    var idl: Idl = .{};
    var t: Tokens = .{ .items = try tokenize(a, src) };
    var iid: ?[]const u8 = null;
    while (t.peek()) |s| {
        if (std.mem.eql(u8, s, "[")) {
            t.at += 1;
            const start = t.at;
            try t.skipTo("[", "]");
            for (t.items[start..t.at], start..) |x, i| if (std.mem.eql(u8, x, "uuid")) {
                iid = t.items[i + 2];
            };
        } else if (t.eat("import")) {
            _ = try t.next();
            try t.expect(";");
        } else if (t.eat("library")) {
            _ = try t.next();
            try t.expect("{");
        } else if (t.eat("}")) {
            _ = t.eat(";");
        } else if (t.eat("cpp_quote")) {
            try t.expect("(");
            try cppQuote(a, &idl, try t.next());
            try t.expect(")");
        } else if (t.eat("typedef")) {
            if (t.eat("enum")) {
                try idl.enums.append(a, try enumDecl(a, &t));
            } else if (t.eat("struct")) {
                try idl.structs.append(a, try structDecl(a, &t));
            } else return error.BadIdl;
        } else if (t.eat("interface")) {
            const name = try t.next();
            if (t.eat(";")) continue;
            try t.expect(":");
            const base = try t.next();
            try t.expect("{");
            var methods: std.ArrayList(Method) = .empty;
            while (!t.eat("}")) try methods.append(a, try method(a, &t));
            _ = t.eat(";");
            try idl.interfaces.append(a, .{ .name = name, .base = base, .iid = iid orelse return error.BadIdl, .methods = methods.items });
            iid = null;
        } else return error.BadIdl;
    }
    return idl;
}

fn enumDecl(a: Allocator, t: *Tokens) Error!Enum {
    const name = try t.next();
    try t.expect("{");
    var values: std.ArrayList(@typeInfo(@FieldType(Enum, "values")).pointer.child) = .empty;
    var next: i64 = 0;
    while (!t.eat("}")) {
        const v = try t.next();
        if (t.eat("=")) next = std.fmt.parseInt(i64, try t.next(), 0) catch return error.BadIdl;
        try values.append(a, .{ .name = v, .value = next });
        next += 1;
        _ = t.eat(",");
    }
    _ = try t.next();
    try t.expect(";");
    return .{ .name = name, .values = values.items };
}

fn structDecl(a: Allocator, t: *Tokens) Error!Struct {
    const name = try t.next();
    try t.expect("{");
    var fields: std.ArrayList(Field) = .empty;
    while (!t.eat("}")) {
        const ty = try t.next();
        var stars: usize = 0;
        while (t.eat("*")) stars += 1;
        try fields.append(a, .{ .ty = ty, .stars = stars, .name = try t.next() });
        try t.expect(";");
    }
    _ = try t.next();
    try t.expect(";");
    return .{ .name = name, .fields = fields.items };
}

/// `[propget]` and `[propput]` get `get_` and `put_`, like in the C header.
fn method(a: Allocator, t: *Tokens) Error!Method {
    var prefix: []const u8 = "";
    if (t.eat("[")) {
        if (t.eat("propget")) prefix = "get_" else if (t.eat("propput")) prefix = "put_" else return error.BadIdl;
        try t.expect("]");
    }
    try t.expect("HRESULT");
    const name = try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, try t.next() });
    try t.expect("(");
    const params = try paramList(a, t);
    try t.expect(";");
    return .{ .name = name, .params = params };
}

/// Reads up to and past `)`.
fn paramList(a: Allocator, t: *Tokens) Error![]const Param {
    var params: std.ArrayList(Param) = .empty;
    while (!t.eat(")")) {
        var out = false;
        if (t.eat("[")) {
            while (!t.eat("]")) {
                if (t.eat("out")) out = true else _ = try t.next();
            }
        }
        _ = t.eat("const");
        const ty = try t.next();
        _ = t.eat("const");
        var stars: usize = 0;
        while (t.eat("*")) stars += 1;
        _ = t.eat("const");
        try params.append(a, .{ .ty = ty, .stars = stars, .out = out, .name = try t.next() });
        _ = t.eat(",");
    }
    return params.items;
}

/// Reads `DEFINE_ENUM_FLAG_OPERATORS(X)` and `STDAPI` prototypes, which are the loader's exports.
fn cppQuote(a: Allocator, idl: *Idl, quoted: []const u8) Error!void {
    const text = quoted[1 .. quoted.len - 1];
    const flag_ops = "DEFINE_ENUM_FLAG_OPERATORS(";
    if (std.mem.startsWith(u8, text, flag_ops)) {
        try idl.flags.put(a, text[flag_ops.len .. text.len - 1], {});
    } else if (std.mem.startsWith(u8, text, "STDAPI ")) {
        var t: Tokens = .{ .items = try tokenize(a, text["STDAPI ".len..]) };
        const name = try t.next();
        try t.expect("(");
        try idl.exports.append(a, .{ .name = name, .params = try paramList(a, &t) });
    }
}

const Gen = struct {
    a: Allocator,
    idl: *const Idl,
    out: std.Io.Writer.Allocating,

    fn writer(g: *Gen) *std.Io.Writer {
        return &g.out.writer;
    }

    fn isInterface(g: *Gen, name: []const u8) bool {
        for (g.idl.interfaces.items) |i| if (std.mem.eql(u8, i.name, name)) return true;
        for ([_][]const u8{ "IUnknown", "IStream", "IDataObject" }) |n| if (std.mem.eql(u8, n, name)) return true;
        return false;
    }

    /// A type in Skry. An interface `IX*` is `*IX`, and text is `*utf16`. Parameters and results can be null.
    fn ty(g: *Gen, name: []const u8, stars: usize, in: bool) Error![]const u8 {
        const is_text = std.mem.eql(u8, name, "LPCWSTR") or std.mem.eql(u8, name, "LPWSTR") or std.mem.eql(u8, name, "PCWSTR");
        var text: []const u8 = name;
        var left = stars;
        if (is_text or g.isInterface(name)) {
            if (!is_text) {
                if (stars == 0) return error.BadIdl;
                left -= 1;
            }
            const object = if (is_text) "*utf16" else try std.fmt.allocPrint(g.a, "*{s}", .{try g.mapped(name)});
            text = try std.fmt.allocPrint(g.a, "{s}{s}", .{ if (in or left > 0) "?" else "", object });
        } else text = try g.mapped(name);
        for (0..left) |_| text = try std.fmt.allocPrint(g.a, "*{s}", .{text});
        return text;
    }

    fn mapped(g: *Gen, name: []const u8) Error![]const u8 {
        _ = g;
        for (types) |p| if (std.mem.eql(u8, p[0], name)) return p[1];
        return name;
    }

    fn params(g: *Gen, ps: []const Param) Error!void {
        for (ps, 0..) |p, i| try g.writer().print("{s}{s}: {s}", .{ if (i > 0) ", " else "", p.name, try g.ty(p.ty, p.stars, !p.out) });
    }

    fn write(g: *Gen, from: []const u8) Error!void {
        const w = g.writer();
        try w.print("//! Generated from {s}. Don't edit.\n\n[Only(windows)] namespace WebView2;\n", .{from});
        for (g.idl.enums.items) |e| {
            const one_bit = for (e.values) |v| {
                if (v.value != 0 and @popCount(v.value) != 1) break false;
            } else true;
            if (g.idl.flags.contains(e.name) and one_bit) {
                try w.print("\nbitfield {s}: u32 {{\n", .{e.name});
                for (e.values) |v| if (v.value != 0) try w.print("    [Bit({d})] {s}: bool,\n", .{ @ctz(v.value), v.name });
            } else {
                // MIDL's enums are 32 bits. A value like `0xFFFFFFFF` doesn't fit `i32`, so it's unsigned
                const unsigned = for (e.values) |v| {
                    if (v.value > std.math.maxInt(i32)) break true;
                } else false;
                try w.print("\nenum {s}: {s} {{\n", .{ e.name, if (unsigned) "u32" else "i32" });
                for (e.values) |v| try w.print("    {s} = {d},\n", .{ v.name, v.value });
            }
            try w.writeAll("}\n");
        }
        for (g.idl.structs.items) |s| {
            try w.print("\nstruct {s} {{\n", .{s.name});
            for (s.fields) |f| try w.print("    {s}: {s},\n", .{ f.name, try g.ty(f.ty, f.stars, false) });
            try w.writeAll("}\n");
        }
        for (g.idl.interfaces.items) |i| {
            const lower = try std.ascii.allocLowerString(g.a, i.name);
            try w.print("\n/// https://learn.microsoft.com/microsoft-edge/webview2/reference/win32/{s}\n[Iid(\"{s}\")]\ntrait {s}: {s} {{\n", .{ lower, i.iid, i.name, try g.mapped(i.base) });
            for (i.methods) |m| {
                try w.print("    fn {s}(", .{m.name});
                try g.params(m.params);
                try w.writeAll(") Win32.Foundation.HRESULT;\n");
            }
            try w.writeAll("}\n");
        }
        for (g.idl.exports.items) |e| {
            try w.print("\n[Export(\"WebView2Loader.dll\"), System] fn {s}(", .{e.name});
            try g.params(e.params);
            try w.writeAll(") Win32.Foundation.HRESULT;\n");
        }
    }
};

pub fn generate(a: Allocator, idl_text: []const u8, version: []const u8, from: []const u8) Error!win32.Output {
    const idl = try parse(a, idl_text);
    var g: Gen = .{ .a = a, .idl = &idl, .out = .init(a) };
    try g.write(from);
    const files = try a.alloc(win32.File, 2);
    files[0] = .{ .path = "webview2/skry.json", .text = try std.fmt.allocPrint(a,
        \\{{
        \\  "name": "WebView2",
        \\  "version": "{s}",
        \\  "libraries": {{
        \\    "Win32": {{ "path": "../win32" }}
        \\  }}
        \\}}
        \\
    , .{version}) };
    files[1] = .{ .path = "webview2/webview2.skry", .text = g.out.written() };
    return .{ .files = files, .notes = &.{} };
}

test "tokenize keeps a uuid whole" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const t = try tokenize(arena.allocator(), "[uuid(b99369f3-9b11-47b5-bc6f-8e7895fcea17)] a-b // c\n");
    try std.testing.expectEqualStrings("b99369f3-9b11-47b5-bc6f-8e7895fcea17", t[3]);
    try std.testing.expectEqualStrings("a", t[6]);
    try std.testing.expectEqualStrings("-", t[7]);
}
