#import "Frame.h"
#import <Metal/Metal.h>
#import <ImageIO/ImageIO.h>
#import "../ImageOps/ImageOps.h"
#import "../Render/Render.h"
#include "../CompilerBridge/xe_pci.hpp"
#include <cmath>
#include <sys/sysctl.h>
#import <AppKit/NSWorkspace.h>
#include <zlib.h>
#include <chrono>
#include "../ImageOps/OutputBuffer.hpp"

namespace {
NSString *pipelineMessage(NSError *error, NSString *fallback) {
    for(unsigned i=0;i<6 && error;i++,error=error.userInfo[NSUnderlyingErrorKey]){
        if([error.localizedDescription localizedCaseInsensitiveContainsString:@"unsupported serialized request"]){
            fprintf(stderr,"reason=request_shape code=%ld\n",(long)error.code);
            return @"显卡编译器无法处理这次请求。若正在使用 Metal 捕获，请结束捕获后重试。";
        }
    }
    return fallback;
}
constexpr size_t limit = 16777216;
bool dimensions(size_t w,size_t h) {
    return w && h && w<=8192 && h<=8192 && w*h<=limit;
}
id<MTLTexture> texture(id<MTLDevice> d,size_t w,size_t h) {
    if(!dimensions(w,h))return nil;
    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                       width:w height:h mipmapped:NO];
    desc.storageMode=MTLStorageModeShared;
    desc.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite|MTLTextureUsageRenderTarget;
    return [d newTextureWithDescriptor:desc];
}
CGContextRef context(size_t w,size_t h) {
    auto space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto result=CGBitmapContextCreate(nullptr,w,h,8,w*4,space,
        kCGBitmapByteOrder32Little | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst));
    CGColorSpaceRelease(space);
    return result;
}
CGImageRef readback(id<MTLTexture> t) {
    auto ctx=context(t.width,t.height);
    if(!ctx)return nullptr;
    [t getBytes:CGBitmapContextGetData(ctx) bytesPerRow:t.width*4
       fromRegion:MTLRegionMake2D(0,0,t.width,t.height) mipmapLevel:0];
    auto img=CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}
