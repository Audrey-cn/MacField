// SPDX-License-Identifier: GPL-2.0-or-later
#include "DrawRange.hpp"

namespace drawrange {
id<MTLComputePipelineState> pipeline(id<MTLDevice> device) {
    NSString *source = @R"(
#include <metal_stdlib>
using namespace metal;
kernel void selectDraws(device const uint4 *input [[buffer(0)]],
                        device const uint *range [[buffer(1)]],
                        device uint *result [[buffer(2)]],
                        constant uint2 &limits [[buffer(3)]],
                        device uint *indices [[buffer(4)]]) {
    uint start = range[0], length = range[1];
    result[0] = 0;
    result[1] = 1;
    result[2] = 0;
    result[3] = 0;
    result[4] = 0;
    if (start > limits.x || length > limits.x - start) {
        result[5] = 2;
        return;
    }
    uint total = 0;
    for (uint i = 0; i < length; ++i) {
        uint4 draw = input[2 * (start + i)];
        if (!draw.x || !draw.y) continue;
        // Keep the carry test explicit. On A780 the equivalent subtraction
        // guard without diagnostic stores rejected a valid six-vertex slot.
        if (draw.x > limits.y || draw.x % 3 || draw.y != 1 || draw.w != 0 ||
            draw.z + (draw.x - 1u) < draw.z) {
            result[6] = start+i;
            result[7] = limits.y;
            result[8] = draw.x;
            result[9] = draw.y;
            result[10] = draw.z;
            result[11] = draw.w;
            result[12] = draw.x % 3;
            result[13] = 0xffffffffu - (draw.x - 1);
            result[5] = 3;
            return;
        }
        for (uint j = 0; j < draw.x; ++j) indices[total++] = draw.z + j;
    }
    result[0] = total;
    result[5] = 1;
}
)";
    auto library = [device newLibraryWithSource:source options:nil error:nil];
    auto function = [library newFunctionWithName:@"selectDraws"];
    return function ? [device newComputePipelineStateWithFunction:function error:nil] : nil;
}

static bool fits(Slice slice, id<MTLDevice> device, NSUInteger bytes) {
    return slice.buffer && slice.buffer.device == device &&
        slice.buffer.hazardTrackingMode != MTLHazardTrackingModeUntracked &&
        slice.offset % 4 == 0 && slice.offset <= slice.buffer.length &&
        bytes <= slice.buffer.length - slice.offset;
}

bool encode(id<MTLCommandBuffer> commands, id<MTLComputePipelineState> state,
            uint32_t slots, Slice input, Slice range, Slice result, Slice indices) {
    auto device = commands.device;
    if (!commands.retainedReferences || !state || state.device != device ||
        !slots || slots > maxSlots || input.offset % 16 ||
        !fits(input, device, slots * sizeof(Draw)) ||
        !fits(range, device, 2 * sizeof(uint32_t)) ||
        !fits(result, device, resultWords * sizeof(uint32_t)) ||
        !fits(indices, device, slots * cap * sizeof(uint32_t))) return false;
    if (result.buffer == indices.buffer || result.buffer == input.buffer ||
        result.buffer == range.buffer || indices.buffer == input.buffer ||
        indices.buffer == range.buffer) return false;
    auto compute = [commands computeCommandEncoder];
    if (!compute) return false;
    const uint32_t limits[] = {slots, cap};
    [compute setComputePipelineState:state];
    [compute setBuffer:input.buffer offset:input.offset atIndex:0];
    [compute setBuffer:range.buffer offset:range.offset atIndex:1];
    [compute setBuffer:result.buffer offset:result.offset atIndex:2];
    [compute setBytes:limits length:sizeof(limits) atIndex:3];
    [compute setBuffer:indices.buffer offset:indices.offset atIndex:4];
    [compute dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
    [compute endEncoding];
    return true;
}
}
