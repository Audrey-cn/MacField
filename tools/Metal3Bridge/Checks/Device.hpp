// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "../CompilerBridge/xe_pci.hpp"
#include <cstdio>

static id<MTLDevice> selectDevice(bool control) {
    id<MTLDevice> chosen = nil;
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (control ? [device supportsFamily:MTLGPUFamilyApple1] :
                      xepci::lookup(device.registryID).matches()) {
            if (chosen) return nil;
            chosen = device;
        }
    }
    if (chosen) printf("scope=%s\n", control ? "apple-control" : "a780-rev4");
    else fprintf(stderr, "requested device unavailable\n");
    return chosen;
}

static inline id<MTLDevice> parseDevice(int argc, char **argv) {
    if (argc == 1) return selectDevice(false);
    if (argc == 2 && !strcmp(argv[1], "--control")) return selectDevice(true);
    fprintf(stderr, "usage: %s [--control]\n", argv[0]);
    return nil;
}

static inline bool complete(id<MTLCommandBuffer> cmd) {
    auto done = dispatch_semaphore_create(0);
    [cmd addCompletedHandler:^(id<MTLCommandBuffer>) { dispatch_semaphore_signal(done); }];
    [cmd commit];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
        fprintf(stderr, "GPU timeout\n");
        return false;
    }
    return cmd.status == MTLCommandBufferStatusCompleted && !cmd.error;
}
