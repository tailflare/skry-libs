//! Reads a `.winmd`'s metadata (ECMA-335 II.24).

const std = @import("std");

pub const Error = error{ OutOfMemory, BadMetadata };

pub const Table = enum(u6) {
    module = 0x00,
    type_ref = 0x01,
    type_def = 0x02,
    field_ptr = 0x03,
    field = 0x04,
    method_ptr = 0x05,
    method_def = 0x06,
    param_ptr = 0x07,
    param = 0x08,
    interface_impl = 0x09,
    member_ref = 0x0a,
    constant = 0x0b,
    custom_attribute = 0x0c,
    field_marshal = 0x0d,
    decl_security = 0x0e,
    class_layout = 0x0f,
    field_layout = 0x10,
    stand_alone_sig = 0x11,
    event_map = 0x12,
    event_ptr = 0x13,
    event = 0x14,
    property_map = 0x15,
    property_ptr = 0x16,
    property = 0x17,
    method_semantics = 0x18,
    method_impl = 0x19,
    module_ref = 0x1a,
    type_spec = 0x1b,
    impl_map = 0x1c,
    field_rva = 0x1d,
    enc_log = 0x1e,
    enc_map = 0x1f,
    assembly = 0x20,
    assembly_processor = 0x21,
    assembly_os = 0x22,
    assembly_ref = 0x23,
    assembly_ref_processor = 0x24,
    assembly_ref_os = 0x25,
    file = 0x26,
    exported_type = 0x27,
    manifest_resource = 0x28,
    nested_class = 0x29,
    generic_param = 0x2a,
    method_spec = 0x2b,
    generic_param_constraint = 0x2c,
    _,
};

/// A coded index's tables, by tag.
pub const Coded = enum {
    type_def_or_ref,
    has_constant,
    has_custom_attribute,
    has_field_marshal,
    has_decl_security,
    member_ref_parent,
    has_semantics,
    method_def_or_ref,
    member_forwarded,
    implementation,
    custom_attribute_type,
    resolution_scope,
    type_or_method_def,

    pub fn tables(c: Coded) []const ?Table {
        return switch (c) {
            .type_def_or_ref => &.{ .type_def, .type_ref, .type_spec },
            .has_constant => &.{ .field, .param, .property },
            .has_custom_attribute => &.{ .method_def, .field, .type_ref, .type_def, .param, .interface_impl, .member_ref, .module, .decl_security, .property, .event, .stand_alone_sig, .module_ref, .type_spec, .assembly, .assembly_ref, .file, .exported_type, .manifest_resource, .generic_param, .generic_param_constraint, .method_spec },
            .has_field_marshal => &.{ .field, .param },
            .has_decl_security => &.{ .type_def, .method_def, .assembly },
            .member_ref_parent => &.{ .type_def, .type_ref, .module_ref, .method_def, .type_spec },
            .has_semantics => &.{ .event, .property },
            .method_def_or_ref => &.{ .method_def, .member_ref },
            .member_forwarded => &.{ .field, .method_def },
            .implementation => &.{ .file, .assembly_ref, .exported_type },
            .custom_attribute_type => &.{ null, null, .method_def, .member_ref, null },
            .resolution_scope => &.{ .module, .module_ref, .assembly_ref, .type_ref },
            .type_or_method_def => &.{ .type_def, .method_def },
        };
    }

    pub fn bits(c: Coded) u5 {
        return @intCast(std.math.log2_int_ceil(usize, c.tables().len));
    }
};

const Col = union(enum) { u16, u32, str, guid, blob, index: Table, coded: Coded };

