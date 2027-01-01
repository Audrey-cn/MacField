// Intel 25G342 only. Watch texture views, leaving MSL compilation, library
// loading and all pipeline creation (including async and archive paths) alone.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <sys/sysctl.h>
#include <dlfcn.h>
#include <mach-o/loader.h>
#include "../CompilerBridge/xe_pci.hpp"
#include "cube_write.h"

// The native encoder layout is specific to this TGL image. Verify both
// the ObjC getter and the kernel setter resolve into that exact image.
static bool knownEncoder(Class enc) {
    if (!enc) return false;
    Method get = class_getInstanceMethod(enc,@selector(getCommandEncoder));
    Method set = class_getInstanceMethod(enc,@selector(setComputePipelineState:));
    Dl_info a{}, b{};
    if (!get || !set || !dladdr((const void *)method_getImplementation(get), &a) ||
        !dladdr((const void *)method_getImplementation(set), &b) || a.dli_fbase != b.dli_fbase)
        return false;
    const auto *header = (const mach_header_64 *)a.dli_fbase;
    if (!header || header->magic != MH_MAGIC_64) return false;
    const char *ptr = (const char *)(header+1), *end = ptr+header->sizeofcmds;
    for (unsigned i=0; i<header->ncmds && end-ptr >= (long)sizeof(load_command); ++i) {
        const auto *cmd = (const load_command *)ptr;
        if (cmd->cmdsize < sizeof(*cmd) || cmd->cmdsize > end-ptr) return false;
        if (cmd->cmd==LC_UUID && cmd->cmdsize==sizeof(uuid_command)) {
            static const uint8_t expected[] = {0x2b,0x84,0x9e,0x57,0xac,0x6a,0x32,0x16,
                                              0xa6,0x7b,0x38,0xe0,0x80,0x60,0x35,0x85};
            return !memcmp(((const uuid_command *)cmd)->uuid,expected,sizeof(expected));
        }
        ptr += cmd->cmdsize;
    }
    return false;
}

struct Entry { Class cls; SEL sel; IMP replacement; IMP *previous; };
template<size_t N> static void install(const Entry (&entries)[N]) {
    for (auto &e : entries) {
        Method method = class_getInstanceMethod(e.cls,e.sel);
        if (!method) return;
        *e.previous = method_getImplementation(method);
    }
    for (auto &e : entries) {
        Method m = class_getInstanceMethod(e.cls,e.sel);
        class_replaceMethod(e.cls,e.sel,e.replacement,method_getTypeEncoding(m));
    }
}

static void observe(id<MTLTexture> view) {
    if (!xeCubeShape(view)) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLDevice> device = view.device;
        if (!xepci::lookup(device.registryID).matches()) return;
        Class enc = objc_lookUpClass("MTLIGAccelComputeCommandEncoder");
        // Also skip a process with a previous standalone library installed.
        if (!enc || !knownEncoder(enc)) return;
        xeCubeDevice = device.registryID;
        const Entry entries[] = {
            {enc,@selector(endEncoding),(IMP)xeCubeEnd,(IMP*)&xeEndEncoding},
            {enc,@selector(setComputePipelineState:),(IMP)xeCubePipeline,(IMP*)&xeSetPipeline},
            {enc,@selector(setTexture:atIndex:),(IMP)xeCubeTexture,(IMP*)&xeSetTexture},
            {enc,@selector(setTextures:withRange:),(IMP)xeCubeTextures,(IMP*)&xeSetTextures}
        };
        install(entries);
    });
}

typedef id (*View)(id,SEL,MTLPixelFormat,MTLTextureType,NSRange,NSRange) NS_RETURNS_RETAINED;
typedef id (*Swizzled)(id,SEL,MTLPixelFormat,MTLTextureType,NSRange,NSRange,MTLTextureSwizzleChannels) NS_RETURNS_RETAINED;
static View newView;
static Swizzled newSwizzled;

static id makeView(id self, SEL sel, MTLPixelFormat format, MTLTextureType type,
                   NSRange levels, NSRange slices) NS_RETURNS_RETAINED {
    id view = newView(self,sel,format,type,levels,slices);
    if (type==MTLTextureTypeCube && slices.location) observe(view);
    return view;
}

