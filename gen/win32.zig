//! Makes the `Win32` library from win32metadata, with the namespaces asked for and what they use.

const std = @import("std");
const Md = @import("winmd.zig");

const Allocator = std.mem.Allocator;
const Error = Md.Error || std.Io.Writer.Error;

pub const File = struct { path: []const u8, text: []const u8 };

pub const Output = struct {
    files: []const File,
    /// What couldn't be written, and why.
    notes: []const []const u8,

    /// What has to be fixed before anything's written.
    failures: []const []const u8 = &.{},
};

const prefix = "Windows.Win32.";

/// Direct3D 9 parameters the docs say can be null. win32metadata doesn't have any.
const d3d9_optional = std.StaticStringMap([]const []const u8).initComptime(.{
    .{ "", &.{"pSharedHandle"} },
    .{ "CheckDeviceMultiSampleType", &.{"pQualityLevels"} },
    .{ "Present", &.{ "pSourceRect", "pDestRect", "pDirtyRegion" } },
    .{ "PresentEx", &.{ "pSourceRect", "pDestRect", "pDirtyRegion" } },
    .{ "CreateDeviceEx", &.{"pFullscreenDisplayMode"} },
    .{ "ResetEx", &.{"pFullscreenDisplayMode"} },
    .{ "GetAdapterModeCountEx", &.{"pFilter"} },
    .{ "EnumAdapterModesEx", &.{"pFilter"} },
    .{ "GetAdapterDisplayModeEx", &.{ "pMode", "pRotation" } },
    .{ "GetDisplayModeEx", &.{ "pMode", "pRotation" } },
    .{ "UpdateSurface", &.{ "pSourceRect", "pDestPoint" } },
    .{ "StretchRect", &.{ "pSourceRect", "pDestRect" } },
    .{ "ColorFill", &.{"pRect"} },
    .{ "SetRenderTarget", &.{"pRenderTarget"} },
    .{ "SetDepthStencilSurface", &.{"pNewZStencil"} },
    .{ "Clear", &.{"pRects"} },
    .{ "SetTexture", &.{"pTexture"} },
    .{ "ProcessVertices", &.{"pVertexDecl"} },
    .{ "SetVertexShader", &.{"pShader"} },
    .{ "SetPixelShader", &.{"pShader"} },
    .{ "SetStreamSource", &.{"pStreamData"} },
    .{ "SetIndices", &.{"pIndexData"} },
    .{ "DrawRectPatch", &.{ "pNumSegs", "pRectPatchInfo" } },
    .{ "DrawTriPatch", &.{ "pNumSegs", "pTriPatchInfo" } },
    .{ "CreateQuery", &.{"ppQuery"} },
    .{ "GetData", &.{"pData"} },
    .{ "GetDeclaration", &.{"pElement"} },
    .{ "GetFunction", &.{"param0"} },
    .{ "LockRect", &.{"pRect"} },
    .{ "LockBox", &.{"pBox"} },
    .{ "AddDirtyRect", &.{"pDirtyRect"} },
    .{ "AddDirtyBox", &.{"pDirtyBox"} },
});

/// WinHTTP parameters its docs say can be null, or have to be when it's asynchronous.
const winhttp_optional = std.StaticStringMap([]const []const u8).initComptime(.{
    .{ "", &.{"lpvStatusInformation"} },
    .{ "WinHttpOpenRequest", &.{ "pwszVerb", "pwszObjectName", "pwszVersion", "pwszReferrer", "ppwszAcceptTypes" } },
    .{ "WinHttpReceiveResponse", &.{"lpReserved"} },
    .{ "WinHttpReadData", &.{"lpdwNumberOfBytesRead"} },
    .{ "WinHttpWriteData", &.{"lpdwNumberOfBytesWritten"} },
    .{ "WinHttpQueryDataAvailable", &.{"lpdwNumberOfBytesAvailable"} },
    .{ "WinHttpQueryHeaders", &.{ "pwszName", "lpdwIndex" } },
    .{ "WinHttpSetCredentials", &.{ "pwszUserName", "pwszPassword", "pAuthParams" } },
    .{ "WinHttpWebSocketReceive", &.{ "pdwBytesRead", "peBufferType" } },
});

fn isOptional(ns: []const u8, method: []const u8, param: []const u8) bool {
    const list = if (std.mem.eql(u8, ns, "Windows.Win32.Graphics.Direct3D9"))
        &d3d9_optional
    else if (std.mem.eql(u8, ns, "Windows.Win32.Networking.WinHttp"))
        &winhttp_optional
    else
        return false;
    for ([_][]const u8{ "", method }) |m| for (list.get(m) orelse &.{}) |name| {
        if (std.mem.eql(u8, name, param)) return true;
    };
    return false;
}

/// Writes `roots` as `.skry` files under `win32/`. `files` are winmds, with `Windows.Win32.winmd` first.
pub fn generate(a: Allocator, files: []const *const Md, roots: []const []const u8, source: []const u8) Error!Output {
    var shared: Shared = .{};
    const gens = try a.alloc(Gen, files.len);
    for (gens, files, 0..) |*g, m, n| {
        g.* = .{ .a = a, .m = m, .attrs = try .init(m, a), .s = &shared, .base = if (n == 0) null else &gens[0] };
        try g.index();
        for (1..m.rows(.type_def) + 1) |i| {
            const row: u32 = @intCast(i);
            if (g.enclosing.contains(row)) continue;
            const td = m.typeDef(row);
            for (roots) |r| if (std.mem.eql(u8, td.namespace, r)) {
                try g.want(row);
            };
        }
    }
    // Keep going until no file has anything left, as one can use another's
    const done = try a.alloc(usize, gens.len);
    @memset(done, 0);
    var more = true;
    while (more) {
        more = false;
        for (gens, done) |*g, *i| while (i.* < g.wanted.count()) : (i.* += 1) {
            more = true;
            try g.decl(g.wanted.keys()[i.*]);
        };
    }
    return writeFiles(a, gens, &shared, source);
}

/// Which namespace has each function. Null if none do.
pub fn where(a: Allocator, files: []const *const Md, names: []const []const u8) Error![]const ?[]const u8 {
    const out = try a.alloc(?[]const u8, names.len);
    @memset(out, null);
    for (files) |m| for (1..m.rows(.type_def) + 1) |i| {
        const td = m.typeDef(@intCast(i));
        const apis = std.mem.eql(u8, td.name, "Apis");
        for (names, out) |n, *o| if (o.* == null and std.mem.eql(u8, n, td.name)) {
            o.* = td.namespace;
        };
        var me = td.methods.start;
        if (apis) while (me < td.methods.end) : (me += 1) note(names, out, m.str(m.get(.method_def, me, 3)), td.namespace);
        // Constants, and an enum's members as `Enum.Member`
        var f = td.fields.start;
        while (f < td.fields.end) : (f += 1) {
            const fname = m.str(m.get(.field, f, 1));
            note(names, out, fname, if (apis) td.namespace else try std.fmt.allocPrint(a, "{s}.{s}", .{ td.namespace, td.name }));
        }
    };
    return out;
}

