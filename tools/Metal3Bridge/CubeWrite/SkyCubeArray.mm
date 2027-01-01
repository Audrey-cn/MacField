#include "cube_client.h"
#include <cstdio>
#include <cstring>

static const char *source = R"(
#include <metal_stdlib>
using namespace metal;
float3 cubeAxis(uint face) {
    const float sign = (face & 1u) ? -1.0f : 1.0f;
    return float3(face < 2u ? sign : 0.0f, face / 2u == 1u ? sign : 0.0f, face >= 4u ? sign : 0.0f);
}
half4 color(uint face, uint mip) {
    return half4(half(face + 1), half(mip + 1), half(face % 6 + 1), 1);
}
kernel void original(texturecube_array<half, access::write> tex [[texture(0)]],
                     constant uint2 &p [[buffer(0)]], uint3 pos [[thread_position_in_grid]]) {
    tex.write(color(6*p.x + pos.z, p.y), pos.xy, pos.z, p.x, p.y);
}
kernel void arrayView(texture2d_array<half, access::write> tex [[texture(0)]],
                      constant uint2 &p [[buffer(0)]], uint3 pos [[thread_position_in_grid]]) {
    tex.write(color(6*p.x + pos.z, p.y), pos.xy, pos.z);
}
kernel void cubeView(texturecube<half, access::write> tex [[texture(0)]],
                     constant uint2 &p [[buffer(0)]], uint3 pos [[thread_position_in_grid]]) {
    tex.write(color(6*p.x + pos.z, p.y), pos.xy, pos.z);
}
kernel void flatWrite(texture2d_array<half, access::write> tex [[texture(0)]],
                      constant uint2 &p [[buffer(0)]], uint3 pos [[thread_position_in_grid]]) {
    uint slice = 6*p.x + pos.z;
    tex.write(color(slice, p.y), pos.xy, slice, p.y);
}
kernel void viewSample(texturecube<half> tex [[texture(0)]],
                       device half4 *out [[buffer(0)]], uint face [[thread_position_in_grid]]) {
    constexpr sampler s(filter::nearest, mip_filter::nearest);
    out[face] = tex.sample(s, cubeAxis(face), level(0.0f));
}
kernel void viewRead(texturecube<half, access::read> tex [[texture(0)]],
                     device half4 *out [[buffer(0)]], uint face [[thread_position_in_grid]]) {
    out[face] = tex.read(uint2(tex.get_width()/2), face);
}
kernel void lookup(texturecube_array<half> tex [[texture(0)]],
                   device half4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    constexpr sampler s(filter::nearest, mip_filter::nearest);
    uint face = i % 48;
    out[i] = tex.sample(s, cubeAxis(face % 6), face / 6, level(float(i / 48)));
}
)";

struct Pixel { _Float16 r, g, b, a; };
static void printPixel(Pixel p) {
    printf("(%g,%g,%g,%g)", double(p.r), double(p.g), double(p.b), double(p.a));
}

