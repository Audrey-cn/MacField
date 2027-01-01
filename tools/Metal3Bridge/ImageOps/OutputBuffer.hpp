// SPDX-License-Identifier: MIT
#pragma once
#import <Metal/Metal.h>
#include <memory>
#include <sys/mman.h>

namespace xe_image {
// A NoCopy buffer gives the last reader control over when its pages go away.
// Keep the mapping alive even if Metal releases its callback during a failed allocation.
inline id<MTLBuffer> outputBuffer(id<MTLDevice> device, size_t size) {
    if (!size || size>64*1024*1024) return nil;
    const size_t length=round_page(size);
    void *base=mmap(nullptr,length,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
    if (base==MAP_FAILED) return nil;
    auto pages=std::shared_ptr<void>(base,[length](void *p){ munmap(p,length); });
    return [device newBufferWithBytesNoCopy:base length:length options:MTLResourceStorageModeShared
                                 deallocator:^(void *, NSUInteger) { (void)pages; }];
}

} // namespace xe_image