fn schema(t: Table) []const Col {
    return switch (t) {
        .module => &.{ .u16, .str, .guid, .guid, .guid },
        .type_ref => &.{ .{ .coded = .resolution_scope }, .str, .str },
        .type_def => &.{ .u32, .str, .str, .{ .coded = .type_def_or_ref }, .{ .index = .field }, .{ .index = .method_def } },
        .field_ptr => &.{.{ .index = .field }},
        .field => &.{ .u16, .str, .blob },
        .method_ptr => &.{.{ .index = .method_def }},
        .method_def => &.{ .u32, .u16, .u16, .str, .blob, .{ .index = .param } },
        .param_ptr => &.{.{ .index = .param }},
        .param => &.{ .u16, .u16, .str },
        .interface_impl => &.{ .{ .index = .type_def }, .{ .coded = .type_def_or_ref } },
        .member_ref => &.{ .{ .coded = .member_ref_parent }, .str, .blob },
        .constant => &.{ .u16, .{ .coded = .has_constant }, .blob },
        .custom_attribute => &.{ .{ .coded = .has_custom_attribute }, .{ .coded = .custom_attribute_type }, .blob },
        .field_marshal => &.{ .{ .coded = .has_field_marshal }, .blob },
        .decl_security => &.{ .u16, .{ .coded = .has_decl_security }, .blob },
        .class_layout => &.{ .u16, .u32, .{ .index = .type_def } },
        .field_layout => &.{ .u32, .{ .index = .field } },
        .stand_alone_sig => &.{.blob},
        .event_map => &.{ .{ .index = .type_def }, .{ .index = .event } },
        .event_ptr => &.{.{ .index = .event }},
        .event => &.{ .u16, .str, .{ .coded = .type_def_or_ref } },
        .property_map => &.{ .{ .index = .type_def }, .{ .index = .property } },
        .property_ptr => &.{.{ .index = .property }},
        .property => &.{ .u16, .str, .blob },
        .method_semantics => &.{ .u16, .{ .index = .method_def }, .{ .coded = .has_semantics } },
        .method_impl => &.{ .{ .index = .type_def }, .{ .coded = .method_def_or_ref }, .{ .coded = .method_def_or_ref } },
        .module_ref => &.{.str},
        .type_spec => &.{.blob},
        .impl_map => &.{ .u16, .{ .coded = .member_forwarded }, .str, .{ .index = .module_ref } },
        .field_rva => &.{ .u32, .{ .index = .field } },
        .enc_log => &.{ .u32, .u32 },
        .enc_map => &.{.u32},
        .assembly => &.{ .u32, .u16, .u16, .u16, .u16, .u32, .blob, .str, .str },
        .assembly_processor => &.{.u32},
        .assembly_os => &.{ .u32, .u32, .u32 },
        .assembly_ref => &.{ .u16, .u16, .u16, .u16, .u32, .blob, .str, .str, .blob },
        .assembly_ref_processor => &.{ .u32, .{ .index = .assembly_ref } },
        .assembly_ref_os => &.{ .u32, .u32, .u32, .{ .index = .assembly_ref } },
        .file => &.{ .u32, .str, .blob },
        .exported_type => &.{ .u32, .u32, .str, .str, .{ .coded = .implementation } },
        .manifest_resource => &.{ .u32, .u32, .str, .{ .coded = .implementation } },
        .nested_class => &.{ .{ .index = .type_def }, .{ .index = .type_def } },
        .generic_param => &.{ .u16, .u16, .{ .coded = .type_or_method_def }, .str },
        .method_spec => &.{ .{ .coded = .method_def_or_ref }, .blob },
        .generic_param_constraint => &.{ .{ .index = .generic_param }, .{ .coded = .type_def_or_ref } },
        _ => &.{},
    };
}

const max_cols = 9;

const Layout = struct {
    rows: u32 = 0,
    row_size: u32 = 0,
    start: usize = 0,
    offsets: [max_cols]u8 = @splat(0),
    widths: [max_cols]u8 = @splat(0),
};

/// A row of a table, from 1. 0 is none.
pub const Row = struct { table: Table, index: u32 };

data: []const u8,
strings: []const u8,
blobs: []const u8,
guids: []const u8,
layouts: [64]Layout,

const Metadata = @This();

