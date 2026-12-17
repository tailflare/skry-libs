//! `zig build gen` downloads the sources and writes the libraries again. `zig build test` checks them all, for x86 and x64.

const std = @import("std");
const skry_build = @import("skry");

/// Each library's folder and the ones it uses.
const libraries = [_]struct { []const u8, []const []const u8 }{
    .{ "win32", &.{} },
    .{ "vulkan", &.{} },
    .{ "gl", &.{} },
    .{ "dotnet", &.{} },
    .{ "webview2", &.{"win32"} },
    .{ "slang", &.{} },
};

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    const tool = b.dependency("skry", .{ .target = b.graph.host, .optimize = .safe }).artifact("skry");

    const gen = b.addExecutable(.{ .name = "gen", .root_module = b.createModule(.{
        .root_source_file = b.path("gen/main.zig"),
        .target = b.graph.host,
        .optimize = .safe,
    }) });
    const run_gen = b.addRunArtifact(gen);
    run_gen.addDirectoryArg(.{ .relative = .{ .base = .global_cache, .sub_path = "skry-libs" } });
    run_gen.addDirectoryArg(b.path("."));
    run_gen.addArg(b.graph.zig_exe);
    b.step("gen", "Write the libraries again from their sources").dependOn(&run_gen.step);
    const where = b.addRunArtifact(gen);
    where.addDirectoryArg(.{ .relative = .{ .base = .global_cache, .sub_path = "skry-libs" } });
    where.addDirectoryArg(b.path("."));
    where.addArg(b.graph.zig_exe);
    where.addArg("where");
    where.addPassthruArgs();
    b.step("where", "Say which win32metadata namespace declares each function, constant or type: zig build where -- CreateFileW").dependOn(&where.step);

    const tests = b.step("test", "Check each library, compile it in each language and call through its Zig");
    for ([_][]const u8{ "gen/winmd.zig", "gen/xml.zig", "gen/webview2.zig", "gen/slang.zig" }) |file| tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path(file),
        .target = b.graph.host,
        .optimize = optimize,
    }) })).step);

    // Tests each library on its own, first loading its exports, then linking them
    var headers: [libraries.len]std.Build.LazyPath = undefined;
    var hpps: [libraries.len]std.Build.LazyPath = undefined;
    var crates: [libraries.len]std.Build.LazyPath = undefined;
    var css: [libraries.len]std.Build.LazyPath = undefined;
    var zigs: [2][libraries.len]std.Build.LazyPath = undefined;
    for (libraries, 0..) |lib, i| {
        const folder = b.path(lib[0]);
        const json = skry_build.generate(b, tool, .{ .as = .json, .name = b.fmt("{s}.json", .{lib[0]}), .library = folder });
        tests.dependOn(&b.addInstallFile(json, b.fmt("check/{s}.json", .{lib[0]})).step);
        headers[i] = skry_build.generate(b, tool, .{ .as = .{ .c = .{} }, .name = b.fmt("{s}.h", .{lib[0]}), .library = folder });
        hpps[i] = skry_build.generate(b, tool, .{ .as = .{ .cpp = .{} }, .name = b.fmt("{s}.hpp", .{lib[0]}), .library = folder });
        crates[i] = skry_build.generate(b, tool, .{ .as = .{ .rust = .{} }, .name = b.fmt("{s}.rs", .{lib[0]}), .library = folder });
        css[i] = skry_build.generate(b, tool, .{ .as = .{ .cs = .{} }, .name = b.fmt("{s}.cs", .{lib[0]}), .library = folder });
        for (0..2) |linked| zigs[linked][i] = skry_build.generate(b, tool, .{ .as = .{ .zig = .{ .linked = if (linked == 1) .all else .none } }, .name = b.fmt("{s}.zig", .{lib[0]}), .library = folder });
    }
    const skry_types = skry_build.skryModule(b, tool);
    const skry_hpp = skry_build.skryHeader(b, tool);
    const skry_rs = skry_build.skryCrate(b, tool);
    const skry_cs = skry_build.skryCs(b, tool);

    const abi = b.option(enum { gnu, msvc }, "abi", "The ABI to test with") orelse .gnu;
    for ([_]std.Target.Cpu.Arch{ .x86_64, .x86 }) |arch| {
        const target = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .windows, .abi = if (abi == .msvc) .msvc else .gnu });
        const obj = b.addObject(.{ .name = "compiles_c", .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }) });
        obj.root_module.addCSourceFile(.{ .file = b.path("test/compiles.c"), .flags = &.{"-std=c11"} });
        for (headers) |h| obj.root_module.addIncludePath(h.dirname());
        tests.dependOn(&obj.step);

        // MSVC's C++ library comes with its C one, and Zig passes a flag for it that Clang then says is unused
        const cpp = b.addObject(.{ .name = "compiles_cpp", .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .link_libcpp = abi != .msvc }) });
        cpp.root_module.addCSourceFile(.{ .file = b.path("test/compiles.cpp"), .flags = &.{ "-std=c++17", "-Wno-unused-command-line-argument" } });
        cpp.root_module.addIncludePath(skry_hpp.dirname());
        for (hpps) |h| cpp.root_module.addIncludePath(h.dirname());
        tests.dependOn(&cpp.step);

        rust(b, tests, target, skry_rs, &crates);
        cs(b, tests, target, skry_cs, &css);

        for (0..2) |linked| {
            const skry_module = b.createModule(.{ .root_source_file = skry_types, .target = target, .optimize = optimize });
            const imports = b.allocator.alloc(std.Build.Module.Import, libraries.len) catch @panic("out of memory");
            for (libraries, zigs[linked], 0..) |lib, file, i| imports[i] = .{ .name = lib[0], .module = b.createModule(.{
                .root_source_file = file,
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "skry", .module = skry_module }},
            }) };
            // A library's output imports the ones it uses
            for (libraries, imports) |lib, imp| for (lib[1]) |used| for (imports) |other| {
                if (std.mem.eql(u8, other.name, used)) imp.module.addImport(used, other.module);
            };
            if (linked == 0) tests.dependOn(&b.addObject(.{ .name = "compiles_zig", .root_module = b.createModule(.{
                .root_source_file = b.path("test/compiles.zig"),
                .target = target,
                .optimize = optimize,
                .imports = imports,
            }) }).step);

            // x86 runs on x64 Windows too. Linking Vulkan needs its SDK, so it's only loaded
            const files: []const []const u8 = if (linked == 1) &.{ "test/calls.zig", "test/gl.zig" } else &.{ "test/calls.zig", "test/vulkan.zig", "test/gl.zig" };
            for (files) |file| {
                const calls = b.addTest(.{ .name = b.fmt("{s}{s}", .{ std.fs.path.stem(file), if (linked == 1) "_linked" else "" }), .root_module = b.createModule(.{
                    .root_source_file = b.path(file),
                    .target = target,
                    .optimize = optimize,
                    .imports = imports,
                }) });
                tests.dependOn(&b.addRunArtifact(calls).step);
            }

            // There's no 32-bit Slang, and its DLLs are only needed to run this
            if (linked == 0 and target.result.cpu.arch == .x86_64) if (dllsOf(b, tests)) |dlls| {
                const compiles = b.addTest(.{ .name = "slang", .root_module = b.createModule(.{
                    .root_source_file = b.path("test/slang.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = imports,
                }) });
                const options = b.addOptions();
                options.addOptionPathDirectory("slang", dlls.slang);
                options.addOptionPathDirectory("dxc", dlls.dxc);
                compiles.root_module.addOptions("options", options);
                tests.dependOn(&b.addRunArtifact(compiles).step);
            };
        }
    }
}

