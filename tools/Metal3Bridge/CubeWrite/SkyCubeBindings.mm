#include "cube_client.h"
#include <cstdio>
#include <cstring>
#include <initializer_list>

static const char *shader = R"(
#include <metal_stdlib>
using namespace metal;
float3 cubeAxis(uint face) {
    const float sign = (face & 1u) ? -1.0f : 1.0f;
    return float3(face < 2u ? sign : 0.0f, face / 2u == 1u ? sign : 0.0f, face >= 4u ? sign : 0.0f);
}
kernel void paint(texturecube<half, access::write> image [[texture(3)]],
                  constant uint &tag [[buffer(0)]], uint3 pos [[thread_position_in_grid]]) {
    image.write(half4(half(tag), half(pos.z+1), 0, 1), pos.xy, pos.z);
}
kernel void fetch(texturecube<half> image [[texture(3)]],
                  device half4 *out [[buffer(1)]], uint face [[thread_position_in_grid]]) {
    constexpr sampler s(filter::nearest);
    out[face] = image.sample(s, cubeAxis(face), level(0.0f));
}
)";

enum Entry { DescriptorSync, DescriptorAsync, FunctionSync, FunctionAsync };
static const char *names[] = {"descriptor-sync", "descriptor-async", "function-sync", "function-async"};

static id<MTLComputePipelineState> pipeline(id<MTLDevice> gpu, id<MTLLibrary> lib,
                                           NSString *name, Entry entry) {
    auto function = [lib newFunctionWithName:name];
    auto desc = [MTLComputePipelineDescriptor new];
    desc.computeFunction = function;
    __block id<MTLComputePipelineState> state;
    __block MTLComputePipelineReflection *reflection;
    __block NSError *error;
    if (entry == DescriptorAsync || entry == FunctionAsync) {
        auto done = dispatch_semaphore_create(0);
        auto complete = ^(id<MTLComputePipelineState> ps, MTLComputePipelineReflection *info, NSError *err) {
            state = ps;
            reflection = info;
            error = err;
            dispatch_semaphore_signal(done);
        };
        if (entry == DescriptorAsync) {
            [gpu newComputePipelineStateWithDescriptor:desc options:MTLPipelineOptionBindingInfo
                                     completionHandler:complete];
        } else {
            [gpu newComputePipelineStateWithFunction:function
                                   completionHandler:^(id<MTLComputePipelineState> ps, NSError *err) {
                complete(ps, nil, err);
            }];
        }
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC))) {
            fprintf(stderr, "%s %s completion timeout after 15s\n", names[entry], name.UTF8String);
            return nil;
        }
    } else {
        MTLComputePipelineReflection *info;
        NSError *err;
        if (entry == DescriptorSync)
            state = [gpu newComputePipelineStateWithDescriptor:desc options:MTLPipelineOptionBindingInfo
                                                   reflection:&info error:&err];
        else
            state = [gpu newComputePipelineStateWithFunction:function options:MTLPipelineOptionBindingInfo
                                                 reflection:&info error:&err];
        reflection = info;
        error = err;
    }
    if (!state) {
        fprintf(stderr, "%s %s pipeline failed: %s\n", names[entry], name.UTF8String,
                error.description.UTF8String ?: "missing pipeline");
        return nil;
    }
    if (entry == FunctionAsync) return state;
    for (id<MTLBinding> binding in reflection.bindings)
        if (binding.type == MTLBindingTypeTexture && binding.index == 3) return state;
    fprintf(stderr, "%s %s reflection missing slot 3\n", names[entry], name.UTF8String);
    return nil;
}

struct Pixel { _Float16 tag, face, blue, alpha; };

