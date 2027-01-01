// SPDX-License-Identifier: MIT
#import "Readback.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>

using readback::Route;
constexpr NSUInteger width = 256, height = 128, row = width * 4;
constexpr NSUInteger bytes = row * height, guard = 64, padding = 64;
constexpr unsigned batch = 6;
constexpr auto shared = MTLResourceStorageModeShared | MTLResourceHazardTrackingModeTracked;

struct Frame {
    id<MTLCommandBuffer> command;
    id<MTLTexture> texture;
    id<MTLBuffer> staging;
    id<MTLBuffer> output;
    uint32_t color;
};

static bool encode(Frame &frame, id<MTLCommandQueue> queue, unsigned index, Route expected) {
    auto gpu = queue.device;
    frame.command = index % 2 ? [queue commandBuffer] : [queue commandBufferWithUnretainedReferences];
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:width height:height mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.hazardTrackingMode = MTLHazardTrackingModeTracked;
    desc.usage = MTLTextureUsageRenderTarget;
    frame.texture = [gpu newTextureWithDescriptor:desc];
    frame.staging = [gpu newBufferWithLength:bytes
        options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked];
    frame.output = [gpu newBufferWithLength:bytes + 2 * guard options:shared];
    if (!frame.command || !frame.texture || !frame.staging || !frame.output.contents) return false;
    memset(frame.output.contents, 0xa5, frame.output.length);
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto attachment = pass.colorAttachments[0];
    attachment.texture = frame.texture;
    attachment.loadAction = MTLLoadActionClear;
    attachment.storeAction = MTLStoreActionStore;
    attachment.clearColor = MTLClearColorMake((index + 1) / 255.0, 1, 0, 1);
    frame.color = 0xff00ff00 | (index + 1);
    auto render = [frame.command renderCommandEncoderWithDescriptor:pass];
    if (!render) return false;
    [render endEncoding];
    if (index % 2)
        return readback::texture(frame.command, frame.texture, frame.output, guard, row) == expected;
    auto blit = [frame.command blitCommandEncoder];
    if (!blit) return false;
    [blit copyFromTexture:frame.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
           sourceSize:MTLSizeMake(width,height,1) toBuffer:frame.staging destinationOffset:0
           destinationBytesPerRow:row destinationBytesPerImage:bytes];
    [blit endEncoding];
    return readback::buffer(frame.command, frame.staging, 0, frame.output, guard, bytes) == expected;
}

static bool check(id<MTLBuffer> output, uint32_t color, NSUInteger stride, NSUInteger start) {
    auto words = static_cast<const uint32_t *>(output.contents);
    for (NSUInteger offset = 0; offset < output.length; offset += 4) {
        bool pixel = offset >= start && offset - start < stride * height &&
                     (offset - start) % stride < row;
        if (words[offset / 4] != (pixel ? color : 0xa5a5a5a5)) return false;
    }
    return true;
}

static bool fallback(Frame &frame, id<MTLCommandQueue> queue) {
    auto command = [queue commandBuffer];
    auto padded = [queue.device newBufferWithLength:(row + padding) * height + 2 * guard options:shared];
    auto shifted = [queue.device newBufferWithLength:bytes + 2 * guard options:shared];
    if (!command || !padded.contents || !shifted.contents) return false;
    memset(padded.contents, 0xa5, padded.length);
    memset(shifted.contents, 0xa5, shifted.length);
    if (readback::texture(command, frame.texture, padded, guard, row + padding) != Route::direct ||
        readback::buffer(command, frame.staging, 0, shifted, guard + 4, bytes) != Route::direct ||
        readback::buffer(command, frame.staging, 0, shifted, NSUIntegerMax - 3, bytes) != Route::rejected ||
        readback::texture(command, frame.texture, shifted, 3 * guard, row) != Route::rejected)
        return false;
    [command commit];
    [command waitUntilCompleted];
    return command.status == MTLCommandBufferStatusCompleted &&
           check(padded, frame.color, row + padding, guard) &&
           check(shifted, frame.color, row, guard + 4);
}

int main() {
    @autoreleasepool {
        id<MTLDevice> gpu = nil;
        for (id<MTLDevice> device in MTLCopyAllDevices()) {
            if (!readback::supported(device)) continue;
            if (gpu) return 2;
            gpu = device;
        }
        if (!gpu) {
            puts("No eligible device");
            return 2;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC),
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ _Exit(124); });
        id<MTLCommandQueue> queues[] = {[gpu newCommandQueue], [gpu newCommandQueue]};
        if (!queues[0] || !queues[1]) return 2;
        Frame frames[batch];
        for (unsigned round = 0; round < 2; ++round) {
            for (unsigned i = 0; i < batch; ++i) {
                auto expected = round && i < 4 ? Route::reused : Route::allocated;
                if (!encode(frames[i], queues[i % 2], round * batch + i, expected)) {
                    fprintf(stderr, "Encoding or reuse mismatch, round %u frame %u\n", round, i);
                    return 1;
                }
            }
            for (auto &frame : frames) [frame.command commit];
            for (auto &frame : frames) {
                [frame.command waitUntilCompleted];
                if (frame.command.status != MTLCommandBufferStatusCompleted ||
                    !check(frame.output, frame.color, row, guard)) return 1;
            }
        }
        if (!fallback(frames[0], queues[0])) return 1;
        puts("PASS queues=2 frames=12 allocated=8 reused=4 direct=2 rejected=2 pixels=458752 guards=9984");
        return 0;
    }
}
