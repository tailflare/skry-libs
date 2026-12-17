//! Calls OpenGL in a hidden window's context: exports, the `Context` table, a buffer and text.

const std = @import("std");
const Win32 = @import("win32").Win32;
const GL = @import("gl").OpenGL;

const W = std.unicode.utf8ToUtf16LeStringLiteral;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "a context, its version, a buffer and extensions" {
    const Ui = Win32.UI.WindowsAndMessaging;
    const Gdi = Win32.Graphics.Gdi;
    const Ogl = Win32.Graphics.OpenGL;
    const window = Ui.CreateWindowExW(@fromBackingInt(@intCast(0)), W("STATIC"), null, .{ .WS_POPUP = true }, 0, 0, 16, 16, @fromBackingInt(@intCast(0)), @fromBackingInt(@intCast(0)), @fromBackingInt(@intCast(0)), null);
    try expect(@backingInt(window) != 0);
    defer _ = Ui.DestroyWindow(window);
    const dc = Gdi.GetDC(window);
    defer _ = Gdi.ReleaseDC(window, dc);
    var pfd: Ogl.PIXELFORMATDESCRIPTOR = .{
        .nSize = @sizeOf(Ogl.PIXELFORMATDESCRIPTOR),
        .nVersion = 1,
        .dwFlags = .{ .PFD_DRAW_TO_WINDOW = true, .PFD_SUPPORT_OPENGL = true, .PFD_DOUBLEBUFFER = true },
        .iPixelType = .PFD_TYPE_RGBA,
        .cColorBits = 32,
    };
    const format = Ogl.ChoosePixelFormat(dc, &pfd);
    // No GL driver, like in a remote session
    if (format == 0 or @backingInt(Ogl.SetPixelFormat(dc, format, &pfd)) == 0) return error.SkipZigTest;
    const context = Ogl.wglCreateContext(dc);
    if (@backingInt(context) == 0) return error.SkipZigTest;
    defer _ = Ogl.wglDeleteContext(context);
    try expect(@backingInt(Ogl.wglMakeCurrent(dc, context)) != 0);
    defer _ = Ogl.wglMakeCurrent(@fromBackingInt(@intCast(0)), @fromBackingInt(@intCast(0)));

    const version = std.mem.span(GL.glGetString(GL.GL_VERSION) orelse return error.NoVersion);
    try expect(version.len > 0);
    // Microsoft's own GL 1.1 doesn't have the rest
    if (std.mem.startsWith(u8, version, "1.1")) return error.SkipZigTest;
    const gl = GL.Context.load();
    var major: GL.GLint = 0;
    GL.glGetIntegerv(GL.GL_MAJOR_VERSION, &major);
    try expect(major >= 3);
    try expectEqual(GL.GL_NO_ERROR, GL.glGetError());

    var buffer: GL.GLuint = 0;
    gl.glGenBuffers(1, &buffer);
    try expect(buffer != 0);
    defer gl.glDeleteBuffers(1, &buffer);
    gl.glBindBuffer(GL.GL_ARRAY_BUFFER, buffer);
    var data = [_]f32{ 1, 2, 3, 4 };
    gl.glBufferData(GL.GL_ARRAY_BUFFER, @sizeOf(@TypeOf(data)), &data, GL.GL_STATIC_DRAW);
    var size: GL.GLint = 0;
    gl.glGetBufferParameteriv(GL.GL_ARRAY_BUFFER, GL.GL_BUFFER_SIZE, &size);
    try expectEqual(@sizeOf(@TypeOf(data)), size);
    var back: [4]f32 = undefined;
    gl.glGetBufferSubData(GL.GL_ARRAY_BUFFER, 0, @sizeOf(@TypeOf(back)), &back);
    try expectEqual(data, back);

    var count: GL.GLint = 0;
    GL.glGetIntegerv(GL.GL_NUM_EXTENSIONS, &count);
    try expect(count > 0);
    try expect(std.mem.span(gl.glGetStringi(GL.GL_EXTENSIONS, 0) orelse return error.NoExtension).len > 0);
    try expect(gl.has(.glDebugMessageCallback));
    try expectEqual(GL.GL_NO_ERROR, GL.glGetError());
}
