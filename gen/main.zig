//! Makes the libraries from their sources, which are downloaded once and checked by hash. `gen <cache> <repo> <zig>`.

const std = @import("std");
const Md = @import("winmd.zig");
const win32 = @import("win32.zig");
const vulkan = @import("vulkan.zig");
const gl = @import("gl.zig");
const webview2 = @import("webview2.zig");
const slang = @import("slang.zig");

const Io = std.Io;

const metadata_version = "71.0.45-preview";
const metadata_url = "https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.win32metadata/" ++ metadata_version ++ "/microsoft.windows.sdk.win32metadata." ++ metadata_version ++ ".nupkg";
const metadata_sha256 = "c26f8ac7190dcd5599d074b534c5e2c1860cca84e107a63090ac22aceb7ad556";

const vulkan_version = "1.4.371";
const vk_xml_url = "https://raw.githubusercontent.com/KhronosGroup/Vulkan-Headers/v" ++ vulkan_version ++ "/registry/vk.xml";
const vk_xml_sha256 = "d78b307a54f5994583ecc37e3ebe92bf88db69e26d9eec54aa8fcb6478999131";
const video_xml_url = "https://raw.githubusercontent.com/KhronosGroup/Vulkan-Headers/v" ++ vulkan_version ++ "/registry/video.xml";
const video_xml_sha256 = "1b6ed670bd1a4e1abb04b40a324f54d60e2a2ab5938fe72e99cb8223d298873f";

const gl_commit = "6af574a14089ccfee87efe230ebcdd8742859813";
const gl_xml_url = "https://raw.githubusercontent.com/KhronosGroup/OpenGL-Registry/" ++ gl_commit ++ "/xml/gl.xml";
const gl_xml_sha256 = "b9ca2cfa5c676e901c20d34af3407f1687cde0f1336a5ff7a8974d04c7494ad3";

const webview2_version = "1.0.4370.26";
const webview2_url = "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/" ++ webview2_version ++ "/microsoft.web.webview2." ++ webview2_version ++ ".nupkg";
const webview2_sha256 = "1c0dacac84b70109b3fd42f90c53a0ba942abc3a87590d7a4e0ccd86e4a06cf4";

const slang_version = "2026.24";
const slang_url = "https://raw.githubusercontent.com/shader-slang/slang/v" ++ slang_version ++ "/include/";
const slang_headers = [_]struct { []const u8, []const u8 }{
    .{ "slang.h", "fc9f7e96494e81ed81c01e7a0373f26bc6fb3f2413c517bc5db599dcbdef76eb" },
    .{ "slang-deprecated.h", "824c12cdff251a59f4632fecf4769a55bfea234d358f7bed3c4c9aaf718ec869" },
    .{ "slang-image-format-defs.h", "35ad9b68cfa889157b2bf4a4ef39263b4ad5f0f760ffee66aca03438e8363bcd" },
};