fn int(comptime T: type, data: []const u8, at: usize) Error!T {
    if (at + @sizeOf(T) > data.len) return error.BadMetadata;
    return std.mem.readInt(T, data[at..][0..@sizeOf(T)], .little);
}

/// Reads the metadata in PE image `file`, which has to outlive it.
pub fn init(file: []const u8) Error!Metadata {
    const pe = try int(u32, file, 0x3c);
    if (try int(u32, file, pe) != 0x4550) return error.BadMetadata;
    const coff = pe + 4;
    const sections = try int(u16, file, coff + 2);
    const opt = coff + 20;
    const opt_size = try int(u16, file, coff + 16);
    const dirs: usize = switch (try int(u16, file, opt)) {
        0x10b => opt + 96,
        0x20b => opt + 112,
        else => return error.BadMetadata,
    };
    const cli = try rvaAt(file, opt + opt_size, sections, try int(u32, file, dirs + 14 * 8));
    const root = try rvaAt(file, opt + opt_size, sections, try int(u32, file, cli + 8));
    if (try int(u32, file, root) != 0x424a5342) return error.BadMetadata;
    const version_len = try int(u32, file, root + 12);
    var at = root + 16 + version_len + 2;
    const streams = try int(u16, file, at);
    at += 2;
    var m: Metadata = .{ .data = file, .strings = "", .blobs = "", .guids = "", .layouts = @splat(.{}) };
    var tables: ?[]const u8 = null;
    for (0..streams) |_| {
        const off = try int(u32, file, at);
        const size = try int(u32, file, at + 4);
        const name_start = at + 8;
        const name_end = std.mem.indexOfScalarPos(u8, file, name_start, 0) orelse return error.BadMetadata;
        const name = file[name_start..name_end];
        at = std.mem.alignForward(usize, name_end + 1, 4);
        if (root + off + size > file.len) return error.BadMetadata;
        const body = file[root + off ..][0..size];
        if (std.mem.eql(u8, name, "#~")) tables = body else if (std.mem.eql(u8, name, "#Strings")) {
            m.strings = body;
        } else if (std.mem.eql(u8, name, "#Blob")) {
            m.blobs = body;
        } else if (std.mem.eql(u8, name, "#GUID")) m.guids = body;
    }
    try m.readTables(tables orelse return error.BadMetadata);
    return m;
}

fn rvaAt(file: []const u8, section_table: usize, sections: u16, rva: u32) Error!usize {
    for (0..sections) |i| {
        const s = section_table + i * 40;
        const va = try int(u32, file, s + 12);
        const size = @max(try int(u32, file, s + 8), try int(u32, file, s + 16));
        if (rva >= va and rva < va + size) return try int(u32, file, s + 20) + (rva - va);
    }
    return error.BadMetadata;
}

fn readTables(m: *Metadata, t: []const u8) Error!void {
    const heaps = t[6];
    const valid = try int(u64, t, 8);
    var at: usize = 24;
    for (0..64) |i| if (valid & (@as(u64, 1) << @intCast(i)) != 0) {
        m.layouts[i].rows = try int(u32, t, at);
        at += 4;
    };
    const str_w: u8 = if (heaps & 1 != 0) 4 else 2;
    const guid_w: u8 = if (heaps & 2 != 0) 4 else 2;
    const blob_w: u8 = if (heaps & 4 != 0) 4 else 2;
    for (0..64) |i| {
        const cols = schema(@fromBackingInt(@intCast(i)));
        if (m.layouts[i].rows != 0 and cols.len == 0) return error.BadMetadata;
        var size: u8 = 0;
        for (cols, 0..) |c, j| {
            const w: u8 = switch (c) {
                .u16 => 2,
                .u32 => 4,
                .str => str_w,
                .guid => guid_w,
                .blob => blob_w,
                .index => |x| if (m.layouts[@backingInt(x)].rows < 0x10000) 2 else 4,
                .coded => |x| m.codedWidth(x),
            };
            m.layouts[i].offsets[j] = size;
            m.layouts[i].widths[j] = w;
            size += w;
        }
        m.layouts[i].row_size = size;
        m.layouts[i].start = (@intFromPtr(t.ptr) - @intFromPtr(m.data.ptr)) + at;
        at += @as(usize, size) * m.layouts[i].rows;
    }
    if (at > t.len) return error.BadMetadata;
}

