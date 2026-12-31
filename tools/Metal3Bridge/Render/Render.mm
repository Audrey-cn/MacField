#import "Render.h"
#import <simd/simd.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <mutex>
#include <vector>

namespace {
constexpr auto format = MTLPixelFormatBGRA8Unorm;
constexpr auto zformat = MTLPixelFormatDepth32Float;
constexpr unsigned segments=480, sides=80;
constexpr float tau=6.2831853071795864769f;
using V=simd_float3;
using W=simd_float4;
using Texture=id<MTLTexture>;
using Pipeline=id<MTLRenderPipelineState>;
using Device=id<MTLDevice>;
using Library=id<MTLLibrary>;
using Pixels=std::vector<uint8_t>;

bool fail(NSError** error, NSString* message) {
    if (error && !*error) *error=[NSError errorWithDomain:@"XeRender" code:1
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return false;
}
bool legal(Texture t,Device d,MTLTextureUsage usage) {
    return d && t && t.device==d && t.textureType==MTLTextureType2D && t.pixelFormat==format &&
           t.width && t.height && t.storageMode==MTLStorageModeShared && !t.framebufferOnly &&
           (t.usage==MTLTextureUsageUnknown || (t.usage & usage)==usage);
}
bool finish(id<MTLCommandBuffer> command,NSError** error) {
    [command commit];
    [command waitUntilCompleted];
    if (command.status==MTLCommandBufferStatusCompleted && !command.error) return true;
    if (error) *error=command.error;
    return fail(error,@"Metal render did not complete.");
}

// Preserve the GPU pipeline between divider drags. Cache only the last
// device/library pair. No descriptor, drawable or user image is retained.
struct States {
    Device device=nil;
    Library library=nil;
    id<MTLCommandQueue> queue=nil;
    Pipeline wipe=nil,studio=nil,sculpture=nil;
    id<MTLDepthStencilState> depth=nil;
    NSUInteger samples=0;
};
Pipeline pipeline(Device device,Library library,NSString* vs,NSString* fs,
                  NSUInteger samples,bool depth,NSError** error) {
    auto pd=[MTLRenderPipelineDescriptor new];
    pd.vertexFunction=[library newFunctionWithName:vs];
    pd.fragmentFunction=[library newFunctionWithName:fs];
    if (!pd.vertexFunction || !pd.fragmentFunction) return nil;
    pd.colorAttachments[0].pixelFormat=format;
    pd.rasterSampleCount=samples;
    if (depth) pd.depthAttachmentPixelFormat=zformat;
    pd.label=fs;
    return [device newRenderPipelineStateWithDescriptor:pd error:error];
}
bool prepare(States& result,Device d,Library l,NSUInteger samples,NSError** error) {
    static std::mutex lock;
    static States cache;
    std::lock_guard<std::mutex> guard(lock);
    if (!d || !l || l.device!=d) return fail(error,@"Metal library and device must match.");
    if (cache.device!=d || cache.library!=l) {
        cache=States{};
        cache.device=d; cache.library=l;
    }
    if (!cache.queue) cache.queue=[d newCommandQueue];
    if (!cache.queue) return fail(error,@"Metal queue unavailable.");
    if (!samples) {
        if (!cache.wipe) cache.wipe=pipeline(d,l,@"xer_screen",@"xer_wipe",1,false,error);
        if (!cache.wipe) return fail(error,@"Image comparison shaders unavailable.");
    } else if (cache.samples!=samples) {
        auto background=pipeline(d,l,@"xer_screen",@"xer_studio",samples,true,error);
        if (!background) return fail(error,@"Studio shader unavailable.");
        auto object=pipeline(d,l,@"xer_sculpture",@"xer_copper",samples,true,error);
        if (!object) return fail(error,@"Sculpture shader unavailable.");
        auto descriptor=[MTLDepthStencilDescriptor new];
        descriptor.depthCompareFunction=MTLCompareFunctionLess;
        descriptor.depthWriteEnabled=YES;
        auto z=[d newDepthStencilStateWithDescriptor:descriptor];
        if (!z) return fail(error,@"Depth testing unavailable.");
        cache.studio=background;cache.sculpture=object;cache.depth=z;cache.samples=samples;
    }
    result=cache;
    return true;
}
void viewport(id<MTLRenderCommandEncoder> enc,Texture t) {
    MTLViewport view{0,0,double(t.width),double(t.height),0,1};
    [enc setViewport:view];
}
bool compare(Device d,Library l,Texture a,Texture b,Texture target,float split,NSError** error) {
    if (!legal(target,d,MTLTextureUsageRenderTarget) || !legal(a,d,MTLTextureUsageShaderRead) ||
        !legal(b,d,MTLTextureUsageShaderRead) || a==target || b==target ||
        a.width!=target.width || a.height!=target.height || b.width!=target.width || b.height!=target.height ||
        !std::isfinite(split) || split<0 || split>1)
        return fail(error,@"Invalid comparison textures or divider.");
    States states;
    if (!prepare(states,d,l,0,error)) return false;
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=target;
    pass.colorAttachments[0].loadAction=MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    auto cb=[states.queue commandBuffer];
    auto enc=[cb renderCommandEncoderWithDescriptor:pass];
    if (!enc) return fail(error,@"Unable to begin image comparison.");
    const uint32_t boundary=uint32_t(double(split)*target.width);
    viewport(enc,target);
    [enc setRenderPipelineState:states.wipe];
    [enc setFragmentTexture:a atIndex:0];
    [enc setFragmentTexture:b atIndex:1];
    [enc setFragmentBytes:&boundary length:sizeof boundary atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    return finish(cb,error);
}

// A closed trefoil swept along a moving frame. Independent seam vertices
// avoid interpolation across the 2*pi discontinuity in brushed coordinates.
struct Vertex {W point,normal;};
struct Mesh {
    std::vector<Vertex> vertices;
    std::vector<uint32_t> indices;
    std::array<W,48> spine;
    static V curve(float t) {
        float x=sinf(t)+2*sinf(2*t), y=2*cosf(2*t)-cosf(t);
        return V{0.98723f*x+0.15932f*y,0.98723f*y-0.15932f*x-0.43f,1.10f*sinf(3*t)};
    }
    static V surface(float t,float a) {
        const V tangent=simd_normalize(curve(t+0.002f)-curve(t-0.002f));
        const V x=simd_normalize(simd_cross(tangent,V{0,0,1})), y=simd_cross(tangent,x);
        return curve(t)+(0.535f+0.057f*cosf(3*a+5*t))*(x*cosf(a)+y*sinf(a));
    }
    Mesh() {
        vertices.reserve((segments+1)*(sides+1));
        indices.reserve(segments*sides*6);
        for (unsigned i=0;i<=segments;++i) {
            const float t=tau*(i%segments)/segments;
            if (i<segments && i%10==0) spine[i/10]=simd_make_float4(curve(t),0.f);
            for (unsigned j=0;j<=sides;++j) {
                const float a=tau*(j%sides)/sides;
                auto p=surface(t,a);
                auto n=simd_normalize(simd_cross(surface(t,a+0.003f)-surface(t,a-0.003f),
                                                surface(t+0.003f,a)-surface(t-0.003f,a)));
                if (simd_dot(n,p-curve(t))<0.f) n=-n;
                vertices.push_back({simd_make_float4(p,tau*i/segments),simd_make_float4(n,tau*j/sides)});
                if (i<segments && j<sides) {
                    const uint32_t k=i*(sides+1)+j, f=k+sides+1;
                    indices.insert(indices.end(),{k,f,k+1,k+1,f,f+1});
                }
            }
        }
    }
};
Texture attachment(Device d,Texture target,MTLPixelFormat type,NSUInteger count) {
    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:type width:target.width
                                                                height:target.height mipmapped:NO];
    desc.storageMode=MTLStorageModePrivate;
    desc.usage=MTLTextureUsageRenderTarget;
    desc.textureType=count>1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    desc.sampleCount=count;
    return [d newTextureWithDescriptor:desc];
}
bool scene(Device d,Library l,Texture target,bool reverse,NSError** error,Pipeline flat=nil) {
    if (!legal(target,d,MTLTextureUsageRenderTarget)) return fail(error,@"Invalid scene texture.");
    const NSUInteger samples=[d supportsTextureSampleCount:4] ? 4 : 1;
    States states;
    if (!prepare(states,d,l,samples,error)) return false;
    static const Mesh mesh;
#if defined(__arm64__) // XE_APPLE_CORNERS
    id<MTLBuffer> vertices=nil,indices=nil;
    // On Apple silicon, sharing indices between subpixel triangles changed
    // shaded MSAA results across independent first draws. Preserve each corner
    // in draw order. The flat control needs the original vertex IDs.
    if (!flat && !reverse && [d supportsFamily:MTLGPUFamilyApple1]) {
        vertices=[d newBufferWithLength:mesh.indices.size()*sizeof(Vertex)
                                 options:MTLResourceStorageModeShared];
        if (!vertices) return fail(error,@"Unable to allocate scene corners.");
        auto corners=static_cast<Vertex*>(vertices.contents);
        for (auto index:mesh.indices) *corners++=mesh.vertices[index];
    } else {
        vertices=[d newBufferWithBytes:mesh.vertices.data() length:mesh.vertices.size()*sizeof(Vertex)
                               options:MTLResourceStorageModeShared];
        indices=[d newBufferWithBytes:mesh.indices.data() length:mesh.indices.size()*sizeof(uint32_t)
                              options:MTLResourceStorageModeShared];
        if (!vertices || !indices) return fail(error,@"Unable to allocate scene mesh.");
    }
    auto z=attachment(d,target,zformat,samples);
    Texture color=samples>1 ? attachment(d,target,format,samples) : target;
    if (!z || !color) return fail(error,@"Unable to allocate scene attachments.");
#else
    auto vertices=[d newBufferWithBytes:mesh.vertices.data() length:mesh.vertices.size()*sizeof(Vertex)
                                options:MTLResourceStorageModeShared];
    auto indices=[d newBufferWithBytes:mesh.indices.data() length:mesh.indices.size()*sizeof(uint32_t)
                               options:MTLResourceStorageModeShared];
    auto z=attachment(d,target,zformat,samples);
    Texture color=samples>1 ? attachment(d,target,format,samples) : target;
    if (!vertices || !indices || !z || !color) return fail(error,@"Unable to allocate scene attachments.");
#endif // XE_APPLE_CORNERS
    if (reverse) {
        auto data=static_cast<uint32_t*>(indices.contents);
        for (size_t i=0;i<mesh.indices.size()/2;i+=3)
            std::swap_ranges(data+i,data+i+3,data+mesh.indices.size()-3-i);
    }
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    auto c=pass.colorAttachments[0];
    c.texture=color;
    c.loadAction=MTLLoadActionDontCare;
    c.storeAction=samples>1 ? MTLStoreActionMultisampleResolve : MTLStoreActionStore;
    if (samples>1) c.resolveTexture=target;
    pass.depthAttachment.texture=z;
    pass.depthAttachment.loadAction=MTLLoadActionClear;
    pass.depthAttachment.clearDepth=1.0;
    pass.depthAttachment.storeAction=MTLStoreActionDontCare;
    auto cb=[states.queue commandBuffer];
    auto enc=[cb renderCommandEncoderWithDescriptor:pass];
    if (!enc) return fail(error,@"Unable to begin scene.");
    viewport(enc,target);
    const simd_float2 extent{float(target.width),float(target.height)};
    const simd_float2 scale=std::min(extent.x,extent.y)/(3.72f*extent);
    [enc setRenderPipelineState:states.studio];
    [enc setFragmentBytes:&extent length:sizeof extent atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc setRenderPipelineState:flat ? flat : states.sculpture];
    [enc setDepthStencilState:states.depth];
    [enc setVertexBuffer:vertices offset:0 atIndex:0];
    [enc setVertexBytes:&scale length:sizeof scale atIndex:1];
    [enc setFragmentBytes:mesh.spine.data() length:sizeof mesh.spine atIndex:0];
#if defined(__arm64__) // XE_APPLE_CORNERS
    if (indices) {
        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:mesh.indices.size()
            indexType:MTLIndexTypeUInt32 indexBuffer:indices indexBufferOffset:0];
    } else {
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:mesh.indices.size()];
    }
#else
    [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:mesh.indices.size()
        indexType:MTLIndexTypeUInt32 indexBuffer:indices indexBufferOffset:0];
#endif // XE_APPLE_CORNERS
    [enc endEncoding];
    return finish(cb,error);
}
}
bool xeRender(Device d,Library l,Texture a,Texture b,Texture t,float split,NSError** error) {
    if (error) *error=nil;
    @try { return compare(d,l,a,b,t,split,error); }
    @catch(NSException*) { return fail(error,@"Metal rejected the comparison."); }
}
bool xeScene(Device d,Library l,Texture target,NSError** error) {
    if (error) *error=nil;
    @try {
        try { return scene(d,l,target,false,error); }
        catch (...) { return fail(error,@"Unable to create scene mesh."); }
    } @catch(NSException*) { return fail(error,@"Metal rejected the scene."); }
}

