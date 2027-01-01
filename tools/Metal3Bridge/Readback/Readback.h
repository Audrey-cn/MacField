// SPDX-License-Identifier: MIT
#pragma once
#import <Metal/Metal.h>

namespace readback {
enum class Route { rejected, direct, allocated, reused };

// Call between encoders on an uncommitted command buffer. The caller owns
// the source and destination lifetimes, including on unretained commands.
Route buffer(id<MTLCommandBuffer> command, id<MTLBuffer> source, NSUInteger from,
             id<MTLBuffer> destination, NSUInteger to, NSUInteger bytes);
Route texture(id<MTLCommandBuffer> command, id<MTLTexture> source,
              id<MTLBuffer> destination, NSUInteger to, NSUInteger row);
bool supported(id<MTLDevice> device);
}