/// Folders with 64-bit `slang.dll` and `dxcompiler.dll`, which makes DXIL.
pub const SlangDlls = struct { slang: std.Build.LazyPath, dxc: std.Build.LazyPath };

/// The DLLs `Slang` is tested with, for builds that use this one. Null until they're fetched, then the build runs again.
pub fn slangDlls(libs: *std.Build.Dependency) ?SlangDlls {
    const b = libs.package.install_tls.step.owner;
    // Ask for both first, so they're fetched together
    const slang = b.lazyDependency("slang", .{});
    const dxc = b.lazyDependency("dxc", .{});
    return foldersOf(slang orelse return null, dxc orelse return null);
}

fn foldersOf(slang: *std.Build.Dependency, dxc: *std.Build.Dependency) SlangDlls {
    return .{ .slang = slang.path("bin"), .dxc = dxc.path("bin/x64") };
}

/// Only fetched for `step`.
fn dllsOf(b: *std.Build, step: *std.Build.Step) ?SlangDlls {
    const slang = b.dependencyStep(step, "slang", .{});
    const dxc = b.dependencyStep(step, "dxc", .{});
    return foldersOf(slang orelse return null, dxc orelse return null);
}

/// Checks each library's crate, if rustc has the target's standard library.
fn rust(b: *std.Build, tests: *std.Build.Step, t: std.Build.ResolvedTarget, skry_rs: std.Build.LazyPath, crates: []const std.Build.LazyPath) void {
    const triple = rustTarget(b, t) orelse return;
    const skry = rustCheck(b, tests, triple, "skry", skry_rs, &.{});
    var checked: [libraries.len]std.Build.LazyPath = undefined;
    for (libraries, crates, 0..) |lib, root, i| {
        var deps: std.ArrayList(struct { []const u8, std.Build.LazyPath }) = .empty;
        deps.append(b.allocator, .{ "skry", skry }) catch @panic("OOM");
        // `libraries` already has the ones it uses first
        for (lib[1]) |used| for (libraries[0..i], checked[0..i]) |other, meta| {
            if (std.mem.eql(u8, other[0], used)) deps.append(b.allocator, .{ used, meta }) catch @panic("OOM");
        };
        checked[i] = rustCheck(b, tests, triple, lib[0], root, deps.items);
    }
}

