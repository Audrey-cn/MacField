// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Metal/Metal.h>
#include <cstdint>

namespace drawrange {
struct Draw {
    uint32_t count, instances, first, base;
    uint32_t padding[4] = {};
};
static_assert(sizeof(Draw) == 32);
static_assert(sizeof(MTLDrawIndexedPrimitivesIndirectArguments) == 20);
constexpr uint32_t cap = 256, maxSlots = 4096, resultWords = 14;

struct Slice {
    id<MTLBuffer> buffer;
    NSUInteger offset;
};

id<MTLComputePipelineState> pipeline(id<MTLDevice> device);

// Encode one selection. A false return means nothing was dispatched.
bool encode(id<MTLCommandBuffer> commands, id<MTLComputePipelineState> state,
            uint32_t slots, Slice input, Slice range, Slice result, Slice indices);
}
