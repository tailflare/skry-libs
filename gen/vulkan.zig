//! Makes the `Vulkan` library from vk.xml: every core version, and extensions for Windows, X11, Wayland and Metal.

const std = @import("std");
const xml = @import("xml.zig");
const win32 = @import("win32.zig");

const Allocator = std.mem.Allocator;
const Node = xml.Node;
const Error = xml.Error || std.Io.Writer.Error || error{BadRegistry};

/// The platforms to write. Extensions for others are left out.
const platforms = [_][]const u8{ "win32", "xlib", "xlib_xrandr", "xcb", "wayland", "metal" };

/// Types from platform headers, in Skry.
const platform_types = [_]struct { []const u8, []const u8 }{
    .{ "Display", "opaque Display;" },
    .{ "VisualID", "type VisualID = usize;" },
    .{ "Window", "type Window = usize;" },
    .{ "RROutput", "type RROutput = usize;" },
    .{ "wl_display", "opaque wl_display;" },
    .{ "wl_surface", "opaque wl_surface;" },
    .{ "HINSTANCE", "type HINSTANCE = isize;" },
    .{ "HWND", "type HWND = isize;" },
    .{ "HMONITOR", "type HMONITOR = isize;" },
    .{ "HANDLE", "type HANDLE = isize;" },
    .{ "SECURITY_ATTRIBUTES", "opaque SECURITY_ATTRIBUTES;" },
    .{ "DWORD", "type DWORD = u32;" },
    .{ "LPCWSTR", "type LPCWSTR = ?*utf16;" },
    .{ "xcb_connection_t", "opaque xcb_connection_t;" },
    .{ "xcb_visualid_t", "type xcb_visualid_t = u32;" },
    .{ "xcb_window_t", "type xcb_window_t = u32;" },
};

const primitives = [_]struct { []const u8, []const u8 }{
    .{ "void", "void" },   .{ "char", "utf8" },    .{ "float", "f32" },   .{ "double", "f64" },
    .{ "int8_t", "i8" },   .{ "uint8_t", "u8" },   .{ "int16_t", "i16" }, .{ "uint16_t", "u16" },
    .{ "int32_t", "i32" }, .{ "uint32_t", "u32" }, .{ "int64_t", "i64" }, .{ "uint64_t", "u64" },
    .{ "int", "i32" },     .{ "size_t", "usize" },
};

fn lookup(table: anytype, name: []const u8) ?[]const u8 {
    for (table) |e| if (std.mem.eql(u8, e[0], name)) return e[1];
    return null;
}

/// Whether a list like `vulkan,vulkansc` is missing or has `want`.
fn listHas(list: ?[]const u8, want: []const u8) bool {
    var it = std.mem.splitScalar(u8, list orelse return true, ',');
    while (it.next()) |x| if (std.mem.eql(u8, x, want)) return true;
    return false;
}

fn forVulkan(n: *const Node) bool {
    return listHas(n.attr("api"), "vulkan");
}

/// A member, parameter or prototype, like `const <type>char</type>* const* <name>p</name>[4]`.
const Decl = struct {
    type: []const u8,
    name: []const u8,
    stars: usize = 0,
    dims: []const []const u8 = &.{},
    bits: ?u32 = null,
};