fn codedWidth(m: *const Metadata, c: Coded) u8 {
    var most: u32 = 0;
    for (c.tables()) |x| if (x) |tb| {
        most = @max(most, m.layouts[@backingInt(tb)].rows);
    };
    return if (most < (@as(u32, 1) << (16 - c.bits()))) 2 else 4;
}

pub fn rows(m: *const Metadata, t: Table) u32 {
    return m.layouts[@backingInt(t)].rows;
}

/// Column `col` of row `row` (from 1), as it's stored.
pub fn get(m: *const Metadata, t: Table, row: u32, col: usize) u32 {
    const l = m.layouts[@backingInt(t)];
    std.debug.assert(row >= 1 and row <= l.rows);
    const at = l.start + (row - 1) * l.row_size + l.offsets[col];
    return switch (l.widths[col]) {
        2 => std.mem.readInt(u16, m.data[at..][0..2], .little),
        else => std.mem.readInt(u32, m.data[at..][0..4], .little),
    };
}

pub fn decode(c: Coded, value: u32) ?Row {
    const tag = value & ((@as(u32, 1) << c.bits()) - 1);
    const ts = c.tables();
    if (tag >= ts.len) return null;
    const t = ts[tag] orelse return null;
    const index = value >> c.bits();
    if (index == 0) return null;
    return .{ .table = t, .index = index };
}

pub fn encode(c: Coded, r: Row) u32 {
    for (c.tables(), 0..) |t, tag| if (t == r.table) return (r.index << c.bits()) | @as(u32, @intCast(tag));
    unreachable;
}

pub fn str(m: *const Metadata, index: u32) []const u8 {
    if (index >= m.strings.len) return "";
    const end = std.mem.indexOfScalarPos(u8, m.strings, index, 0) orelse m.strings.len;
    return m.strings[index..end];
}

pub fn blob(m: *const Metadata, index: u32) []const u8 {
    if (index >= m.blobs.len) return "";
    var r: Reader = .{ .data = m.blobs[index..] };
    const len = r.uint() catch return "";
    return r.data[r.at..][0..@min(len, r.data.len - r.at)];
}

pub fn guid(m: *const Metadata, index: u32) ?[16]u8 {
    if (index == 0 or index * 16 > m.guids.len) return null;
    return m.guids[(index - 1) * 16 ..][0..16].*;
}

/// Reads a signature or attribute blob.
pub const Reader = struct {
    data: []const u8,
    at: usize = 0,

    pub fn byte(r: *Reader) Error!u8 {
        if (r.at >= r.data.len) return error.BadMetadata;
        r.at += 1;
        return r.data[r.at - 1];
    }

    pub fn peek(r: *const Reader) ?u8 {
        return if (r.at < r.data.len) r.data[r.at] else null;
    }

    pub fn uint(r: *Reader) Error!u32 {
        const b = try r.byte();
        if (b & 0x80 == 0) return b;
        if (b & 0xc0 == 0x80) return (@as(u32, b & 0x3f) << 8) | try r.byte();
        if (b & 0xe0 == 0xc0) {
            var v: u32 = b & 0x1f;
            for (0..3) |_| v = (v << 8) | try r.byte();
            return v;
        }
        return error.BadMetadata;
    }

    pub fn fixed(r: *Reader, comptime T: type) Error!T {
        const v = try int(T, r.data, r.at);
        r.at += @sizeOf(T);
        return v;
    }

    pub fn bytes(r: *Reader, n: usize) Error![]const u8 {
        if (r.at + n > r.data.len) return error.BadMetadata;
        r.at += n;
        return r.data[r.at - n .. r.at];
    }

    /// A SerString: null or UTF-8.
    pub fn serString(r: *Reader) Error!?[]const u8 {
        if (r.peek() == 0xff) {
            r.at += 1;
            return null;
        }
        return try r.bytes(try r.uint());
    }
};

