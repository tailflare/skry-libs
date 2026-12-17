//! Compiles every type in the libraries, which checks their layouts. Skips what this platform doesn't have.

const std = @import("std");
const builtin = @import("builtin");
const win32 = @import("win32");
const vulkan = @import("vulkan");
const gl = @import("gl");
const dotnet = @import("dotnet");
const webview2 = @import("webview2");
const slang = @import("slang");
const absent = @import("absent.zig");

const missing = switch (builtin.cpu.arch) {
    // There's no 32-bit Slang
    .x86 => &absent.windows_x86 ++ [_][]const u8{"Slang"},
    // Written by hand, so not in absent.zig
    else => &absent.windows_x64 ++ [_][]const u8{"Win32.Graphics.Direct3D8"},
};

fn isMissing(comptime path: []const u8) bool {
    for (missing) |m| {
        // An export's `_fn` and `_find` go with it
        for ([_][]const u8{ "", "_fn", "_find" }) |after| if (path.len == m.len + after.len and std.mem.startsWith(u8, path, m) and std.mem.endsWith(u8, path, after)) return true;
    }
    return false;
}

fn refAll(comptime T: type, comptime path: []const u8) void {
    @setEvalBranchQuota(100_000_000);
    inline for (comptime std.meta.declarations(T)) |name| {
        const full = if (path.len == 0) name else path ++ "." ++ name;
        // Function types have no layout, and can use types a platform doesn't have
        if (comptime isMissing(full) or std.mem.eql(u8, name, "Fns")) continue;
        const v = @field(T, name);
        if (@TypeOf(v) != type) continue;
        switch (@typeInfo(v)) {
            // A namespace
            .@"struct" => |s| if (s.field_names.len == 0 and s.layout == .auto) refAll(v, full) else {
                _ = @sizeOf(v);
            },
            .@"union", .@"enum" => _ = @sizeOf(v),
            else => {},
        }
    }
}

comptime {
    refAll(win32, "");
    refAll(vulkan, "");
    refAll(gl, "");
    refAll(dotnet, "");
    refAll(webview2, "");
    refAll(slang, "");
}
