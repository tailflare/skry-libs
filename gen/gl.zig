//! Makes the `OpenGL` library from gl.xml: every desktop version and extension. 1.1 is exports, the rest is in `Context`.

const std = @import("std");
const xml = @import("xml.zig");
const win32 = @import("win32.zig");

const Allocator = std.mem.Allocator;
const Node = xml.Node;
const Error = xml.Error || std.Io.Writer.Error || error{BadRegistry};

/// gl.xml's C types in Skry.
const types =
    \\type GLenum = u32;
    \\type GLboolean = u8;
    \\type GLbitfield = u32;
    \\type GLbyte = i8;
    \\type GLubyte = u8;
    \\type GLshort = i16;
    \\type GLushort = u16;
    \\type GLint = i32;
    \\type GLuint = u32;
    \\type GLclampx = i32;
    \\type GLsizei = i32;
    \\type GLfloat = f32;
    \\type GLclampf = f32;
    \\type GLdouble = f64;
    \\type GLclampd = f64;
    \\type GLeglClientBufferEXT = ?*void;
    \\type GLeglImageOES = ?*void;
    \\type GLchar = utf8;
    \\type GLcharARB = utf8;
    \\type GLhandleARB = u32;
    \\type GLhalf = u16;
    \\type GLhalfARB = u16;
    \\type GLfixed = i32;
    \\type GLintptr = isize;
    \\type GLintptrARB = isize;
    \\type GLsizeiptr = isize;
    \\type GLsizeiptrARB = isize;
    \\type GLint64 = i64;
    \\type GLint64EXT = i64;
    \\type GLuint64 = u64;
    \\type GLuint64EXT = u64;
    \\type GLsync = ?*void;
    \\opaque _cl_context;
    \\opaque _cl_event;
    \\type GLhalfNV = u16;
    \\type GLvdpauSurfaceNV = GLintptr;
    \\
    \\[System]
    \\type GLDEBUGPROC = *fn(source: GLenum, type: GLenum, id: GLuint, severity: GLenum, length: GLsizei, message: cstring, userParam: ?*void) void;
    \\
    \\[System]
    \\type GLDEBUGPROCARB = *fn(source: GLenum, type: GLenum, id: GLuint, severity: GLenum, length: GLsizei, message: cstring, userParam: ?*void) void;
    \\
    \\[System]
    \\type GLDEBUGPROCKHR = *fn(source: GLenum, type: GLenum, id: GLuint, severity: GLenum, length: GLsizei, message: cstring, userParam: ?*void) void;
    \\
    \\[System]
    \\type GLDEBUGPROCAMD = *fn(id: GLuint, category: GLenum, severity: GLenum, length: GLsizei, message: cstring, userParam: ?*void) void;
    \\
    \\[System]
    \\type GLVULKANPROCNV = *fn() void;
    \\
;

const callbacks = [_][]const u8{ "GLDEBUGPROC", "GLDEBUGPROCARB", "GLDEBUGPROCKHR", "GLDEBUGPROCAMD", "GLVULKANPROCNV" };

/// Whether it's for desktop GL.
fn forGl(n: *const Node) bool {
    var it = std.mem.splitScalar(u8, n.attr("api") orelse return true, ',');
    while (it.next()) |x| if (std.mem.eql(u8, x, "gl")) return true;
    return false;
}