// ImageIO can synthesize a transparent image from a truncated PNG.
bool completePNG(NSData *data) {
    const auto *p=static_cast<const Bytef *>(data.bytes);
    size_t n=data.length;
    if(n<8||memcmp(p,"\211PNG\r\n\032\n",8))return false;
    for(size_t at=8;n-at>=12;){
        const size_t len=OSReadBigInt32(p,at);
        if(len>n-at-12||crc32(0,p+at+4,uInt(len+4))!=OSReadBigInt32(p,at+8+len))return false;
        if(!memcmp(p+at+4,"IEND",4))return !len && at+12==n;
        at+=len+12;
    }
    return false;
}
// Walk segment lengths so the EOI of an embedded EXIF preview cannot end the main image.
bool completeJPEG(NSData *data) {
    const auto *p=static_cast<const uint8_t *>(data.bytes);
    const size_t n=data.length;
    if(n<4||p[0]!=0xff||p[1]!=0xd8)return false;
    bool scanning=false,hasScan=false;
    for(size_t at=2;at<n;){
        if(scanning)while(at<n && p[at]!=0xff)++at;
        if(at==n||p[at++]!=0xff)return false;
        while(at<n && p[at]==0xff)++at;
        if(at==n)return false;
        const auto marker=p[at++];
        if(marker==0xd9)return hasScan;
        if(scanning&&(marker==0|| (marker>=0xd0&&marker<=0xd7)))continue;
        if(marker==1)continue;
        if(n-at<2)return false;
        const size_t length=OSReadBigInt16(p,at);
        if(length<2||length>n-at)return false;
        scanning=marker==0xda;
        hasScan|=scanning;
        at+=length;
    }
    return false;
}
id<MTLTexture> load(id<MTLDevice> d,NSURL *url) {
    if(!url.isFileURL)return nil;
    NSNumber *regular=nil;
    if(![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil]||!regular.boolValue)return nil;
    NSData *bytes=[NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
    if(!bytes.length)return nil;
    auto src=CGImageSourceCreateWithData((__bridge CFDataRef)bytes,nullptr);
    if(!src)return nil;
    if(CGImageSourceGetCount(src)!=1||CGImageSourceGetStatus(src)!=kCGImageStatusComplete||
       ([(__bridge NSString *)CGImageSourceGetType(src) isEqual:@"public.jpeg"]&&!completeJPEG(bytes))||
       ([(__bridge NSString *)CGImageSourceGetType(src) isEqual:@"public.png"]&&!completePNG(bytes))){CFRelease(src);return nil;}
    NSDictionary *info=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,0,nullptr));
    size_t w=[info[(id)kCGImagePropertyPixelWidth] unsignedLongValue];
    size_t h=[info[(id)kCGImagePropertyPixelHeight] unsignedLongValue];
    if(!dimensions(w,h)){CFRelease(src);return nil;}
    NSDictionary *options=@{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                             (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
                             (id)kCGImageSourceThumbnailMaxPixelSize:@(MAX(w,h))};
    auto img=CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)options);
    const bool ok=CGImageSourceGetStatusAtIndex(src,0)==kCGImageStatusComplete;
    CFRelease(src);
    if(!img||!ok){CGImageRelease(img);return nil;}
    size_t width=CGImageGetWidth(img),height=CGImageGetHeight(img);
    auto t=(width*height==w*h)?texture(d,width,height):nil;
    if(t){
        auto ctx=context(width,height);
        if(ctx){
            CGContextDrawImage(ctx,CGRectMake(0,0,width,height),img);
            [t replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0
                  withBytes:CGBitmapContextGetData(ctx) bytesPerRow:width*4];
            CGContextRelease(ctx);
        }else t=nil;
    }
    CGImageRelease(img);
    return t;
}
id<MTLLibrary> library(id<MTLDevice> d) {
    NSURL *url=[NSBundle.mainBundle URLForResource:@"Studio" withExtension:@"metallib"];
    if(!d||!url)return nil;
    return [d newLibraryWithURL:url error:nil];
}
}
// One idle target per path and frame. Pressure invalidates outstanding leases.
static bool canKeep(id<MTLResource> t) {
    uint32_t level=0;
    size_t n=sizeof(level);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level",&level,&n,nullptr,0) ||
        n!=sizeof(level) || level!=1) return false;
    const auto budget=t.device.recommendedMaxWorkingSetSize;
    return t.allocatedSize<=64*1024*1024 && t.allocatedSize<=budget/32 &&
           t.device.currentAllocatedSize<budget/2;
}
@interface XeFrame () {
@public
    id<MTLTexture> source,processed;
    id<MTLLibrary> lib;
    id<MTLCommandQueue> copyQueue;
    id<MTLTexture> spare;
    id<MTLBuffer> sparePixels;
    dispatch_source_t pressure;
    unsigned generation, hits;
    bool sleeping;
    CGImageRef _before,_after;
    NSString *_message;
    double _elapsedMS;
}
@end
@implementation XeFrame
@synthesize before=_before,after=_after,message=_message,elapsedMS=_elapsedMS;
- (void)trim {
    @synchronized(self) { ++generation; spare=nil; sparePixels=nil; }
}
- (void)willSleep:(NSNotification *)notification {
    @synchronized(self) { sleeping=true; ++generation; spare=nil; sparePixels=nil; }
}
- (void)didWake:(NSNotification *)notification {
    @synchronized(self) { sleeping=false; }
}
- (void)observe {
    pressure=dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,0,
        DISPATCH_MEMORYPRESSURE_WARN|DISPATCH_MEMORYPRESSURE_CRITICAL,
        dispatch_get_global_queue(QOS_CLASS_UTILITY,0));
    if (pressure) {
        __weak XeFrame *weakSelf=self;
        dispatch_source_set_event_handler(pressure, ^{ [weakSelf trim]; });
        dispatch_resume(pressure);
    }
    auto center=NSWorkspace.sharedWorkspace.notificationCenter;
    [center addObserver:self selector:@selector(willSleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [center addObserver:self selector:@selector(didWake:) name:NSWorkspaceDidWakeNotification object:nil];
}
- (void)dealloc {
    if (pressure) dispatch_source_cancel(pressure);
    CGImageRelease(_before); CGImageRelease(_after);
}
@end
namespace {
struct Snapshot {
    id<MTLBuffer> pixels;
    __weak XeFrame *frame;
    unsigned generation;
};

void releaseSnapshot(void *p, const void *, size_t) {
    std::unique_ptr<Snapshot> snapshot(static_cast<Snapshot *>(p));
    XeFrame *frame=snapshot->frame;
    if (!frame || !canKeep(snapshot->pixels)) return;
    @synchronized(frame) {
        if (!frame->sleeping && frame->pressure && frame->generation==snapshot->generation &&
            !frame->sparePixels && !frame->spare) frame->sparePixels=snapshot->pixels;
    }
}

// A caller can keep an exported image alive after its frame is gone.
// Return at most one buffer to that frame, only after the last reader releases it.
CGImageRef publish(id<MTLBuffer> buffer, size_t w, size_t h, XeFrame *frame=nil, unsigned generation=0) {
    auto owner=new (std::nothrow) Snapshot{buffer,frame,generation};
    if (!owner) return nullptr;
    auto provider=CGDataProviderCreateWithData(owner,buffer.contents,w*h*4,releaseSnapshot);
    if (!provider) { delete owner; return nullptr; }
    auto space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto image = space ? CGImageCreate(w,h,8,32,w*4,space,
        kCGBitmapByteOrder32Little | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst),
        provider,nullptr,true,kCGRenderingIntentDefault) : nullptr;
    if (space) CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}

// The comparison shader selects one BGRA8 pixel without filtering or blending.
// Copy its two rectangles directly to the final image, with one submission.
CGImageRef copySplit(id<MTLCommandQueue> queue, id<MTLTexture> a, id<MTLTexture> b,
                     size_t cut, bool &submitted, id<MTLBuffer> __weak *observed=nullptr, XeFrame *frame=nil) {
    const size_t w=a.width, h=a.height;
    unsigned generation=0;
    id<MTLBuffer> buffer=nil;
    if (frame) {
        @synchronized(frame) {
            generation=frame->generation;
            buffer=frame->sparePixels;
            frame->sparePixels=nil;
        }
    }
    if (!buffer) buffer=frame ? xe_image::outputBuffer(queue.device,w*h*4) :
        [queue.device newBufferWithLength:w*h*4 options:MTLResourceStorageModeShared];
    if (!buffer.contents) return nullptr;
    auto cb=[queue commandBuffer];
    auto blit=[cb blitCommandEncoder];
    if (!blit) return nullptr;
    auto copy=[&](id<MTLTexture> src,size_t x,size_t n) {
        if (n) [blit copyFromTexture:src sourceSlice:0 sourceLevel:0
            sourceOrigin:MTLOriginMake(x,0,0) sourceSize:MTLSizeMake(n,h,1)
            toBuffer:buffer destinationOffset:x*4 destinationBytesPerRow:w*4 destinationBytesPerImage:0];
    };
    copy(a,0,cut);
    copy(b,cut,w-cut);
    [blit endEncoding];
    submitted=true;
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status!=MTLCommandBufferStatusCompleted || cb.error) return nullptr;
    if (observed) *observed=buffer;
    // Match the bitmap context's interpolation when SwiftUI scales the preview.
    return publish(buffer,w,h,frame,generation);
}

} // namespace