int main(int argc, char **argv) {
    @autoreleasepool {
        CubeLibrary input(argc,argv);
        bool full = argc == 3 && !strcmp(argv[2], "--full");
        if ((!full && argc != 2) || ![@[@"Intel", @"AMD", @"Apple"] containsObject:@(argv[1])]) {
            fprintf(stderr, "usage: %s Intel|AMD|Apple [--full] [--metallib-url PATH | --metallib-data PATH]\n", argv[0]);
            return 2;
        }
        id<MTLDevice> gpu = nil;
        for (id<MTLDevice> d in MTLCopyAllDevices()) {
            if ([d.name containsString:@(argv[1])]) {
                if (gpu) return 2;
                gpu = d;
            }
        }
        if (!gpu) {
            fprintf(stderr, "GPU %s unavailable\n", argv[1]);
            return 2;
        }
        printf("gpu=%s\n", gpu.name.UTF8String);
        NSError *err = nil;
        id<MTLLibrary> lib = input.load(gpu,source,&err);
        if (!lib) {
            fprintf(stderr, "%s\n", err.description.UTF8String ?: "empty or invalid library");
            return 2;
        }
        id<MTLCommandQueue> queue = [gpu newCommandQueue];
        id<MTLComputePipelineState> pipelines[7];
        const char *names[] = {"original", "arrayView", "cubeView", "lookup",
                               "flatWrite", "viewSample", "viewRead"};
        for (int i = 0; i < 7; ++i) {
            pipelines[i] = [gpu newComputePipelineStateWithFunction:[lib newFunctionWithName:@(names[i])]
                                                              error:&err];
            if (!pipelines[i]) {
                fprintf(stderr, "%s: %s\n", names[i], err.description.UTF8String);
                return 2;
            }
        }
        const unsigned levels = full ? 9 : 5, count = levels * 48;
        const unsigned width = 1u << (levels-1);
        const unsigned stride = full ? width * sizeof(Pixel) : 256;
        const unsigned viewCount = full ? count : 90;
        auto selected = [full](unsigned i) { return full || i == 0 || i == 1 || i == 7; };
        int failures = 0;
        const char *paths[] = {"original", "arrayView", "cubeView", "flatWrite", "flatCubeView"};
        for (int mode = 0; mode < 5; ++mode) @autoreleasepool {
            const bool flat = mode >= 3;
            const bool checkViews = mode == 1 || mode == 3;
            const int writer = mode == 3 ? 4 : mode == 4 ? 2 : mode;
            const char *path = paths[mode];
            auto desc = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                             size:width mipmapped:YES];
            desc.textureType = flat ? MTLTextureType2DArray : MTLTextureTypeCubeArray;
            desc.arrayLength = flat ? 48 : 8;
            desc.storageMode = MTLStorageModePrivate;
            desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
            id<MTLTexture> tex = [gpu newTextureWithDescriptor:desc];
            id<MTLBuffer> raw = [gpu newBufferWithLength:MAX(count * 256, stride * width) options:MTLResourceStorageModeShared];
            id<MTLBuffer> samples = [gpu newBufferWithLength:3 * count * sizeof(Pixel) options:MTLResourceStorageModeShared];
            if (!tex || !raw || !samples || !queue) return 2;
            memset(samples.contents,0xff,samples.length);
            id<MTLTexture> lookup = tex;
            if (flat) {
                lookup = [tex newTextureViewWithPixelFormat:tex.pixelFormat textureType:MTLTextureTypeCubeArray
                                                    levels:NSMakeRange(0,levels) slices:NSMakeRange(0,48)];
                if (!lookup) {
                    fprintf(stderr, "%s cube array lookup view failed\n", path);
                    return 2;
                }
            }
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
            [blit fillBuffer:raw range:NSMakeRange(0, raw.length) value:0];
            // Initialize every face so writes to the wrong cube are observable.
            for (unsigned i = 0; i < count; ++i) {
                unsigned size = width >> (i / 48);
                [blit copyFromBuffer:raw sourceOffset:0 sourceBytesPerRow:stride sourceBytesPerImage:stride*size
                          sourceSize:MTLSizeMake(size,size,1) toTexture:tex destinationSlice:i%48
                    destinationLevel:i/48 destinationOrigin:MTLOriginMake(0,0,0)];
            }
            [blit endEncoding];
            id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
            [enc setComputePipelineState:pipelines[writer]];
            for (unsigned cube = 0; cube < 8; ++cube) {
                if (!selected(cube)) continue;
                for (unsigned mip = 0; mip < levels; ++mip) {
                    id<MTLTexture> target = tex;
                    if (writer == 1 || writer == 2) {
                        target = [tex newTextureViewWithPixelFormat:tex.pixelFormat
                                                       textureType:writer == 1 ? MTLTextureType2DArray : MTLTextureTypeCube
                                                            levels:NSMakeRange(mip,1) slices:NSMakeRange(6*cube,6)];
                        if (!target) {
                            fprintf(stderr, "%s view failed cube=%u mip=%u\n", path, cube, mip);
                            return 2;
                        }
                    }
                    unsigned params[] = {cube, mip};
                    [enc setBytes:params length:sizeof(params) atIndex:0];
                    [enc setTexture:target atIndex:0];
                    unsigned size = width >> mip;
                    [enc dispatchThreads:MTLSizeMake(size,size,6) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
                }
            }
            [enc endEncoding];
            enc = [cmd computeCommandEncoder];
            [enc setComputePipelineState:pipelines[3]];
            [enc setTexture:lookup atIndex:0];
            [enc setBuffer:samples offset:0 atIndex:0];
            [enc dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(16,1,1)];
            [enc endEncoding];
            if (checkViews) {
                for (unsigned cube = 0; cube < 8; ++cube) {
                    if (!selected(cube)) continue;
                    for (unsigned mip = 0; mip < levels; ++mip) {
                        id<MTLTexture> view = [tex newTextureViewWithPixelFormat:tex.pixelFormat
                                                                     textureType:MTLTextureTypeCube
                                                                          levels:NSMakeRange(mip,1)
                                                                          slices:NSMakeRange(6*cube,6)];
                        if (!view) {
                            fprintf(stderr, "%s cube read view failed cube=%u mip=%u\n", path, cube, mip);
                            return 2;
                        }
                        for (int pass = 0; pass < 2; ++pass) {
                            enc = [cmd computeCommandEncoder];
                            [enc setComputePipelineState:pipelines[5+pass]];
                            [enc setTexture:view atIndex:0];
                            NSUInteger offset = ((pass+1)*count + mip*48 + cube*6) * sizeof(Pixel);
                            [enc setBuffer:samples offset:offset atIndex:0];
                            [enc dispatchThreads:MTLSizeMake(6,1,1) threadsPerThreadgroup:MTLSizeMake(6,1,1)];
                            [enc endEncoding];
                        }
                    }
                }
            }
            blit = [cmd blitCommandEncoder];
            for (unsigned i = 0; i < count; ++i) {
                unsigned center = (width >> (i/48)) / 2;
                [blit copyFromTexture:tex sourceSlice:i%48 sourceLevel:i/48
                         sourceOrigin:MTLOriginMake(center,center,0) sourceSize:MTLSizeMake(1,1,1)
                             toBuffer:raw destinationOffset:i*256 destinationBytesPerRow:256 destinationBytesPerImage:256];
            }
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status != MTLCommandBufferStatusCompleted) {
                fprintf(stderr, "%s: %s\n", path, cmd.error.description.UTF8String);
                return 2;
            }
            int bad[4] = {};
            for (unsigned i = 0; i < count; ++i) {
                unsigned slice = i % 48, cube = slice / 6, mip = i / 48;
                Pixel expected{};
                if (selected(cube))
                    expected = {(_Float16)(slice+1), (_Float16)(mip+1), (_Float16)(slice%6+1), 1};
                const Pixel *values = (Pixel *)samples.contents;
                Pixel got[] = {((Pixel *)raw.contents)[i*32], values[i], {}, {}};
                if (checkViews && expected.a) { got[2] = values[count+i]; got[3] = values[2*count+i]; }
                const char *reads[] = {"blit", "sample", "viewSample", "viewRead"};
                int checks = checkViews && expected.a ? 4 : 2;
                for (int read = 0; read < checks; ++read) {
                    if (!memcmp(&got[read], &expected, sizeof(Pixel))) continue;
                    if (bad[read]++ < 8) {
                        printf("FAIL %s %s cube=%u slice=%u mip=%u expected=", path,
                               reads[read], cube, slice, mip);
                        printPixel(expected);
                        printf(" actual=");
                        printPixel(got[read]);
                        puts("");
                    }
                }
            }
            printf("%s blit_bad=%d/%u sample_bad=%d/%u\n", path, bad[0], count, bad[1], count);
            if (checkViews)
                printf("%s viewSample_bad=%d/%u viewRead_bad=%d/%u\n", path, bad[2], viewCount, bad[3], viewCount);
            for (int n : bad) failures += n;
        }
        return failures ? 1 : 0;
    }
}
