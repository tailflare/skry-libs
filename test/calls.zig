//! Calls Windows functions: plain ones, structs, callbacks and COM.

const std = @import("std");
const builtin = @import("builtin");
const lib = @import("win32");

const Win32 = lib.Win32;
const Foundation = Win32.Foundation;
const W = std.unicode.utf8ToUtf16LeStringLiteral;
const x86 = builtin.cpu.arch == .x86;

fn ok(b: Foundation.BOOL) bool {
    return @backingInt(b) != 0;
}

/// A failed COM call as an error.
fn check(hr: Foundation.HRESULT) !void {
    if (@backingInt(hr) < 0) return error.ComFailed;
}

test "threads and events" {
    const T = Win32.System.Threading;
    try std.testing.expect(T.GetCurrentProcessId() == std.os.windows.GetCurrentProcessId());
    const event = T.CreateEventW(null, @fromBackingInt(@intCast(1)), @fromBackingInt(@intCast(0)), null);
    try std.testing.expect(@backingInt(event) != 0);
    defer _ = Foundation.CloseHandle(event);
    try std.testing.expectEqual(Foundation.WAIT_EVENT.WAIT_TIMEOUT, T.WaitForSingleObject(event, 0));
    try std.testing.expect(ok(T.SetEvent(event)));
    try std.testing.expectEqual(Foundation.WAIT_EVENT.WAIT_OBJECT_0, T.WaitForSingleObject(event, 0));
}

test "native API, kept by hand" {
    const N = Win32.System.Native;
    const T = Win32.System.Threading;
    try std.testing.expectEqual(0, @backingInt(N.RtlDllShutdownInProgress()));

    // This process's first thread, and where it started
    var thread: Foundation.HANDLE = @fromBackingInt(@intCast(0));
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.NtGetNextThread(T.GetCurrentProcess(), @fromBackingInt(@intCast(0)), 0x40, 0, 0, &thread));
    defer _ = Foundation.CloseHandle(thread);
    var start: usize = 0;
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.NtQueryInformationThread(thread, .ThreadQuerySetWin32StartAddress, &start, @sizeOf(usize), null));
    try std.testing.expect(start != 0);

    // Returns right away, as the value's already different
    var value: u32 = 1;
    var compare: u32 = 0;
    var timeout: i64 = -1;
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.RtlWaitOnAddress(&value, &compare, @sizeOf(u32), &timeout));
    N.RtlWakeAddressSingle(&value);

    const Seen = struct {
        fn f(_: u32, _: *N.LDR_DLL_NOTIFICATION_DATA, _: ?*anyopaque) callconv(lib.skry.system) void {}
    };
    var cookie: *anyopaque = undefined;
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.LdrRegisterDllNotification(0, &Seen.f, null, &cookie));
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.LdrUnregisterDllNotification(cookie));

    // A file's name, from its handle
    const Files = Win32.Storage.FileSystem;
    const ntdll = Files.CreateFileW(W("C:\\Windows\\System32\\ntdll.dll"), 0, .{ .FILE_SHARE_READ = true }, null, .OPEN_EXISTING, .{}, @fromBackingInt(@intCast(0)));
    var name: [512]u16 align(@alignOf(Foundation.UNICODE_STRING)) = undefined;
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.NtQueryObject(ntdll, .ObjectNameInformation, &name, @sizeOf(@TypeOf(name)), null));
    const said: *const Foundation.UNICODE_STRING = @ptrCast(&name);
    const text = @as([*]const u16, @ptrCast(said.Buffer))[0 .. said.Length / 2];
    try std.testing.expect(std.mem.endsWith(u16, text, W("\\ntdll.dll")));
    try std.testing.expectEqual(Foundation.STATUS_SUCCESS, N.NtClose(ntdll));
}

test "system info" {
    const S = Win32.System.SystemInformation;
    var info: S.SYSTEM_INFO = .{};
    S.GetSystemInfo(&info);
    try std.testing.expectEqual(4096, info.dwPageSize);
    try std.testing.expect(info.dwNumberOfProcessors > 0);
    try std.testing.expect(S.GetTickCount64() > 0);
}

test "virtual memory" {
    const M = Win32.System.Memory;
    const p = M.VirtualAlloc(null, 4096, .{ .MEM_COMMIT = true, .MEM_RESERVE = true }, .{ .PAGE_READWRITE = true }) orelse return error.NoMemory;
    defer _ = M.VirtualFree(p, 0, .MEM_RELEASE);
    var info: M.MEMORY_BASIC_INFORMATION = .{};
    try std.testing.expectEqual(@sizeOf(M.MEMORY_BASIC_INFORMATION), M.VirtualQuery(p, &info, @sizeOf(M.MEMORY_BASIC_INFORMATION)));
    try std.testing.expectEqual(@intFromPtr(p), @intFromPtr(info.BaseAddress));
    try std.testing.expect(info.RegionSize >= 4096);
}

