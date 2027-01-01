// SPDX-License-Identifier: GPL-2.0-or-later
#include "Device.hpp"

static NSString *const source = @R"(
#include <metal_stdlib>
using namespace metal;
kernel void writeArgs(device uint4 *args [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    args[i] = uint4(6u, i == 1u ? 0u : 1u, 6u * i, 0u);
}
vertex float4 vmain(uint vid [[vertex_id]]) {
    float2 p[6] = { float2(0,-1), float2(1,-1), float2(0,1),
                    float2(0,1), float2(1,-1), float2(1,1) };
    float2 v = p[vid % 6u];
    return float4((float(vid / 6u) + v.x) * 0.5f - 1.0f, v.y, 0, 1);
}
fragment float4 fmain() { return float4(0.25f, 0.75f, 0.5f, 1.0f); }
)";

using Args = MTLDrawPrimitivesIndirectArguments;
static_assert(sizeof(Args) == 16);
static constexpr NSUInteger side = 16, stride = 256;
static constexpr Args draws[] = {{6,1,0,0}, {6,0,6,0}, {6,1,12,0}, {6,1,18,0}};

static bool draw(id<MTLDevice> device, id<MTLCommandQueue> queue,
                 id<MTLRenderPipelineState> render, id<MTLComputePipelineState> compute,
                 bool indirect) {
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:side height:side mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageRenderTarget;
    auto texture = [device newTextureWithDescriptor:desc];
    auto output = [device newBufferWithLength:side * stride options:MTLResourceStorageModeShared];
    auto cmd = [queue commandBuffer];
    if (!texture || !output.contents || !cmd) return false;
    id<MTLBuffer> args = nil;
    if (indirect) {
        args = [device newBufferWithLength:sizeof(draws) options:MTLResourceStorageModePrivate];
        auto enc = [cmd computeCommandEncoder];
        if (!args || !enc) return false;
        [enc setComputePipelineState:compute];
        [enc setBuffer:args offset:0 atIndex:0];
        [enc dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(4,1,1)];
        [enc endEncoding];
    }
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto color = pass.colorAttachments[0];
    color.texture = texture;
    color.loadAction = MTLLoadActionClear;
    color.clearColor = MTLClearColorMake(0,0,0,1);
    color.storeAction = MTLStoreActionStore;
    auto enc = [cmd renderCommandEncoderWithDescriptor:pass];
    if (!enc) return false;
    [enc setRenderPipelineState:render];
    for (NSUInteger i = 0; i < 4; ++i) {
        if (indirect)
            [enc drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:args indirectBufferOffset:i * sizeof(Args)];
        else
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:draws[i].vertexStart
                vertexCount:draws[i].vertexCount instanceCount:draws[i].instanceCount];
    }
    [enc endEncoding];
    auto blit = [cmd blitCommandEncoder];
    if (!blit) return false;
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
        sourceSize:MTLSizeMake(side,side,1) toBuffer:output destinationOffset:0
        destinationBytesPerRow:stride destinationBytesPerImage:stride * side];
    [blit endEncoding];
    if (!complete(cmd)) return false;
    auto pixels = static_cast<const uint8_t *>(output.contents);
    unsigned mismatches = 0;
    for (NSUInteger y = 0; y < side; ++y)
        for (NSUInteger x = 0; x < side; ++x) {
            const uint8_t *p = pixels + y * stride + x * 4;
            bool blank = x / 4 == 1;
            mismatches += p[0] != (blank ? 0 : 64) || p[1] != (blank ? 0 : 191) ||
                          p[2] != (blank ? 0 : 128) || p[3] != 255;
        }
    printf("mode=%s pixels=256 mismatches=%u\n", indirect ? "indirect" : "direct", mismatches);
    return mismatches == 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        auto device = parseDevice(argc, argv);
        if (!device || ![device supportsFamily:MTLGPUFamilyMac2]) return 2;
        auto lib = [device newLibraryWithSource:source options:nil error:nil];
        if (!lib) return 3;
        auto desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [lib newFunctionWithName:@"vmain"];
        desc.fragmentFunction = [lib newFunctionWithName:@"fmain"];
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        auto render = [device newRenderPipelineStateWithDescriptor:desc error:nil];
        auto compute = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"writeArgs"] error:nil];
        auto queue = [device newCommandQueue];
        if (!render || !compute || !queue) return 3;
        return draw(device, queue, render, compute, false) &&
               draw(device, queue, render, compute, true) ? 0 : 1;
    }
}
