#pragma once
#import <Metal/Metal.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
// Matching, distinct 2D shared BGRA8Unorm textures. Premultiplied display RGB.
// 0 original, 1 monochrome, 2 detail, 3 warm. CPU readable when successful.
bool xeProcess(id<MTLDevice> device, id<MTLLibrary> library,
               id<MTLTexture> input, id<MTLTexture> output,
               unsigned preset, NSError **error);
bool xeOpsCheck(id<MTLDevice> device, id<MTLLibrary> library);
#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
// Caller-owned synchronous image stream. Only private, overwritten intermediates
// survive a frame. The caller must finish all work before destroying the stream.
#include <mutex>
class XeImageStream {
    std::mutex lock;
    id<MTLTexture> field=nil,row=nil;
public:
    bool process(id<MTLDevice>, id<MTLLibrary>, id<MTLTexture>, id<MTLTexture>,
                 unsigned preset, NSError **);
};
#endif