XeFrame *XeLoad(NSURL *url,XeFrame *previous,unsigned preset) {
    XeFrame *f=[XeFrame new];
    f->_message=@"无法创建 Metal 管线。请检查设备和程序库。";
    auto start=std::chrono::steady_clock::now();
    @try {
        f->lib=previous?previous->lib:library(MTLCreateSystemDefaultDevice());
        if(!f->lib)return f;
        auto d=f->lib.device;
        NSError *error=nil;
        if(previous && previous->source){
            f->source=previous->source;
        } else if(url) {
            f->source=load(d,url);
            if(!f->source){
                f->_message=@"请选择完整的单张静态图片，最长边 8192 像素，总计不超过 1677 万像素。";
                return f;
            }
        } else {
            f->source=texture(d,1280,800);
            if(!f->source||!xeScene(d,f->lib,f->source,&error)){
                f->_message=pipelineMessage(error,@"三维场景渲染失败。请检查 Metal 图形管线。");
                return f;
            }
        }
        f->processed=texture(d,f->source.width,f->source.height);
        if(!f->processed||!xeProcess(d,f->lib,f->source,f->processed,preset,&error)) {
            f->_message=pipelineMessage(error,@"图像计算失败，未改变当前图片。");
            return f;
        }
        [f observe];
        // An effect change never writes the original. Keep its immutable image.
        f->_before=previous && previous->source==f->source && previous.before ?
            CGImageRetain(previous.before) : readback(f->source);
#ifdef __x86_64__
        if (f->source.width*f->source.height>=1920*1080 &&
            xepci::lookup(d.registryID).matches())
            f->copyQueue=previous && previous->copyQueue ? previous->copyQueue : [d newCommandQueue];
#endif
        f->_after=XeCompare(f,0);
        if(f->_before && f->_after)f->_message=@"";
        f->_elapsedMS=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
    } @catch(NSException *) { f->_message=@"Metal 未能完成此次操作。"; }
    return f;
}
CGImageRef XeCompare(XeFrame *f,float split) {
    if(!f->source||!f->processed||!std::isfinite(split)||split<0||split>1)return nullptr;
    @try {
        auto d=f->lib.device;
        if (f->copyQueue) {
            const size_t cut=size_t(double(split)*f->source.width);
            if (!cut && f.after) return CGImageRetain(f.after);
            if (cut==f->source.width && f.before) return CGImageRetain(f.before);
            bool submitted=false;
            // The permanent effect preview is displayed by SwiftUI. Keep its native storage.
            // Only a separately exported split can borrow the frame’s idle buffer.
            auto image=copySplit(f->copyQueue,f->source,f->processed,cut,submitted,nullptr,cut ? f : nil);
            // Allocation or encoder failure can use the ordinary path. Never
            // resubmit a failed GPU command.
            if (submitted) return image;
        }
        id<MTLTexture> result;
        unsigned lease;
        @synchronized(f) {
            lease=f->generation;
            result=f->spare;
            f->spare=nil;
            if(result) ++f->hits;
        }
        if(!result) result=texture(d,f->source.width,f->source.height);
        NSError *error=nil;
        if(result&&xeRender(d,f->lib,f->source,f->processed,result,split,&error)) {
            auto image=readback(result);
            if(image && canKeep(result)) {
                @synchronized(f) {
                    if(f->pressure && lease==f->generation && !f->sleeping && !f->spare && !f->sparePixels)
                        f->spare=result;
                }
            }
            return image;
        }
    } @catch(NSException *) {}
    return nullptr;
}
BOOL XeCheckSplit(XeFrame *f) {
    if (!f || !f.before || !f.after || !f->source || !f->processed) return NO;
    @try {
        auto queue=[f->source.device newCommandQueue];
        const size_t w=f->source.width, h=f->source.height;
        if (!queue || w!=1280 || h!=800) return NO;
        auto data=[&](CGImageRef image) -> NSData * {
            if (!image || CGImageGetWidth(image)!=w || CGImageGetHeight(image)!=h ||
                CGImageGetBytesPerRow(image)!=w*4) return nil;
            NSData *d=CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(image)));
            return d.length==w*h*4 ? d : nil;
        };
        NSData *left=data(f.before), *right=data(f.after);
        if (!left || !right) return NO;
        auto matches=[&](CGImageRef image,size_t cut) {
            NSData *pixels=data(image);
            if (!pixels) return false;
            const auto *p=static_cast<const uint8_t *>(pixels.bytes);
            const auto *a=static_cast<const uint8_t *>(left.bytes);
            const auto *b=static_cast<const uint8_t *>(right.bytes);
            for (size_t y=0; y<h; ++y) {
                const size_t off=y*w*4, mid=off+cut*4;
                if (memcmp(p+off,a+off,cut*4) || memcmp(p+mid,b+mid,(w-cut)*4)) return false;
            }
            return true;
        };
        XeFrame *reuse=nil;
