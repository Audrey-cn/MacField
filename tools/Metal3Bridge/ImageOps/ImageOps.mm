#import "ImageOps.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <mutex>
#include <vector>

namespace {
bool fail(NSError **out, NSInteger code, NSString *message, NSError *cause = nil) {
    if (out) {
        NSDictionary *details = cause ? @{NSLocalizedDescriptionKey:message, NSUnderlyingErrorKey:cause}
                                      : @{NSLocalizedDescriptionKey:message};
        *out = [NSError errorWithDomain:@"XeImageOps" code:code userInfo:details];
    }
    return false;
}

struct Pipelines {
    id<MTLDevice> device;
    id<MTLLibrary> library;
    id<MTLCommandQueue> queue;
    id<MTLComputePipelineState> stages[3];
};

// A bounded cache. Keep strong snapshots through GPU completion outside the lock.
bool prepare(id<MTLDevice> device, id<MTLLibrary> library, bool filters,
             Pipelines &result, NSError **error) {
    static std::mutex guard;
    static Pipelines cache{};
    std::lock_guard<std::mutex> lock(guard);
    if (cache.device != device || cache.library != library || (filters && !cache.stages[2])) {
        Pipelines next{};
        next.device = device;
        next.library = library;
        next.queue = [device newCommandQueue];
        if (!next.queue) return fail(error, 2, @"Could not create the image command queue.");
        if (filters) {
            NSString *names[] = {@"xeop_luma", @"xeop_horizontal", @"xeop_finish"};
            for (int i = 0; i < 3; ++i) {
                id<MTLFunction> fn = [library newFunctionWithName:names[i]];
                if (!fn) return fail(error, 3, [@"Missing Metal function " stringByAppendingString:names[i]]);
                NSError *cause = nil;
                next.stages[i] = [device newComputePipelineStateWithFunction:fn error:&cause];
                if (!next.stages[i]) return fail(error, 4, @"Could not build an image pipeline.", cause);
            }
        }
        cache = next;
    }
    result = cache;
    return true;
}

bool compatible(id<MTLTexture> texture, id<MTLDevice> device, MTLTextureUsage usage) {
    return texture && texture.device == device && texture.textureType == MTLTextureType2D &&
           texture.pixelFormat == MTLPixelFormatBGRA8Unorm && texture.storageMode == MTLStorageModeShared &&
           texture.sampleCount == 1 && !texture.framebufferOnly &&
           (texture.usage == MTLTextureUsageUnknown || (texture.usage & usage) != 0);
}

bool encode(id<MTLCommandBuffer> cb, const Pipelines &ps, id<MTLTexture> src,
            id<MTLTexture> dst, unsigned preset, NSError **error,
            id<MTLTexture> __strong &field, id<MTLTexture> __strong &row) {
    const NSUInteger w = src.width, h = src.height;
    if (!preset) {
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (!blit) return fail(error, 5, @"Could not encode the image copy.");
        [blit copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                   sourceSize:MTLSizeMake(w,h,1) toTexture:dst destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(0,0,0)];
        [blit endEncoding];
        return true;
    }
    if (!field || !row || field.device != ps.device || field.width != w || field.height != h) {
        field=nil;
        row=nil;
        auto spec=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG16Float
                                        width:w height:h mipmapped:NO];
        spec.storageMode=MTLStorageModePrivate;
        spec.usage=MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        field=[ps.device newTextureWithDescriptor:spec];
        row=[ps.device newTextureWithDescriptor:spec];
        if (!field || !row) {
            field=nil;
            row=nil;
            return fail(error, 6, @"Insufficient space for image intermediates.");
        }
    }
    for (int i = 0; i < 3; ++i) {
        id<MTLComputeCommandEncoder> encoder = [cb computeCommandEncoder];
        if (!encoder) return fail(error, 7, @"Could not encode an image pass.");
        id<MTLComputePipelineState> stage = ps.stages[i];
        [encoder setComputePipelineState:stage];
        if (i < 2) {
            [encoder setTexture:(i == 0 ? src : field) atIndex:0];
            [encoder setTexture:(i == 0 ? field : row) atIndex:1];
        } else {
            [encoder setTexture:src atIndex:0];
            [encoder setTexture:field atIndex:1];
            [encoder setTexture:row atIndex:2];
            [encoder setTexture:dst atIndex:3];
            [encoder setBytes:&preset length:sizeof(preset) atIndex:0];
        }
        const NSUInteger tx = std::min<NSUInteger>(16, stage.maxTotalThreadsPerThreadgroup);
        const NSUInteger ty = std::min<NSUInteger>(8, stage.maxTotalThreadsPerThreadgroup/tx);
        [encoder dispatchThreadgroups:MTLSizeMake((w+tx-1)/tx,(h+ty-1)/ty,1)
                threadsPerThreadgroup:MTLSizeMake(tx,ty,1)];
        [encoder endEncoding];
    }
    return true;
}
} // namespace

bool xeProcess(id<MTLDevice> device, id<MTLLibrary> library, id<MTLTexture> input,
               id<MTLTexture> output, unsigned preset, NSError **error) {
    XeImageStream single;
    return single.process(device,library,input,output,preset,error);
}