/// The namespaces to write in full. What they use from others gets added.
const roots = [_][]const u8{
    "Windows.Win32.Devices.Display",
    "Windows.Win32.Devices.HumanInterfaceDevice",
    "Windows.Win32.Foundation",
    "Windows.Win32.Globalization",
    "Windows.Win32.Graphics.Direct3D",
    "Windows.Win32.Graphics.Direct3D.Fxc",
    "Windows.Win32.Graphics.Direct3D10",
    "Windows.Win32.Graphics.Direct3D11",
    "Windows.Win32.Graphics.Direct3D12",
    "Windows.Win32.Graphics.Direct3D9",
    "Windows.Win32.Graphics.DirectComposition",
    "Windows.Win32.Graphics.Dwm",
    "Windows.Win32.Graphics.Dxgi",
    "Windows.Win32.Graphics.Dxgi.Common",
    "Windows.Win32.Graphics.Gdi",
    "Windows.Win32.Graphics.OpenGL",
    "Windows.Win32.Media",
    "Windows.Win32.Media.Audio",
    "Windows.Win32.Security",
    "Windows.Win32.Security.Authorization",
    "Windows.Win32.Security.Credentials",
    "Windows.Win32.Storage.EnhancedStorage",
    "Windows.Win32.Storage.FileSystem",
    "Windows.Win32.System.ApplicationInstallationAndServicing",
    "Windows.Win32.System.Com",
    "Windows.Win32.System.Com.StructuredStorage",
    "Windows.Win32.System.Console",
    "Windows.Win32.System.DataExchange",
    "Windows.Win32.System.Diagnostics.Debug",
    "Windows.Win32.System.Diagnostics.ToolHelp",
    "Windows.Win32.System.Environment",
    "Windows.Win32.System.IO",
    "Windows.Win32.System.Ioctl",
    "Windows.Win32.System.Kernel",
    "Windows.Win32.System.LibraryLoader",
    "Windows.Win32.System.Memory",
    "Windows.Win32.System.Ole",
    "Windows.Win32.System.Performance",
    "Windows.Win32.System.Pipes",
    "Windows.Win32.System.ProcessStatus",
    "Windows.Win32.System.Registry",
    "Windows.Win32.System.RemoteDesktop",
    "Windows.Win32.System.Services",
    "Windows.Win32.System.SystemInformation",
    "Windows.Win32.System.SystemServices",
    "Windows.Win32.System.Threading",
    "Windows.Win32.System.WinRT",
    "Windows.Win32.System.WindowsProgramming",
    "Windows.Win32.UI.Controls",
    "Windows.Win32.UI.HiDpi",
    "Windows.Win32.UI.Input",
    "Windows.Win32.UI.Input.GameInput",
    "Windows.Win32.UI.Input.Ime",
    "Windows.Win32.UI.Input.KeyboardAndMouse",
    "Windows.Win32.UI.Input.XboxController",
    "Windows.Win32.UI.Shell",
    "Windows.Win32.UI.Shell.PropertiesSystem",
    "Windows.Win32.UI.WindowsAndMessaging",
};

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    var args = try init.minimal.args.iterateAllocator(a);
    _ = args.skip();
    const cache = args.next() orelse return error.NoCache;
    const repo = args.next() orelse return error.NoRepo;
    const zig = args.next() orelse return error.NoZig;
    const cwd = Io.Dir.cwd();

    const dir = try std.fs.path.join(a, &.{ cache, "win32metadata-" ++ metadata_version });
    const winmd_path = try std.fs.path.join(a, &.{ dir, "Windows.Win32.winmd" });
    const winmd = cwd.readFileAlloc(io, winmd_path, a, .limited(256 << 20)) catch |err| switch (err) {
        error.FileNotFound => blk: {
            const zip = try fetch(a, io, init.gpa, metadata_url, metadata_sha256);
            try unzip(a, io, dir, zip);
            break :blk try cwd.readFileAlloc(io, winmd_path, a, .limited(256 << 20));
        },
        else => return err,
    };
    const m = try Md.init(winmd);
    // D3D12's types are in their own winmd
    const d3d12 = try Md.init(try cwd.readFileAlloc(io, try std.fs.path.join(a, &.{ dir, "Microsoft.Direct3D.D3D12.winmd" }), a, .limited(64 << 20)));
    const winmds = [_]*const Md{ &m, &d3d12 };
    if (args.next()) |mode| if (std.mem.eql(u8, mode, "where")) {
        var names: std.ArrayList([]const u8) = .empty;
        while (args.next()) |n| try names.append(a, n);
        for (names.items, try win32.where(a, &winmds, names.items)) |n, ns| std.debug.print("{s} {s}\n", .{ ns orelse "-", n });
        return;
    };
    try write(a, io, repo, "win32", try win32.generate(a, &winmds, &roots, "71.0.45", "win32metadata " ++ metadata_version));

    const vk_xml = try cached(a, io, init.gpa, cache, "vk-" ++ vulkan_version ++ ".xml", vk_xml_url, vk_xml_sha256);
    const video_xml = try cached(a, io, init.gpa, cache, "video-" ++ vulkan_version ++ ".xml", video_xml_url, video_xml_sha256);
    try write(a, io, repo, "vulkan", try vulkan.generate(a, vk_xml, video_xml, vulkan_version, "vk.xml " ++ vulkan_version));

    const gl_xml = try cached(a, io, init.gpa, cache, "gl-" ++ gl_commit ++ ".xml", gl_xml_url, gl_xml_sha256);
    try write(a, io, repo, "gl", try gl.generate(a, gl_xml, "4.6.0", "gl.xml " ++ gl_commit[0..7]));

    const wv2_dir = try std.fs.path.join(a, &.{ cache, "webview2-" ++ webview2_version });
    const idl_path = try std.fs.path.join(a, &.{ wv2_dir, "WebView2.idl" });
    const idl = cwd.readFileAlloc(io, idl_path, a, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => blk: {
            try unzip(a, io, wv2_dir, try fetch(a, io, init.gpa, webview2_url, webview2_sha256));
            break :blk try cwd.readFileAlloc(io, idl_path, a, .limited(64 << 20));
        },
        else => return err,
    };
    try write(a, io, repo, "webview2", try webview2.generate(a, idl, webview2_version[0..std.mem.lastIndexOfScalar(u8, webview2_version, '.').?], "WebView2.idl " ++ webview2_version));

    const slang_dir = try std.fs.path.join(a, &.{ cache, "slang-" ++ slang_version });
    for (slang_headers) |h| _ = try cached(a, io, init.gpa, slang_dir, h[0], try std.mem.concat(a, u8, &.{ slang_url, h[0] }), h[1]);
    const probe = try std.fs.path.join(a, &.{ slang_dir, "probe.cpp" });
    try cwd.writeFile(io, .{ .sub_path = probe, .data = slang.probe });
    try cwd.writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ slang_dir, "config.h" }), .data = slang.config });
    const clang = try std.process.run(a, io, .{ .argv = &.{ zig, "clang", "--target=x86_64-unknown-windows-gnu", "-std=c++17", "-fsyntax-only", "-Xclang", "-ast-dump=json", probe } });
    if (!std.meta.eql(clang.term, .{ .exited = 0 })) {
        std.debug.print("{s}\n", .{clang.stderr});
        return error.ClangFailed;
    }
    try write(a, io, repo, "slang", try slang.generate(a, clang.stdout, slang_version ++ ".0", "slang.h " ++ slang_version));
}

