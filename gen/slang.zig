//! Makes the `Slang` library from Clang's view of Slang's headers.

const std = @import("std");
const win32 = @import("win32.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Error = Allocator.Error || std.Io.Writer.Error || error{BadHeader};

/// Clang's tree has no macros, so `probe` puts each one in an enum.
const results = [_][]const u8{
    "SLANG_OK",                 "SLANG_FAIL",
    "SLANG_E_NOT_IMPLEMENTED",  "SLANG_E_NO_INTERFACE",
    "SLANG_E_ABORT",            "SLANG_E_INVALID_HANDLE",
    "SLANG_E_INVALID_ARG",      "SLANG_E_OUT_OF_MEMORY",
    "SLANG_E_BUFFER_TOO_SMALL", "SLANG_E_UNINITIALIZED",
    "SLANG_E_PENDING",          "SLANG_E_CANNOT_OPEN",
    "SLANG_E_NOT_FOUND",        "SLANG_E_INTERNAL_FAIL",
    "SLANG_E_NOT_AVAILABLE",    "SLANG_E_TIME_OUT",
};
const sizes = [_][]const u8{ "SLANG_UNBOUNDED_SIZE", "SLANG_UNKNOWN_SIZE" };
const versions = [_][]const u8{"SLANG_API_VERSION"};

/// Structs with their size in the first field.
const sized = [_][]const u8{
    "slang::TargetDesc",         "slang::SessionDesc",           "slang::CoverageEntryInfo",
    "slang::CoverageBufferInfo", "slang::SyntheticResourceInfo", "SlangGlobalSessionDesc",
    "slang::ByteCodeRunnerDesc",
};

/// What Clang parses: the header and the values above. It has its own integers, so no system headers.
pub const probe = blk: {
    @setEvalBranchQuota(10_000);
    var text: []const u8 =
        \\#define SLANG_USER_CONFIG "config.h"
        \\#include "slang.h"
        \\namespace skry {
        \\
    ;
    for (.{ .{ "Results", "int", &results }, .{ "Sizes", "unsigned long long", &sizes }, .{ "Versions", "unsigned", &versions } }) |e| {
        text = text ++ "enum " ++ e[0] ++ " : " ++ e[1] ++ " {\n";
        for (e[2]) |n| text = text ++ "is_" ++ n ++ " = " ++ n ++ ",\n";
        text = text ++ "};\n";
    }
    text = text ++ "enum Sized : unsigned long long {\n";
    for (sized) |s| text = text ++ "is_" ++ bare(s) ++ " = sizeof(" ++ s ++ "),\n";
    break :blk text ++ "};\n}\n";
};

pub const config =
    \\#define SLANG_NO_INTTYPES
    \\#define SLANG_NO_STDDEF
    \\typedef signed char int8_t;
    \\typedef unsigned char uint8_t;
    \\typedef short int16_t;
    \\typedef unsigned short uint16_t;
    \\typedef int int32_t;
    \\typedef unsigned int uint32_t;
    \\typedef long long int64_t;
    \\typedef unsigned long long uint64_t;
    \\typedef __SIZE_TYPE__ size_t;
    \\typedef __INTPTR_TYPE__ intptr_t;
    \\typedef __UINTPTR_TYPE__ uintptr_t;
    \\
;

/// Types that are something else in Skry, so they aren't declared.
const types = [_][2][]const u8{
    .{ "bool", "bool" },
    .{ "char", "utf8" },
    .{ "float", "f32" },
    .{ "double", "f64" },
    .{ "int", "i32" },
    .{ "unsigned int", "u32" },
    // Only a profiler's milliseconds: 32 bits on Windows, and the low half elsewhere
    .{ "long", "i32" },
    .{ "int8_t", "i8" },
    .{ "uint8_t", "u8" },
    .{ "int16_t", "i16" },
    .{ "uint16_t", "u16" },
    .{ "int32_t", "i32" },
    .{ "uint32_t", "u32" },
    .{ "int64_t", "i64" },
    .{ "uint64_t", "u64" },
    .{ "size_t", "usize" },
    .{ "intptr_t", "isize" },
    .{ "uintptr_t", "usize" },
    .{ "SlangInt32", "i32" },
    .{ "SlangUInt32", "u32" },
    .{ "SlangInt", "isize" },
    .{ "SlangUInt", "usize" },
    .{ "SlangSSizeT", "isize" },
    .{ "SlangSizeT", "usize" },
    .{ "SlangBool", "bool" },
    .{ "SlangUUID", "Guid" },
    .{ "IBlob", "ISlangBlob" },
    // The C++ reflection classes, as what their functions take
    .{ "TypeReflection", "SlangReflectionType" },
    .{ "TypeLayoutReflection", "SlangReflectionTypeLayout" },
    .{ "VariableReflection", "SlangReflectionVariable" },
    .{ "VariableLayoutReflection", "SlangReflectionVariableLayout" },
    .{ "FunctionReflection", "SlangReflectionFunction" },
    .{ "GenericReflection", "SlangReflectionGeneric" },
    .{ "GenericArgReflection", "SlangReflectionGenericArg" },
    .{ "GenericArgType", "SlangReflectionGenericArgType" },
    .{ "DeclReflection", "SlangReflectionDecl" },
    .{ "Modifier", "SlangReflectionModifier" },
    .{ "Attribute", "SlangReflectionUserAttribute" },
    .{ "UserAttribute", "SlangReflectionUserAttribute" },
    .{ "TypeParameterReflection", "SlangReflectionTypeParameter" },
    .{ "EntryPointReflection", "SlangEntryPointLayout" },
    .{ "EntryPointLayout", "SlangEntryPointLayout" },
    .{ "ShaderReflection", "SlangProgramLayout" },
    .{ "ProgramLayout", "SlangProgramLayout" },
};

fn mapped(name: []const u8) ?[]const u8 {
    for (types) |t| if (std.mem.eql(u8, t[0], name)) return t[1];
    return null;
}

/// A node's string, or "" if it has none.
fn str(n: Value, key: []const u8) []const u8 {
    return switch (n.object.get(key) orelse return "") {
        .string => |s| s,
        else => "",
    };
}

fn is(n: Value, key: []const u8) bool {
    return switch (n.object.get(key) orelse return false) {
        .bool => |b| b,
        else => false,
    };
}

fn inner(n: Value) []const Value {
    return if (n.object.get("inner")) |i| i.array.items else &.{};
}

/// A node's type as it's written, with typedef names.
fn typeOf(n: Value) []const u8 {
    return str(n.object.get("type") orelse return "", "qualType");
}

/// `name` without its namespace or `struct`.
fn bare(name: []const u8) []const u8 {
    var out = name;
    for ([_][]const u8{ "struct ", "union ", "enum ", "class ", "slang::" }) |p| {
        if (std.mem.startsWith(u8, out, p)) out = out[p.len..];
    }
    return out;
}

const Named = struct { name: []const u8, value: i128 };

const Gen = struct {
    a: Allocator,
    out: std.Io.Writer.Allocating,
    /// Values of enum constants and variables, by node id.
    values: std.hash_map.String(i128) = .empty,
    /// Names for the named enums' values.
    enums: std.hash_map.String([]const Named) = .empty,
    /// Integer typedefs that have an enum for their bits.
    flags: std.hash_map.String([]const Named) = .empty,
    /// What `probe` gave.
    probed: std.hash_map.String([]const Named) = .empty,
    /// The functions the C++ classes call.
    called: std.hash_map.String(void) = .empty,
    /// Function pointers, which can be null.
    callbacks: std.hash_map.String(void) = .empty,
    declared: std.hash_map.String(void) = .empty,
    /// The struct being written. Its enums get its name first.
    record: []const u8 = "",
    notes: std.ArrayList([]const u8) = .empty,

    fn w(g: *Gen) *std.Io.Writer {
        return &g.out.writer;
    }

    /// Finds every enum's values and what the C++ calls, before writing.
    fn index(g: *Gen, n: Value, scope: []const u8) Error!void {
        var last: []const u8 = "";
        for (inner(n)) |c| {
            if (c != .object) continue;
            const kind = str(c, "kind");
            const name = str(c, "name");
            if (std.mem.eql(u8, kind, "TypedefDecl")) {
                last = name;
                if (std.mem.indexOf(u8, typeOf(c), "(*)(") != null) try g.callbacks.put(g.a, name, {});
            } else if (std.mem.eql(u8, kind, "EnumDecl")) {
                const list = try g.members(c);
                if (std.mem.eql(u8, scope, "skry")) {
                    try g.probed.put(g.a, name, list);
                } else if (name.len == 0) {
                    // Its bits are the typedef before it, if any
                    if (last.len == 0) return error.BadHeader;
                    try g.flags.put(g.a, last, list);
                } else if (std.mem.eql(u8, name, "Enum")) {
                    try g.flags.put(g.a, str(c.object.get("fixedUnderlyingType") orelse return error.BadHeader, "qualType"), list);
                } else if (scope.len == 0 or std.mem.eql(u8, scope, "slang")) {
                    try g.enums.put(g.a, name, list);
                } else {
                    try g.enums.put(g.a, try std.fmt.allocPrint(g.a, "{s}{s}", .{ scope, name }), list);
                }
            } else if (std.mem.eql(u8, kind, "VarDecl")) {
                for (inner(c)) |v| if (try g.eval(v)) |x| try g.values.put(g.a, str(c, "id"), x);
            } else if (std.mem.eql(u8, kind, "DeclRefExpr")) {
                const to = c.object.get("referencedDecl") orelse continue;
                if (std.mem.eql(u8, str(to, "kind"), "FunctionDecl")) try g.called.put(g.a, str(to, "name"), {});
            } else {
                const scoped = std.mem.eql(u8, kind, "NamespaceDecl") or std.mem.eql(u8, kind, "CXXRecordDecl");
                try g.index(c, if (scoped and name.len > 0) name else scope);
            }
        }
    }

    fn members(g: *Gen, e: Value) Error![]const Named {
        var list: std.ArrayList(Named) = .empty;
        var next: i128 = 0;
        for (inner(e)) |c| {
            if (!std.mem.eql(u8, str(c, "kind"), "EnumConstantDecl")) continue;
            for (inner(c)) |v| if (try g.eval(v)) |x| {
                next = x;
            };
            try g.values.put(g.a, str(c, "id"), next);
            try list.append(g.a, .{ .name = str(c, "name"), .value = next });
            next += 1;
        }
        return list.items;
    }

    /// An expression's value, or null if it isn't a number.
    fn eval(g: *Gen, n: Value) Error!?i128 {
        const kind = str(n, "kind");
        if (std.mem.eql(u8, kind, "ConstantExpr") or std.mem.eql(u8, kind, "IntegerLiteral")) {
            const text = str(n, "value");
            if (text.len > 0) return std.fmt.parseInt(i128, text, 10) catch error.BadHeader;
        }
        if (std.mem.eql(u8, kind, "CXXBoolLiteralExpr")) return @intFromBool(is(n, "value"));
        if (std.mem.eql(u8, kind, "DeclRefExpr")) return g.values.get(str(n.object.get("referencedDecl") orelse return null, "id"));
        if (std.mem.eql(u8, kind, "UnaryExprOrTypeTraitExpr")) {
            const of = bare(str(n.object.get("argType") orelse return null, "qualType"));
            for (g.probed.get("Sized") orelse return null) |s| if (std.mem.eql(u8, s.name["is_".len..], of)) return s.value;
            return null;
        }
        const parts = inner(n);
        if (parts.len != 1) return null;
        const v = try g.eval(parts[0]) orelse return null;
        if (!std.mem.eql(u8, kind, "UnaryOperator")) return v;
        const op = str(n, "opcode");
        if (std.mem.eql(u8, op, "-")) return -v;
        // The header's are all `uint32_t`
        if (std.mem.eql(u8, op, "~")) return std.math.maxInt(u32) - v;
        return null;
    }

    /// A type in Skry. Pointers can be null, references can't, and `many` points at several.
    fn ty(g: *Gen, text: []const u8, many: bool) Error![]const u8 {
        const t = std.mem.trim(u8, text, " ");
        if (std.mem.indexOf(u8, t, "(*)(")) |at| {
            var s: std.ArrayList(u8) = .empty;
            try s.appendSlice(g.a, "*fn(");
            var args = std.mem.splitSequence(u8, t[at + "(*)(".len .. t.len - 1], ", ");
            var i: usize = 0;
            while (args.next()) |arg| : (i += 1) {
                if (arg.len > 0) try s.print(g.a, "{s}a{d}: {s}", .{ if (i > 0) ", " else "", i, try g.ty(arg, false) });
            }
            try s.print(g.a, ") {s}", .{try g.ty(t[0..at], false)});
            return s.items;
        }
        if (std.mem.endsWith(u8, t, "]")) {
            const at = std.mem.lastIndexOfScalar(u8, t, '[').?;
            return std.fmt.allocPrint(g.a, "{s}{s}", .{ t[at..], try g.ty(t[0..at], false) });
        }
        const end = std.mem.indexOfAny(u8, t, "*&") orelse t.len;
        var base = std.mem.trim(u8, t[0..end], " ");
        var constant = false;
        if (std.mem.startsWith(u8, base, "const ")) {
            constant = true;
            base = base["const ".len..];
        }
        var out = try g.named(bare(base));
        var left = t[end..];
        if (constant and std.mem.eql(u8, base, "char") and left.len > 0 and left[0] == '*') {
            out = "?cstring";
            left = left[1..];
            constant = false;
        }
        while (left.len > 0) {
            if (std.mem.startsWith(u8, left, "const")) {
                constant = true;
                left = left["const".len..];
            } else if (left[0] == ' ') {
                left = left[1..];
            } else {
                const outermost = std.mem.indexOfAny(u8, left[1..], "*&") == null;
                out = try std.fmt.allocPrint(g.a, "{s}{s}{s}{s}", .{
                    if (left[0] == '*') "?" else "",
                    if (many and outermost) "[*]" else "*",
                    if (constant) "const " else "",
                    out,
                });
                constant = false;
                left = left[1..];
            }
        }
        return if (g.callbacks.contains(out)) std.fmt.allocPrint(g.a, "?{s}", .{out}) else out;
    }

    /// A type's name in the library.
    fn named(g: *Gen, name: []const u8) Error![]const u8 {
        if (std.mem.eql(u8, name, "void")) return name;
        if (mapped(name)) |m| return m;
        if (std.mem.eql(u8, name, "SlangSession")) return "IGlobalSession";
        if (std.mem.eql(u8, name, "SlangCompileRequest")) return "ICompileRequest";
        const nested = try std.fmt.allocPrint(g.a, "{s}{s}", .{ g.record, name });
        if (g.record.len > 0 and g.enums.contains(nested)) return nested;
        return try g.original(name) orelse name;
    }

    /// The C enum a C++ one renames, like `SlangBindingType` for `BindingType`.
    fn original(g: *Gen, name: []const u8) Error!?[]const u8 {
        const c = try std.fmt.allocPrint(g.a, "Slang{s}", .{name});
        return if (g.enums.contains(name) and g.enums.contains(c)) c else null;
    }

    /// Whether one of `all` is `name`'s count, like `targetCount` for `targets`.
    fn counted(g: *Gen, all: []const Value, name: []const u8) Error!bool {
        const one = if (std.mem.endsWith(u8, name, "ies"))
            try std.fmt.allocPrint(g.a, "{s}yCount", .{name[0 .. name.len - 3]})
        else if (std.mem.endsWith(u8, name, "s"))
            try std.fmt.allocPrint(g.a, "{s}Count", .{name[0 .. name.len - 1]})
        else if (std.mem.eql(u8, name, "argv")) "argc" else return false;
        for (all) |c| if (std.mem.eql(u8, str(c, "name"), one)) return true;
        return false;
    }

    fn write(g: *Gen, n: Value) Error!void {
        for (inner(n)) |c| {
            const kind = str(c, "kind");
            if (is(c, "isImplicit")) continue;
            if (std.mem.eql(u8, kind, "NamespaceDecl")) {
                if (std.mem.eql(u8, str(c, "name"), "slang")) try g.write(c);
            } else if (std.mem.eql(u8, kind, "LinkageSpecDecl")) {
                try g.write(c);
            } else if (std.mem.eql(u8, kind, "TypedefDecl")) {
                try g.typedef(c);
            } else if (std.mem.eql(u8, kind, "EnumDecl")) {
                try g.enumeration(c, str(c, "name"));
            } else if (std.mem.eql(u8, kind, "CXXRecordDecl")) {
                if (is(c, "completeDefinition")) try g.recordDecl(c);
            } else if (std.mem.eql(u8, kind, "FunctionDecl")) {
                try g.function(c);
            }
        }
    }

    /// Whether `name` is new. It isn't after this.
    fn first(g: *Gen, name: []const u8) Error!bool {
        return !(try g.declared.getOrPut(g.a, name)).found_existing;
    }

    fn typedef(g: *Gen, n: Value) Error!void {
        const name = str(n, "name");
        // An enum's integer is only its backing
        if (mapped(name) != null or std.mem.endsWith(u8, name, "Integral")) return;
        const to = typeOf(n);
        if (std.mem.startsWith(u8, to, "struct slang::") or std.mem.startsWith(u8, to, "slang::")) return;
        if (!try g.first(name)) return;
        if (g.flags.get(name)) |bits| return g.bitfield(name, bits);
        if (std.mem.eql(u8, bare(to), name)) return g.w().print("\nopaque {s};\n", .{name});
        try g.w().print("\ntype {s} = {s};\n", .{ name, try g.ty(to, false) });
    }

    fn bitfield(g: *Gen, name: []const u8, bits: []const Named) Error!void {
        const some = for (bits) |b| {
            if (b.value != 0) break true;
        } else false;
        if (!some) {
            try g.w().print("\ntype {s} = u32;\n", .{name});
            for (bits) |b| try g.w().print("const {s}: {s} = {d};\n", .{ b.name, name, b.value });
            return;
        }
        try g.w().print("\nbitfield {s}: u32 {{\n", .{name});
        for (bits) |b| if (b.value != 0) {
            if (b.value < 0 or @popCount(b.value) != 1) return error.BadHeader;
            try g.w().print("    [Bit({d})] {s}: bool,\n", .{ @ctz(b.value), b.name });
        };
        for (bits) |b| if (b.value == 0) try g.w().print("    const {s}: {s} = 0,\n", .{ b.name, name });
        try g.w().writeAll("}\n");
    }

    fn enumeration(g: *Gen, n: Value, name: []const u8) Error!void {
        if (name.len == 0 or try g.original(name) != null) return;
        const backing = if (n.object.get("fixedUnderlyingType")) |t| blk: {
            const under = str(t, "desugaredQualType");
            const direct = str(t, "qualType");
            break :blk mapped(if (under.len > 0) under else direct) orelse
                if (std.mem.eql(u8, under, "unsigned char")) "u8" else return error.BadHeader;
        } else "i32";
        try g.w().print("\nenum {s}: {s} {{\n", .{ name, backing });
        for (g.enums.get(name) orelse return error.BadHeader) |v| try g.w().print("    {s} = {d},\n", .{ v.name, v.value });
        try g.w().writeAll("}\n");
    }

    fn recordDecl(g: *Gen, n: Value) Error!void {
        const name = str(n, "name");
        if (mapped(name) != null) return;
        g.record = name;
        defer g.record = "";
        // A struct can have an id too
        const interface = n.object.get("bases") != null or for (inner(n)) |c| {
            if (is(c, "pure")) break true;
        } else false;
        const guid: ?Value = if (interface) for (inner(n)) |c| {
            if (std.mem.eql(u8, str(c, "name"), "getTypeGuid")) break c;
        } else null else null;
        if (guid) |id| return g.trait(n, name, id);
        var fields: usize = 0;
        for (inner(n)) |c| {
            if (std.mem.eql(u8, str(c, "kind"), "FieldDecl")) fields += 1;
            if (std.mem.eql(u8, str(c, "kind"), "EnumDecl") and !std.mem.eql(u8, str(c, "name"), "Enum"))
                try g.enumeration(c, try std.fmt.allocPrint(g.a, "{s}{s}", .{ name, str(c, "name") }));
        }
        // Only a scope for an enum
        if (fields == 0) return;
        try g.w().print("\n{s} {s} {{\n", .{ str(n, "tagUsed"), name });
        try g.fieldList(n, "    ");
        try g.w().writeAll("}\n");
    }

    fn fieldList(g: *Gen, n: Value, indent: []const u8) Error!void {
        const all = inner(n);
        var anonymous: ?Value = null;
        var bits = false;
        for (all, 0..) |c, i| {
            const kind = str(c, "kind");
            const name = str(c, "name");
            if (std.mem.eql(u8, kind, "CXXRecordDecl") and name.len == 0 and !is(c, "isImplicit")) anonymous = c;
            if (!std.mem.eql(u8, kind, "FieldDecl")) continue;
            if (name.len == 0) {
                const u = anonymous orelse return error.BadHeader;
                try g.w().print("{s}value: {s} {{\n", .{ indent, str(u, "tagUsed") });
                try g.fieldList(u, "        ");
                try g.w().print("{s}}},\n", .{indent});
                continue;
            }
            if (is(c, "isBitfield")) {
                // C bit-fields next to each other share a `u32`
                if (!bits) try g.w().print("{s}bits: bitfield: u32 {{ ", .{indent});
                bits = true;
                try g.w().print("{s}: u32: {d}", .{ name, try g.eval(inner(c)[0]) orelse return error.BadHeader });
                const more = i + 1 < all.len and is(all[i + 1], "isBitfield");
                try g.w().writeAll(if (more) ", " else " },\n");
                if (!more) bits = false;
                continue;
            }
            const field_type = try g.ty(typeOf(c), try g.counted(all, name));
            try g.w().print("{s}{s}: {s}", .{ indent, name, field_type });
            if (is(c, "hasInClassInitializer")) try g.default(c, field_type);
            try g.w().writeAll(",\n");
        }
    }

    fn default(g: *Gen, field: Value, field_type: []const u8) Error!void {
        const init = inner(field)[0];
        if (field_type[0] == '?') return g.w().writeAll(" = null");
        if (field_type[0] == '[') {
            const count = std.fmt.parseInt(usize, field_type[1..std.mem.indexOfScalar(u8, field_type, ']').?], 10) catch return error.BadHeader;
            try g.w().writeAll(" = { 0");
            for (1..count) |_| try g.w().writeAll(", 0");
            return g.w().writeAll(" }");
        }
        const value = try g.eval(init) orelse return error.BadHeader;
        if (std.mem.eql(u8, field_type, "bool")) return g.w().print(" = {}", .{value != 0});
        if (g.enums.get(field_type)) |names| {
            for (names) |v| if (v.value == value) return g.w().print(" = {s}", .{v.name});
            return error.BadHeader;
        }
        if (g.flags.get(field_type)) |names| for (names) |v| {
            if (v.value != 0 and v.value == value) return g.w().print(" = {{ {s}: true }}", .{v.name});
        };
        try g.w().print(" = {d}", .{value});
    }

    fn trait(g: *Gen, n: Value, name: []const u8, guid: Value) Error!void {
        var parts: std.ArrayList(u64) = .empty;
        try literals(g.a, guid, &parts);
        const p = parts.items;
        if (p.len != 11) return error.BadHeader;
        try g.w().print("\n[Iid(\"{x:0>8}-{x:0>4}-{x:0>4}-{x:0>2}{x:0>2}-", .{ p[0], p[1], p[2], p[3], p[4] });
        for (p[5..]) |b| try g.w().print("{x:0>2}", .{b});
        try g.w().print("\")]\ntrait {s}", .{name});
        if (n.object.get("bases")) |bases| try g.w().print(": {s}", .{bare(typeOf(bases.array.items[0]))});
        try g.w().writeAll(" {\n");
        for (inner(n)) |m| {
            if (!is(m, "pure")) continue;
            try g.w().writeAll("    ");
            try g.signature(m);
        }
        try g.w().writeAll("}\n");
    }

    fn function(g: *Gen, n: Value) Error!void {
        const name = str(n, "name");
        for (inner(n)) |c| if (std.mem.eql(u8, str(c, "kind"), "CompoundStmt")) return;
        const wanted = std.mem.startsWith(u8, name, "slang_") or std.mem.startsWith(u8, name, "spReflection") or g.called.contains(name);
        if (!wanted or !try g.first(name)) return;
        // Not `extern "C"`, so its export's name depends on the compiler
        if (!std.mem.eql(u8, str(n, "mangledName"), name)) return g.notes.append(g.a, try std.fmt.allocPrint(g.a, "{s} is C++", .{name}));
        try g.w().writeAll("\n[Export(windows: \"slang.dll\", linux: \"libslang.so\", macos: \"libslang.dylib\")]\n");
        try g.signature(n);
    }

    fn signature(g: *Gen, n: Value) Error!void {
        var params: std.ArrayList(Value) = .empty;
        for (inner(n)) |c| if (std.mem.eql(u8, str(c, "kind"), "ParmVarDecl")) try params.append(g.a, c);
        try g.w().print("fn {s}(", .{str(n, "name")});
        for (params.items, 0..) |p, i| {
            const name = str(p, "name");
            if (i > 0) try g.w().writeAll(", ");
            if (name.len > 0) try g.w().writeAll(name) else try g.w().print("a{d}", .{i});
            try g.w().print(": {s}", .{try g.ty(typeOf(p), try g.counted(params.items, name))});
        }
        const all = typeOf(n);
        try g.w().print(") {s};\n", .{try g.ty(all[0 .. std.mem.indexOfScalar(u8, all, '(') orelse return error.BadHeader], false)});
    }
};

/// The numbers in a tree, in order.
fn literals(a: Allocator, n: Value, out: *std.ArrayList(u64)) Error!void {
    for (inner(n)) |c| {
        if (std.mem.eql(u8, str(c, "kind"), "IntegerLiteral")) {
            try out.append(a, std.fmt.parseInt(u64, str(c, "value"), 10) catch return error.BadHeader);
        } else try literals(a, c, out);
    }
}

/// Makes the library from Clang's JSON tree of `probe`, for 64-bit.
pub fn generate(a: Allocator, tree: []const u8, from: []const u8) !win32.Output {
    const root = try std.json.parseFromSliceLeaky(Value, a, tree, .{});
    var g: Gen = .{ .a = a, .out = .init(a) };
    // Values go first, as a struct's default can use a size from later on
    for (inner(root)) |c| if (std.mem.eql(u8, str(c, "name"), "skry")) try g.index(c, "skry");
    try g.index(root, "");
    try g.w().print("//! Generated from {s}. Don't edit.\n\n[Only(!x86)] namespace Slang;\n\ntype SlangResult = i32;\n", .{from});
    _ = try g.first("SlangResult");
    for ([_][2][]const u8{ .{ "Results", "SlangResult" }, .{ "Sizes", "usize" }, .{ "Versions", "u32" } }) |group| {
        try g.w().writeByte('\n');
        for (g.probed.get(group[0]) orelse return error.BadHeader) |v| try g.w().print("const {s}: {s} = {d};\n", .{ v.name["is_".len..], group[1], v.value });
    }
    try g.write(root);
    const files = try a.alloc(win32.File, 2);
    files[0] = .{ .path = "slang/skry.json", .text = "{\n  \"name\": \"Slang\"\n}\n" };
    files[1] = .{ .path = "slang/slang.skry", .text = g.out.written() };
    return .{ .files = files, .notes = g.notes.items };
}

const tests = struct {
    test "types" {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        var g: Gen = .{ .a = arena.allocator(), .out = .init(arena.allocator()) };
        for ([_][2][]const u8{
            .{ "const char *", "?cstring" },
            .{ "const char *&", "*?cstring" },
            .{ "const char *const *", "?*const ?cstring" },
            .{ "IComponentType *const *", "?*const ?*IComponentType" },
            .{ "const slang::SessionDesc &", "*const SessionDesc" },
            .{ "slang::IBlob **", "?*?*ISlangBlob" },
            .{ "uint32_t[16]", "[16]u32" },
            .{ "void (*)(const char *, void *)", "*fn(a0: ?cstring, a1: ?*void) void" },
        }) |t| try std.testing.expectEqualStrings(t[1], try g.ty(t[0], false));
        try std.testing.expectEqualStrings("?[*]const TargetDesc", try g.ty("const TargetDesc *", true));
    }
};

test {
    _ = tests;
}