fn parseDecl(a: Allocator, n: *const Node) Error!Decl {
    var d: Decl = .{ .type = "", .name = "" };
    var dims: std.ArrayList([]const u8) = .empty;
    var after: std.ArrayList(u8) = .empty;
    for (n.children) |c| switch (c) {
        .text => |t| if (d.name.len == 0) {
            d.stars += std.mem.count(u8, t, "*");
        } else try after.appendSlice(a, t),
        .node => |k| if (std.mem.eql(u8, k.tag, "type")) {
            d.type = try k.text(a);
        } else if (std.mem.eql(u8, k.tag, "name")) {
            d.name = try k.text(a);
        } else if (std.mem.eql(u8, k.tag, "enum")) {
            try after.appendSlice(a, try k.text(a));
        },
    };
    var rest = std.mem.trim(u8, after.items, " \t\r\n");
    while (rest.len > 0 and rest[0] == '[') {
        const end = std.mem.indexOfScalar(u8, rest, ']') orelse return error.BadRegistry;
        try dims.append(a, std.mem.trim(u8, rest[1..end], " "));
        rest = std.mem.trim(u8, rest[end + 1 ..], " ");
    }
    if (rest.len > 0 and rest[0] == ':') d.bits = std.fmt.parseInt(u32, std.mem.trim(u8, rest[1..], " "), 10) catch return error.BadRegistry;
    d.dims = dims.items;
    if (d.type.len == 0 or d.name.len == 0) return error.BadRegistry;
    return d;
}

const Value = struct { name: []const u8, value: i128 };

const Table = enum { global, instance, device };