// Signatures

pub const Prim = enum { void, bool, char, i8, u8, i16, u16, i32, u32, i64, u64, f32, f64, isize, usize, string, object };

pub const Type = union(enum) {
    prim: Prim,
    pointer: *const Type,
    /// A TypeDef or TypeRef row.
    named: Row,
    array: struct { of: *const Type, len: u32 },
    function: *const MethodSig,
    /// A generic parameter, or anything else we don't read.
    other,
};

pub const MethodSig = struct {
    has_this: bool,
    ret: Type,
    params: []const Type,
};

const SigReader = struct {
    r: Reader,
    a: std.mem.Allocator,

    fn ty(s: *SigReader) Error!Type {
        const e = try s.r.byte();
        return switch (e) {
            0x01 => .{ .prim = .void },
            0x02 => .{ .prim = .bool },
            0x03 => .{ .prim = .char },
            0x04 => .{ .prim = .i8 },
            0x05 => .{ .prim = .u8 },
            0x06 => .{ .prim = .i16 },
            0x07 => .{ .prim = .u16 },
            0x08 => .{ .prim = .i32 },
            0x09 => .{ .prim = .u32 },
            0x0a => .{ .prim = .i64 },
            0x0b => .{ .prim = .u64 },
            0x0c => .{ .prim = .f32 },
            0x0d => .{ .prim = .f64 },
            0x0e => .{ .prim = .string },
            0x18 => .{ .prim = .isize },
            0x19 => .{ .prim = .usize },
            0x1c => .{ .prim = .object },
            0x0f, 0x10 => .{ .pointer = try s.boxed(try s.ty()) },
            0x11, 0x12 => .{ .named = decode(.type_def_or_ref, try s.r.uint()) orelse return error.BadMetadata },
            0x14 => {
                const of = try s.boxed(try s.ty());
                const rank = try s.r.uint();
                const sizes = try s.r.uint();
                var len: u32 = 0;
                for (0..sizes) |i| {
                    const n = try s.r.uint();
                    if (i == 0) len = n;
                }
                const los = try s.r.uint();
                for (0..los) |_| _ = try s.r.uint();
                if (rank != 1) return .other;
                return .{ .array = .{ .of = of, .len = len } };
            },
            0x1d => .{ .pointer = try s.boxed(try s.ty()) },
            0x1b => .{ .function = try s.boxedSig(try s.method()) },
            0x1f, 0x20 => {
                _ = try s.r.uint();
                return s.ty();
            },
            0x13, 0x1e => {
                _ = try s.r.uint();
                return .other;
            },
            else => .other,
        };
    }

    fn method(s: *SigReader) Error!MethodSig {
        const conv = try s.r.byte();
        if (conv & 0x10 != 0) _ = try s.r.uint();
        const n = try s.r.uint();
        const ret = try s.ty();
        const params = try s.a.alloc(Type, n);
        for (params) |*p| p.* = try s.ty();
        return .{ .has_this = conv & 0x20 != 0, .ret = ret, .params = params };
    }

    fn boxed(s: *SigReader, t: Type) Error!*const Type {
        const p = try s.a.create(Type);
        p.* = t;
        return p;
    }

    fn boxedSig(s: *SigReader, t: MethodSig) Error!*const MethodSig {
        const p = try s.a.create(MethodSig);
        p.* = t;
        return p;
    }
};

/// A field's type, from its signature blob.
pub fn fieldType(m: *const Metadata, a: std.mem.Allocator, sig: u32) Error!Type {
    var s: SigReader = .{ .r = .{ .data = m.blob(sig) }, .a = a };
    if (try s.r.byte() != 0x06) return error.BadMetadata;
    return s.ty();
}