test "a context, laid out per architecture" {
    const D = Win32.System.Diagnostics.Debug;
    // The headers align CONTEXT to 16 on x64, which Skry doesn't have
    var context: D.CONTEXT align(16) = .{};
    D.RtlCaptureContext(&context);
    try std.testing.expect(@as(u32, @bitCast(context.ContextFlags)) != 0);
    try std.testing.expect((if (x86) context.Eip else context.Rip) != 0);
    try std.testing.expectEqual(@as(usize, if (x86) 0x2cc else 0x4d0), @sizeOf(D.CONTEXT));
}

test "a struct packed on x86 only" {
    const Shell = Win32.UI.Shell;
    try std.testing.expectEqual(@as(usize, if (x86) 36 else 48), @sizeOf(Shell.APPBARDATA));
    var bar: Shell.APPBARDATA = .{ .cbSize = @sizeOf(Shell.APPBARDATA) };
    _ = Shell.SHAppBarMessage(Shell.ABM_GETTASKBARPOS, &bar);
}

test "processes, through toolhelp" {
    const H = Win32.System.Diagnostics.ToolHelp;
    const snapshot = H.CreateToolhelp32Snapshot(.{ .TH32CS_SNAPPROCESS = true }, 0);
    defer _ = Foundation.CloseHandle(snapshot);
    var entry: H.PROCESSENTRY32W = .{ .dwSize = @sizeOf(H.PROCESSENTRY32W) };
    var more = H.Process32FirstW(snapshot, &entry);
    const me = Win32.System.Threading.GetCurrentProcessId();
    var found = false;
    while (ok(more)) : (more = H.Process32NextW(snapshot, &entry)) found = found or entry.th32ProcessID == me;
    try std.testing.expect(found);
}

test "memory counters" {
    const P = Win32.System.ProcessStatus;
    var counters: P.PROCESS_MEMORY_COUNTERS = .{};
    try std.testing.expect(ok(P.K32GetProcessMemoryInfo(Win32.System.Threading.GetCurrentProcess(), &counters, @sizeOf(P.PROCESS_MEMORY_COUNTERS))));
    try std.testing.expect(counters.WorkingSetSize > 0);
}

test "the registry" {
    const R = Win32.System.Registry;
    var buf: [256]u16 = undefined;
    var size: u32 = @sizeOf(@TypeOf(buf));
    const err = R.RegGetValueW(R.HKEY_LOCAL_MACHINE, W("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"), W("ProductName"), .{ .RRF_RT_REG_SZ = true }, null, &buf, &size);
    try std.testing.expectEqual(0, @backingInt(err));
    try std.testing.expect(size > 2);
}

fn countWindow(_: Foundation.HWND, count: Foundation.LPARAM) callconv(lib.skry.system) Foundation.BOOL {
    const n: *u32 = @ptrFromInt(@as(usize, @bitCast(@backingInt(count))));
    n.* += 1;
    return @fromBackingInt(@intCast(1));
}

test "a callback" {
    var count: u32 = 0;
    _ = Win32.UI.WindowsAndMessaging.EnumWindows(&countWindow, @fromBackingInt(@intCast(@as(isize, @bitCast(@intFromPtr(&count))))));
    try std.testing.expect(count > 0);
}

test "a known folder, freed through COM's allocator" {
    const Shell = Win32.UI.Shell;
    var path: *u16 = undefined;
    try check(Shell.SHGetKnownFolderPath(@constCast(&Shell.FOLDERID_System), 0, @fromBackingInt(@intCast(0)), &path));
    defer Win32.System.Com.CoTaskMemFree(path);
    try std.testing.expect(Win32.Globalization.lstrlenW(@ptrCast(path)) > 3);
}

test "COM: DXGI's adapters" {
    const Dxgi = Win32.Graphics.Dxgi;
    var raw: *anyopaque = undefined;
    try check(Dxgi.CreateDXGIFactory1(@constCast(&Dxgi.IDXGIFactory1.IID), &raw));
    const factory: *Dxgi.IDXGIFactory1 = @ptrCast(@alignCast(raw));
    defer _ = factory.Release();
    // At least WARP
    var adapter: *Dxgi.IDXGIAdapter1 = undefined;
    try check(factory.EnumAdapters1(0, &adapter));
    defer _ = adapter.Release();
    var desc: Dxgi.DXGI_ADAPTER_DESC1 = .{};
    try check(adapter.GetDesc1(&desc));
    try std.testing.expect(desc.Description[0] != 0);
}

