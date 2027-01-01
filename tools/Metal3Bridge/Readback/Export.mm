// SPDX-License-Identifier: MIT
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#include "../CompilerBridge/xe_pci.hpp"
#include "../ImageOps/OutputBuffer.hpp"
#include <chrono>
#include <cstdio>
#include <cstring>

namespace {
using Clock = std::chrono::steady_clock;
double elapsed(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

CIImage *load(NSURL *url) {
    auto source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
    if (!source) return nil;
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr));
    const size_t w = [info[(id)kCGImagePropertyPixelWidth] unsignedLongValue];
    const size_t h = [info[(id)kCGImagePropertyPixelHeight] unsignedLongValue];
    const bool valid = w && h && w <= 8192 && h <= 8192 && w*h <= 16777216;
    auto image = valid && CGImageSourceGetCount(source) == 1
        ? CGImageSourceCreateImageAtIndex(source, 0, nullptr) : nullptr;
    bool complete = image && CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete;
    CFRelease(source);
    if (!complete) {
        if (image) CGImageRelease(image);
        return nil;
    }
    CIImage *input = [CIImage imageWithCGImage:image];
    CGImageRelease(image);
    NSNumber *orientation = info[(id)kCGImagePropertyOrientation];
    if (orientation.intValue >= 1 && orientation.intValue <= 8)
        input = [input imageByApplyingOrientation:orientation.intValue];
    return input;
}

bool finish(id<MTLCommandBuffer> command) {
    [command commit];
    [command waitUntilCompleted];
    return command.status == MTLCommandBufferStatusCompleted && !command.error;
}

id<MTLBuffer> render(CIContext *context, id<MTLCommandQueue> queue, CIImage *image,
                     CGColorSpaceRef space, bool combined, id<MTLBuffer> reuse=nil) {
    const size_t w = image.extent.size.width, h = image.extent.size.height;
    auto spec = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:w height:h mipmapped:NO];
    spec.storageMode = MTLStorageModePrivate;
    spec.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite;
    auto texture = [queue.device newTextureWithDescriptor:spec];
    auto output = reuse ?: [queue.device newBufferWithLength:w*h*4 options:MTLResourceStorageModeShared];
    auto command = [queue commandBuffer];
    if (!texture || !output.contents || !command) return nil;
    auto destination = [[CIRenderDestination alloc] initWithMTLTexture:texture commandBuffer:command];
    destination.colorSpace = space;
    destination.flipped = YES;
    destination.alphaMode = CIRenderDestinationAlphaPremultiplied;
    NSError *error = nil;
    auto task = [context startTaskToRender:image toDestination:destination error:&error];
    if (!task || error) return nil;
    if (!combined) {
        if (!finish(command)) return nil;
        command = [queue commandBuffer];
    }
    auto blit = [command blitCommandEncoder];
    if (!blit) return nil;
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
               sourceSize:MTLSizeMake(w,h,1) toBuffer:output destinationOffset:0
   destinationBytesPerRow:w*4 destinationBytesPerImage:0];
    [blit endEncoding];
    if (!finish(command) || ![task waitUntilCompletedAndReturnError:&error] || error) return nil;
    return output;
}

bool save(id<MTLBuffer> pixels, CGSize size, CGColorSpaceRef space, NSURL *url) {
    auto owner = (__bridge_retained void *)pixels;
    auto provider = CGDataProviderCreateWithData(owner, pixels.contents, size.width*size.height*4,
        [](void *p, const void *, size_t) { CFRelease(p); });
    if (!provider) {
        CFRelease(owner);
        return false;
    }
    auto image = CGImageCreate(size.width, size.height, 8, 32, size.width*4, space,
        kCGBitmapByteOrder32Little | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst),
        provider, nullptr, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if (!image) return false;
    auto data = [NSMutableData data];
    auto dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                CFSTR("public.png"), 1, nullptr);
    if (dest) CGImageDestinationAddImage(dest, image, nullptr);
    bool ok = dest && CGImageDestinationFinalize(dest);
    if (dest) CFRelease(dest);
    CGImageRelease(image);
    return ok && [data writeToURL:url options:NSDataWritingWithoutOverwriting error:nil];
}

// Only PNG encoding can overlap. Each slot owns one output allocation
// and is drained before reuse, including on early exit.
struct Slot {
    dispatch_group_t pending=dispatch_group_create();
    id<MTLBuffer> pixels=nil;
    bool ok=true;
    bool drain() {
        dispatch_group_wait(pending,DISPATCH_TIME_FOREVER);
        return ok;
    }
    ~Slot() { drain(); }
};