/// Writes a library's files, deleting the old generated ones. Files written by hand stay.
fn write(a: std.mem.Allocator, io: Io, repo: []const u8, folder: []const u8, out: win32.Output) !void {
    if (out.failures.len > 0) {
        for (out.failures) |x| std.debug.print("error: {s}\n", .{x});
        std.debug.print("{s}: nothing written\n", .{folder});
        return error.GenerationFailed;
    }
    const cwd = Io.Dir.cwd();
    const target = try std.fs.path.join(a, &.{ repo, folder });
    if (cwd.openDir(io, target, .{ .iterate = true })) |out_dir| {
        var gone: std.ArrayList([]const u8) = .empty;
        var walker = try out_dir.walk(a);
        while (try walker.next(io)) |e| {
            if (e.kind != .file) continue;
            const text = try out_dir.readFileAlloc(io, e.path, a, .limited(64 << 20));
            if (std.mem.eql(u8, e.basename, "skry.json") or std.mem.startsWith(u8, text, "//! Generated")) try gone.append(a, try a.dupe(u8, e.path));
        }
        walker.deinit(io);
        for (gone.items) |p| try out_dir.deleteFile(io, p);
    } else |_| {}
    for (out.files) |f| {
        const path = try std.fs.path.join(a, &.{ repo, f.path });
        try cwd.createDirPath(io, std.fs.path.dirname(path).?);
        try cwd.writeFile(io, .{ .sub_path = path, .data = f.text });
    }
    std.debug.print("{s}: {d} files\n", .{ folder, out.files.len });
    for (out.notes) |n| std.debug.print("note: {s}\n", .{n});
}

/// `name` in the cache. Downloads it if it isn't there.
fn cached(a: std.mem.Allocator, io: Io, gpa: std.mem.Allocator, cache: []const u8, name: []const u8, url: []const u8, sha256: []const u8) ![]const u8 {
    const cwd = Io.Dir.cwd();
    const path = try std.fs.path.join(a, &.{ cache, name });
    return cwd.readFileAlloc(io, path, a, .limited(256 << 20)) catch |err| switch (err) {
        error.FileNotFound => {
            const body = try fetch(a, io, gpa, url, sha256);
            try cwd.createDirPath(io, cache);
            try cwd.writeFile(io, .{ .sub_path = path, .data = body });
            return body;
        },
        else => return err,
    };
}

/// Downloads `url` and checks its hash.
fn fetch(a: std.mem.Allocator, io: Io, gpa: std.mem.Allocator, url: []const u8, sha256: []const u8) ![]const u8 {
    var http: std.http.Client = .{ .allocator = gpa, .io = io };
    defer http.deinit();
    var body: Io.Writer.Allocating = .init(a);
    const result = try http.fetch(.{ .location = .{ .url = url }, .response_writer = &body.writer });
    if (result.status != .ok) return error.DownloadFailed;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(body.written(), &digest, .{});
    if (!std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), sha256)) return error.HashMismatch;
    return body.written();
}

/// Unpacks a zip into `dir`.
fn unzip(a: std.mem.Allocator, io: Io, dir: []const u8, zip: []const u8) !void {
    const cwd = Io.Dir.cwd();
    const zip_path = try std.fmt.allocPrint(a, "{s}.zip", .{dir});
    try cwd.createDirPath(io, std.fs.path.dirname(zip_path).?);
    try cwd.writeFile(io, .{ .sub_path = zip_path, .data = zip });
    defer cwd.deleteFile(io, zip_path) catch {};
    var out = try cwd.createDirPathOpen(io, dir, .{});
    defer out.close(io);
    const file = try cwd.openFile(io, zip_path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    try std.zip.extract(out, &reader, .{ .allow_backslashes = true });
}