bool XeImageStream::process(id<MTLDevice> device, id<MTLLibrary> library, id<MTLTexture> input,
                           id<MTLTexture> output, unsigned preset, NSError **error) {
    std::lock_guard<std::mutex> guard(lock);
    if (error) *error = nil;
    if (!device || !library || library.device != device || preset > 3 || input == output ||
        !compatible(input,device,MTLTextureUsageShaderRead) ||
        !compatible(output,device,MTLTextureUsageShaderWrite) ||
        input.width != output.width || input.height != output.height)
        return fail(error, 1, @"Expected distinct matching shared BGRA8 textures and a valid preset.");
    Pipelines ps{};
    if (!prepare(device,library,preset != 0,ps,error)) return false;
    id<MTLCommandBuffer> cb = [ps.queue commandBuffer];
    if (!cb) return fail(error, 8, @"Could not allocate the image command buffer.");
    if (!encode(cb,ps,input,output,preset,error,field,row)) return false;
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted || cb.error) {
        field=nil;
        row=nil;
        return fail(error, 9, @"The GPU did not complete image processing.",cb.error);
    }
    return true;
}

namespace {
using Bytes = std::vector<uint8_t>;

// Independent CPU reference: a direct 5x5 convolution in double precision, BGRA byte order.
double luminance(const uint8_t *p) {
    return (722*p[0] + 7152*p[1] + 2126*p[2]) / 10000.0;
}
Bytes reference(const Bytes &src, int w, int h, unsigned preset) {
    Bytes dst = src;
    if (!preset) return dst;
    constexpr int weights[] = {1,4,6,4,1};
    for (int y=0; y<h; ++y) for (int x=0; x<w; ++x) {
        const int base = (y*w+x)*4;
        const int a = src[base+3];
        double total = 0, alpha = 0;
        for (int j=-2; j<=2; ++j) for (int i=-2; i<=2; ++i) {
            const int ix = std::clamp(x+i,0,w-1), iy = std::clamp(y+j,0,h-1);
            const uint8_t *p = &src[(iy*w+ix)*4];
            const int weight = weights[i+2]*weights[j+2];
            total += weight*luminance(p);
            alpha += weight*p[3];
        }
        const double lum = luminance(&src[base]);
        const double edge = lum - (alpha > 0 ? a*total/alpha : 0.0);
        const double tint[] = {-0.095*lum-0.012*a,0.01*lum,0.075*lum+0.015*a};
        for (int k=0; k<3; ++k) {
            double value = src[base+k]+0.88*edge;
            if (preset==1) value = lum+0.20*edge;
            if (preset==3) value = src[base+k]+tint[k]+0.15*edge;
            dst[base+k] = uint8_t(std::lround(std::clamp(value,0.0,double(a))));
        }
    }
    return dst;
}

struct Totals {
    unsigned cases=0, pixels=0, alphaErrors=0, errors=0, maxError=0;
};
bool checkSize(id<MTLDevice> device, id<MTLLibrary> lib, int w, int h, Totals &s) {
    MTLTextureDescriptor *spec =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:w height:h mipmapped:NO];
    spec.storageMode = MTLStorageModeShared;
    spec.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> src = [device newTextureWithDescriptor:spec];
    id<MTLTexture> dst = [device newTextureWithDescriptor:spec];
    if (!src || !dst) return false;
    NSError *error = nil;
    if (xeProcess(device,lib,src,src,2,&error) || !error ||
        xeProcess(device,lib,src,dst,4,&error) || !error) return false;
    const MTLRegion region = MTLRegionMake2D(0,0,w,h);
    Bytes input(size_t(w)*h*4), output(input.size());
    for (int y=0; y<h; ++y) for (int x=0; x<w; ++x) {
        const int i = (y*w+x)*4;
        const unsigned a = (x+3*y)%5 == 0 ? 255 : (31*x+17*y+67)%256;
        input[i+3] = a;
        input[i] = a*((x*7+y*11+23)%256)/255;
        input[i+1] = a*((x*47+y*13+191)%256)/255;
        input[i+2] = a*((x^y)&1);
    }
    [src replaceRegion:region mipmapLevel:0 withBytes:input.data() bytesPerRow:4*w];
    for (unsigned preset : {0u,1u,2u,3u}) {
        if (!xeProcess(device,lib,src,dst,preset,&error) || error) return false;
        [dst getBytes:output.data() bytesPerRow:4*w fromRegion:region mipmapLevel:0];
        const Bytes expected = reference(input,w,h,preset);
        ++s.cases;
        s.pixels += unsigned(w*h);
        for (size_t i=0; i<output.size(); ++i) {
            const unsigned diff = unsigned(std::abs(int(output[i])-int(expected[i])));
            if (i%4==3) s.alphaErrors += unsigned(diff != 0);
            else {
                s.maxError = std::max(s.maxError,diff);
                s.errors += unsigned(diff > (preset ? 1u : 0u) || output[i] > input[(i/4)*4+3]);
            }
        }
    }
    [src getBytes:output.data() bytesPerRow:4*w fromRegion:region mipmapLevel:0];
    return input == output;
}
} // namespace

bool xeOpsCheck(id<MTLDevice> device, id<MTLLibrary> library) {
    Totals totals;
    bool ok = device && library && library.device == device;
    const int cases[][2] = {{1,1},{1,17},{19,1},{3,5},{37,23},{129,67}};
    for (const auto &size : cases) {
        if (!ok) break;
        @autoreleasepool { ok = checkSize(device,library,size[0],size[1],totals); }
    }
    ok = ok && totals.cases == 24 && !totals.errors && !totals.alphaErrors;
    std::printf("{\"xe_ops_pass\":%s,\"cases\":%u,\"pixels\":%u,\"max_error\":%u,"
                "\"alpha_errors\":%u,\"color_errors\":%u}\n",ok?"true":"false",
                totals.cases,totals.pixels,totals.maxError,totals.alphaErrors,totals.errors);
    return ok;
}