const Gen = struct {
    a: Allocator,
    types: std.array_hash_map.String(*const Node) = .empty,
    enums: std.hash_map.String(*const Node) = .empty,
    commands: std.array_hash_map.String(*const Node) = .empty,
    /// API constants by name, like `VK_UUID_SIZE`.
    constants: std.array_hash_map.String(*const Node) = .empty,
    /// Values that extensions and versions add to an enum.
    added: std.hash_map.String(std.ArrayList(Value)) = .empty,
    /// The bitmask each `FlagBits` enum is for, like `VkCullModeFlags`.
    owner: std.hash_map.String([]const u8) = .empty,
    wanted: std.hash_map.String(void) = .empty,
    wanted_commands: std.array_hash_map.String(void) = .empty,
    /// Extensions' `_SPEC_VERSION` and `_EXTENSION_NAME` constants.
    ext_constants: std.ArrayList(struct { name: []const u8, value: []const u8 }) = .empty,
    seen_constants: std.hash_map.String(void) = .empty,
    versions: std.ArrayList([]const u8) = .empty,
    out: std.Io.Writer.Allocating,

    fn w(g: *Gen) *std.Io.Writer {
        return &g.out.writer;
    }

    fn index(g: *Gen, root: *const Node) Error!void {
        for (root.children) |c| {
            if (c != .node) continue;
            const sec = c.node;
            if (std.mem.eql(u8, sec.tag, "types")) {
                for (try sec.all(g.a, "type")) |t| {
                    if (!forVulkan(t)) continue;
                    const name = try declName(g.a, t) orelse continue;
                    try g.types.put(g.a, name, t);
                    if (std.mem.eql(u8, t.attr("category") orelse "", "bitmask")) {
                        if (t.attr("requires") orelse t.attr("bitvalues")) |bits| try g.owner.put(g.a, bits, name);
                    }
                }
            } else if (std.mem.eql(u8, sec.tag, "enums")) {
                const name = sec.attr("name") orelse continue;
                if (std.mem.eql(u8, name, "API Constants")) {
                    for (try sec.all(g.a, "enum")) |e| if (e.attr("alias") == null) try g.constants.put(g.a, e.attr("name").?, e);
                } else try g.enums.put(g.a, name, sec);
            } else if (std.mem.eql(u8, sec.tag, "extensions")) {
                // video.xml's sizes, like STD_VIDEO_H264_CPB_CNT_LIST_SIZE, have types like API constants
                for (try sec.all(g.a, "extension")) |e| for (try e.all(g.a, "require")) |r| for (try r.all(g.a, "enum")) |k| {
                    if (k.attr("type") != null and k.attr("extends") == null) try g.constants.put(g.a, k.attr("name").?, k);
                };
            } else if (std.mem.eql(u8, sec.tag, "commands")) {
                for (try sec.all(g.a, "command")) |cmd| {
                    if (!forVulkan(cmd)) continue;
                    const name = cmd.attr("name") orelse try cmd.child("proto").?.child("name").?.text(g.a);
                    try g.commands.put(g.a, name, cmd);
                }
            }
        }
    }

    fn select(g: *Gen, root: *const Node) Error!void {
        for (try root.all(g.a, "feature")) |f| {
            if (!listHas(f.attr("api"), "vulkan")) continue;
            const name = f.attr("name").?;
            if (std.mem.startsWith(u8, name, "VK_VERSION_")) try g.versions.append(g.a, f.attr("number").?);
            try g.require(f, null);
        }
        const exts = root.child("extensions") orelse return error.BadRegistry;
        for (try exts.all(g.a, "extension")) |e| {
            if (!listHas(e.attr("supported"), "vulkan")) continue;
            if (std.mem.eql(u8, e.attr("provisional") orelse "", "true")) continue;
            if (e.attr("platform")) |p| if (lookup(platforms_set, p) == null) continue;
            try g.require(e, std.fmt.parseInt(i128, e.attr("number").?, 10) catch return error.BadRegistry);
        }
    }

    const platforms_set = blk: {
        var s: [platforms.len]struct { []const u8, []const u8 } = undefined;
        for (platforms, 0..) |p, i| s[i] = .{ p, p };
        break :blk s;
    };

    fn require(g: *Gen, block: *const Node, ext: ?i128) Error!void {
        for (try block.all(g.a, "require")) |r| {
            if (!forVulkan(r)) continue;
            for (r.children) |c| {
                if (c != .node) continue;
                const n = c.node;
                if (!forVulkan(n)) continue;
                const name = n.attr("name") orelse continue;
                if (std.mem.eql(u8, n.tag, "type")) {
                    try g.want(name);
                } else if (std.mem.eql(u8, n.tag, "command")) {
                    try g.wantCommand(name);
                } else if (std.mem.eql(u8, n.tag, "enum")) {
                    try g.requireEnum(n, ext);
                }
            }
        }
    }

    fn requireEnum(g: *Gen, e: *const Node, ext: ?i128) Error!void {
        const name = e.attr("name").?;
        const extends = e.attr("extends") orelse {
            if (g.constants.contains(name) or e.attr("alias") != null) return;
            const value = e.attr("value") orelse return;
            if ((try g.seen_constants.getOrPut(g.a, name)).found_existing) return;
            try g.ext_constants.append(g.a, .{ .name = name, .value = value });
            return;
        };
        if (e.attr("alias") != null) return;
        const value: i128 = if (e.attr("bitpos")) |b|
            @as(i128, 1) << @intCast(std.fmt.parseInt(u7, b, 10) catch return error.BadRegistry)
        else if (e.attr("value")) |v|
            try number(v)
        else if (e.attr("offset")) |o| blk: {
            const at = if (e.attr("extnumber")) |x| std.fmt.parseInt(i128, x, 10) catch return error.BadRegistry else ext orelse return error.BadRegistry;
            const v = 1000000000 + (at - 1) * 1000 + (std.fmt.parseInt(i128, o, 10) catch return error.BadRegistry);
            break :blk if (std.mem.eql(u8, e.attr("dir") orelse "", "-")) -v else v;
        } else return error.BadRegistry;
        const list = try g.added.getOrPut(g.a, extends);
        if (!list.found_existing) list.value_ptr.* = .empty;
        for (list.value_ptr.items) |v| if (std.mem.eql(u8, v.name, name)) return;
        try list.value_ptr.append(g.a, .{ .name = name, .value = value });
    }

    fn wantCommand(g: *Gen, name: []const u8) Error!void {
        if ((try g.wanted_commands.getOrPut(g.a, name)).found_existing) return;
        const cmd = try g.signature(name);
        try g.want(try (cmd.child("proto") orelse return error.BadRegistry).child("type").?.text(g.a));
        for (try cmd.all(g.a, "param")) |p| if (forVulkan(p)) try g.want((try parseDecl(g.a, p)).type);
    }

    /// The command with the parameters, following aliases.
    fn signature(g: *Gen, name: []const u8) Error!*const Node {
        var cmd = g.commands.get(name) orelse return error.BadRegistry;
        while (cmd.attr("alias")) |to| cmd = g.commands.get(to) orelse return error.BadRegistry;
        return cmd;
    }

    fn want(g: *Gen, name: []const u8) Error!void {
        if (lookup(primitives, name) != null) return;
        if ((try g.wanted.getOrPut(g.a, name)).found_existing) return;
        const t = g.types.get(name) orelse return;
        if (t.attr("alias")) |to| return g.want(to);
        const category = t.attr("category") orelse "";
        if (std.mem.eql(u8, category, "struct") or std.mem.eql(u8, category, "union")) {
            for (try t.all(g.a, "member")) |m| if (forVulkan(m)) try g.want((try parseDecl(g.a, m)).type);
        } else if (std.mem.eql(u8, category, "funcpointer")) {
            try g.want(try (t.child("proto") orelse return error.BadRegistry).child("type").?.text(g.a));
            for (try t.all(g.a, "param")) |p| try g.want((try parseDecl(g.a, p)).type);
        } else if (std.mem.eql(u8, category, "bitmask")) {
            if (t.attr("requires") orelse t.attr("bitvalues")) |bits| try g.want(bits);
        } else if (std.mem.eql(u8, category, "enum")) {
            if (g.owner.get(name)) |flags| try g.want(flags);
        } else if (std.mem.eql(u8, category, "basetype")) {
            if (t.child("type")) |k| try g.want(try k.text(g.a));
        }
    }

    // Writing

    fn typeName(g: *Gen, name: []const u8) []const u8 {
        _ = g;
        return lookup(primitives, name) orelse name;
    }

    fn isFuncPointer(g: *Gen, name: []const u8) bool {
        const t = g.types.get(name) orelse return false;
        return std.mem.eql(u8, t.attr("category") orelse "", "funcpointer");
    }

    /// The Skry type of a member or parameter.
    fn skryType(g: *Gen, d: Decl) Error![]const u8 {
        var stars = d.stars;
        var inner: []const u8 = if (std.mem.eql(u8, d.type, "char") and stars > 0) blk: {
            stars -= 1;
            // Its pointers can be null too
            break :blk "?cstring";
        } else if (stars == 0 and g.isFuncPointer(d.type))
            try std.fmt.allocPrint(g.a, "?{s}", .{d.type})
        else
            g.typeName(d.type);
        for (0..stars) |_| inner = try std.fmt.allocPrint(g.a, "?*{s}", .{inner});
        var i = d.dims.len;
        while (i > 0) {
            i -= 1;
            inner = try std.fmt.allocPrint(g.a, "[{d}]{s}", .{ try g.length(d.dims[i]), inner });
        }
        return inner;
    }

    /// A parameter's type. C passes an array as a pointer to it.
    fn paramType(g: *Gen, d: Decl) Error![]const u8 {
        const t = try g.skryType(d);
        return if (d.dims.len > 0) std.fmt.allocPrint(g.a, "*{s}", .{t}) else t;
    }

    fn length(g: *Gen, dim: []const u8) Error!u64 {
        if (std.fmt.parseInt(u64, dim, 10)) |n| return n else |_| {}
        const c = g.constants.get(dim) orelse return error.BadRegistry;
        return std.fmt.parseInt(u64, c.attr("value").?, 10) catch error.BadRegistry;
    }

    fn doc(g: *Gen, name: []const u8) Error!void {
        try g.w().print("/// https://registry.khronos.org/vulkan/specs/latest/man/html/{s}.html\n", .{name});
    }

    fn write(g: *Gen, roots: []const *const Node, source: []const u8) Error!void {
        try g.w().print("//! Generated from {s}. Don't edit.\n\nnamespace Vulkan;\n\n", .{source});
        // Constants
        for (g.versions.items) |v| {
            const dot = std.mem.indexOfScalar(u8, v, '.') orelse return error.BadRegistry;
            const major = std.fmt.parseInt(u32, v[0..dot], 10) catch return error.BadRegistry;
            const minor = std.fmt.parseInt(u32, v[dot + 1 ..], 10) catch return error.BadRegistry;
            try g.w().print("const VK_API_VERSION_{d}_{d}: u32 = {d};\n", .{ major, minor, (major << 22) | (minor << 12) });
        }
        if (g.types.get("VK_HEADER_VERSION")) |t| {
            const text = std.mem.trim(u8, try t.text(g.a), " \r\n");
            const at = std.mem.lastIndexOfScalar(u8, text, ' ') orelse return error.BadRegistry;
            try g.w().print("const VK_HEADER_VERSION: u32 = {s};\n", .{text[at + 1 ..]});
        }
        for (g.constants.values()) |c| {
            const ty = g.typeName(c.attr("type") orelse return error.BadRegistry);
            try g.w().print("const {s}: {s} = {s};\n", .{ c.attr("name").?, ty, try constant(g.a, c.attr("value").?, ty) });
        }
        for (g.ext_constants.items) |c| {
            if (c.value.len > 0 and c.value[0] == '"') {
                try g.w().print("const {s}: cstring = {s};\n", .{ c.name, c.value });
            } else if (number(c.value)) |n| {
                try g.w().print("const {s}: u32 = {d};\n", .{ c.name, n });
            } else |_| {}
        }

        for (roots) |root| for ((root.child("types") orelse return error.BadRegistry).children) |c| {
            if (c != .node or !std.mem.eql(u8, c.node.tag, "type")) continue;
            const t = c.node;
            if (!forVulkan(t)) continue;
            const name = try declName(g.a, t) orelse continue;
            if (!g.wanted.contains(name) or g.types.get(name) != t) continue;
            try g.typeDecl(name, t);
        };
        try g.tables();
    }

    fn typeDecl(g: *Gen, name: []const u8, t: *const Node) Error!void {
        const category = t.attr("category") orelse "";
        if (t.attr("alias")) |to| {
            try g.w().print("\ntype {s} = {s};\n", .{ name, to });
            return;
        }
        if (category.len == 0) {
            const decl = lookup(platform_types, name) orelse {
                if (t.attr("requires") != null) return error.BadRegistry;
                return; // a C primitive's own entry
            };
            try g.w().print("\n{s}\n", .{decl});
        } else if (std.mem.eql(u8, category, "basetype")) {
            try g.w().writeByte('\n');
            if (t.child("type")) |k| {
                try g.w().print("type {s} = {s};\n", .{ name, g.typeName(try k.text(g.a)) });
            } else {
                const text = try t.text(g.a);
                const plain = if (std.mem.lastIndexOf(u8, text, "#else")) |at| text[at..] else text;
                if (std.mem.indexOfScalar(u8, plain, '*') != null) {
                    try g.w().print("type {s} = ?*void;\n", .{name});
                } else try g.w().print("opaque {s};\n", .{name});
            }
        } else if (std.mem.eql(u8, category, "handle")) {
            const kind = try (t.child("type") orelse return error.BadRegistry).text(g.a);
            try g.w().writeByte('\n');
            try g.doc(name);
            try g.w().print("type {s}: {s};\n", .{ name, if (std.mem.eql(u8, kind, "VK_DEFINE_HANDLE")) "usize" else "u64" });
        } else if (std.mem.eql(u8, category, "enum")) {
            if (g.owner.get(name)) |flags| {
                try g.w().print("\ntype {s} = {s};\n", .{ name, flags });
            } else {
                const e = g.enums.get(name) orelse return error.BadRegistry;
                if (std.mem.eql(u8, e.attr("type") orelse "", "bitmask")) {
                    try g.bitfield(name, e, if (std.mem.eql(u8, e.attr("bitwidth") orelse "32", "64")) "u64" else "u32");
                } else try g.enumDecl(name, e);
            }
        } else if (std.mem.eql(u8, category, "bitmask")) {
            const width = if (std.mem.eql(u8, try (t.child("type") orelse return error.BadRegistry).text(g.a), "VkFlags64")) "u64" else "u32";
            if (t.attr("requires") orelse t.attr("bitvalues")) |bits| {
                try g.bitfield(name, g.enums.get(bits) orelse return error.BadRegistry, width);
            } else {
                try g.w().writeByte('\n');
                try g.doc(name);
                try g.w().print("bitfield {s}: {s} {{}}\n", .{ name, width });
            }
        } else if (std.mem.eql(u8, category, "funcpointer")) {
            const proto = try parseDecl(g.a, t.child("proto") orelse return error.BadRegistry);
            try g.w().writeByte('\n');
            try g.doc(name);
            try g.w().print("[System]\ntype {s} = *fn(", .{name});
            for (try t.all(g.a, "param"), 0..) |p, i| {
                const d = try parseDecl(g.a, p);
                try g.w().print("{s}{s}: {s}", .{ if (i > 0) ", " else "", d.name, try g.paramType(d) });
            }
            try g.w().print(") {s};\n", .{try g.skryType(.{ .type = proto.type, .name = "", .stars = proto.stars })});
        } else if (std.mem.eql(u8, category, "struct") or std.mem.eql(u8, category, "union")) {
            try g.record(name, t, category);
        }
    }

    fn enumDecl(g: *Gen, name: []const u8, e: *const Node) Error!void {
        try g.w().writeByte('\n');
        try g.doc(name);
        try g.w().print("enum {s}: i32 {{\n", .{name});
        for (try g.values(name, e)) |v| try g.w().print("    {s} = {d},\n", .{ v.name, v.value });
        try g.w().writeAll("}\n");
    }

    /// An enum's values and any added to it, without aliases.
    fn values(g: *Gen, name: []const u8, e: *const Node) Error![]const Value {
        var out: std.ArrayList(Value) = .empty;
        for (try e.all(g.a, "enum")) |v| {
            if (v.attr("alias") != null or !forVulkan(v)) continue;
            const value: i128 = if (v.attr("bitpos")) |b|
                @as(i128, 1) << @intCast(std.fmt.parseInt(u7, b, 10) catch return error.BadRegistry)
            else
                try number(v.attr("value") orelse return error.BadRegistry);
            try out.append(g.a, .{ .name = v.attr("name").?, .value = value });
        }
        if (g.added.get(name)) |more| for (more.items) |v| {
            for (out.items) |o| {
                if (std.mem.eql(u8, o.name, v.name)) break;
            } else try out.append(g.a, v);
        };
        return out.items;
    }

    /// Single bits become flags. Other values, like `VK_CULL_MODE_FRONT_AND_BACK`, become constants.
    fn bitfield(g: *Gen, name: []const u8, e: *const Node, width: []const u8) Error!void {
        const vs = try g.values(e.attr("name").?, e);
        var taken: u64 = 0;
        var rest: std.ArrayList(Value) = .empty;
        try g.w().writeByte('\n');
        try g.doc(name);
        try g.w().print("bitfield {s}: {s} {{\n", .{ name, width });
        for (vs) |v| {
            const bits: u64 = @intCast(v.value & 0xFFFF_FFFF_FFFF_FFFF);
            if (@popCount(bits) == 1 and taken & bits == 0) {
                taken |= bits;
                try g.w().print("    [Bit({d})] {s}: bool,\n", .{ @ctz(bits), v.name });
            } else try rest.append(g.a, v);
        }
        try g.w().writeAll("}\n");
        for (rest.items) |v| try g.w().print("const {s}: {s} = {d};\n", .{ v.name, width, v.value });
    }

    fn record(g: *Gen, name: []const u8, t: *const Node, category: []const u8) Error!void {
        try g.w().writeByte('\n');
        try g.doc(name);
        try g.w().print("{s} {s} {{\n", .{ category, name });
        const members = try t.all(g.a, "member");
        var groups: usize = 0;
        var i: usize = 0;
        while (i < members.len) : (i += 1) {
            const m = members[i];
            if (!forVulkan(m)) continue;
            const d = try parseDecl(g.a, m);
            if (d.bits != null) {
                // C bit-fields share a u32 while they fit
                var group: std.ArrayList(Decl) = .empty;
                var used: u32 = 0;
                while (i < members.len) : (i += 1) {
                    const k = try parseDecl(g.a, members[i]);
                    const bits = k.bits orelse break;
                    if (used + bits > 32) break;
                    used += bits;
                    try group.append(g.a, k);
                }
                i -= 1;
                // Called `bits`, then `bits2` and so on, as C doesn't name the u32
                groups += 1;
                if (groups == 1) try g.w().writeAll("    bits") else try g.w().print("    bits{d}", .{groups});
                try g.w().writeAll(": bitfield: u32 { ");
                for (group.items, 0..) |k, n| try g.w().print("{s}{s}: u32: {d}", .{ if (n > 0) ", " else "", k.name, k.bits.? });
                try g.w().writeAll(" },\n");
                continue;
            }
            try g.w().print("    {s}: {s}", .{ d.name, try g.skryType(d) });
            if (m.attr("values")) |v| if (std.mem.eql(u8, d.type, "VkStructureType") and g.hasValue("VkStructureType", v)) try g.w().print(" = {s}", .{v});
            try g.w().writeAll(",\n");
        }
        try g.w().writeAll("}\n");
    }

    fn hasValue(g: *Gen, enum_name: []const u8, value: []const u8) bool {
        const vs = g.values(enum_name, g.enums.get(enum_name) orelse return false) catch return false;
        for (vs) |v| if (std.mem.eql(u8, v.name, value)) return true;
        return false;
    }

    /// A command's table, from the handle it's called on.
    fn tableOf(g: *Gen, cmd: *const Node) Error!Table {
        const params = try cmd.all(g.a, "param");
        if (params.len == 0) return .global;
        var handle = (try parseDecl(g.a, params[0])).type;
        const first = g.types.get(handle) orelse return .global;
        if (!std.mem.eql(u8, first.attr("category") orelse "", "handle")) return .global;
        if (!std.mem.eql(u8, try (first.child("type") orelse return .global).text(g.a), "VK_DEFINE_HANDLE")) return .global;
        // A command buffer's parent is its pool, and the pool's is the device
        for (0..8) |_| {
            if (std.mem.eql(u8, handle, "VkDevice")) return .device;
            if (std.mem.eql(u8, handle, "VkInstance")) return .instance;
            handle = (g.types.get(handle) orelse return error.BadRegistry).attr("parent") orelse return error.BadRegistry;
        }
        return error.BadRegistry;
    }

    fn tables(g: *Gen) Error!void {
        try g.w().writeAll(
            \\
            \\/// Finds the global functions, with a null instance, and an instance's.
            \\[Export(windows: "vulkan-1.dll", linux: "libvulkan.so.1", macos: "libvulkan.1.dylib"), System]
            \\fn vkGetInstanceProcAddr(instance: VkInstance, pName: cstring) ?*void;
            \\
            \\/// Finds a device's functions, called on it without the loader's dispatch.
            \\[Export(windows: "vulkan-1.dll", linux: "libvulkan.so.1", macos: "libvulkan.1.dylib"), System]
            \\fn vkGetDeviceProcAddr(device: VkDevice, pName: cstring) ?*void;
            \\
        );
        const kinds = [_]struct { Table, []const u8, []const u8 }{
            .{ .global, "Global", "vkGetInstanceProcAddr" },
            .{ .instance, "Instance", "vkGetInstanceProcAddr" },
            .{ .device, "Device", "vkGetDeviceProcAddr" },
        };
        for (kinds) |k| {
            try g.w().print("\n[Loads({s})]\nnamespace {s} {{\n", .{ k[2], k[1] });
            for (g.wanted_commands.keys()) |name| {
                if (std.mem.eql(u8, name, "vkGetInstanceProcAddr") or std.mem.eql(u8, name, "vkGetDeviceProcAddr")) continue;
                const cmd = try g.signature(name);
                if (try g.tableOf(cmd) != k[0]) continue;
                const proto = try parseDecl(g.a, cmd.child("proto").?);
                try g.w().print("    /// https://registry.khronos.org/vulkan/specs/latest/man/html/{s}.html\n    [System] fn {s}(", .{ name, name });
                var first = true;
                for (try cmd.all(g.a, "param")) |p| {
                    if (!forVulkan(p)) continue;
                    const d = try parseDecl(g.a, p);
                    try g.w().print("{s}{s}: {s}", .{ if (first) "" else ", ", d.name, try g.paramType(d) });
                    first = false;
                }
                try g.w().print(") {s};\n", .{try g.skryType(.{ .type = proto.type, .name = "", .stars = proto.stars })});
            }
            try g.w().writeAll("}\n");
        }
    }
};

