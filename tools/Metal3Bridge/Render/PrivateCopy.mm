// Isolated render-copy comparison. Build and run recipe in README.md.
#include "PrivateCopy.hpp"
#import <CommonCrypto/CommonDigest.h>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include <cmath>

namespace {
constexpr NSUInteger width = 4096, height = 4096, passes = 16;
constexpr NSUInteger rowBytes = width * 4, bytes = rowBytes * height;
constexpr auto format = MTLPixelFormatBGRA8Unorm;
using Pixels = std::vector<unsigned char>;

const char *shader = R"(
#include <metal_stdlib>
using namespace metal;
vertex float4 triangle(uint i [[vertex_id]]) {
    return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);
}
fragment float4 smoothFill(float4 p [[position]]) {
    return float4(p.x / float(XE_WIDTH), p.y / float(XE_HEIGHT), 0.5f, 1.0f);
}
fragment float4 noiseFill(float4 p [[position]]) {
    // Bijective integer mixer on the linear pixel index. Use all four channels.
    uint x = uint(p.y) * uint(XE_WIDTH) + uint(p.x);
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return float4(uint4(x, x >> 8, x >> 16, x >> 24) & 255u) / 255.0f;
}
fragment float4 transfer(float4 p [[position]], texture2d<float, access::read> src [[texture(0)]]) {
    return src.read(uint2(p.xy));
}
)";

#ifdef XE_VERIFY_GENERATIONS
const char *markedShader = R"(
fragment float4 markedTransfer(float4 p [[position]], texture2d<float, access::read> src [[texture(0)]]) {
    uint2 xy = uint2(p.xy);
    float4 v = src.read(xy);
    if (((xy.x | xy.y) & 63u) == 0u)
        v.b = float((uint(round(v.b * 255.0f)) + 1u) & 255u) / 255.0f;
    return v;
}
)";
#endif

[[noreturn]] void fail(const char *what, NSError *error = nil) {
    fprintf(stderr, "%s %s\n", what, error ? error.localizedDescription.UTF8String : "");
    std::exit(EXIT_FAILURE);
}

id<MTLRenderPipelineState> pipeline(id<MTLDevice> device, id<MTLLibrary> library, NSString *name) {
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [library newFunctionWithName:@"triangle"];
    desc.fragmentFunction = [library newFunctionWithName:name];
    desc.colorAttachments[0].pixelFormat = format;
    NSError *error = nil;
    auto state = [device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!state) fail("Pipeline creation failed", error);
    return state;
}

void render(id<MTLCommandBuffer> cmd, id<MTLRenderPipelineState> state,
            id<MTLTexture> dst, id<MTLTexture> src) {
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto color = pass.colorAttachments[0];
    color.texture = dst;
    color.loadAction = MTLLoadActionDontCare;
    color.storeAction = MTLStoreActionStore;
    auto encoder = [cmd renderCommandEncoderWithDescriptor:pass];
    if (!encoder) fail("Render encoder creation failed");
    [encoder setRenderPipelineState:state];
    if (src) [encoder setFragmentTexture:src atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
}

void complete(id<MTLCommandBuffer> cmd) {
    if (!cmd) fail("No command buffer");
    [cmd commit];
    [cmd waitUntilCompleted];
    if (cmd.status != MTLCommandBufferStatusCompleted || cmd.error) fail("GPU command failed", cmd.error);
}

Pixels readback(id<MTLCommandQueue> queue, id<MTLTexture> texture) {
    auto buffer = [queue.device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    auto cmd = [queue commandBuffer];
    auto blit = [cmd blitCommandEncoder];
    if (!buffer || !blit) fail("Readback allocation failed");
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
               sourceSize:MTLSizeMake(width,height,1) toBuffer:buffer destinationOffset:0
    destinationBytesPerRow:rowBytes destinationBytesPerImage:bytes];
    [blit endEncoding];
    complete(cmd);
    Pixels result(bytes);
    std::memcpy(result.data(), buffer.contents, bytes);
    return result;
}

// Produce a reference independently of the route and order under test.
// The caller already needs these pixels for correctness checks.
Pixels source(id<MTLCommandQueue> queue, id<MTLRenderPipelineState> fill) {
    auto desc = xe_copy::descriptor(queue.device, width, height);
    auto tex = [queue.device newTextureWithDescriptor:desc];
    if (!tex) fail("Missing source");
    auto cmd = [queue commandBuffer];
    render(cmd, fill, tex, nil);
    complete(cmd);
    return readback(queue, tex);
}

void measure(id<MTLCommandQueue> queue, id<MTLRenderPipelineState> fill,
             id<MTLRenderPipelineState> copy, id<MTLRenderPipelineState> transfer,
             const Pixels &reference,
             bool adaptive, const char *label) {
    auto d = xe_copy::descriptor(queue.device, width, height, adaptive ? reference.data() : nullptr,
                                 reference.size(), rowBytes);
    bool view = d.usage & MTLTextureUsagePixelFormatView;
    auto a = [queue.device newTextureWithDescriptor:d];
    auto b = [queue.device newTextureWithDescriptor:d];
    if (!a || !b || a == b || a.usage != d.usage || b.usage != d.usage) fail("Bad private targets");

    auto setup = [queue commandBuffer];
    render(setup, fill, a, nil);
    render(setup, copy, b, a);
    complete(setup);
    if (readback(queue, a) != reference || readback(queue, b) != reference) fail("Warmup mismatch");

    auto cmd = [queue commandBuffer];
    for (NSUInteger i = 0; i < passes; ++i) {
        render(cmd, transfer, b, a);
        auto previous = a;
        a = b;
        b = previous;
    }
    complete(cmd);
#ifdef XE_VERIFY_GENERATIONS
    // Separate correctness run. The marker adds work and is never timed.
    Pixels expected = reference;
    for (unsigned generation : {15u, 16u}) {
        for (size_t y = 0; y < height; y += 64) {
            for (size_t x = 0; x < width; x += 64) {
                size_t blue = 4 * (y * width + x);
                expected[blue] = static_cast<unsigned char>(reference[blue] + generation);
            }
        }
        if (readback(queue, generation == 15 ? b : a) != expected) fail("Generation mismatch");
    }
    printf("verified route=%s pattern=%s view=%d generations=15,16 markers=4096\n",
           adaptive ? "adaptive" : "default", label, view);
#else
    double seconds = cmd.GPUEndTime - cmd.GPUStartTime;
    if (!(seconds > 0) || !std::isfinite(seconds)) fail("Invalid GPU timestamps");
    if (readback(queue, a) != reference || readback(queue, b) != reference) fail("Copy mismatch");

    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(reference.data(), static_cast<CC_LONG>(reference.size()), digest);
    printf("result route=%s pattern=%s view=%d gpu_ms=%.3f effective_gbs=%.4f digest=",
           adaptive ? "adaptive" : "default", label, view, seconds * 1000, 2.0 * bytes * passes / seconds / 1e9);
    for (auto x : digest) printf("%02x", x);
    puts("");
#endif
}
} // namespace

