// SPDX-License-Identifier: GPL-2.0-or-later
#include "Device.hpp"
#include <set>

using Texture = id<MTLTexture>;
static constexpr size_t count = 16, workers = 8, rounds = 16;

static Texture makeTexture(id<MTLDevice> device, bool array) {
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:8 height:8 mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageShaderRead;
    if (array) {
        desc.textureType = MTLTextureType2DArray;
        desc.arrayLength = 2;
    }
    return [device newTextureWithDescriptor:desc];
}

// Independent scratch per call. Destroy it before rechecking the public getter.
static bool encode(Texture t, uint64_t &bits) {
    @autoreleasepool {
        auto slot = [MTLArgumentDescriptor argumentDescriptor];
        slot.dataType = MTLDataTypeTexture;
        slot.textureType = t.textureType;
        auto encoder = [t.device newArgumentEncoderWithArguments:@[slot]];
        if (!encoder || encoder.encodedLength < sizeof(bits)) return false;
        auto buffer = [t.device newBufferWithLength:encoder.encodedLength options:MTLResourceStorageModeShared];
        if (!buffer.contents) return false;
        [encoder setArgumentBuffer:buffer offset:0];
        [encoder setTexture:t atIndex:0];
        memcpy(&bits, buffer.contents, sizeof(bits));
        return true;
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        bool control = false, prime = false;
        for (int i = 1; i < argc; ++i) {
            if (!control && !strcmp(argv[i], "--control")) control = true;
            else if (!prime && !strcmp(argv[i], "--prime")) prime = true;
            else { fprintf(stderr, "usage: %s [--control] [--prime]\n", argv[0]); return 2; }
        }
        id<MTLDevice> device = selectDevice(control);
        if (!device) return 2;
        if (device.argumentBuffersSupport != MTLArgumentBuffersTier2) {
            fprintf(stderr, "argument buffers tier 2 required\n");
            return 2;
        }
        printf("tier=2 prime=%d\n", prime);
        // A persistent texture overlaps every cohort. Never compare IDs belonging
        // to different retired cohorts, which the driver is free to recycle.
        Texture anchor = makeTexture(device, false);
        uint64_t encoded = 0;
        if (!anchor || (prime && !encode(anchor, encoded))) return 3;
        const uint64_t anchorID = anchor.gpuResourceID._impl;
        size_t zero = !anchorID, changed = 0, alias = 0, mismatch = 0;
        if (!encode(anchor, encoded)) return 3;
        mismatch += encoded != anchorID;
        for (size_t round = 0; round < rounds; ++round) @autoreleasepool {
            auto live = [NSMutableArray<id<MTLTexture>> arrayWithCapacity:count];
            uint64_t primed[count]{};
            for (size_t i = 0; i < count; ++i) {
                Texture t = makeTexture(device, i % 4 == 3);
                if (!t || (prime && !encode(t, primed[i]))) return 3;
                [live addObject:t];
            }
            uint64_t samples[workers][count]{};
            auto rows = samples;
            // Even rounds race the same cold resource. Odd rounds start on
            // different cold resources of the same type. Each worker owns a row.
            dispatch_apply(workers, DISPATCH_APPLY_AUTO, ^(size_t worker) {
                @autoreleasepool {
                    for (size_t j = 0; j < count; ++j) {
                        size_t i = (j + (round % 2 ? worker / 3 * 4 + worker % 3 : 0)) % count;
                        rows[worker][i] = live[i].gpuResourceID._impl;
                    }
                }
            });
            std::set<uint64_t> ids{anchorID};
            for (size_t i = 0; i < count; ++i) {
                auto first = samples[0][i];
                for (auto &row : samples) {
                    zero += !row[i];
                    changed += row[i] != first;
                }
                alias += first && !ids.insert(first).second;
                if (!encode(live[i], encoded)) return 3;
                mismatch += encoded != first || (prime && primed[i] != first);
            }
            for (size_t i = count; i-- > 0;)
                changed += live[i].gpuResourceID._impl != samples[0][i];
            changed += anchor.gpuResourceID._impl != anchorID;
        }
        printf("rounds=%zu workers=%zu textures=%zu zero_reads=%zu changed=%zu live_alias=%zu encoder_mismatch=%zu\n",
               rounds, workers, rounds * count + 1, zero, changed, alias, mismatch);
        return zero || changed || alias || mismatch ? 1 : 0;
    }
}