fn rustCheck(b: *std.Build, tests: *std.Build.Step, triple: []const u8, name: []const u8, root: std.Build.LazyPath, deps: []const struct { []const u8, std.Build.LazyPath }) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "rustc", "--edition", "2024", "--crate-type", "rlib", "--crate-name", name, "--target", triple, "--emit=metadata", "-D", "warnings" });
    for (deps) |dep| {
        run.addArg("--extern");
        run.addPrefixedFileArg(b.fmt("{s}=", .{dep[0]}), dep[1]);
    }
    run.addFileArg(root);
    run.addArg("-o");
    const out = run.addOutputFileArg(b.fmt("lib{s}.rmeta", .{name}));
    run.setName(b.fmt("rust {s} {s}", .{ name, triple }));
    tests.dependOn(&run.step);
    return out;
}

/// Rust's name for `t`, MSVC first, then GNU. Null if rustc doesn't have it.
fn rustTarget(b: *std.Build, t: std.Build.ResolvedTarget) ?[]const u8 {
    const arch = if (t.result.cpu.arch == .x86) "i686" else "x86_64";
    for ([_][]const u8{ "msvc", "gnu" }) |abi| {
        const triple = b.fmt("{s}-pc-windows-{s}", .{ arch, abi });
        var code: u8 = 0;
        const out = b.runAllowFail(&.{ "rustc", "--print", "target-libdir", "--target", triple }, &code, .ignore) catch return null;
        std.Io.Dir.cwd().access(b.graph.io, std.mem.trim(u8, out, " \r\n"), .{}) catch continue;
        return triple;
    }
    return null;
}

/// Builds every library's C# into one program, and runs its layout checks if dotnet runs `t`.
fn cs(b: *std.Build, tests: *std.Build.Step, t: std.Build.ResolvedTarget, skry_cs: std.Build.LazyPath, files: []const std.Build.LazyPath) void {
    const dotnet = b.findProgram(.{ .names = &.{"dotnet"} }) orelse return;
    const x86 = t.result.cpu.arch == .x86;
    const host = b.graph.host.result;
    const x86_root: ?[]const u8 = if (x86 and host.os.tag == .windows and host.cpu.arch == .x86_64) blk: {
        const programs = b.graph.environ_map.get("ProgramFiles(x86)") orelse break :blk null;
        const root = b.pathJoin(&.{ programs, "dotnet" });
        std.Io.Dir.cwd().access(b.graph.io, b.pathJoin(&.{ root, "dotnet.exe" }), .{}) catch break :blk null;
        break :blk root;
    } else null;
    const runs = host.os.tag == .windows and (host.cpu.arch == t.result.cpu.arch or x86_root != null);
    const project = b.addWriteFiles();
    _ = project.addCopyFile(b.path("test/cs/Test.csproj"), "Test.csproj");
    _ = project.addCopyFile(b.path("test/cs/Main.cs"), "Main.cs");
    _ = project.addCopyFile(skry_cs, "Skry.cs");
    for (libraries, files) |lib, f| _ = project.addCopyFile(f, b.fmt("{s}.g.cs", .{lib[0]}));
    const run = b.addSystemCommand(if (runs) &.{ dotnet, "run", "--project" } else &.{ dotnet, "build" });
    run.addDirectoryArg(project.getDirectory());
    run.addArgs(&.{ "-v:q", "-tl:off", if (x86) "-p:DefineConstants=SKRY_WINDOWS%3BSKRY_X86" else "-p:DefineConstants=SKRY_WINDOWS%3BSKRY_X64", if (x86) "-p:PlatformTarget=x86" else "-p:PlatformTarget=x64" });
    if (!runs) run.addArgs(&.{ "-p:UseAppHost=false", "-clp:NoSummary" });
    _ = run.addPrefixedOutputDirectoryArg("--artifacts-path=", "artifacts");
    run.setName(b.fmt("cs {s}", .{if (x86) "x86" else "x64"}));
    run.setEnvironmentVariable("DOTNET_NOLOGO", "1");
    run.setEnvironmentVariable("DOTNET_CLI_TELEMETRY_OPTOUT", "1");
    // A 32-bit program finds 32-bit .NET, whatever DOTNET_ROOT says
    if (runs) if (x86_root) |root| run.setEnvironmentVariable("DOTNET_ROOT(x86)", root);
    // Show its output, as dotnet's errors go there
    run.stdio = .inherit;
    tests.dependOn(&run.step);
}
