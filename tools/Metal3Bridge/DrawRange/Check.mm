// SPDX-License-Identifier: GPL-2.0-or-later
#include "DrawRange.hpp"
#include "../CompilerBridge/xe_pci.hpp"
#include <cstdio>

namespace {
using namespace drawrange;
constexpr uint32_t slots = 8, guard = 8, sentinel = 0xa5a5a5a5;
struct Case {
    const char *name;
    uint32_t start, length;
    Draw draw;
    uint32_t status, count;
};

bool check(id<MTLCommandQueue> queue, id<MTLComputePipelineState> state,
           const Case &test, NSMutableArray *rows) {
    // Slot 1 supplies a valid prefix. Slot 2 is the probe. The excluded
    // neighbors must never contribute indices or trigger validation.
    Draw table[slots] = {{4,1,0,0}, {3,1,30,0}, test.draw, {4,1,0,0}};
    uint32_t range[] = {0, slots, 0, 0, test.start, test.length};
    auto device = queue.device;
    auto shared = MTLResourceStorageModeShared;
    auto input = [device newBufferWithBytes:table length:sizeof(table) options:shared];
    auto selection = [device newBufferWithBytes:range length:sizeof(range) options:shared];
    auto result = [device newBufferWithLength:(2 * guard + resultWords) * 4 options:shared];
    auto indices = [device newBufferWithLength:(2 * guard + slots * cap) * 4 options:shared];
    if (!input || !selection || !result.contents || !indices.contents) return false;
    memset(result.contents, 0xa5, result.length);
    memset(indices.contents, 0xa5, indices.length);
    auto cb = [queue commandBuffer];
    Slice src{input, 0}, span{selection, 16}, dst{result, guard * 4}, dataOut{indices, guard * 4};
    // These calls must reject before creating an encoder.
    if (encode(cb, state, 0, src, span, dst, dataOut) ||
        encode(cb, state, maxSlots + 1, src, span, dst, dataOut) ||
        encode(cb, state, slots, {input, 16}, span, dst, dataOut) ||
        encode(cb, state, slots, src, {selection, 20}, dst, dataOut) ||
        encode(cb, state, slots, src, span, {result, 68}, dataOut) ||
        encode(cb, state, slots, src, span, dst, {indices, 68}) ||
        encode(cb, state, slots, src, span, dst, {indices, NSUIntegerMax - 3}) ||
        encode(cb, state, slots, src, span, {indices, 0}, dataOut)) return false;
    if (!encode(cb, state, slots, src, span, dst, dataOut)) return false;
    auto done = dispatch_semaphore_create(0);
    [cb addCompletedHandler:^(id<MTLCommandBuffer>) { dispatch_semaphore_signal(done); }];
    [cb commit];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) return false;
    if (cb.status != MTLCommandBufferStatusCompleted) return false;

    auto words = static_cast<const uint32_t *>(result.contents) + guard;
    auto data = static_cast<const uint32_t *>(indices.contents) + guard;
    uint32_t bad = 0;
    for (uint32_t i = 0; i < guard; ++i) {
        bad += words[int(i) - int(guard)] != sentinel;
        bad += words[resultWords + i] != sentinel;
        bad += data[int(i) - int(guard)] != sentinel;
        bad += data[slots * cap + i] != sentinel;
    }
    // A rejected second draw may leave the prefix in scratch storage.
    // Its published count must still be zero.
    uint32_t written = test.status > 2 ? 3 : test.count;
    for (uint32_t i = 0; i < slots * cap; ++i) {
        uint32_t expected = sentinel;
        if (i < written) expected = i < 3 ? 30 + i : test.draw.first + i - 3;
        bad += data[i] != expected;
    }
    bool pass = !bad && words[0] == test.count && words[1] == 1 &&
        !words[2] && !words[3] && !words[4] && words[5] == test.status;
    if (test.status == 3) {
        uint32_t expected[] = {2, cap, test.draw.count, test.draw.instances, test.draw.first,
                               test.draw.base, test.draw.count % 3, UINT32_MAX - (test.draw.count - 1)};
        pass &= !memcmp(words + 6, expected, sizeof(expected));
    } else {
        for (uint32_t i = 6; i < resultWords; ++i) pass &= words[i] == sentinel;
    }
    // Only a rejected draw publishes a failing slot.
    int failedSlot = words[5] == 3 ? int(words[6]) : -1;
    [rows addObject:@{@"name":@(test.name), @"start":@(test.start), @"length":@(test.length),
        @"slot":@(failedSlot), @"status":@(words[5]), @"count":@(words[0]), @"bad_words":@(bad), @"pass":@(pass)}];
    return pass;
}
}

int main(int argc, char **argv) {
    @autoreleasepool {
        bool control = argc == 2 && !strcmp(argv[1], "--control");
        if (argc != 1 && !control) {
            fprintf(stderr, "usage: %s [--control]\n", argv[0]);
            return 2;
        }
        id<MTLDevice> device = nil;
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if (control ? [candidate supportsFamily:MTLGPUFamilyApple1] :
                          xepci::lookup(candidate.registryID).matches()) {
                if (device) return 2;
                device = candidate;
            }
        }
        if (!device) return 2;
        auto report = [NSMutableDictionary dictionary];
        report[@"scope"] = control ? @"apple-control" : @"a780-rev4";
        auto queue = [device newCommandQueue];
        auto state = pipeline(device);
        if (!queue || !state) return 1;
        const Case cases[] = {
            {"triangles",1,2,{6,1,12,0},1,9},
            {"max_multiple",1,2,{255,1,42,0},1,258},
            {"last_index",1,2,{6,1,UINT32_MAX-5,0},1,9},
            {"zero_instances",1,2,{6,0,12,0},1,3},
            {"zero_vertices",1,2,{0,1,12,0},1,3},
            {"empty",slots,0,{},1,0},
            {"bad_start",slots+1,0,{},2,0},
            {"bad_length",1,UINT32_MAX,{},2,0},
            {"over_cap",1,2,{258,1,12,0},3,0},
            {"remainder",1,2,{4,1,12,0},3,0},
            {"instances",1,2,{6,2,12,0},3,0},
            {"base_instance",1,2,{6,1,12,1},3,0},
            {"overflow",1,2,{6,1,UINT32_MAX-3,0},3,0},
            {"combined",1,2,{259,2,UINT32_MAX,1},3,0},
        };
        auto rows = [NSMutableArray array];
        static_assert(sizeof(cases) / sizeof(Case) == 14);
        bool pass = true;
        for (const auto &test : cases) {
            if (!check(queue, state, test, rows)) {
                pass = false;
                break;
            }
        }
        report[@"cases"] = rows;
        report[@"pass"] = @(pass);
        auto json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        if (!json) return 1;
        fwrite(json.bytes, 1, json.length, stdout);
        putchar('\n');
        return pass ? 0 : 1;
    }
}