test "COM: Direct3D 12 on WARP, with methods returning structs" {
    const Dxgi = Win32.Graphics.Dxgi;
    const D3D12 = Win32.Graphics.Direct3D12;
    var raw: *anyopaque = undefined;
    try check(Dxgi.CreateDXGIFactory1(@constCast(&Dxgi.IDXGIFactory4.IID), &raw));
    const factory: *Dxgi.IDXGIFactory4 = @ptrCast(@alignCast(raw));
    defer _ = factory.Release();
    try check(factory.EnumWarpAdapter(@constCast(&Dxgi.IDXGIAdapter.IID), &raw));
    const adapter: *Dxgi.IDXGIAdapter = @ptrCast(@alignCast(raw));
    defer _ = adapter.Release();
    try check(D3D12.D3D12CreateDevice(@ptrCast(adapter), .D3D_FEATURE_LEVEL_11_0, @constCast(&D3D12.ID3D12Device.IID), &raw));
    const device: *D3D12.ID3D12Device = @ptrCast(@alignCast(raw));
    defer _ = device.Release();
    var want: D3D12.D3D12_DESCRIPTOR_HEAP_DESC = .{ .Type = .D3D12_DESCRIPTOR_HEAP_TYPE_RTV, .NumDescriptors = 3, .NodeMask = 1 };
    try check(device.CreateDescriptorHeap(&want, @constCast(&D3D12.ID3D12DescriptorHeap.IID), &raw));
    const heap: *D3D12.ID3D12DescriptorHeap = @ptrCast(@alignCast(raw));
    defer _ = heap.Release();
    // Both return through a pointer after `this`
    try std.testing.expectEqual(want, heap.GetDesc());
    try std.testing.expect(heap.GetCPUDescriptorHandleForHeapStart().ptr != 0);
}

test "Direct3D 8, kept by hand" {
    // Windows only has it for x86
    if (x86) try direct3d8() else return error.SkipZigTest;
}

fn direct3d8() !void {
    const D3D8 = Win32.Graphics.Direct3D8;
    // pack(4)
    try std.testing.expectEqual(1068, @sizeOf(D3D8.D3DADAPTER_IDENTIFIER8));
    try std.testing.expectEqual(52, @sizeOf(D3D8.D3DPRESENT_PARAMETERS));
    const d3d = D3D8.Direct3DCreate8(D3D8.D3D_SDK_VERSION) orelse return error.NoDirect3D8;
    defer _ = d3d.Release();
    try std.testing.expect(d3d.GetAdapterCount() > 0);
    var id: D3D8.D3DADAPTER_IDENTIFIER8 = .{};
    try check(d3d.GetAdapterIdentifier(0, 0, &id));
    try std.testing.expect(id.Description[0] != 0);
    var mode: D3D8.D3DDISPLAYMODE = .{};
    try check(d3d.GetAdapterDisplayMode(0, &mode));
    try std.testing.expect(mode.Width > 0 and mode.Height > 0);
}

test "WinRT: Windows.Gaming.Input, kept by hand" {
    const WinRT = Win32.System.WinRT;
    const Gaming = Win32.UI.Input.GamingInput;
    const started = @backingInt(WinRT.RoInitialize(.RO_INIT_MULTITHREADED)) >= 0;
    defer if (started) WinRT.RoUninitialize();
    var header: WinRT.HSTRING_HEADER = undefined;
    var name: WinRT.HSTRING = undefined;
    const class = Gaming.Gamepad;
    try check(WinRT.WindowsCreateStringReference(class, @intCast(std.mem.len(class)), &header, &name));
    var raw: *anyopaque = undefined;
    try check(WinRT.RoGetActivationFactory(name, @constCast(&Gaming.IGamepadStatics.IID), &raw));
    const statics: *Gaming.IGamepadStatics = @ptrCast(@alignCast(raw));
    defer _ = statics.Release();
    var pads: *Gaming.IVectorView_Gamepad = undefined;
    try check(statics.get_Gamepads(&pads));
    defer _ = pads.Release();
    // It answers to its own id, so the id's right
    try check(pads.QueryInterface(@constCast(&Gaming.IVectorView_Gamepad.IID), &raw));
    _ = pads.Release();
    var n: u32 = 1000;
    try check(pads.get_Size(&n));
    try std.testing.expect(n < 1000);
}
