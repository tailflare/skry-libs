//! Makes a Vulkan instance and device with whatever GPU is here, and loads each table.

const std = @import("std");
const Vk = @import("vulkan").Vulkan;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "instance, physical devices and a device" {
    const global = Vk.Global.load(@fromBackingInt(@intCast(0)));
    // No loader, or one too old for 1.1
    if (!global.has(.vkEnumerateInstanceVersion)) return error.SkipZigTest;
    var version: u32 = 0;
    try expectEqual(.VK_SUCCESS, global.vkEnumerateInstanceVersion(&version));
    try expect(version >= Vk.VK_API_VERSION_1_1);

    var count: u32 = 0;
    try expectEqual(.VK_SUCCESS, global.vkEnumerateInstanceExtensionProperties(null, &count, null));
    var extensions: [512]Vk.VkExtensionProperties = undefined;
    count = @min(count, extensions.len);
    _ = global.vkEnumerateInstanceExtensionProperties(null, &count, &extensions[0]);
    const surface = for (extensions[0..count]) |e| {
        if (std.mem.eql(u8, std.mem.sliceTo(&e.extensionName, 0), std.mem.span(Vk.VK_KHR_SURFACE_EXTENSION_NAME))) break true;
    } else false;

    var app: Vk.VkApplicationInfo = .{ .pApplicationName = "skry-libs", .apiVersion = Vk.VK_API_VERSION_1_1 };
    var info: Vk.VkInstanceCreateInfo = .{ .pApplicationInfo = &app };
    try expectEqual(.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, info.sType);
    var instance: Vk.VkInstance = undefined;
    const made = global.vkCreateInstance(&info, null, &instance);
    // No driver for this architecture
    if (made == .VK_ERROR_INCOMPATIBLE_DRIVER) return error.SkipZigTest;
    try expectEqual(.VK_SUCCESS, made);
    try expect(surface);
    const fns = Vk.Instance.load(instance);
    defer fns.vkDestroyInstance(instance, null);

    var devices: [16]Vk.VkPhysicalDevice = undefined;
    count = devices.len;
    try expect(fns.vkEnumeratePhysicalDevices(instance, &count, &devices[0]) != .VK_ERROR_INITIALIZATION_FAILED);
    if (count == 0) return error.SkipZigTest;
    const gpu = devices[0];
    var props: Vk.VkPhysicalDeviceProperties = undefined;
    fns.vkGetPhysicalDeviceProperties(gpu, &props);
    try expect(props.apiVersion >= Vk.VK_API_VERSION_1_0);
    try expect(std.mem.sliceTo(&props.deviceName, 0).len > 0);

    // A pNext chain, through the 1.1 function
    var id: Vk.VkPhysicalDeviceIDProperties = .{};
    var props2: Vk.VkPhysicalDeviceProperties2 = .{ .pNext = &id };
    fns.vkGetPhysicalDeviceProperties2(gpu, &props2);
    try expectEqual(props.deviceID, props2.properties.deviceID);

    var families: [32]Vk.VkQueueFamilyProperties = undefined;
    count = families.len;
    fns.vkGetPhysicalDeviceQueueFamilyProperties(gpu, &count, &families[0]);
    const family: u32 = for (families[0..count], 0..) |f, i| {
        if (f.queueFlags.VK_QUEUE_GRAPHICS_BIT or f.queueFlags.VK_QUEUE_COMPUTE_BIT) break @intCast(i);
    } else return error.SkipZigTest;

    var priority: f32 = 1;
    var queue_info: Vk.VkDeviceQueueCreateInfo = .{ .queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &priority };
    var device_info: Vk.VkDeviceCreateInfo = .{ .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue_info };
    var device: Vk.VkDevice = undefined;
    try expectEqual(.VK_SUCCESS, fns.vkCreateDevice(gpu, &device_info, null, &device));
    const dev = Vk.Device.load(device);
    defer dev.vkDestroyDevice(device, null);
    var queue: Vk.VkQueue = undefined;
    dev.vkGetDeviceQueue(device, family, 0, &queue);
    try expect(@backingInt(queue) != 0);
    try expectEqual(.VK_SUCCESS, dev.vkQueueWaitIdle(queue));
    try expectEqual(.VK_SUCCESS, dev.vkDeviceWaitIdle(device));
}
