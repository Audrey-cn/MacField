#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>

static const char *reportOwner(id object, SEL selector) {
    Method method = class_getInstanceMethod(object_getClass(object), selector);
    Dl_info info{};
    if (!method || !dladdr(reinterpret_cast<const void *>(method_getImplementation(method)), &info) ||
        !info.dli_fname) {
        printf("%s image=unresolved\n", sel_getName(selector));
        return nullptr;
    }
    const char *leaf = strrchr(info.dli_fname, '/');
    printf("%s image=%s\n", sel_getName(selector), leaf ? leaf + 1 : info.dli_fname);
    return leaf ? leaf + 1 : info.dli_fname;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        bool cube = argc == 3 && !strcmp(argv[2], "--cube");
        if ((argc != 2 && !cube) || ![@[@"Intel", @"AMD"] containsObject:@(argv[1])]) {
            fprintf(stderr, "usage: %s Intel|AMD [--cube]\n", argv[0]);
            return 2;
        }
        id<MTLDevice> gpu = nil;
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if (![candidate.name containsString:@(argv[1])]) continue;
            if (gpu) return 2;
            gpu = candidate;
        }
        if (!gpu) return 2;
        printf("gpu=%s\n", gpu.name.UTF8String);
        NSError *error = nil;
        auto lib = [gpu newLibraryWithSource:@
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "kernel void arithmetic(device uint *values [[buffer(0)]], uint i [[thread_position_in_grid]]) {\n"
            "    values[i] = values[i] * 3u + 7u;\n"
            "}\n" options:nil error:&error];
        if (!lib) return 2;
        auto descriptor = [MTLComputePipelineDescriptor new];
        descriptor.computeFunction = [lib newFunctionWithName:@"arithmetic"];
        if (!descriptor.computeFunction) return 2;
        bool ok = reportOwner(gpu, @selector(newComputePipelineStateWithDescriptor:options:reflection:error:));
        constexpr int warmCount = 8;
        double cold = 0, warm = 0;
        int reflectionCount = 0;
        id<MTLComputePipelineState> state = nil;
        using Clock = std::chrono::steady_clock;
        for (int i = 0; i <= warmCount; ++i) {
            MTLComputePipelineReflection *reflection = nil;
            auto start = Clock::now();
            state = [gpu newComputePipelineStateWithDescriptor:descriptor options:MTLPipelineOptionNone
                                                    reflection:&reflection error:&error];
            double elapsed = std::chrono::duration<double, std::micro>(Clock::now() - start).count();
            if (!state) {
                fprintf(stderr, "pipeline failed iteration=%d code=%ld\n", i, long(error.code));
                return 2;
            }
            if (i) warm += elapsed;
            else cold = elapsed;
            if (reflection) {
                ++reflectionCount;
                printf("reflection iteration=%d bindings=%lu\n", i, (unsigned long)reflection.bindings.count);
            }
        }
        printf("cold_us=%.1f warm_avg_us=%.1f warm_count=%d reflection_nonnull=%d/%d\n",
               cold, warm / warmCount, warmCount, reflectionCount, warmCount + 1);
        const char *before[2] = {};
        auto arithmetic = [&](bool after) {
            printf("arithmetic phase=%s\n", after ? "after" : "before");
            constexpr unsigned count = 16;
            auto buffer = [gpu newBufferWithLength:count*sizeof(uint32_t) options:MTLResourceStorageModeShared];
            auto cmd = [[gpu newCommandQueue] commandBuffer];
            auto encoder = [cmd computeCommandEncoder];
            if (!buffer || !encoder) return 2;
            const char *images[] = {reportOwner(encoder, @selector(setComputePipelineState:)),
                                    reportOwner(encoder, @selector(setTexture:atIndex:))};
            for (int i = 0; i < 2; ++i) {
                if (!images[i]) return 2;
                if (after)
                    printf("encoder_%s_changed=%d\n", i ? "texture" : "pipeline", strcmp(before[i], images[i]) != 0);
                else
                    before[i] = images[i];
            }
            auto values = static_cast<uint32_t *>(buffer.contents);
            for (unsigned i = 0; i < count; ++i) values[i] = i;
            [encoder setComputePipelineState:state];
            [encoder setBuffer:buffer offset:0 atIndex:0];
            [encoder dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(count,1,1)];
            [encoder endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status != MTLCommandBufferStatusCompleted) return 2;
            unsigned bad = 0;
            for (unsigned i = 0; i < count; ++i) {
                if (values[i] == i*3 + 7) continue;
                printf("index=%u expected=%u actual=%u\n", i, i*3 + 7, values[i]);
                ++bad;
            }
            printf("arithmetic_bad=%u/%u\n", bad, count);
            return bad ? 1 : 0;
        };
        int initial = arithmetic(false);
        if (initial == 2) return 2;
        ok &= initial == 0 && reflectionCount == 0;
        if (!cube) return ok ? 0 : 1;

        auto done = dispatch_semaphore_create(0);
        __block id<MTLComputePipelineState> cubeState;
        __block MTLComputePipelineReflection *cubeReflection;
        __block NSError *failure;
        [gpu newLibraryWithSource:@
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "kernel void paint(texturecube<half, access::write> image [[texture(0)]],\n"
            "                  uint3 pos [[thread_position_in_grid]]) {\n"
            "    image.write(half4(1), pos.xy, pos.z);\n"
            "}\n" options:nil completionHandler:^(id<MTLLibrary> library, NSError *err) {
            auto d = [MTLComputePipelineDescriptor new];
            d.computeFunction = [library newFunctionWithName:@"paint"];
            if (!d.computeFunction) {
                failure = err;
                dispatch_semaphore_signal(done);
                return;
            }
            [gpu newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionNone
                                     completionHandler:^(id<MTLComputePipelineState> ps,
                                                         MTLComputePipelineReflection *info, NSError *cause) {
                cubeState = ps;
                cubeReflection = info;
                failure = cause;
                dispatch_semaphore_signal(done);
            }];
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC))) {
            fprintf(stderr, "cube async timeout after 30s\n");
            return 2;
        }
        printf("cube_async_success=%d error_code=%ld reflection_nonnull=%d bindings=%lu\n",
               cubeState != nil, long(failure.code), cubeReflection != nil,
               (unsigned long)cubeReflection.bindings.count);
        if (!cubeState) return 2;
        // Compiling the shader is insufficient. The encoder should still be
        // native until a real, nonzero private cube view is created.
        if (arithmetic(true)) return 2;
        auto td = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                       size:4 mipmapped:NO];
        td.textureType = MTLTextureTypeCubeArray;
        td.arrayLength = 2;
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        td.storageMode = MTLStorageModePrivate;
        auto parent = [gpu newTextureWithDescriptor:td];
        auto view = [parent newTextureViewWithPixelFormat:td.pixelFormat textureType:MTLTextureTypeCube
                                                  levels:NSMakeRange(0,1) slices:NSMakeRange(6,6)];
        if (!view || view.parentRelativeSlice != 6) return 2;
        puts("created_nonzero_view=1");
        int final = arithmetic(true);
        if (final == 2 || !cubeState) return 2;
        return ok && !cubeReflection && !final ? 0 : 1;
    }
}
