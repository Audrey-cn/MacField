#pragma once
// Choose a layout before allocating a pair of private BGRA8 copy targets.
// Never read a GPU texture back just to make this decision.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include "../CompilerBridge/xe_pci.hpp"

namespace xe_copy {
inline const char *allocator(id<MTLDevice> device) {
    if (!device) return "";
    Method m = class_getInstanceMethod(object_getClass(device), @selector(newTextureWithDescriptor:));
    Dl_info info{};
    if (!m || !dladdr(reinterpret_cast<const void *>(method_getImplementation(m)), &info)
        || !info.dli_fname) return "";
    const char *slash = strrchr(info.dli_fname, '/');
    return slash ? slash + 1 : info.dli_fname;
}

// Sample 256 small neighborhoods, ignoring alpha and row padding. Require
// variation on both axes and across tones, so stripes, flat UI, gradients
// and even a black/white checkerboard keep the default descriptor.
inline bool noisyBGRA(const uint8_t *data, size_t length, size_t stride,
                      size_t width, size_t height) {
    if (!data || width < 32 || height < 32 || width > SIZE_MAX / 4 ||
        stride < width * 4 || length < width * 4 ||
        height - 1 > (length - width * 4) / stride) return false;
    unsigned rough = 0, bins[16]{};
    auto different = [](const uint8_t *p, const uint8_t *q) {
        unsigned n = 0;
        for (int c = 0; c < 3; ++c)
            n += (p[c] > q[c] ? p[c] - q[c] : q[c] - p[c]) >= 32;
        return n >= 2;
    };
    for (size_t j = 0; j < 16; ++j) {
        for (size_t i = 0; i < 16; ++i) {
            const auto x = i * ((width - 1) / 16) + (j * 13 + i * 5) % ((width - 1) / 16);
            const auto y = j * ((height - 1) / 16) + (i * 11 + j * 7) % ((height - 1) / 16);
            const auto *p = data + y * stride + x * 4;
            rough += different(p, p + 4) && different(p, p + stride);
            ++bins[p[1] >> 4];
        }
    }
    unsigned occupied = 0;
    for (auto count : bins) occupied += count >= 4;
    return rough >= 160 && occupied >= 12;
}

// This project's A780 allocator excludes view-capable targets from its CCS
// override. Metal does not guarantee the same effect on unrelated drivers.
// Call once per stable source type. No image data or settings are retained.
inline MTLTextureDescriptor *descriptor(id<MTLDevice> device, NSUInteger w, NSUInteger h,
                                        const uint8_t *bgra = nullptr, size_t length = 0,
                                        size_t stride = 0) {
    auto d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                 width:w height:h mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    if (w >= 256 && h >= 256 && w % 32 == 0 && h % 4 == 0 &&
        noisyBGRA(bgra, length, stride, w, h) &&
        !strcmp(allocator(device), "impostor.dylib") &&
        xepci::lookup(device.registryID).matches()) {
        d.usage |= MTLTextureUsagePixelFormatView;
    }
    return d;
}
} // namespace xe_copy
