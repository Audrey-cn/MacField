// SPDX-License-Identifier: MIT
#import "Readback.h"
#include "../CompilerBridge/xe_pci.hpp"
#include <os/lock.h>
#include <sys/sysctl.h>

namespace readback {
constexpr NSUInteger limit = 128 * 1024;
constexpr unsigned slots = 4;

bool supported(id<MTLDevice> device) {
    if (!device) return false;
#ifdef READBACK_CONTROL
    return device.registryID == MTLCreateSystemDefaultDevice().registryID;
#else
    char build[32] = {};
    size_t n = sizeof(build);
    return !sysctlbyname("kern.osversion", build, &n, nullptr, 0) &&
           n == sizeof("25G342") && !memcmp(build, "25G342", n) &&
           xepci::lookup(device.registryID).matches();
#endif
}

struct Pool {
    os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    id<MTLBuffer> idle[slots] = {};
    unsigned count = 0;
    uint64_t epoch = 0;
    bool normal = false;
    dispatch_source_t observer;

    void pressure(unsigned long event) {
        // A Metal release can re-enter the driver. Keep it outside the lock.
        id<MTLBuffer> retired[slots] __attribute__((objc_precise_lifetime)) = {};
        os_unfair_lock_lock(&lock);
        normal = event == DISPATCH_MEMORYPRESSURE_NORMAL;
        if (!normal) {
            ++epoch;
            while (count) {
                --count;
                retired[count] = idle[count];
                idle[count] = nil;
            }
        }
        os_unfair_lock_unlock(&lock);
    }

    Pool() {
        observer = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
            DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN |
            DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        if (!observer) return;
        dispatch_source_set_event_handler(observer, ^{
            pressure(dispatch_source_get_data(observer));
        });
        uint32_t level = 0;
        size_t length = sizeof(level);
        normal = !sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nullptr, 0)
            && length == sizeof(level) && level == DISPATCH_MEMORYPRESSURE_NORMAL;
        dispatch_activate(observer);
    }

    id<MTLBuffer> borrow(id<MTLCommandBuffer> command, NSUInteger bytes, Route &route) {
        os_unfair_lock_lock(&lock);
        const uint64_t generation = epoch;
        const bool cacheable = normal;
        id<MTLBuffer> scratch = nil;
        if (count) {
            scratch = idle[--count];
            idle[count] = nil;
        }
        os_unfair_lock_unlock(&lock);
        if (scratch && scratch.device == command.device && scratch.length >= bytes + 4) {
            route = Route::reused;
        } else {
            scratch = [command.device newBufferWithLength:bytes + 4
                options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked];
            if (!scratch) return nil;
            route = Route::allocated;
        }
        // Capture even during pressure so unretained commands own their scratch.
        [command addCompletedHandler:^(id<MTLCommandBuffer> done) {
            if (!cacheable || done.status != MTLCommandBufferStatusCompleted) return;
            os_unfair_lock_lock(&lock);
            if (normal && generation == epoch && count < slots) idle[count++] = scratch;
            os_unfair_lock_unlock(&lock);
        }];
        return scratch;
    }
};

// Only one exact PCI target is admitted. Cache the identity check once per
// device, and keep the observer alive for the lifetime of the process.
static Pool *pool(id<MTLDevice> device) {
    static id<MTLDevice> target;
    static Pool *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (id<MTLDevice> gpu in MTLCopyAllDevices()) {
            if (!supported(gpu)) continue;
            if (target) {
                target = nil;
                return;
            }
            target = gpu;
        }
        if (target) cache = new Pool;
    });
    return target && device.registryID == target.registryID ? cache : nullptr;
}

static bool fits(id<MTLBuffer> buffer, NSUInteger offset, NSUInteger bytes) {
    return buffer && bytes && offset <= buffer.length && bytes <= buffer.length - offset;
}

static bool trackedPrivate(id<MTLResource> resource) {
    return resource.storageMode == MTLStorageModePrivate &&
           resource.hazardTrackingMode == MTLHazardTrackingModeTracked;
}

static id<MTLBuffer> intermediate(id<MTLCommandBuffer> command, id<MTLBuffer> dst,
                                 NSUInteger offset, NSUInteger bytes, Route &route) {
    if (bytes > limit || (bytes & 3) || (offset & 63) || dst.heap ||
        dst.hazardTrackingMode != MTLHazardTrackingModeTracked ||
        (dst.storageMode != MTLStorageModePrivate && dst.storageMode != MTLStorageModeShared))
        return nil;
    Pool *cache = pool(command.device);
    return cache ? cache->borrow(command, bytes, route) : nil;
}

Route buffer(id<MTLCommandBuffer> command, id<MTLBuffer> src, NSUInteger from,
             id<MTLBuffer> dst, NSUInteger to, NSUInteger bytes) {
    if (!command || command.status >= MTLCommandBufferStatusCommitted ||
        src.device != command.device || dst.device != command.device ||
        !fits(src, from, bytes) || !fits(dst, to, bytes) || ((from | to | bytes) & 3) ||
        (src == dst && (from < to ? to - from : from - to) < bytes)) return Route::rejected;
    auto blit = [command blitCommandEncoder];
    if (!blit) return Route::rejected;
    Route route = Route::direct;
    id<MTLBuffer> scratch = nil;
    if (src != dst && !(from & 63) && !src.heap && trackedPrivate(src) &&
        dst.storageMode == MTLStorageModeShared)
        scratch = intermediate(command, dst, to, bytes, route);
    [blit copyFromBuffer:src sourceOffset:from toBuffer:scratch ?: dst
        destinationOffset:scratch ? 4 : to size:bytes];
    if (scratch) [blit copyFromBuffer:scratch sourceOffset:4 toBuffer:dst destinationOffset:to size:bytes];
    [blit endEncoding];
    return route;
}

Route texture(id<MTLCommandBuffer> command, id<MTLTexture> src,
              id<MTLBuffer> dst, NSUInteger to, NSUInteger row) {
    if (!command || command.status >= MTLCommandBufferStatusCommitted ||
        src.device != command.device || dst.device != command.device ||
        src.textureType != MTLTextureType2D || src.framebufferOnly || !src.height ||
        src.width > row / 4 || (row & 3) || (to & 3) || row > NSUIntegerMax / src.height)
        return Route::rejected;
    switch (src.pixelFormat) {
        case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatRGBA8Unorm_sRGB:
        case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: break;
        default: return Route::rejected;
    }
    NSUInteger bytes = row * src.height;
    if (!fits(dst, to, bytes)) return Route::rejected;
    auto blit = [command blitCommandEncoder];
    if (!blit) return Route::rejected;
    Route route = Route::direct;
    id<MTLBuffer> scratch = nil;
    if (row == src.width * 4 && trackedPrivate(src) &&
        (!src.heap || (src.heap.type == MTLHeapTypePlacement &&
                       src.heap.hazardTrackingMode == MTLHazardTrackingModeTracked &&
                       dst.storageMode == MTLStorageModeShared)))
        scratch = intermediate(command, dst, to, bytes, route);
    [blit copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
          sourceSize:MTLSizeMake(src.width,src.height,1) toBuffer:scratch ?: dst
          destinationOffset:scratch ? 4 : to destinationBytesPerRow:row destinationBytesPerImage:bytes];
    if (scratch) [blit copyFromBuffer:scratch sourceOffset:4 toBuffer:dst destinationOffset:to size:bytes];
    [blit endEncoding];
    return route;
}
}