int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout, nullptr);
        // f/r swap route order, an uppercase letter swaps the input order.
        if (argc != 2 || strlen(argv[1]) != 1 || !strchr("fFrR", argv[1][0])) return 64;
        const char *policy = getenv("XE_CCS_DISABLE");
        if (!policy || (strcmp(policy, "1") && strcmp(policy, "0"))) return 64;
        bool off = policy[0] == '1';
        id<MTLDevice> device = nil;
        for (id<MTLDevice> d in MTLCopyAllDevices())
            if (xepci::lookup(d.registryID).matches()) device = d;
        const char *allocator = xe_copy::allocator(device);
        if (!device || strcmp(allocator, off ? "AppleIntelTGLGraphicsMTLDriver" : "impostor.dylib"))
            fail("Unexpected device or allocator");
        printf("pci=8086:a780:04 allocator=%s case=%s\n", allocator, off ? "off" : "system");
        auto queue = [device newCommandQueue];
        if (!queue) fail("No queue");
        NSError *error = nil;
        auto options = [MTLCompileOptions new];
        options.preprocessorMacros = @{@"XE_WIDTH":@(width), @"XE_HEIGHT":@(height)};
        NSString *sourceCode = @(shader);
#ifdef XE_VERIFY_GENERATIONS
        sourceCode = [sourceCode stringByAppendingString:@(markedShader)];
#endif
        auto library = [device newLibraryWithSource:sourceCode options:options error:&error];
        if (!library) fail("Shader compilation failed", error);
        auto copy = pipeline(device, library, @"transfer");
#ifdef XE_VERIFY_GENERATIONS
        auto transfer = pipeline(device, library, @"markedTransfer");
#else
        auto transfer = copy;
#endif
        auto gradient = pipeline(device, library, @"smoothFill");
        auto noise = pipeline(device, library, @"noiseFill");
        bool reverse = argv[1][0] == 'r' || argv[1][0] == 'R';
        for (int i = 0; i < 2; ++i) {
            bool second = (i != 0) != (argv[1][0] < 'a');
            auto fill = second ? noise : gradient;
            Pixels reference;
            @autoreleasepool { reference = source(queue, fill); }
            if (reference == Pixels(bytes)) fail("All-zero input");
            for (int j = 0; j < (off ? 1 : 2); ++j) {
                @autoreleasepool {
                    measure(queue, fill, copy, transfer, reference, !off && ((j != 0) != reverse),
                            second ? "noise" : "gradient");
                }
            }
        }
        puts("PASS");
    }
}