fn note(names: []const []const u8, out: []?[]const u8, name: []const u8, at: []const u8) void {
    for (names, out) |n, *o| if (o.* == null and std.mem.eql(u8, n, name)) {
        o.* = at;
    };
}

const Kind = enum { enumeration, flags, structure, @"union", com, virtual, plain_interface, delegate, typedef, apis, class, other };

/// What every file's `Gen` writes to.
const Shared = struct {
    /// The architectures being written.
    arch: u8 = all_arches,

    /// Declarations x86 and x64 don't have, for `test/compiles.zig` to skip.
    absent: [2]std.ArrayList([]const u8) = .{ .empty, .empty },
    notes: std.ArrayList([]const u8) = .empty,
    noted: std.hash_map.String(void) = .empty,
    failures: std.ArrayList([]const u8) = .empty,
};

/// One winmd's declarations.
const Gen = struct {
    a: Allocator,
    m: *const Md,
    attrs: Md.Attributes,
    s: *Shared,

    /// Where to look for types this file doesn't have.
    base: ?*Gen,

    /// `Namespace.Name` to its TypeDef. The first one if architectures differ.
    by_name: std.hash_map.String(u32) = .empty,
    /// `Namespace.Name` to all its TypeDefs, more than one if architectures differ.
    variants: std.hash_map.String(std.ArrayList(u32)) = .empty,
    /// Which architectures a TypeDef is for, if not all.
    arches: std.hash_map.Auto(u32, u8) = .empty,
    /// A TypeDef's packing, if it has one.
    packs: std.hash_map.Auto(u32, u32) = .empty,
    enclosing: std.hash_map.Auto(u32, u32) = .empty,
    nested: std.hash_map.Auto(u32, std.ArrayList(u32)) = .empty,
    constants: std.hash_map.Auto(u32, u32) = .empty,
    impl_maps: std.hash_map.Auto(u32, u32) = .empty,
    field_offsets: std.hash_map.Auto(u32, u32) = .empty,
    /// TypeDefs to write, in the order they're found.
    wanted: std.array_hash_map.Auto(u32, void) = .empty,
    /// Each namespace's declarations, by TypeDef row.
    texts: std.array_hash_map.String(std.array_hash_map.Auto(u32, []const u8)) = .empty,

    fn index(g: *Gen) Error!void {
        const m = g.m;
        for (1..m.rows(.nested_class) + 1) |i| {
            const inner = m.get(.nested_class, @intCast(i), 0);
            const outer = m.get(.nested_class, @intCast(i), 1);
            try g.enclosing.put(g.a, inner, outer);
            const got = try g.nested.getOrPut(g.a, outer);
            if (!got.found_existing) got.value_ptr.* = .empty;
            try got.value_ptr.append(g.a, inner);
        }
        for (1..m.rows(.type_def) + 1) |i| {
            const row: u32 = @intCast(i);
            if (g.enclosing.contains(row)) continue;
            const td = m.typeDef(row);
            const full = try std.fmt.allocPrint(g.a, "{s}.{s}", .{ td.namespace, td.name });
            const got = try g.variants.getOrPut(g.a, full);
            if (!got.found_existing) {
                got.value_ptr.* = .empty;
                try g.by_name.put(g.a, full, row);
            }
            try got.value_ptr.append(g.a, row);
            const as = try g.attributes(.{ .table = .type_def, .index = row });
            if (attr(as, "SupportedArchitectureAttribute")) |sa| try g.arches.put(g.a, row, @intCast(bitsOf(sa.args[0]) & all_arches));
        }
        for (1..m.rows(.class_layout) + 1) |i| {
            const pack = m.get(.class_layout, @intCast(i), 0);
            if (pack != 0) try g.packs.put(g.a, m.get(.class_layout, @intCast(i), 2), pack);
        }
        for (1..m.rows(.constant) + 1) |i| try g.constants.put(g.a, m.get(.constant, @intCast(i), 1), @intCast(i));
        for (1..m.rows(.impl_map) + 1) |i| try g.impl_maps.put(g.a, m.get(.impl_map, @intCast(i), 1), @intCast(i));
        for (1..m.rows(.field_layout) + 1) |i| try g.field_offsets.put(g.a, m.get(.field_layout, @intCast(i), 1), m.get(.field_layout, @intCast(i), 0));
    }

    fn note(g: *Gen, comptime fmt: []const u8, args: anytype) Error!void {
        const text = try std.fmt.allocPrint(g.a, fmt, args);
        const got = try g.s.noted.getOrPut(g.a, text);
        if (!got.found_existing) try g.s.notes.append(g.a, text);
    }

    /// Reports a problem. Nothing's written until it's fixed.
    fn fail(g: *Gen, comptime fmt: []const u8, args: anytype) Error!void {
        try g.s.failures.append(g.a, try std.fmt.allocPrint(g.a, fmt, args));
    }

    fn want(g: *Gen, row: u32) Error!void {
        try g.wanted.put(g.a, row, {});
    }

    // Attributes

    fn attributes(g: *Gen, r: Md.Row) Error![]const Md.Attribute {
        const rows = g.attrs.of(r);
        const out = try g.a.alloc(Md.Attribute, rows.len);
        for (rows, out) |row, *o| o.* = try Md.attribute(g.m, g.a, row);
        return out;
    }

    fn attr(list: []const Md.Attribute, name: []const u8) ?Md.Attribute {
        for (list) |x| if (std.mem.eql(u8, x.name, name)) return x;
        return null;
    }

    // Names

    /// Its namespace. A nested type uses its outer type's.
    fn namespaceOf(g: *const Gen, row: u32) []const u8 {
        var r = row;
        while (g.enclosing.get(r)) |o| r = o;
        return g.m.typeDef(r).namespace;
    }

    /// Its name in Skry. Nested types add their outer type's, like `D3D11_BUFFER_SRV_Anonymous1`. Some add their architectures.
    fn nameOf(g: *Gen, row: u32) Error![]const u8 {
        const top = g.topOf(row);
        const group = g.variantsOf(top) orelse &.{};
        const plain = try g.plainName(row);
        if (group.len < 2) return plain;
        const differs = if (row != top) true else (try g.kindOf(row)) == .delegate and row != g.keeper(group);
        if (!differs) return plain;
        return std.fmt.allocPrint(g.a, "{s}_{s}", .{ plain, try archList(g.a, g.archOf(row), "_") });
    }

    fn plainName(g: *const Gen, row: u32) Error![]const u8 {
        const td = g.m.typeDef(row);
        const outer = g.enclosing.get(row) orelse return td.name;
        var short = td.name;
        if (std.mem.startsWith(u8, short, "_")) short = short[1..];
        for ([_][]const u8{ "_e__Union", "_e__Struct" }) |s| if (std.mem.endsWith(u8, short, s)) {
            short = short[0 .. short.len - s.len];
        };
        return std.fmt.allocPrint(g.a, "{s}_{s}", .{ try g.plainName(outer), short });
    }

    // Architectures

    fn topOf(g: *const Gen, row: u32) u32 {
        var r = row;
        while (g.enclosing.get(r)) |o| r = o;
        return r;
    }

    /// A type's variants per architecture, or null if there's only one.
    fn variantsOf(g: *const Gen, top: u32) ?[]const u32 {
        const td = g.m.typeDef(top);
        var buf: [512]u8 = undefined;
        const full = std.fmt.bufPrint(&buf, "{s}.{s}", .{ td.namespace, td.name }) catch return null;
        return if (g.variants.get(full)) |l| l.items else null;
    }

    /// The architectures it's for, from its outermost type.
    fn archOf(g: *const Gen, row: u32) u8 {
        return g.arches.get(g.topOf(row)) orelse all_arches;
    }

    /// The variant that keeps the name: x64's, or the first.
    fn keeper(g: *const Gen, group: []const u32) u32 {
        for (group) |r| if (g.archOf(r) & 2 != 0) return r;
        return group[0];
    }

    /// The variant of `full` for what's being written.
    fn pick(g: *const Gen, full: []const u8) ?u32 {
        const list = g.variants.get(full) orelse return null;
        for (list.items) |r| if (g.archOf(r) & g.s.arch != 0) return r;
        return list.items[0];
    }

    /// `Win32.Graphics.Dxgi` for `Windows.Win32.Graphics.Dxgi`.
    fn skryNamespace(g: *const Gen, ns: []const u8) Error![]const u8 {
        if (!std.mem.startsWith(u8, ns, prefix)) return std.fmt.allocPrint(g.a, "Win32.{s}", .{ns});
        return std.fmt.allocPrint(g.a, "Win32.{s}", .{ns[prefix.len..]});
    }

    /// What to call it from namespace `from`.
    fn refName(g: *Gen, row: u32, from: []const u8) Error![]const u8 {
        try g.want(row);
        const ns = g.namespaceOf(row);
        if (std.mem.eql(u8, ns, from)) return g.nameOf(row);
        return std.fmt.allocPrint(g.a, "{s}.{s}", .{ try g.skryNamespace(ns), try g.nameOf(row) });
    }

    /// A TypeDef, and the file it's in.
    const Def = struct { g: *Gen, row: u32 };

    const Resolved = union(enum) { def: Def, guid, unknown: []const u8 };

    fn resolve(g: *Gen, r: Md.Row) Error!Resolved {
        switch (r.table) {
            .type_def => return .{ .def = .{ .g = g, .row = r.index } },
            .type_ref => {
                const n = g.m.nameOf(r);
                if (std.mem.eql(u8, n.namespace, "System") and std.mem.eql(u8, n.name, "Guid")) return .guid;
                if (Md.decode(.resolution_scope, g.m.get(.type_ref, r.index, 0))) |scope| if (scope.table == .type_ref) {
                    const outer = switch (try g.resolve(scope)) {
                        .def => |d| d,
                        else => return .{ .unknown = n.name },
                    };
                    if (outer.g.nested.get(outer.row)) |list| for (list.items) |inner| {
                        if (std.mem.eql(u8, outer.g.m.typeDef(inner).name, n.name)) return .{ .def = .{ .g = outer.g, .row = inner } };
                    };
                    return .{ .unknown = n.name };
                };
                const full = try std.fmt.allocPrint(g.a, "{s}.{s}", .{ n.namespace, n.name });
                if (g.pick(full)) |d| return .{ .def = .{ .g = g, .row = d } };
                if (g.base) |b| if (b.pick(full)) |d| return .{ .def = .{ .g = b, .row = d } };
                return .{ .unknown = full };
            },
            else => return .{ .unknown = "a TypeSpec" },
        }
    }

    fn kindOf(g: *Gen, row: u32) Error!Kind {
        const td = g.m.typeDef(row);
        const as = try g.attributes(.{ .table = .type_def, .index = row });
        if (td.flags & 0x20 != 0) {
            // COM starts at IUnknown. A vtable that doesn't is a virtual trait without an IID
            if (!try g.rootsAtUnknown(row)) return .virtual;
            return if (attr(as, "GuidAttribute") != null) .com else .plain_interface;
        }
        const base = if (td.extends) |e| g.m.nameOf(e).name else return .other;
        if (std.mem.eql(u8, base, "Enum")) return if (attr(as, "FlagsAttribute") != null) .flags else .enumeration;
        if (std.mem.eql(u8, base, "MulticastDelegate")) return .delegate;
        if (std.mem.eql(u8, base, "Object")) return if (std.mem.eql(u8, td.name, "Apis")) .apis else .other;
        if (!std.mem.eql(u8, base, "ValueType")) return .other;
        // A COM class is an empty struct with its CLSID
        if (td.fields.start == td.fields.end and attr(as, "GuidAttribute") != null) return .class;
        if (attr(as, "NativeTypedefAttribute") != null or attr(as, "MetadataTypedefAttribute") != null) return .typedef;
        if (td.flags & 0x18 == 0x10) {
            var f = td.fields.start;
            while (f < td.fields.end) : (f += 1) if ((g.field_offsets.get(f) orelse 0) != 0) return .structure;
            return .@"union";
        }
        return .structure;
    }

    fn rootsAtUnknown(g: *Gen, row: u32) Error!bool {
        var at: Def = .{ .g = g, .row = row };
        while (true) {
            if (std.mem.eql(u8, at.g.m.typeDef(at.row).name, "IUnknown")) return true;
            at = switch (try at.g.resolve(at.g.baseOf(at.row) orelse return false)) {
                .def => |d| d,
                else => return false,
            };
        }
    }

    /// An interface's base, from its first InterfaceImpl.
    fn baseOf(g: *Gen, row: u32) ?Md.Row {
        for (1..g.m.rows(.interface_impl) + 1) |i| if (g.m.get(.interface_impl, @intCast(i), 0) == row) {
            return Md.decode(.type_def_or_ref, g.m.get(.interface_impl, @intCast(i), 1));
        };
        return null;
    }

    fn bitsOf(v: Md.Value) u64 {
        return switch (v) {
            .int => |x| @bitCast(x),
            .uint => |x| x,
            else => 0,
        };
    }

    // Types

    const Place = struct {
        /// The namespace it's written in.
        ns: []const u8,
        /// Whether it can be null: an optional parameter, a field or a result.
        nullable: bool = false,
        /// Marked `Const`. win32metadata writes `PCWSTR` as a const `PWSTR`.
        constant: bool = false,
    };

    fn prim(p: Md.Prim) []const u8 {
        return switch (p) {
            .char => "utf16",
            .string, .object => "usize",
            else => @tagName(p),
        };
    }

    fn ty(g: *Gen, t: Md.Type, at: Place) Error![]const u8 {
        const q = if (at.nullable) "?" else "";
        const inner: Place = .{ .ns = at.ns };
        return switch (t) {
            .prim => |p| prim(p),
            .pointer => |c| switch (c.*) {
                .prim => |p| if (p == .void) std.fmt.allocPrint(g.a, "{s}*void", .{q}) else std.fmt.allocPrint(g.a, "{s}*{s}", .{ q, prim(p) }),
                else => std.fmt.allocPrint(g.a, "{s}*{s}", .{ q, try g.ty(c.*, inner) }),
            },
            .array => |arr| std.fmt.allocPrint(g.a, "[{d}]{s}", .{ arr.len, try g.ty(arr.of.*, inner) }),
            .function => blk: {
                try g.note("function pointers in signatures are written as *void", .{});
                break :blk std.fmt.allocPrint(g.a, "{s}*void", .{q});
            },
            .other => blk: {
                try g.note("a type win32metadata gives that this doesn't read is written as usize", .{});
                break :blk "usize";
            },
            .named => |r| switch (try g.resolve(r)) {
                .guid => "Guid",
                .unknown => |n| blk: {
                    try g.note("{s} isn't in the metadata, so it's written as usize", .{n});
                    break :blk "usize";
                },
                .def => |d| d.g.named(d.row, at),
            },
        };
    }

    fn named(g: *Gen, given: u32, at: Place) Error![]const u8 {
        const q = if (at.nullable) "?" else "";
        // The variant for what's being written
        var d = given;
        for (g.variantsOf(given) orelse &.{}) |r| if (g.archOf(r) & g.s.arch != 0) {
            d = r;
            break;
        };
        const full = try std.fmt.allocPrint(g.a, "{s}.{s}", .{ g.namespaceOf(d), g.m.typeDef(d).name });
        return switch (try g.kindOf(d)) {
            // An interface is used through a pointer
            .com, .virtual => std.fmt.allocPrint(g.a, "{s}*{s}", .{ q, try g.refName(d, at.ns) }),
            .plain_interface => blk: {
                try g.note("{s} extends IUnknown without an IID of its own, written as *void", .{full});
                break :blk std.fmt.allocPrint(g.a, "{s}*void", .{q});
            },
            // Callbacks are often null, and others have no default
            .delegate => std.fmt.allocPrint(g.a, "?{s}", .{try g.refName(d, at.ns)}),
            .typedef => g.typedef(d, at),
            else => g.refName(d, at.ns),
        };
    }

    /// Constant text is `cstring` or `osstring`, other text is a pointer. The rest are thin types.
    fn typedef(g: *Gen, d: u32, at: Place) Error![]const u8 {
        const q = if (at.nullable) "?" else "";
        const td = g.m.typeDef(d);
        if (std.mem.eql(u8, td.name, "PCSTR") or (at.constant and std.mem.eql(u8, td.name, "PSTR"))) return std.fmt.allocPrint(g.a, "{s}cstring", .{q});
        // Windows' own text is UTF-16, so it's `osstring`, and `PCSTR` is `cstring`
        if (std.mem.eql(u8, td.name, "PCWSTR") or (at.constant and std.mem.eql(u8, td.name, "PWSTR"))) return std.fmt.allocPrint(g.a, "{s}osstring", .{q});
        if (std.mem.eql(u8, td.name, "PSTR")) return std.fmt.allocPrint(g.a, "{s}*utf8", .{q});
        if (std.mem.eql(u8, td.name, "PWSTR") or std.mem.eql(u8, td.name, "BSTR")) return std.fmt.allocPrint(g.a, "{s}*utf16", .{q});
        return g.refName(d, at.ns);
    }

    /// What a typedef wraps, or null if it can't be a thin type. Pointers are `isize`, so `INVALID_HANDLE_VALUE` is -1.
    fn typedefBacking(g: *Gen, d: u32) Error!?[]const u8 {
        const td = g.m.typeDef(d);
        if (td.fields.end - td.fields.start != 1) return null;
        const t = try g.m.fieldType(g.a, g.m.get(.field, td.fields.start, 2));
        return switch (t) {
            .pointer, .function => "isize",
            .prim => |p| switch (p) {
                .i8, .u8, .i16, .u16, .i32, .u32, .i64, .u64, .isize, .usize => @tagName(p),
                .char => "u16",
                else => null,
            },
            .named => |r| switch (try g.resolve(r)) {
                .def => |inner| if (try inner.g.kindOf(inner.row) == .typedef) try inner.g.typedefBacking(inner.row) else null,
                else => null,
            },
            else => null,
        };
    }

    // Declarations

    fn decl(g: *Gen, row: u32) Error!void {
        const ns = g.namespaceOf(row);
        var out: std.Io.Writer.Allocating = .init(g.a);
        const w = &out.writer;
        const as = try g.attributes(.{ .table = .type_def, .index = row });
        const kind = try g.kindOf(row);
        // A struct's variants go in one struct
        const self = [_]u32{row};
        const group = if (g.enclosing.contains(row)) &self else g.variantsOf(row) orelse &self;
        const merged = group.len > 1 and (kind == .structure or kind == .@"union");
        if (merged and row != group[0]) return g.want(group[0]);
        var arch: u8 = 0;
        for (if (merged) group else &[_]u32{row}) |r| arch |= g.archOf(r);
        const saved = g.s.arch;
        defer g.s.arch = saved;
        g.s.arch = arch;
        const name = if (kind == .class) try std.fmt.allocPrint(g.a, "CLSID_{s}", .{try g.nameOf(row)}) else try g.nameOf(row);
        if (kind != .apis) try docOf(w, "", as);
        if (kind != .apis and arch != all_arches) try w.print("[Only({s})]\n", .{try archList(g.a, arch, " | ")});
        if (kind != .apis) for (&g.s.absent, 0..) |*list, i| if (arch & (@as(u8, 1) << @intCast(i)) == 0) {
            try list.append(g.a, try std.fmt.allocPrint(g.a, "{s}.{s}", .{ try g.skryNamespace(ns), name }));
        };
        switch (kind) {
            .enumeration, .flags => try g.enumDecl(w, row, name, kind == .flags),
            .structure, .@"union" => try g.structDecl(w, row, name, ns, kind == .@"union"),
            .com, .virtual => try g.comDecl(w, row, name, ns, as, kind == .virtual),
            .delegate => try g.delegateDecl(w, row, name, ns, as),
            .typedef => {
                const backing = try g.typedefBacking(row) orelse {
                    try g.note("{s} is a typedef of a type an enum can't hold", .{name});
                    return;
                };
                try w.print("type {s}: {s};\n", .{ name, backing });
            },
            .apis => try g.apis(w, row, ns),
            .class => try guidConst(w, name, attr(as, "GuidAttribute").?) orelse return,
            .plain_interface, .other => return,
        }
        const got = try g.texts.getOrPut(g.a, ns);
        if (!got.found_existing) got.value_ptr.* = .empty;
        try got.value_ptr.put(g.a, row, out.written());
    }

    /// `const name: Guid = ...`, or null if `gu` isn't a GUID.
    fn guidConst(w: *std.Io.Writer, name: []const u8, gu: Md.Attribute) Error!?void {
        if (gu.args.len != 11) return null;
        try w.print("const {s}: Guid = {{ data1: 0x{x:0>8}, data2: 0x{x:0>4}, data3: 0x{x:0>4}, data4: {{ ", .{ name, bitsOf(gu.args[0]), bitsOf(gu.args[1]), bitsOf(gu.args[2]) });
        for (gu.args[3..], 0..) |v, i| try w.print("{s}0x{x:0>2}", .{ if (i > 0) ", " else "", bitsOf(v) });
        try w.writeAll(" } };\n");
    }

    fn docOf(w: *std.Io.Writer, indent: []const u8, as: []const Md.Attribute) Error!void {
        const d = attr(as, "DocumentationAttribute") orelse return;
        if (d.args.len == 0 or d.args[0] != .string) return;
        const url = d.args[0].string orelse return;
        try w.print("{s}/// {s}\n", .{ indent, url });
    }

    fn enumDecl(g: *Gen, w: *std.Io.Writer, row: u32, name: []const u8, flags: bool) Error!void {
        const td = g.m.typeDef(row);
        var backing: []const u8 = "i32";
        var f = td.fields.start;
        while (f < td.fields.end) : (f += 1) if (std.mem.eql(u8, g.m.str(g.m.get(.field, f, 1)), "value__")) {
            backing = prim((try g.m.fieldType(g.a, g.m.get(.field, f, 2))).prim);
        };
        try w.print("{s} {s}: {s} {{\n", .{ if (flags) "bitfield" else "enum", name, backing });
        if (flags) return g.flagsBody(w, row, name, std.fmt.parseInt(u7, backing[1..], 10) catch 64);
        f = td.fields.start;
        while (f < td.fields.end) : (f += 1) {
            const c = g.constants.get(Md.encode(.has_constant, .{ .table = .field, .index = f })) orelse continue;
            try w.print("    {s} = {f},\n", .{ g.m.str(g.m.get(.field, f, 1)), number(try Md.constantValue(g.m, c)) });
        }
        try w.writeAll("}\n");
    }

    /// Each bit is a field with its first name. Aliases, combinations and masks are constants.
    fn flagsBody(g: *Gen, w: *std.Io.Writer, row: u32, name: []const u8, width: u7) Error!void {
        const td = g.m.typeDef(row);
        // A negative value goes past its backing
        const mask: u64 = if (width >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(width)) - 1;
        var names: [64]?[]const u8 = @splat(null);
        var f = td.fields.start;
        while (f < td.fields.end) : (f += 1) {
            const c = g.constants.get(Md.encode(.has_constant, .{ .table = .field, .index = f })) orelse continue;
            const bits = bitsOf(try Md.constantValue(g.m, c)) & mask;
            if (bits == 0 or !std.math.isPowerOfTwo(bits) or names[@ctz(bits)] != null) continue;
            names[@ctz(bits)] = g.m.str(g.m.get(.field, f, 1));
            try w.print("    [Bit({d})] {s}: bool,\n", .{ @ctz(bits), names[@ctz(bits)].? });
        }
        f = td.fields.start;
        while (f < td.fields.end) : (f += 1) {
            const c = g.constants.get(Md.encode(.has_constant, .{ .table = .field, .index = f })) orelse continue;
            const bits = bitsOf(try Md.constantValue(g.m, c)) & mask;
            const fname = g.m.str(g.m.get(.field, f, 1));
            if (bits != 0 and std.math.isPowerOfTwo(bits) and std.mem.eql(u8, names[@ctz(bits)].?, fname)) continue;
            // Masks can have bits with no field, so write them as numbers
            var parts: std.ArrayList(u8) = .empty;
            var rest = bits;
            const by_fields = while (rest != 0) : (rest &= rest - 1) {
                const field = names[@ctz(rest)] orelse break false;
                try parts.print(g.a, "{s}{s}: true", .{ if (parts.items.len > 0) ", " else "", field });
            } else true;
            if (by_fields) {
                try w.print("    const {s}: {s} = {{ {s} }},\n", .{ fname, name, parts.items });
            } else {
                try w.print("    const {s}: {s} = 0x{x},\n", .{ fname, name, bits });
            }
        }
        try w.writeAll("}\n");
    }

    const Field = struct { attrs: []const u8, body: []const u8, arch: u8 };

    /// A struct or union with its variants merged. Fields that aren't in all of them get `[Only]`.
    fn structDecl(g: *Gen, w: *std.Io.Writer, row: u32, name: []const u8, ns: []const u8, is_union: bool) Error!void {
        const self = [_]u32{row};
        const group = if (g.enclosing.contains(row)) &self else g.variantsOf(row) orelse &self;
        const all = g.s.arch;
        try g.packDecl(w, group);
        var fields: std.ArrayList(Field) = .empty;
        // One architecture at a time, as field types can differ
        for (group) |r| for (0..3) |bit| {
            const one: u8 = @as(u8, 1) << @intCast(bit);
            if (g.archOf(r) & all & one == 0) continue;
            g.s.arch = one;
            defer g.s.arch = all;
            var at: usize = 0;
            for (try g.fieldsOf(r, ns, is_union)) |f| {
                const found = for (fields.items[at..], at..) |e, i| {
                    if (std.mem.eql(u8, e.attrs, f.attrs) and std.mem.eql(u8, e.body, f.body)) break i;
                } else null;
                if (found) |i| {
                    fields.items[i].arch |= g.s.arch;
                    at = i + 1;
                } else {
                    try fields.insert(g.a, at, f);
                    at += 1;
                }
            }
        };
        try w.print("{s} {s} {{\n", .{ if (is_union) "union" else "struct", name });
        for (fields.items) |f| {
            var attrs: std.ArrayList(u8) = .empty;
            if (f.arch != all) try attrs.print(g.a, "Only({s})", .{try archList(g.a, f.arch, " | ")});
            if (f.attrs.len > 0) try attrs.print(g.a, "{s}{s}", .{ if (attrs.items.len > 0) ", " else "", f.attrs });
            if (attrs.items.len > 0) try w.print("    [{s}] {s},\n", .{ attrs.items, f.body }) else try w.print("    {s},\n", .{f.body});
        }
        try w.writeAll("}\n");
    }

    /// `[Pack(n)]`, per architecture if they differ.
    fn packDecl(g: *Gen, w: *std.Io.Writer, group: []const u32) Error!void {
        const first = g.packs.get(group[0]) orelse 0;
        var same = true;
        for (group[1..]) |r| same = same and (g.packs.get(r) orelse 0) == first;
        if (same) {
            if (first != 0) try w.print("[Pack({d})]\n", .{first});
            return;
        }
        // Fields align to their size without packing, which is at most 8
        try w.print("[Pack({d}", .{if (first == 0) 8 else first});
        for (group[1..]) |r| {
            const p = g.packs.get(r) orelse 0;
            if (p != first) try w.print(", {s}: {d}", .{ try archList(g.a, g.archOf(r), " | "), if (p == 0) 8 else p });
        }
        try w.writeAll(")]\n");
    }

    fn fieldsOf(g: *Gen, row: u32, ns: []const u8, is_union: bool) Error![]const Field {
        const td = g.m.typeDef(row);
        const explicit = !is_union and td.flags & 0x18 == 0x10;
        var out: std.ArrayList(Field) = .empty;
        var f = td.fields.start;
        while (f < td.fields.end) : (f += 1) {
            const fname = g.m.str(g.m.get(.field, f, 1));
            const fas = try g.attributes(.{ .table = .field, .index = f });
            const t = try g.m.fieldType(g.a, g.m.get(.field, f, 2));
            var text = try g.ty(t, .{ .ns = ns, .nullable = true, .constant = attr(fas, "ConstAttribute") != null });
            if (attr(fas, "AssociatedEnumAttribute")) |ae| if (try g.associated(ae, t, ns)) |e| {
                text = e;
            };
            const at = if (explicit) try std.fmt.allocPrint(g.a, "Offset({d})", .{g.field_offsets.get(f) orelse 0}) else "";
            var bits: std.ArrayList(u8) = .empty;
            for (fas) |x| if (std.mem.eql(u8, x.name, "NativeBitfieldAttribute") and x.args.len == 3) {
                const bn = x.args[0].string orelse continue;
                try bits.print(g.a, "{s}[Bit({d})] {s}: {s}: {d}", .{ if (bits.items.len > 0) ", " else "", x.args[1].int, bn, text, x.args[2].int });
            };
            const body = if (bits.items.len > 0)
                try std.fmt.allocPrint(g.a, "{s}: bitfield: {s} {{ {s} }}", .{ fname, text, bits.items })
            else
                try std.fmt.allocPrint(g.a, "{s}: {s}", .{ fname, text });
            try out.append(g.a, .{ .attrs = at, .body = body, .arch = g.s.arch });
        }
        return out.items;
    }

    /// The enum a whole number field holds, if it's the same size.
    fn associated(g: *Gen, ae: Md.Attribute, t: Md.Type, ns: []const u8) Error!?[]const u8 {
        if (ae.args.len == 0) return null;
        const en = ae.args[0].string orelse return null;
        if (t != .prim) return null;
        const size: u8 = switch (t.prim) {
            .i32, .u32 => 4,
            .i16, .u16 => 2,
            .i8, .u8 => 1,
            else => return null,
        };
        const row = g.by_name.get(try std.fmt.allocPrint(g.a, "{s}.{s}", .{ ns, en })) orelse return null;
        const td = g.m.typeDef(row);
        var f = td.fields.start;
        while (f < td.fields.end) : (f += 1) if (std.mem.eql(u8, g.m.str(g.m.get(.field, f, 1)), "value__")) {
            const bt = try g.m.fieldType(g.a, g.m.get(.field, f, 2));
            const bsize: u8 = switch (bt.prim) {
                .i32, .u32 => 4,
                .i16, .u16 => 2,
                .i8, .u8 => 1,
                else => 0,
            };
            if (bsize != size) return null;
        };
        return try g.refName(row, ns);
    }

    /// A COM interface, or a virtual trait if it doesn't start at IUnknown.
    fn comDecl(g: *Gen, w: *std.Io.Writer, row: u32, name: []const u8, ns: []const u8, as: []const Md.Attribute, virtual: bool) Error!void {
        if (virtual) try w.writeAll("[Virtual]\n") else {
            const gu = attr(as, "GuidAttribute").?;
            if (gu.args.len != 11) return error.BadMetadata;
            var b: [8]u64 = undefined;
            for (&b, gu.args[3..]) |*x, v| x.* = bitsOf(v);
            try w.print("[Iid(\"{x:0>8}-{x:0>4}-{x:0>4}-{x:0>2}{x:0>2}-{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}{x:0>2}\")]\n", .{ bitsOf(gu.args[0]), bitsOf(gu.args[1]), bitsOf(gu.args[2]), b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7] });
        }
        if (g.baseOf(row)) |b| {
            const base = switch (try g.resolve(b)) {
                .def => |d| try d.g.refName(d.row, ns),
                else => return error.BadMetadata,
            };
            try w.print("trait {s}: {s} {{\n", .{ name, base });
        } else try w.print("trait {s} {{\n", .{name});
        const td = g.m.typeDef(row);
        var seen: std.hash_map.String(u32) = .empty;
        if (g.baseOf(row)) |b| try g.countMethods(b, &seen);
        var me = td.methods.start;
        while (me < td.methods.end) : (me += 1) {
            var mn = g.m.str(g.m.get(.method_def, me, 3));
            const got = try seen.getOrPut(g.a, mn);
            if (got.found_existing) {
                got.value_ptr.* += 1;
                mn = try std.fmt.allocPrint(g.a, "{s}{d}", .{ mn, got.value_ptr.* });
            } else {
                got.value_ptr.* = 1;
            }
            try docOf(w, "    ", try g.attributes(.{ .table = .method_def, .index = me }));
            try w.print("    fn {s}", .{mn});
            try g.signature(w, me, ns);
        }
        try w.writeAll("}\n");
    }

    /// Counts each name in `of` and its bases, to number overloads.
    fn countMethods(g: *Gen, of: anytype, seen: *std.hash_map.String(u32)) Error!void {
        const d = switch (try g.resolve(of)) {
            .def => |d| d,
            else => return error.BadMetadata,
        };
        if (d.g.baseOf(d.row)) |b| try d.g.countMethods(b, seen);
        const td = d.g.m.typeDef(d.row);
        var me = td.methods.start;
        while (me < td.methods.end) : (me += 1) {
            const got = try seen.getOrPut(g.a, d.g.m.str(d.g.m.get(.method_def, me, 3)));
            got.value_ptr.* = if (got.found_existing) got.value_ptr.* + 1 else 1;
        }
    }

    /// A callback, as an alias of a `*fn`.
    fn delegateDecl(g: *Gen, w: *std.Io.Writer, row: u32, name: []const u8, ns: []const u8, as: []const Md.Attribute) Error!void {
        const conv = if (attr(as, "UnmanagedFunctionPointerAttribute")) |u| switch (if (u.args.len > 0) bitsOf(u.args[0]) else 1) {
            2 => "Cdecl",
            3 => "Stdcall",
            4 => "Thiscall",
            5 => "Fastcall",
            else => "System",
        } else "System";
        const td = g.m.typeDef(row);
        var me = td.methods.start;
        while (me < td.methods.end) : (me += 1) {
            if (!std.mem.eql(u8, g.m.str(g.m.get(.method_def, me, 3)), "Invoke")) continue;
            try w.print("[{s}]\ntype {s} = *fn", .{ conv, name });
            return g.signature(w, me, ns);
        }
        return error.BadMetadata;
    }

    /// `(a: T, ...) R;\n`, from a method's signature.
    fn signature(g: *Gen, w: *std.Io.Writer, me: u32, ns: []const u8) Error!void {
        const sig = try g.m.methodSig(g.a, g.m.get(.method_def, me, 4));
        const names = try g.a.alloc([]const u8, sig.params.len);
        const optional = try g.a.alloc(bool, sig.params.len);
        const constants = try g.a.alloc(bool, sig.params.len);
        for (names, 0..) |*n, i| n.* = try std.fmt.allocPrint(g.a, "p{d}", .{i});
        @memset(optional, false);
        @memset(constants, false);
        const ps = g.m.methodParams(me);
        var p = ps.start;
        while (p < ps.end) : (p += 1) {
            const seq = g.m.get(.param, p, 1);
            if (seq == 0 or seq > sig.params.len) continue;
            names[seq - 1] = g.m.str(g.m.get(.param, p, 2));
            optional[seq - 1] = g.m.get(.param, p, 0) & 0x10 != 0 or isOptional(ns, g.m.str(g.m.get(.method_def, me, 3)), names[seq - 1]);
            constants[seq - 1] = attr(try g.attributes(.{ .table = .param, .index = p }), "ConstAttribute") != null;
        }
        try w.writeByte('(');
        for (sig.params, names, optional, constants, 0..) |t, n, o, c, i| {
            try w.print("{s}{s}: {s}", .{ if (i > 0) ", " else "", n, try g.ty(t, .{ .ns = ns, .nullable = o, .constant = c }) });
        }
        try w.print(") {s};\n", .{try g.ty(sig.ret, .{ .ns = ns, .nullable = true })});
    }

    /// A namespace's constants and functions.
    fn apis(g: *Gen, w: *std.Io.Writer, row: u32, ns: []const u8) Error!void {
        const td = g.m.typeDef(row);
        // If architectures differ, the x64 one keeps the name
        var first_of: std.hash_map.String(u32) = .empty;
        var me = td.methods.start;
        while (me < td.methods.end) : (me += 1) {
            const got = try first_of.getOrPut(g.a, g.m.str(g.m.get(.method_def, me, 3)));
            if (!got.found_existing or (g.methodArch(got.value_ptr.*) & 2 == 0 and g.methodArch(me) & 2 != 0)) got.value_ptr.* = me;
        }
        var f = td.fields.start;
        while (f < td.fields.end) : (f += 1) {
            const fname = g.m.str(g.m.get(.field, f, 1));
            // Every x86 compiler has these as macros, with its own values
            if (std.mem.startsWith(u8, fname, "_MM_HINT_")) continue;
            const fas = try g.attributes(.{ .table = .field, .index = f });
            const t = try g.m.fieldType(g.a, g.m.get(.field, f, 2));
            if (g.constants.get(Md.encode(.has_constant, .{ .table = .field, .index = f }))) |c| {
                const v = try Md.constantValue(g.m, c);
                try g.constant(w, fname, t, v, ns);
            } else if (attr(fas, "GuidAttribute")) |gu| {
                try guidConst(w, fname, gu) orelse continue;
            } else try g.note("constants like {s}, given as text, aren't written", .{fname});
        }
        me = td.methods.start;
        while (me < td.methods.end) : (me += 1) {
            const mn = g.m.str(g.m.get(.method_def, me, 3));
            const arch = g.methodArch(me);
            const im = g.impl_maps.get(Md.encode(.member_forwarded, .{ .table = .method_def, .index = me })) orelse continue;
            var lib = g.m.str(g.m.get(.module_ref, g.m.get(.impl_map, im, 3), 0));
            if (std.mem.indexOfScalar(u8, lib, '.') == null) lib = try std.fmt.allocPrint(g.a, "{s}.dll", .{lib});
            const import = g.m.str(g.m.get(.impl_map, im, 2));
            const conv: []const u8 = switch (g.m.get(.impl_map, im, 0) & 0x700) {
                0x200 => "Cdecl",
                0x300 => "Stdcall",
                0x400 => "Thiscall",
                0x500 => "Fastcall",
                else => "System",
            };
            try docOf(w, "", try g.attributes(.{ .table = .method_def, .index = me }));
            const short = if (first_of.get(mn).? == me) mn else try std.fmt.allocPrint(g.a, "{s}_{s}", .{ mn, try archList(g.a, arch, "_") });
            const symbol = if (import.len == 0) mn else import;
            const sym = if (std.mem.eql(u8, symbol, short)) "" else try std.fmt.allocPrint(g.a, "!{s}", .{symbol});
            const only = if (arch == all_arches) "" else try std.fmt.allocPrint(g.a, ", Only({s})", .{try archList(g.a, arch, " | ")});
            try w.print("[Export(\"{s}{s}\"), {s}{s}] fn {s}", .{ lib, sym, conv, only, short });
            for (&g.s.absent, 0..) |*list, i| if (arch & (@as(u8, 1) << @intCast(i)) == 0) {
                try list.append(g.a, try std.fmt.allocPrint(g.a, "{s}.{s}", .{ try g.skryNamespace(ns), short }));
            };
            g.s.arch = arch;
            defer g.s.arch = all_arches;
            try g.signature(w, me, ns);
        }
    }

    fn methodArch(g: *Gen, me: u32) u8 {
        const as = g.attributes(.{ .table = .method_def, .index = me }) catch return all_arches;
        const sa = attr(as, "SupportedArchitectureAttribute") orelse return all_arches;
        return @intCast(bitsOf(sa.args[0]) & all_arches);
    }

    fn constant(g: *Gen, w: *std.Io.Writer, name: []const u8, t: Md.Type, v: Md.Value, ns: []const u8) Error!void {
        if (v == .string) {
            const units = v.string orelse return;
            var text: std.ArrayList(u8) = .empty;
            var i: usize = 0;
            while (i + 1 < units.len) : (i += 2) {
                const c = std.mem.readInt(u16, units[i..][0..2], .little);
                if (c < 0x20 or c > 0x7e or c == '"' or c == '\\') return g.note("text constants with escapes, like {s}, aren't written", .{name});
                try text.append(g.a, @intCast(c));
            }
            try w.print("const {s}: string = \"{s}\";\n", .{ name, text.items });
            return;
        }
        var text = try g.ty(t, .{ .ns = ns });
        // A pointer, like from MAKEINTRESOURCE, is its number
        if (std.mem.startsWith(u8, text, "*")) text = "isize";
        // An enum's value is its number
        if (t == .named) if (try g.resolve(t.named) == .def) {
            const d = (try g.resolve(t.named)).def;
            const k = try d.g.kindOf(d.row);
            if (k == .enumeration or k == .flags) return g.note("enum-typed constants like {s} aren't written", .{name});
        };
        try w.print("const {s}: {s} = {f};\n", .{ name, text, Number{ .v = v, .f32 = std.mem.eql(u8, text, "f32") } });
    }

    const Number = struct {
        v: Md.Value,
        f32: bool = false,
        pub fn format(n: Number, w: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (n.v) {
                .int => |x| try w.print("{d}", .{x}),
                .uint => |x| try w.print("{d}", .{x}),
                .bool => |x| try w.print("{d}", .{@intFromBool(x)}),
                .float => |x| if (std.math.isNan(x) or std.math.isInf(x)) {
                    try w.writeAll("0");
                } else if (x == @trunc(x)) {
                    try w.print("{d}.0", .{x});
                } else if (n.f32) {
                    try w.print("{d}", .{@as(f32, @floatCast(x))});
                } else try w.print("{d}", .{x}),
                else => try w.writeAll("0"),
            }
        }
    };

    fn number(v: Md.Value) Number {
        return .{ .v = v };
    }
};

