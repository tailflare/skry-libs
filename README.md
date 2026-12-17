# skry-libs

[![CI](https://img.shields.io/github/actions/workflow/status/tailflare/skry-libs/main_ci.yml?branch=main&label=CI)](https://github.com/tailflare/skry-libs/actions/workflows/main_ci.yml)
[![License](https://img.shields.io/github/license/tailflare/skry-libs)](https://github.com/tailflare/skry-libs/blob/main/LICENSE)
[![Zig](https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fraw.githubusercontent.com%2Ftailflare%2Fskry-libs%2Fmain%2Fbuild.zig.zon&search=minimum_zig_version%5Cs%2A%3D%5Cs%2A%22%28%5B%5E%22%2B%5D%2B%29&replace=%241&label=zig&color=f7a41d&logo=zig&logoColor=white)](https://github.com/tailflare/skry-libs/blob/main/build.zig.zon)

System APIs as [Skry](https://github.com/tailflare/skry) libraries. Almost all of it is generated.

| Library | Folder | From |
| --- | --- | --- |
| `Win32` | `win32/` | [win32metadata](https://github.com/microsoft/win32metadata), and Direct3D 12's own winmd |
| `Vulkan` | `vulkan/` | `vk.xml` and `video.xml`, for Windows, X11, Wayland and Metal |
| `OpenGL` | `gl/` | `gl.xml`, for desktop GL up to 4.6 with its extensions |
| `WebView2` | `webview2/` | The WebView2 SDK's `WebView2.idl` |
| `Slang` | `slang/` | Slang's C++ headers, read by Clang |
| `DotNet` | `dotnet/` | Written by hand from dotnet/runtime's hosting headers |

A few files are written by hand, as the sources don't have them:

- `win32/graphics/direct3d8/`: Direct3D 8, x86 only.
- `win32/graphics/direct3d9/results.skry`: the `D3DERR` values.
- `win32/graphics/opengl/swap.skry`: `wglSwapBuffers`.
- `win32/system/native/`: calls in ntdll and win32u, like `LdrRegisterDllNotification`.
- `win32/ui/input/gaminginput/`: gamepads from Windows.Gaming.Input.
- `win32/ui/shell/propertiessystem/keys.skry`: property keys.
- `webview2/runtime.skry`: the runtime's own export, so you don't need `WebView2Loader.dll`.

## Using it

Generate a library with Skry's build, using `.library = dep.path("win32")`. Each library only writes its own
declarations, so WebView2's output uses Win32's. In Zig every module also needs Skry's own types as `skry`, from
`skryModule`.

`slangDlls` gives your build the Slang DLLs this is tested with.

## Building

- `zig build gen` downloads the sources and writes the libraries again. Each source is pinned in `gen/main.zig`
  and checked by hash. Files that don't start with `//! Generated` are left alone.
- `zig build test` checks every library in C, C++, Zig, Rust and C#, then calls some of each through Zig. Tests
  that need a GPU driver skip without one.
- `zig build where -- Name...` says which namespace a Windows function, constant or type is in.

To add a Win32 namespace, put it in `roots` in `gen/main.zig`. What it uses from others gets added too.

## Win32

- Typedefs like `HWND`, `BOOL` and `HRESULT` are thin types, so each is its own type. Pointers are `isize`.
- Constant text is `cstring` or `osstring`, and nullable if the parameter's optional. Other text is a pointer.
- `[Flags]` enums are bitfields with a field per bit. Aliases, combinations and masks like `MB_TYPEMASK` are constants.
- A COM interface is a trait with an `Iid`, used as `*IFoo`. A vtable that doesn't start at `IUnknown`, like
  `ID3DInclude`, is a `[Virtual]` trait.
- A COM class is a constant with its CLSID, like `CLSID_ShellLink`.
- A callback is an alias like `[System] type PFN_X = *fn(...) R;`, used as `?PFN_X`.
- If a struct differs by architecture, like `CONTEXT`, its fields have `[Only(x64)]` and so on. Functions and
  callbacks that differ keep their name on x64 and add the architecture elsewhere, like `ImageNtHeader_x86`.
- win32metadata doesn't say which Direct3D 9 parameters can be null, so `gen/win32.zig` has a list.
- Interfaces without their own IID, and text constants with escapes, aren't written yet. `zig build gen` lists them.

## Vulkan

- Handles are thin types. Dispatchable ones like `VkInstance` are `usize`, the rest are `u64`.
- `FlagBits` are bitfields. Values that aren't one bit, like `VK_CULL_MODE_FRONT_AND_BACK`, are constants.
- `sType` is already set. Pointers can be null, and `const char *` is `?cstring`.
- C bit-fields that share a `uint32_t` are one inline bitfield, named after its parts.
- `vkGetInstanceProcAddr` and `vkGetDeviceProcAddr` are exports. The rest are in three tables:
  `Global.load(null instance)`, `Instance.load(instance)` and `Device.load(device)`.
- Old names for promoted functions are still there, like `vkGetPhysicalDeviceFeatures2KHR`. Promoted enum values
  only have the core name. Provisional extensions aren't written.

## WebView2

- Interfaces are COM traits. `[propget]` and `[propput]` are `get_` and `put_`, like in the C header.
- Strings are `*utf16`. Strings and interfaces can be null.

## Slang

- Names are the same as in the headers. `slang::` names are in `Slang` too.
- Interfaces are COM traits that start at `ISlangUnknown`. Pointers can be null, references can't.
- The C++ reflection classes only wrap the `spReflection` functions, so you get those. `slang::TypeReflection` is
  `SlangReflectionType`. The old compile request functions aren't written.
- Structs have the same defaults as in C++, so `.{}` is a valid `SessionDesc`.
- 64-bit only. To use your own copy, load its `slang.dll` by path first.

## OpenGL

- Types like `GLenum` are aliases, and GL's enums are constants.
- 1.0 and 1.1 are exports. The rest is in the `Context` table, which you load with `getProcAddress` while the
  context is current. Each context on Windows has its own functions.
- `const GLchar *` and what `glGetString` gives are `?cstring`.

## Licenses

This repo is MIT, see [LICENSE](LICENSE).

win32metadata has the Windows SDK's license, which `zig build gen` accepts for you when it downloads it. `gl.xml`
is Apache 2.0, `vk.xml` and `video.xml` are Apache 2.0 or MIT, the WebView2 SDK is BSD 3-clause, Slang is Apache 2.0
with the LLVM exception, and dotnet/runtime's headers are MIT.
