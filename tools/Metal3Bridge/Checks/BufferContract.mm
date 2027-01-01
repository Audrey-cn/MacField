// SPDX-License-Identifier: GPL-2.0-or-later
#include "Device.hpp"
#include <atomic>
#include <cstdio>
#include <memory>
#include <sys/mman.h>
#include <unistd.h>

struct Lifetime {
    std::atomic<unsigned> calls{0};
    std::atomic<bool> badArguments{false};
    dispatch_semaphore_t returned = dispatch_semaphore_create(0);
};

static uint32_t pattern(unsigned epoch, unsigned round, unsigned index) {
    return (epoch << 28) ^ (round << 24) ^ (index * 2654435761u);
}

// Keep the allocation in a one-slot pool. Only its deallocator may return it
// for reuse by the next wrapper, even though its virtual address never changes.
static int exercise(id<MTLDevice> device, id<MTLCommandQueue> queue,
                    id<MTLComputePipelineState> pipeline, unsigned epoch,
                    uint32_t *words, NSUInteger bytes, std::shared_ptr<Lifetime> life) {
    const NSUInteger count = bytes / sizeof(uint32_t);
    @autoreleasepool {
        id<MTLBuffer> source = [device newBufferWithBytesNoCopy:words length:bytes
            options:MTLResourceStorageModeShared deallocator:^(void *ptr, NSUInteger size) {
                if (ptr != words || size != bytes) life->badArguments = true;
                ++life->calls;
                dispatch_semaphore_signal(life->returned);
            }];
        if (!source || source.contents != words || source.length != bytes ||
            source.storageMode != MTLStorageModeShared) return 5;
        id<MTLBuffer> result = [device newBufferWithLength:bytes * 2 options:MTLResourceStorageModeShared];
        if (!result || !result.contents) return 6;
        for (unsigned round = 1; round <= 3; ++round) @autoreleasepool {
            if (life->calls) return 7;
            auto rewrite = [&] {
                for (unsigned i = 0; i < count; ++i) words[i] = pattern(epoch, round, i);
            };
            if (round != 2) rewrite();
            memset(result.contents, 0, bytes * 2);
            id<MTLCommandBuffer> cmd = [queue commandBuffer];
            for (unsigned pass = 0; pass < 2; ++pass) {
                id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
                if (!enc) return 8;
                [enc setComputePipelineState:pipeline];
                [enc setBuffer:source offset:0 atIndex:0];
                [enc setBuffer:result offset:bytes * pass atIndex:1];
                uint32_t salt = pass + 1;
                [enc setBytes:&salt length:sizeof(salt) atIndex:2];
                [enc dispatchThreadgroups:MTLSizeMake(count / 32, 1, 1)
                    threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
                [enc endEncoding];
            }
            // Shared memory can change after binding. No didModifyRange.
            if (round == 2) rewrite();
            if (round == 3) source = nil; // Normal command buffers retain encoded resources.
            if (life->calls) return 9;
            if (!complete(cmd)) return 10;
            auto output = static_cast<const uint32_t *>(result.contents);
            for (unsigned pass = 0; pass < 2; ++pass)
                for (unsigned i = 0; i < count; ++i) {
                    auto expected = pattern(epoch, round, i) ^ (pass + 1);
                    auto got = output[pass * count + i];
                    if (got != expected) {
                        fprintf(stderr, "epoch=%u round=%u pass=%u index=%u expected=%08x got=%08x\n",
                                epoch, round, pass, i, expected, got);
                        return 12;
                    }
                }
        }
    }
    if (dispatch_semaphore_wait(life->returned, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)))
        return 13;
    return life->calls == 1 && !life->badArguments ? 0 : 14;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        id<MTLDevice> device = parseDevice(argc, argv);
        if (!device) return 2;
        const NSUInteger bytes = getpagesize() * 4;
        NSString *msl = @"#include <metal_stdlib>\nusing namespace metal;\n"
            "kernel void readWords(device const uint *src [[buffer(0)]], device uint *dst [[buffer(1)]],"
            "constant uint &salt [[buffer(2)]], uint i [[thread_position_in_grid]]) { dst[i]=src[i]^salt; }";
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:msl options:nil error:&error];
        id<MTLFunction> fn = [lib newFunctionWithName:@"readWords"];
        id<MTLComputePipelineState> pipeline = fn ? [device newComputePipelineStateWithFunction:fn error:&error] : nil;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!pipeline || !queue) {
            fprintf(stderr, "setup failed: %s\n", error ? "compiler" : "queue/function");
            return 4;
        }
        auto words = static_cast<uint32_t *>(mmap(nullptr, bytes, PROT_READ | PROT_WRITE,
                                                  MAP_ANON | MAP_PRIVATE, -1, 0));
        if (words == MAP_FAILED) return 15;
        std::shared_ptr<Lifetime> lives[2];
        for (unsigned i = 0; i < 2; ++i) {
            lives[i] = std::make_shared<Lifetime>();
            int rc = exercise(device, queue, pipeline, i + 1, words, bytes, lives[i]);
            printf("epoch=%u rc=%d deallocator=%u bad_arguments=%d\n",
                   i + 1, rc, lives[i]->calls.load(), lives[i]->badArguments.load());
            if (rc) return rc; // Never unmap uncertain/in-flight storage. Process exits.
        }
        if (lives[0]->calls != 1 || lives[1]->calls != 1) return 14;
        if (munmap(words, bytes)) return 16;
        puts("PASS rewrites=6 encoder_reads=12 wrappers=2 address_reuses=1 deallocators=2");
        return 0;
    }
}