int main(int argc, char **argv) {
    @autoreleasepool {
        CubeLibrary input(argc,argv);
        if (argc != 2 || ![@[@"Intel", @"AMD"] containsObject:@(argv[1])]) {
            fprintf(stderr, "usage: %s Intel|AMD [--metallib-url PATH | --metallib-data PATH]\n", argv[0]);
            return 2;
        }
        id<MTLDevice> gpu = nil;
        for (id<MTLDevice> d in MTLCopyAllDevices())
            if ([d.name containsString:@(argv[1])]) gpu = d;
        if (!gpu) return 2;
        printf("gpu=%s\n", gpu.name.UTF8String);
        NSError *error = nil;
        id<MTLLibrary> lib = input.load(gpu,shader,&error);
        if (!lib) {
            fprintf(stderr, "%s\n", error.description.UTF8String ?: "empty or invalid library");
            return 2;
        }
        auto queue = [gpu newCommandQueue];
        int failures = 0;
        for (Entry entry : {DescriptorSync, DescriptorAsync, FunctionSync, FunctionAsync}) {
            auto write = pipeline(gpu, lib, @"paint", entry);
            if (!write) return 2;
            auto sample = pipeline(gpu, lib, @"fetch", entry);
            auto desc = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                             size:4 mipmapped:YES];
            desc.mipmapLevelCount = 2;
            desc.storageMode = MTLStorageModePrivate;
            desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
            auto ordinary = [gpu newTextureWithDescriptor:desc];
            desc.textureType = MTLTextureTypeCubeArray;
            desc.arrayLength = 8;
            auto array = [gpu newTextureWithDescriptor:desc];
            id<MTLTexture> views[2];
            for (unsigned mip = 0; mip < 2; ++mip)
                views[mip] = [array newTextureViewWithPixelFormat:desc.pixelFormat textureType:MTLTextureTypeCube
                                                         levels:NSMakeRange(mip,1) slices:NSMakeRange(42,6)];
            auto raw = [gpu newBufferWithLength:96*256 options:MTLResourceStorageModeShared];
            auto output = [gpu newBufferWithLength:4*256 options:MTLResourceStorageModeShared];
            if (!sample || !queue || !views[0] || !views[1] || !ordinary || !raw || !output) return 2;
            auto cmd = [queue commandBuffer];
            auto blit = [cmd blitCommandEncoder];
            [blit fillBuffer:raw range:NSMakeRange(0,raw.length) value:0];
            for (unsigned i = 0; i < 96; ++i) {
                unsigned size = 4 >> (i/48);
                [blit copyFromBuffer:raw sourceOffset:0 sourceBytesPerRow:256 sourceBytesPerImage:256*size
                          sourceSize:MTLSizeMake(size,size,1) toTexture:array destinationSlice:i%48
                    destinationLevel:i/48 destinationOrigin:MTLOriginMake(0,0,0)];
            }
            [blit endEncoding];
            auto enc = [cmd computeCommandEncoder];
            auto paint = [&](unsigned tag, unsigned size) {
                [enc setBytes:&tag length:sizeof(tag) atIndex:0];
                [enc dispatchThreads:MTLSizeMake(size,size,6) threadsPerThreadgroup:MTLSizeMake(2,2,1)];
            };
            auto fetch = [&](unsigned slot) {
                [enc setComputePipelineState:sample];
                [enc setBuffer:output offset:slot*256 atIndex:1];
                [enc dispatchThreads:MTLSizeMake(6,1,1) threadsPerThreadgroup:MTLSizeMake(6,1,1)];
            };
            [enc setTexture:views[0] atIndex:3];
            [enc setComputePipelineState:write];
            paint(11,4);
            fetch(0);
            id<MTLTexture> batch[] = {nil, views[1]};
            [enc setComputePipelineState:write];
            [enc setTextures:batch withRange:NSMakeRange(2,2)];
            paint(22,2);
            fetch(1);
            [enc setTexture:nil atIndex:3];
            [enc setTexture:ordinary atIndex:3];
            [enc setComputePipelineState:write];
            paint(33,4);
            fetch(2);
            [enc setTexture:views[0] atIndex:3];
            fetch(3);
            [enc endEncoding];
            blit = [cmd blitCommandEncoder];
            for (unsigned i = 0; i < 96; ++i) {
                unsigned center = 2 >> (i/48);
                [blit copyFromTexture:array sourceSlice:i%48 sourceLevel:i/48
                         sourceOrigin:MTLOriginMake(center,center,0) sourceSize:MTLSizeMake(1,1,1)
                             toBuffer:raw destinationOffset:i*256 destinationBytesPerRow:256 destinationBytesPerImage:256];
            }
            [blit endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status != MTLCommandBufferStatusCompleted) {
                fprintf(stderr, "%s\n", cmd.error.description.UTF8String);
                return 2;
            }
            int bad = 0;
            auto check = [&](const char *path, unsigned index, Pixel value, unsigned tag) {
                if (value.tag == tag && value.face == (tag ? index%6+1 : 0) &&
                    value.blue == 0 && value.alpha == (tag ? 1 : 0)) return;
                if (bad++ < 6)
                    printf("FAIL %s %s index=%u expected_tag=%u actual=(%g,%g,%g,%g)\n",
                           names[entry], path, index, tag, double(value.tag),
                           double(value.face), double(value.blue), double(value.alpha));
            };
            const unsigned tags[] = {11,22,33,11};
            for (unsigned i = 0; i < 24; ++i)
                check("sample", i, ((Pixel *)output.contents)[32*(i/6)+i%6], tags[i/6]);
            for (unsigned i = 0; i < 96; ++i)
                check("blit", i, ((Pixel *)raw.contents)[32*i], i%48 >= 42 ? tags[i/48] : 0);
            printf("%s bad=%d/120\n", names[entry], bad);
            failures += bad;
        }
        printf("total bad=%d/480\n", failures);
        return failures ? 1 : 0;
    }
}