#ifdef __x86_64__
        if (xepci::lookup(queue.device.registryID).matches()) reuse=f;
#endif
        __weak id<MTLBuffer> owner=nil, other=nil;
        @autoreleasepool {
            bool sent=false;
            auto first=copySplit(queue,f->source,f->processed,317,sent,&owner,reuse);
            if (!first) return NO;
            auto second=copySplit(queue,f->source,f->processed,963,sent,&other,reuse);
            const bool ok=owner && matches(second,963) && matches(first,317) &&
                          CGImageGetShouldInterpolate(second)==CGImageGetShouldInterpolate(f.before);
            CGImageRelease(second);
            // Evict the returned buffer and invalidate the still-outstanding one.
            [reuse trim];
            CGImageRelease(first);
            if (!ok) return NO;
        }
        return owner==nil && other==nil;
    } @catch(NSException*) { return NO; }
}

// Exercise the production renderer. Only the two lifecycle notifications
// are injected. No system-wide memory pressure or actual sleep is requested.
static int checkCache() {
    auto f=XeLoad(nil,nil,1);
    if(!f.after)return 7;
    auto pixels=[&](float split) -> NSData * {
        @autoreleasepool {
            auto image=XeCompare(f,split);
            if(!image)return nil;
            NSData *data=CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(image)));
            CGImageRelease(image);
            return data;
        }
    };
    auto a=pixels(0.25f), b=pixels(0.75f);
    if(!a || !b)return 8;
    if([a isEqual:b])return 16;
    NSUInteger size;
    unsigned hits;
    @synchronized(f) { size=f->spare.allocatedSize; hits=f->hits; }
    if(!size || !hits)return 9;
    [f trim];
    @synchronized(f) { if(f->spare)return 10; }
    if(![a isEqual:pixels(0.25f)])return 11;
    [f willSleep:nil];
    if(![b isEqual:pixels(0.75f)])return 12;
    @synchronized(f) { if(f->spare)return 13; }
    [f didWake:nil];
    if(![a isEqual:pixels(0.25f)])return 14;
    @synchronized(f) { if(f->spare.allocatedSize!=size)return 15; }
    printf("reused=%u cached_bytes=%lu trimmed=0 restored=%lu pixels=equal events=injected\n",
           hits,(unsigned long)size,(unsigned long)size);
    return 0;
}
int XeChecks(NSString *mode) {
    auto d=MTLCreateSystemDefaultDevice();
    if(!d)return 3;
#ifdef __x86_64__
    if(!xepci::lookup(d.registryID).matches())return 3;
#endif
    auto lib=library(d);
    if(!lib)return 4;
    if([mode isEqual:@"--memory"])return checkCache();
    if([mode isEqual:@"--probe"])return 0;
    if([mode isEqual:@"--ops"])return xeOpsCheck(d,lib)?0:5;
    if([mode isEqual:@"--render"])return xeRenderCheck(d,lib)?0:6;
    return 2;
}