pub fn methodSig(m: *const Metadata, a: std.mem.Allocator, sig: u32) Error!MethodSig {
    var s: SigReader = .{ .r = .{ .data = m.blob(sig) }, .a = a };
    return s.method();
}

// Rows

pub const TypeDef = struct {
    flags: u32,
    name: []const u8,
    namespace: []const u8,
    extends: ?Row,
    fields: Range,
    methods: Range,
};

/// Rows from `start` up to `end`, from 1.
pub const Range = struct { start: u32, end: u32 };

pub fn typeDef(m: *const Metadata, row: u32) TypeDef {
    const n = m.rows(.type_def);
    return .{
        .flags = m.get(.type_def, row, 0),
        .name = m.str(m.get(.type_def, row, 1)),
        .namespace = m.str(m.get(.type_def, row, 2)),
        .extends = decode(.type_def_or_ref, m.get(.type_def, row, 3)),
        .fields = .{ .start = m.get(.type_def, row, 4), .end = if (row < n) m.get(.type_def, row + 1, 4) else m.rows(.field) + 1 },
        .methods = .{ .start = m.get(.type_def, row, 5), .end = if (row < n) m.get(.type_def, row + 1, 5) else m.rows(.method_def) + 1 },
    };
}

pub fn methodParams(m: *const Metadata, row: u32) Range {
    return .{ .start = m.get(.method_def, row, 5), .end = if (row < m.rows(.method_def)) m.get(.method_def, row + 1, 5) else m.rows(.param) + 1 };
}

/// A type's namespace and name. A nested one uses its outer type's namespace.
pub fn nameOf(m: *const Metadata, r: Row) struct { namespace: []const u8, name: []const u8 } {
    return switch (r.table) {
        .type_def => .{ .namespace = m.str(m.get(.type_def, r.index, 2)), .name = m.str(m.get(.type_def, r.index, 1)) },
        .type_ref => .{ .namespace = m.str(m.get(.type_ref, r.index, 2)), .name = m.str(m.get(.type_ref, r.index, 1)) },
        else => .{ .namespace = "", .name = "" },
    };
}

// Custom attributes

pub const Value = union(enum) {
    int: i64,
    uint: u64,
    float: f64,
    string: ?[]const u8,
    bool: bool,
    /// Anything else, as we don't know its bytes.
    other,
};

pub const Attribute = struct {
    /// Like `GuidAttribute`, without its namespace.
    name: []const u8,
    namespace: []const u8,
    args: []const Value,
    named: []const struct { name: []const u8, value: Value },
};

/// Each row's attributes, by its HasCustomAttribute index.
pub const Attributes = struct {
    by_parent: std.hash_map.Auto(u32, std.ArrayList(u32)) = .empty,

    pub fn init(m: *const Metadata, a: std.mem.Allocator) Error!Attributes {
        var out: Attributes = .{};
        for (1..m.rows(.custom_attribute) + 1) |i| {
            const parent = m.get(.custom_attribute, @intCast(i), 0);
            const got = try out.by_parent.getOrPut(a, parent);
            if (!got.found_existing) got.value_ptr.* = .empty;
            try got.value_ptr.append(a, @intCast(i));
        }
        return out;
    }

    pub fn of(as: *const Attributes, r: Row) []const u32 {
        const got = as.by_parent.get(encode(.has_custom_attribute, r)) orelse return &.{};
        return got.items;
    }
};

/// The class that an attribute's constructor is in.
pub fn attributeClass(m: *const Metadata, row: u32) ?Row {
    const ctor = decode(.custom_attribute_type, m.get(.custom_attribute, row, 1)) orelse return null;
    return switch (ctor.table) {
        .member_ref => decode(.member_ref_parent, m.get(.member_ref, ctor.index, 0)),
        .method_def => blk: {
            // The TypeDef with this method in it
            var lo: u32 = 1;
            var hi: u32 = m.rows(.type_def);
            while (lo < hi) {
                const mid = (lo + hi + 1) / 2;
                if (m.get(.type_def, mid, 5) <= ctor.index) lo = mid else hi = mid - 1;
            }
            break :blk .{ .table = .type_def, .index = lo };
        },
        else => null,
    };
}