/// Writes `Win32` as one library with a file per namespace, as they all need each other.
fn writeFiles(a: Allocator, gens: []const Gen, s: *const Shared, source: []const u8) Error!Output {
    var out: std.ArrayList(File) = .empty;
    for (gens) |*g| for (g.texts.keys(), g.texts.values()) |ns, *decls| {
        const sorted = try a.dupe(u32, decls.keys());
        std.mem.sort(u32, sorted, {}, std.sort.asc(u32));
        var text: std.ArrayList(u8) = .empty;
        try text.print(a, "//! Generated from {s}. Don't edit.\n\n[Only(windows)] namespace {s};\n", .{ source, try g.skryNamespace(ns) });
        for (sorted) |row| {
            const d = decls.get(row).?;
            if (d.len == 0) continue;
            try text.print(a, "\n{s}", .{d});
        }
        try out.append(a, .{ .path = try std.fmt.allocPrint(a, "{s}/{s}.skry", .{ try dirOf(a, ns), try lower(a, lastPart(ns)) }), .text = text.items });
    };
    var absent: std.ArrayList(u8) = .empty;
    try absent.appendSlice(a, "//! Generated by `zig build gen`. Declarations each platform doesn't have.\n");
    for (s.absent, [_][]const u8{ "windows_x86", "windows_x64" }) |list, platform| {
        try absent.print(a, "\npub const {s} = [_][]const u8{{\n", .{platform});
        for (list.items) |n| try absent.print(a, "    \"{s}\",\n", .{n});
        try absent.appendSlice(a, "};\n");
    }
    try out.append(a, .{ .path = "test/absent.zig", .text = absent.items });
    try out.append(a, .{ .path = "win32/skry.json", .text = "{\n  \"name\": \"Win32\"\n}\n" });
    return .{ .files = out.items, .notes = s.notes.items, .failures = s.failures.items };
}

/// SupportedArchitecture's bits, with their names.
const all_arches: u8 = 7;
const arch_names = [_][]const u8{ "x86", "x64", "arm64" };

/// `x86 | x64` for `Only`, with `sep` " | ".
fn archList(a: Allocator, arch: u8, sep: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (arch_names, 0..) |n, i| if (arch & (@as(u8, 1) << @intCast(i)) != 0) {
        try out.print(a, "{s}{s}", .{ if (out.items.len > 0) sep else "", n });
    };
    return out.items;
}

fn lastPart(ns: []const u8) []const u8 {
    return ns[(std.mem.lastIndexOfScalar(u8, ns, '.') orelse return ns) + 1 ..];
}

fn lower(a: Allocator, s: []const u8) Error![]const u8 {
    return std.ascii.allocLowerString(a, s);
}

/// `win32/graphics/dxgi` for `Windows.Win32.Graphics.Dxgi`.
fn dirOf(a: Allocator, ns: []const u8) Error![]const u8 {
    const rest = if (std.mem.startsWith(u8, ns, prefix)) ns[prefix.len..] else ns;
    const l = try lower(a, rest);
    return std.fmt.allocPrint(a, "win32/{s}", .{try std.mem.replaceOwned(u8, a, l, ".", "/")});
}