int run(int argc, const char **argv) {
    if (argc < 5 || (strcmp(argv[1],"auto") && strcmp(argv[1],"legacy") && strcmp(argv[1],"verify"))
        || (strcmp(argv[2],"color") && strcmp(argv[2],"mono"))) {
        fprintf(stderr, "usage: mf-export auto|legacy|verify color|mono OUTPUT_DIR INPUT...\n");
        return 2;
    }
    const bool verify = !strcmp(argv[1],"verify");
    auto device = MTLCreateSystemDefaultDevice();
    bool supported = false;
#ifdef __x86_64__
    for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
        if (!xepci::lookup(candidate.registryID).matches()) continue;
        if (supported) return 1;
        device = candidate;
        supported = true;
    }
#endif
    if (!device) {
        fprintf(stderr, "no Metal device available\n");
        return 1;
    }
    if (verify && !supported) {
        fprintf(stderr, "verify requires a matching UHD 770 rev 04\n");
        return 1;
    }
    auto queue = [device newCommandQueue];
    if (!queue) return 1;
    auto context = [CIContext contextWithMTLCommandQueue:queue options:@{kCIContextCacheIntermediates:@NO}];
    id space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB));
    if (!space || !context) return 1;
    NSMutableSet *names=[NSMutableSet set];
    for (int i=4;i<argc;++i) {
        NSString *name=[@(argv[i]) lastPathComponent].lowercaseString;
        if (!name.length || [names containsObject:name]) {
            fprintf(stderr, "use distinct input filenames\n");
            return 1;
        }
        [names addObject:name];
    }
    auto directory = [NSURL fileURLWithPath:@(argv[3]) isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES
                                                  attributes:nil error:nil]) return 1;
    fprintf(stderr, "device=%s\n", device.name.UTF8String);
    auto batch=Clock::now();
    Slot slots[2];
    const bool overlap=supported && strcmp(argv[1],"legacy") && argc>5;
    for (int i = 4; i < argc; ++i) @autoreleasepool {
        Slot *slot=&slots[(i-4)%2];
        if (!slot->drain()) return 1;
        auto start = Clock::now();
        auto url = [NSURL fileURLWithPath:@(argv[i])];
        auto input = load(url);
        auto size = input.extent.size;
        if (!input || size.width < 1 || size.height < 1 || size.width > 8192 ||
            size.height > 8192 || size.width*size.height > 16777216) {
            fprintf(stderr, "invalid or oversized image: %s\n", argv[i]);
            return 1;
        }
        auto image = [input imageByApplyingFilter:@"CIColorControls" withInputParameters:@{
            kCIInputSaturationKey: !strcmp(argv[2],"mono") ? @0 : @1.12,
            kCIInputContrastKey: @1.05
        }];
        bool combined = supported && strcmp(argv[1],"legacy");
        auto color = (__bridge CGColorSpaceRef)space;
        auto begin = Clock::now();
        auto &scratch=slot->pixels;
        size_t bytes=size_t(size.width)*size_t(size.height)*4;
        if (combined && (!scratch || scratch.length!=round_page(bytes))) {
            scratch=nil;
            scratch=xe_image::outputBuffer(device,bytes);
            if (!scratch) combined=false;
        }
        if (verify && !combined) return 1;
        auto pixels = render(context, queue, image, color, combined, scratch);
        double gpu = elapsed(begin);
        if (!pixels) {
            fprintf(stderr, "render failed: %s\n", argv[i]);
            return 1;
        }
        if (verify) {
            auto reference = render(context, queue, image, color, false);
            if (!reference || memcmp(reference.contents, pixels.contents, bytes)) {
                fprintf(stderr, "pixel mismatch or reference failure: %s\n", argv[i]);
                return 1;
            }
        }
        auto name = [url.lastPathComponent stringByAppendingFormat:@".%s.png", argv[2]];
        auto target = [directory URLByAppendingPathComponent:name];
        void (^encode)(void)=^{
            @autoreleasepool {
                @try {
                    slot->ok=save(pixels,size,(__bridge CGColorSpaceRef)space,target);
                } @catch (NSException *exception) {
                    slot->ok=false;
                }
                if (!slot->ok) {
                    fprintf(stderr, "cannot write new PNG: %s\n", target.path.UTF8String);
                    return;
                }
                printf("frame=%d width=%.0f height=%.0f route=%s gpu_ms=%.3f total_ms=%.3f verified=%d\n",
                       i-3, size.width, size.height, combined ? "combined" : "legacy", gpu, elapsed(start), verify);
            }
        };
        if (overlap) {
            dispatch_group_async(slot->pending,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),encode);
        } else {
            encode();
            if (!slot->ok) return 1;
        }
    }
    for (auto &slot:slots) if (!slot.drain()) return 1;
    printf("count=%d batch_ms=%.3f\n",argc-4,elapsed(batch));
    return 0;
}
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        @try {
            return run(argc, argv);
        } @catch (NSException *error) {
            fprintf(stderr, "%s\n", error.reason.UTF8String);
            return 1;
        }
    }
}