/// Reads an attribute with its constructor's signature. Assumes enums are 32-bit.
pub fn attribute(m: *const Metadata, a: std.mem.Allocator, row: u32) Error!Attribute {
    const class = attributeClass(m, row) orelse return error.BadMetadata;
    const n = m.nameOf(class);
    const ctor = decode(.custom_attribute_type, m.get(.custom_attribute, row, 1)) orelse return error.BadMetadata;
    const sig_blob = switch (ctor.table) {
        .member_ref => m.get(.member_ref, ctor.index, 2),
        .method_def => m.get(.method_def, ctor.index, 4),
        else => return error.BadMetadata,
    };
    const sig = try m.methodSig(a, sig_blob);
    var r: Reader = .{ .data = m.blob(m.get(.custom_attribute, row, 2)) };
    if (r.data.len == 0) return .{ .name = n.name, .namespace = n.namespace, .args = &.{}, .named = &.{} };
    if (try r.fixed(u16) != 1) return error.BadMetadata;
    const args = try a.alloc(Value, sig.params.len);
    for (sig.params, args) |p, *v| v.* = try fixedArg(&r, p);
    const count = r.fixed(u16) catch 0;
    var named: std.ArrayList(@typeInfo(@FieldType(Attribute, "named")).pointer.child) = .empty;
    for (0..count) |_| {
        _ = try r.byte();
        var t = try r.byte();
        if (t == 0x55) {
            _ = try r.serString();
            t = 0x08;
        }
        const name = (try r.serString()) orelse "";
        try named.append(a, .{ .name = name, .value = try elem(&r, t) });
    }
    return .{ .name = n.name, .namespace = n.namespace, .args = args, .named = named.items };
}

fn fixedArg(r: *Reader, t: Type) Error!Value {
    return switch (t) {
        .prim => |p| elem(r, switch (p) {
            .bool => 0x02,
            .char => 0x03,
            .i8 => 0x04,
            .u8 => 0x05,
            .i16 => 0x06,
            .u16 => 0x07,
            .i32 => 0x08,
            .u32 => 0x09,
            .i64 => 0x0a,
            .u64 => 0x0b,
            .f32 => 0x0c,
            .f64 => 0x0d,
            .string => 0x0e,
            else => return .other,
        }),
        // An enum
        .named => elem(r, 0x08),
        else => .other,
    };
}

fn elem(r: *Reader, t: u8) Error!Value {
    return switch (t) {
        0x02 => .{ .bool = try r.byte() != 0 },
        0x03, 0x07 => .{ .uint = try r.fixed(u16) },
        0x04 => .{ .int = @as(i8, @bitCast(try r.byte())) },
        0x05 => .{ .uint = try r.byte() },
        0x06 => .{ .int = try r.fixed(i16) },
        0x08 => .{ .int = try r.fixed(i32) },
        0x09 => .{ .uint = try r.fixed(u32) },
        0x0a => .{ .int = try r.fixed(i64) },
        0x0b => .{ .uint = try r.fixed(u64) },
        0x0c => .{ .float = @as(f32, @bitCast(try r.fixed(u32))) },
        0x0d => .{ .float = @bitCast(try r.fixed(u64)) },
        0x0e, 0x50 => .{ .string = try r.serString() },
        else => .other,
    };
}

/// A Constant row's value, by its element type.
pub fn constantValue(m: *const Metadata, row: u32) Error!Value {
    const t: u8 = @truncate(m.get(.constant, row, 0));
    const b = m.blob(m.get(.constant, row, 2));
    if (t == 0x0e) {
        // UTF-16
        return .{ .string = b };
    }
    var r: Reader = .{ .data = b };
    return elem(&r, t);
}