static id makeSwizzled(id self, SEL sel, MTLPixelFormat format, MTLTextureType type,
                       NSRange levels, NSRange slices, MTLTextureSwizzleChannels channels) NS_RETURNS_RETAINED {
    id view = newSwizzled(self,sel,format,type,levels,slices,channels);
    if (type==MTLTextureTypeCube && slices.location) observe(view);
    return view;
}

// On 25G342 TGL inherits _MTLResource's rejecting descriptor stub. Map only
// the affected descriptor to its equivalent, implemented swizzle overload.
typedef id (*DescriptorView)(id,SEL,id) NS_RETURNS_RETAINED;
static DescriptorView newDescriptorView;

API_AVAILABLE(macos(26.0))
static id makeDescriptorView(id<MTLTexture> self, SEL sel, MTLTextureViewDescriptor *desc)
    NS_RETURNS_RETAINED {
    if (desc && desc.textureType==MTLTextureTypeCube && desc.pixelFormat==MTLPixelFormatRGBA16Float &&
        desc.levelRange.length==1 && desc.sliceRange.location && desc.sliceRange.length==6 &&
        self.storageMode==MTLStorageModePrivate && (self.usage & MTLTextureUsageShaderWrite) &&
        (self.textureType==MTLTextureTypeCubeArray || self.textureType==MTLTextureType2DArray) &&
        xepci::lookup(self.device.registryID).matches()) {
        return [self newTextureViewWithPixelFormat:desc.pixelFormat textureType:desc.textureType
                                            levels:desc.levelRange slices:desc.sliceRange swizzle:desc.swizzle];
    }
    return newDescriptorView(self,sel,desc);
}

static void registerViews(Class dev) {
    if (!dev || dev!=objc_lookUpClass("MTLIGAccelDevice")) return;
    Class tex=objc_lookUpClass("MTLIGAccelTexture");
    if (!tex || !knownEncoder(objc_lookUpClass("MTLIGAccelComputeCommandEncoder"))) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char os[32]={}; size_t size=sizeof(os);
        const char *off = getenv("XE_CUBE_WRITE_DISABLE");
        if ((off && !strcmp(off,"1")) || sysctlbyname("kern.osversion",os,&size,nullptr,0) ||
            strcmp(os,"25G342")) return;
        @synchronized(dev) {
            const void *key=(const void *)sel_registerName("macfieldCubeWriteInstalled");
            if (objc_getAssociatedObject(dev,key)) return;
            const Entry views[] = {
                {tex,@selector(newTextureViewWithPixelFormat:textureType:levels:slices:),
                 (IMP)makeView,(IMP*)&newView},
                {tex,@selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:),
                 (IMP)makeSwizzled,(IMP*)&newSwizzled}
            };
            install(views);
            if (!newView || !newSwizzled) return;
            if (@available(macOS 26.0,*)) {
                SEL selector=@selector(newTextureViewWithDescriptor:);
                Class base=objc_lookUpClass("_MTLResource");
                Method method=class_getInstanceMethod(tex,selector);
                if (base && method && method==class_getInstanceMethod(base,selector)) {
                    newDescriptorView=(DescriptorView)method_getImplementation(method);
                    class_replaceMethod(tex,selector,(IMP)makeDescriptorView,method_getTypeEncoding(method));
                }
            }
            objc_setAssociatedObject(dev,key,@YES,OBJC_ASSOCIATION_RETAIN);
        }
    });
}

#ifdef XE_CUBE_SYSTEM
extern "C" void xeInstallCubeViewHooks(Class dev) { registerViews(dev); }
#else
__attribute__((constructor)) static void installCubeBridge() {
    @autoreleasepool {
        for (id<MTLDevice> d in MTLCopyAllDevices())
            if (xepci::lookup(d.registryID).matches()) registerViews(object_getClass(d));
    }
}
#endif
#ifdef XE_CUBE_OBSERVE
__attribute__((destructor)) static void finishCubeTrial() {
    fprintf(stderr,"cube reflections=%u writers=%u aliases=%u binds=%u\n",xeCubeReflections,xeCubeWriters,xeCubeViews,xeCubeBinds);
}
#endif
