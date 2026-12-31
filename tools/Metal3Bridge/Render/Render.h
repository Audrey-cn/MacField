#pragma once
#import <Metal/Metal.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
// All textures are shared 2D BGRA8Unorm. The target is distinct and writable
// as a render attachment. Inputs need shader read access. Split is in [0,1].
// The first floor(split * width) columns come from before. No line is drawn.
bool xeRender(id<MTLDevice> device, id<MTLLibrary> library, id<MTLTexture> before,
              id<MTLTexture> after, id<MTLTexture> target, float split, NSError **error);
bool xeScene(id<MTLDevice> device, id<MTLLibrary> library, id<MTLTexture> target, NSError **error);
bool xeRenderCheck(id<MTLDevice> device, id<MTLLibrary> library);
#ifdef __cplusplus
}
#endif
