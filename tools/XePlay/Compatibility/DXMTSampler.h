// SPDX-License-Identifier: LGPL-2.1-or-later
// DXMT v0.81, winemetal_unix.c, _MTLDevice_newSamplerState.
// Only for descriptors with supportArgumentBuffers set. Manual retain/release.
#pragma once
#import <Metal/Metal.h>
#include <string.h>
#include <stdlib.h>

static uint64_t xeSamplerID(id<MTLDevice> device, id<MTLSamplerState> sampler) {
    uint64_t first = sampler.gpuResourceID._impl;
    if (first || !sampler || ![device.name containsString:@"Intel(R) TGL"]) return first;
    MTLArgumentDescriptor *slot = [MTLArgumentDescriptor argumentDescriptor];
    slot.dataType = MTLDataTypeSampler;
    slot.index = 0;
    id<MTLArgumentEncoder> encoder = [device newArgumentEncoderWithArguments:@[slot]];
    id<MTLBuffer> output = encoder.encodedLength >= 4 ?
        [device newBufferWithLength:encoder.encodedLength options:MTLResourceStorageModeShared] : nil;
    uint32_t encoded = 0;
    if (output.contents) {
        memset(output.contents, 0, output.length);
        [encoder setArgumentBuffer:output offset:0];
        [encoder setSamplerState:sampler atIndex:0];
        memcpy(&encoded, output.contents, sizeof(encoded));
    }
    uint64_t after = sampler.gpuResourceID._impl;
    [output release];
    [encoder release];
    return after && after == encoded ? after : first;
}