/// A number from the registry: decimal, hex or negative.
fn number(text: []const u8) error{BadRegistry}!i128 {
    const t = std.mem.trim(u8, text, " ()");
    if (std.mem.startsWith(u8, t, "0x")) return std.fmt.parseInt(i128, t[2..], 16) catch error.BadRegistry;
    return std.fmt.parseInt(i128, t, 10) catch error.BadRegistry;
}

/// An API constant's C value, like `(~0U)` or `1000.0F`, as a `ty`.
fn constant(a: Allocator, value: []const u8, ty: []const u8) Error![]const u8 {
    const v = std.mem.trim(u8, value, " ()");
    if (v.len > 0 and v[0] == '~') {
        const digits = std.mem.trimEnd(u8, v[1..], "ULul");
        const n = std.fmt.parseInt(u64, digits, 10) catch return error.BadRegistry;
        const max: u64 = if (std.mem.eql(u8, ty, "u64")) std.math.maxInt(u64) else std.math.maxInt(u32);
        return std.fmt.allocPrint(a, "{d}", .{max - n});
    }
    if (std.mem.eql(u8, ty, "f32")) return std.mem.trimEnd(u8, v, "Ff");
    return std.mem.trimEnd(u8, v, "ULul");
}

/// Makes the library from vk.xml, and video.xml for the video codecs' types.
pub fn generate(a: Allocator, vk_xml: []const u8, video_xml: []const u8, version: []const u8, from: []const u8) Error!win32.Output {
    const root = try xml.parse(a, vk_xml);
    const video = try xml.parse(a, video_xml);
    var g: Gen = .{ .a = a, .out = .init(a) };
    try g.index(root);
    try g.index(video);
    try g.select(root);
    try g.write(&.{ root, video }, from);
    const files = try a.alloc(win32.File, 2);
    files[0] = .{ .path = "vulkan/skry.json", .text = try std.fmt.allocPrint(a, "{{\n  \"name\": \"Vulkan\",\n  \"version\": \"{s}\"\n}}\n", .{version}) };
    files[1] = .{ .path = "vulkan/vulkan.skry", .text = g.out.written() };
    return .{ .files = files, .notes = &.{} };
}

/// A `<type>`'s name: its attribute, its `<name>`, or its prototype's if it's a function pointer.
fn declName(a: Allocator, t: *const Node) Error!?[]const u8 {
    if (t.attr("name")) |n| return n;
    const holder = t.child("proto") orelse t;
    return if (holder.child("name")) |n| try n.text(a) else null;
}