const Gen = struct {
    a: Allocator,
    enums: std.hash_map.String(*const Node) = .empty,
    commands: std.hash_map.String(*const Node) = .empty,
    wanted_enums: std.array_hash_map.String(void) = .empty,
    /// Each command, and whether it's an export from 1.0 or 1.1.
    wanted_commands: std.array_hash_map.String(bool) = .empty,
    out: std.Io.Writer.Allocating,

    fn w(g: *Gen) *std.Io.Writer {
        return &g.out.writer;
    }

    fn index(g: *Gen, root: *const Node) Error!void {
        for (try root.all(g.a, "enums")) |block| for (try block.all(g.a, "enum")) |e| {
            if (forGl(e)) try g.enums.put(g.a, e.attr("name").?, e);
        };
        const commands = root.child("commands") orelse return error.BadRegistry;
        for (try commands.all(g.a, "command")) |c| {
            const name = try (c.child("proto") orelse return error.BadRegistry).child("name").?.text(g.a);
            try g.commands.put(g.a, name, c);
        }
    }

    fn select(g: *Gen, root: *const Node) Error!void {
        for (try root.all(g.a, "feature")) |f| {
            if (!std.mem.eql(u8, f.attr("api") orelse "", "gl")) continue;
            const number = f.attr("number") orelse return error.BadRegistry;
            try g.require(f, std.mem.eql(u8, number, "1.0") or std.mem.eql(u8, number, "1.1"));
        }
        const exts = root.child("extensions") orelse return error.BadRegistry;
        for (try exts.all(g.a, "extension")) |e| {
            var it = std.mem.splitScalar(u8, e.attr("supported") orelse "", '|');
            while (it.next()) |api| if (std.mem.eql(u8, api, "gl")) {
                try g.require(e, false);
                break;
            };
        }
    }

    fn require(g: *Gen, block: *const Node, exported: bool) Error!void {
        for (try block.all(g.a, "require")) |r| {
            if (!forGl(r)) continue;
            for (r.children) |c| {
                if (c != .node) continue;
                const name = c.node.attr("name") orelse continue;
                if (std.mem.eql(u8, c.node.tag, "enum")) {
                    try g.wanted_enums.put(g.a, name, {});
                } else if (std.mem.eql(u8, c.node.tag, "command")) {
                    const got = try g.wanted_commands.getOrPut(g.a, name);
                    if (!got.found_existing) got.value_ptr.* = exported;
                }
            }
        }
    }

    /// The Skry type of a parameter or result. `const GLchar *` and a returned `const GLubyte *` are text.
    fn skryType(g: *Gen, n: *const Node, proto: bool) Error![]const u8 {
        var before: std.ArrayList(u8) = .empty;
        var base: ?[]const u8 = null;
        for (n.children) |c| switch (c) {
            .text => |t| try before.appendSlice(g.a, t),
            .node => |k| if (std.mem.eql(u8, k.tag, "ptype")) {
                base = std.mem.trimStart(u8, try k.text(g.a), "struct ");
            } else if (std.mem.eql(u8, k.tag, "name")) break,
        };
        var stars = std.mem.count(u8, before.items, "*");
        const constant = std.mem.startsWith(u8, std.mem.trim(u8, before.items, " "), "const");
        const name = base orelse blk: {
            var words = std.mem.tokenizeAny(u8, before.items, " *");
            while (words.next()) |word| if (!std.mem.eql(u8, word, "const") and !std.mem.eql(u8, word, "struct")) break :blk word;
            return error.BadRegistry;
        };
        if (std.mem.indexOfScalar(u8, n.text(g.a) catch "", '[') != null) return error.BadRegistry;
        var inner: []const u8 = if (std.mem.eql(u8, name, "GLvoid")) "void" else name;
        const text = std.mem.eql(u8, name, "GLchar") or std.mem.eql(u8, name, "GLcharARB") or (proto and std.mem.eql(u8, name, "GLubyte"));
        // Its pointers can be null too
        if (text and constant and stars > 0) {
            inner = "?cstring";
            stars -= 1;
        } else if (stars == 0) for (callbacks) |cb| if (std.mem.eql(u8, name, cb)) {
            inner = try std.fmt.allocPrint(g.a, "?{s}", .{name});
        };
        for (0..stars) |_| inner = try std.fmt.allocPrint(g.a, "?*{s}", .{inner});
        return inner;
    }

    fn function(g: *Gen, indent: []const u8, attrs: []const u8, name: []const u8) Error!void {
        const cmd = g.commands.get(name) orelse return error.BadRegistry;
        try g.w().print("{s}[{s}] fn {s}(", .{ indent, attrs, name });
        for (try cmd.all(g.a, "param"), 0..) |p, i| {
            try g.w().print("{s}{s}: {s}", .{ if (i > 0) ", " else "", try p.child("name").?.text(g.a), try g.skryType(p, false) });
        }
        try g.w().print(") {s};\n", .{try g.skryType(cmd.child("proto").?, true)});
    }

    fn write(g: *Gen, from: []const u8) Error!void {
        try g.w().print("//! Generated from {s}. Don't edit.\n\nnamespace OpenGL;\n\n{s}\n", .{ from, types });
        for (g.wanted_enums.keys()) |name| {
            const e = g.enums.get(name) orelse return error.BadRegistry;
            const value = e.attr("value") orelse return error.BadRegistry;
            const ty = if (std.mem.eql(u8, e.attr("type") orelse "", "ull")) "u64" else if (std.mem.startsWith(u8, value, "-")) "i32" else "u32";
            try g.w().print("const {s}: {s} = {s};\n", .{ name, ty, value });
        }
        try g.w().writeAll(
            \\
            \\/// The current context's function of this name: `wglGetProcAddress` or `glXGetProcAddressARB`.
            \\[Export(windows: "opengl32.dll!wglGetProcAddress", linux: "libGL.so.1!glXGetProcAddressARB"), System]
            \\fn getProcAddress(name: cstring) ?*void;
            \\
            \\
        );
        for (g.wanted_commands.keys(), g.wanted_commands.values()) |name, exported| {
            if (exported) try g.function("", "Export(windows: \"opengl32.dll\", linux: \"libGL.so.1\"), System", name);
        }
        try g.w().writeAll("\n/// Everything past 1.1. Load it while the context is current.\n[Loads(getProcAddress)]\nnamespace Context {\n");
        for (g.wanted_commands.keys(), g.wanted_commands.values()) |name, exported| {
            if (!exported) try g.function("    ", "System", name);
        }
        try g.w().writeAll("}\n");
    }
};

pub fn generate(a: Allocator, gl_xml: []const u8, version: []const u8, from: []const u8) Error!win32.Output {
    const root = try xml.parse(a, gl_xml);
    var g: Gen = .{ .a = a, .out = .init(a) };
    try g.index(root);
    try g.select(root);
    try g.write(from);
    const files = try a.alloc(win32.File, 2);
    files[0] = .{ .path = "gl/skry.json", .text = try std.fmt.allocPrint(a, "{{\n  \"name\": \"OpenGL\",\n  \"version\": \"{s}\"\n}}\n", .{version}) };
    files[1] = .{ .path = "gl/gl.skry", .text = g.out.written() };
    return .{ .files = files, .notes = &.{} };
}