namespace {
constexpr unsigned testW=257,testH=161,area=testW*testH;
struct Evidence {
    unsigned matched=0,passes=0,depthMismatch=0,warm=0,cool=0,opaque=0;
    int range=0;
};
bool exercise(Device d,Library l,Evidence& e) {
    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:testW height:testH mipmapped:NO];
    desc.storageMode=MTLStorageModeShared;
    desc.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;
    auto a=[d newTextureWithDescriptor:desc],b=[d newTextureWithDescriptor:desc],t=[d newTextureWithDescriptor:desc];
    if (!a || !b || !t) return false;
    const auto region=MTLRegionMake2D(0,0,testW,testH);
    Pixels src(4*area),dst(4*area),out(4*area);
    for (unsigned y=0;y<testH;y++) for (unsigned x=0;x<testW;x++) {
        const size_t k=4*(y*testW+x);
        src[k]=x+y*37;src[k+1]=x*19+y;src[k+2]=x*3+y*13;src[k+3]=x*5+y*17;
        for (unsigned i=0;i<4;++i) dst[k+i]=src[k+i]^255;
    }
    [a replaceRegion:region mipmapLevel:0 withBytes:src.data() bytesPerRow:4*testW];
    [b replaceRegion:region mipmapLevel:0 withBytes:dst.data() bytesPerRow:4*testW];
    for (auto split:{0.f,0.25f,0.5f,0.75f,1.f}) {
        if (!xeRender(d,l,a,b,t,split,nullptr)) return false;
        [t getBytes:out.data() bytesPerRow:4*testW fromRegion:region mipmapLevel:0];
        for (unsigned i=0;i<area;++i) {
            const auto& expected=i%testW<unsigned(testW*split) ? src : dst;
            if (!memcmp(out.data()+4*i,expected.data()+4*i,4)) ++e.matched;
        }
        ++e.passes;
    }
    if (e.matched!=area*5 || !xeScene(d,l,t,nullptr)) return false;
    [t getBytes:src.data() bytesPerRow:4*testW fromRegion:region mipmapLevel:0];
    auto flat=pipeline(d,l,@"xer_sculpture",@"xer_surface_id",[d supportsTextureSampleCount:4]?4:1,true,nullptr);
    if (!flat || !scene(d,l,t,false,nullptr,flat)) return false;
    [t getBytes:out.data() bytesPerRow:4*testW fromRegion:region mipmapLevel:0];
    if (!scene(d,l,t,true,nullptr,flat)) return false;
    [t getBytes:dst.data() bytesPerRow:4*testW fromRegion:region mipmapLevel:0];
    int lo=255,hi=0;
    for (unsigned k=0;k<area*4;k+=4) {
        const int b0=src[k],g=src[k+1],r=src[k+2],y=(54*r+183*g+19*b0)/256;
        lo=std::min(lo,y);hi=std::max(hi,y);
        e.warm+=r>b0+65 && r>g+25;
        e.cool+=b0>r+35;
        e.opaque+=src[k+3]==255 && dst[k+3]==255;
        e.depthMismatch+=memcmp(out.data()+k,dst.data()+k,4)!=0;
    }
    e.range=hi-lo;
    // Ties at quantized shared edges can depend on primitive order.
    return e.opaque==area && e.range>=170 && e.warm>area/12 && e.cool>area/5 && e.depthMismatch<=area/1000;
}
}
bool xeRenderCheck(Device d,Library l) {
    Evidence e;
    bool ok=false;
    @try { try { ok=exercise(d,l,e); } catch (...) {} } @catch(NSException*) {}
    printf("render=%s size=%ux%u splits=%u pixels=%u/%u triangles=%u depth_changed=%u warm=%u cool=%u luma_span=%d opaque=%u\n",
           ok?"verified":"failed",testW,testH,e.passes,e.matched,area*5,segments*sides*2,e.depthMismatch,
           e.warm,e.cool,e.range,e.opaque);
    return ok;
}
