//! Compiles a shader to SPIR-V, HLSL and DXIL with Slang, and reads its errors and reflection.

const std = @import("std");
const S = @import("slang").Slang;
const Win32 = @import("win32").Win32;
const options = @import("options");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const shader =
    \\struct Params { float4 tint; uint count; };
    \\ConstantBuffer<Params> params;
    \\RWStructuredBuffer<float4> colors;
    \\
    \\[shader("compute")]
    \\[numthreads(8, 4, 1)]
    \\void main(uint3 id : SV_DispatchThreadID) { if (id.x < params.count) colors[id.x] *= params.tint; }
;

/// Loads `slang.dll` and the DLLs beside it. Its exports can then be found by name.
fn load() !void {
    const a = std.testing.allocator;
    const path = try std.Io.Dir.path.resolve(a, &.{ options.slang, "slang.dll" });
    defer a.free(path);
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(a, path);
    defer a.free(wide);
    const module = Win32.System.LibraryLoader.LoadLibraryExW(wide, @fromBackingInt(@intCast(0)), .{ .LOAD_WITH_ALTERED_SEARCH_PATH = true });
    try expect(@backingInt(module) != 0);
}

fn text(blob: *S.ISlangBlob) []const u8 {
    return @as([*]const u8, @ptrCast(blob.getBufferPointer().?))[0..blob.getBufferSize()];
}

fn ok(result: S.SlangResult) !void {
    try expect(result >= 0);
}

test "a shader compiled and reflected" {
    try load();
    var made: ?*S.IGlobalSession = null;
    try ok(S.slang_createGlobalSession2(&.{}, &made));
    const global = made.?;
    defer _ = global.release();
    const dxc = try std.Io.Dir.path.resolve(std.testing.allocator, &.{options.dxc});
    defer std.testing.allocator.free(dxc);
    const dxc_z = try std.testing.allocator.dupeSentinel(u8, dxc, 0);
    defer std.testing.allocator.free(dxc_z);
    global.setDownstreamCompilerPath(.SLANG_PASS_THROUGH_DXC, dxc_z);

    const targets = [_]S.TargetDesc{
        .{ .format = .SLANG_SPIRV, .profile = global.findProfile("spirv_1_5") },
        .{ .format = .SLANG_HLSL, .profile = global.findProfile("sm_6_0") },
        .{ .format = .SLANG_DXIL, .profile = global.findProfile("sm_6_0") },
    };
    var opened: ?*S.ISession = null;
    try ok(global.createSession(&.{ .targets = &targets, .targetCount = targets.len }, &opened));
    const session = opened.?;
    defer _ = session.release();

    var errors: ?*S.ISlangBlob = null;
    try expectEqual(null, session.loadModuleFromSourceString("wrong", "wrong.slang", "void f() { missing(); }", &errors));
    try expect(std.mem.indexOf(u8, text(errors.?), "missing") != null);
    _ = errors.?.release();

    // The session owns it, so don't release it
    const module = session.loadModuleFromSourceString("tint", "tint.slang", shader, null) orelse return error.NotCompiled;
    var entry: ?*S.IEntryPoint = null;
    try ok(module.findEntryPointByName("main", &entry));
    defer _ = entry.?.release();
    const parts = [_]?*S.IComponentType{ module.asIComponentType(), entry.?.asIComponentType() };
    var composite: ?*S.IComponentType = null;
    try ok(session.createCompositeComponentType(&parts, parts.len, &composite, null));
    defer _ = composite.?.release();
    var linked: ?*S.IComponentType = null;
    try ok(composite.?.link(&linked, null));
    const program = linked.?;
    defer _ = program.release();

    var spirv: ?*S.ISlangBlob = null;
    try ok(program.getEntryPointCode(0, 0, &spirv, null));
    defer _ = spirv.?.release();
    try expectEqual(0x07230203, std.mem.readInt(u32, text(spirv.?)[0..4], .little));
    var hlsl: ?*S.ISlangBlob = null;
    try ok(program.getEntryPointCode(0, 1, &hlsl, null));
    defer _ = hlsl.?.release();
    try expect(std.mem.indexOf(u8, text(hlsl.?), "numthreads(8, 4, 1)") != null);

    var dxil: ?*S.ISlangBlob = null;
    try ok(program.getEntryPointCode(0, 2, &dxil, null));
    defer _ = dxil.?.release();
    try expectEqualStrings("DXBC", text(dxil.?)[0..4]);

    const layout = program.getLayout(0, null);
    try expectEqual(2, S.spReflection_GetParameterCount(layout));
    const names = [_][]const u8{ "params", "colors" };
    const kinds = [_]S.SlangTypeKind{ .SLANG_TYPE_KIND_CONSTANT_BUFFER, .SLANG_TYPE_KIND_RESOURCE };
    for (names, kinds, 0..) |name, kind, i| {
        const parameter = S.spReflection_GetParameterByIndex(layout, @intCast(i));
        const variable = S.spReflectionVariableLayout_GetVariable(parameter);
        try expectEqualStrings(name, std.mem.span(S.spReflectionVariable_GetName(variable).?));
        try expectEqual(kind, S.spReflectionType_GetKind(S.spReflectionVariable_GetType(variable)));
        try expectEqual(@as(u32, @intCast(i)), S.spReflectionParameter_GetBindingIndex(parameter));
    }
    const main = S.spReflection_getEntryPointByIndex(layout, 0);
    try expectEqual(.SLANG_STAGE_COMPUTE, S.spReflectionEntryPoint_getStage(main));
    var size: [3]usize = undefined;
    S.spReflectionEntryPoint_getComputeThreadGroupSize(main, 3, &size[0]);
    try expectEqual([3]usize{ 8, 4, 1 }, size);
}
