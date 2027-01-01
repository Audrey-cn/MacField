// SPDX-License-Identifier: GPL-2.0-or-later
// GPU interval covers the whole command buffer. Neither timestamp identifies an engine.
#import "Readback.h"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

static NSString *source=@R"(
#include <metal_stdlib>
using namespace metal;
vertex float4 vs(uint i [[vertex_id]]) {
    float2 p[] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    return float4(p[i],0,1);
}
fragment float4 fs(float4 pos [[position]],texture2d<float> t [[texture(0)]],
                   constant uint &frame [[buffer(0)]]) {
    float4 c=t.read(uint2(pos.xy));
    c.b=float(frame)/255.0;
    return c;
}
)";

int main(int argc,char **argv) { @autoreleasepool {
    bool staged=false,small=false,native=false;
    for (int i=1;i<argc;++i) {
        if (!strcmp(argv[i],"--staged")) staged=true;
        else if (!strcmp(argv[i],"--small")) small=true;
        else if (!strcmp(argv[i],"--native")) native=true;
        else { fprintf(stderr,"usage: mf-timing [--staged] [--small] [--native]\n"); return 2; }
    }
    id<MTLDevice> gpu=nil;
    for (id<MTLDevice> d in MTLCopyAllDevices()) {
        if (!readback::supported(d)) continue;
        if (gpu) return 2;
        gpu=d;
    }
    if (!gpu) { fprintf(stderr,"Eligible GPU unavailable\n"); return 2; }
    NSError *error=nil;
    auto lib=[gpu newLibraryWithSource:source options:nil error:&error];
    auto desc=[MTLRenderPipelineDescriptor new];
    desc.vertexFunction=[lib newFunctionWithName:@"vs"];
    desc.fragmentFunction=[lib newFunctionWithName:@"fs"];
    desc.colorAttachments[0].pixelFormat=MTLPixelFormatRGBA8Unorm;
    if (!desc.vertexFunction || !desc.fragmentFunction) { fprintf(stderr,"shader failed\n"); return 3; }
    auto pipeline=[gpu newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!pipeline) { fprintf(stderr,"pipeline failed\n"); return 3; }

    constexpr unsigned warmups=3,samples=20;
    const unsigned w=small?64:512,h=small?32:512,bytes=w*h*4;
    auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:w height:h mipmapped:NO];
    td.usage=MTLTextureUsageShaderRead;
    auto input=[gpu newTextureWithDescriptor:td];
    if (!input) return 4;
    std::vector<uint32_t> pixels(w*h);
    for (unsigned i=0;i<w*h;++i) pixels[i]=0xff000000u|(i&255)|(((i/w)&255)<<8);
    [input replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels.data() bytesPerRow:w*4];
    td.storageMode=MTLStorageModePrivate;
    td.hazardTrackingMode=MTLHazardTrackingModeTracked;
    td.usage=MTLTextureUsageRenderTarget;
    auto target=[gpu newTextureWithDescriptor:td];
    auto output=[gpu newBufferWithLength:bytes
        options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeTracked];
    id<MTLBuffer> dst=staged ? [gpu newBufferWithLength:bytes
        options:MTLResourceStorageModePrivate | MTLResourceHazardTrackingModeTracked] : output;
    auto q=[gpu newCommandQueue];
    if (!input || !target || !dst || !output.contents || !q || target.framebufferOnly ||
        target.hazardTrackingMode!=MTLHazardTrackingModeTracked) return 4;
    if (target.storageMode!=MTLStorageModePrivate || target.pixelFormat!=MTLPixelFormatRGBA8Unorm ||
        target.width!=w || target.height!=h || dst.length!=bytes || output.length!=bytes ||
        dst.hazardTrackingMode!=MTLHazardTrackingModeTracked || output.storageMode!=MTLStorageModeShared ||
        dst.storageMode!=(staged ? MTLStorageModePrivate : MTLStorageModeShared)) return 4;
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=target;
    pass.colorAttachments[0].loadAction=MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    printf("{\"mode\":\"%s\",\"staged\":%s,\"width\":%u,\"height\":%u,"
           "\"bytes\":%u,\"warmups\":%u,\"samples\":%u}\n",
           native ? "native" : "library", staged ? "true" : "false", w, h, bytes, warmups, samples);
    fflush(stdout);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC),
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ _Exit(124); });
    using Clock=std::chrono::steady_clock;
    for (unsigned i=0;i<warmups+samples;++i) @autoreleasepool {
        unsigned frame=i+1;
        auto start=Clock::now();
        auto cb=[q commandBuffer];
        if (!cb) return 5;
        auto enc=[cb renderCommandEncoderWithDescriptor:pass];
        if (!enc) return 5;
        [enc setRenderPipelineState:pipeline];
        [enc setFragmentTexture:input atIndex:0];
        [enc setFragmentBytes:&frame length:sizeof frame atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        using readback::Route;
        Route route=Route::direct;
        if (native) {
            auto blit=[cb blitCommandEncoder];
            if (!blit) return 5;
            [blit copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                sourceSize:MTLSizeMake(w,h,1) toBuffer:dst destinationOffset:0
                destinationBytesPerRow:w*4 destinationBytesPerImage:bytes];
            [blit endEncoding];
        } else {
            route=readback::texture(cb,target,dst,0,w*4);
            if (route==Route::rejected) return 5;
        }
        Route second = Route::direct;
        if (staged && !native) {
            second = readback::buffer(cb,dst,0,output,0,bytes);
            if (second==Route::rejected) return 5;
        } else if (staged) {
            auto blit=[cb blitCommandEncoder];
            if (!blit) return 5;
            [blit copyFromBuffer:dst sourceOffset:0 toBuffer:output destinationOffset:0 size:bytes];
            [blit endEncoding];
        }
        [cb commit];
        [cb waitUntilCompleted];
        double wall=std::chrono::duration<double,std::micro>(Clock::now()-start).count();
        if (cb.status!=MTLCommandBufferStatusCompleted) { fprintf(stderr,"GPU failure on frame %u\n",frame); return 6; }
        auto result=static_cast<const uint32_t *>(output.contents);
        unsigned mismatches=0;
        for (unsigned j=0;j<w*h;++j) mismatches+=result[j]!=(pixels[j]|(frame<<16));
        double begin=cb.GPUStartTime,end=cb.GPUEndTime;
        const char *name=route==Route::reused ? "reused" :
                         route==Route::allocated ? "allocated" : "direct";
        printf("{\"route\":\"%s\",\"frame\":%u,\"warmup\":%s,\"wall_us\":%.3f,\"gpu_us\":",name,frame,
               i<warmups ? "true" : "false",wall);
        if (begin>0 && end>begin && std::isfinite(end)) printf("%.3f",(end-begin)*1e6);
        else printf("null");
        printf(",\"mismatches\":%u}\n",mismatches);
        fflush(stdout);
        if (mismatches) return 1;
        Route expected=native || !small ? Route::direct : i ? Route::reused : Route::allocated;
        if (route!=expected || (staged && second!=expected) || !std::isfinite(wall) || wall<=0) return 7;
    }
    return 0;
} }
