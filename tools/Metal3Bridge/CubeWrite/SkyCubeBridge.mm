// Standalone builds are per-process. A host bridge can link the system object
// instead, invoking xeInstallCubeSourceHooks only after its own process gates.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <sys/sysctl.h>
#include <dlfcn.h>
#include "../CompilerBridge/xe_pci.hpp"
#include "cube_write.h"

// Ask for binding types only in the selected process, on the selected device.
// The simple function overloads need the corresponding reflection overloads.
using Done = MTLNewComputePipelineStateWithReflectionCompletionHandler;
typedef id (*Build)(id, SEL, id, MTLPipelineOption, MTLComputePipelineReflection **, NSError **) NS_RETURNS_RETAINED;
using AsyncBuild = void (*)(id, SEL, id, MTLPipelineOption, Done);
typedef id (*SimpleBuild)(id, SEL, id<MTLFunction>, NSError **) NS_RETURNS_RETAINED;
static SimpleBuild simpleBuild;
static void (*simpleBuildAsync)(id, SEL, id<MTLFunction>, MTLNewComputePipelineStateCompletionHandler);
static constexpr NSUInteger reflectMask = MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo;
static Build descriptorBuild, functionBuild;
static AsyncBuild descriptorAsync, functionAsync;

static id build(id self, SEL sel, id arg, MTLPipelineOption options,
                MTLComputePipelineReflection **reflection, NSError **error) NS_RETURNS_RETAINED {
    Build original = sel == @selector(newComputePipelineStateWithFunction:options:reflection:error:)
                       ? functionBuild : descriptorBuild;
    if (((id<MTLDevice>)self).registryID != xeCubeDevice)
        return original(self,sel,arg,options,reflection,error);
    MTLComputePipelineReflection *info = nil;
    id pso = original(self,sel,arg,options|MTLPipelineOptionBindingInfo,&info,error);
    xeCubeReflect(pso,info);
    if (reflection) *reflection = (options & reflectMask) ? info : nil;
    return pso;
}

static void buildAsync(id self, SEL sel, id arg, MTLPipelineOption options, Done handler) {
    AsyncBuild original = sel == @selector(newComputePipelineStateWithFunction:options:completionHandler:)
                            ? functionAsync : descriptorAsync;
    if (!handler || ((id<MTLDevice>)self).registryID != xeCubeDevice)
        return original(self,sel,arg,options,handler);
    original(self,sel,arg,options|MTLPipelineOptionBindingInfo,
             ^(id<MTLComputePipelineState> pso, MTLComputePipelineReflection *info, NSError *error) {
        xeCubeReflect(pso,info);
        handler(pso,(options & reflectMask) ? info : nil,error);
    });
}

static id simple(id<MTLDevice> self, SEL sel, id<MTLFunction> fn, NSError **error) NS_RETURNS_RETAINED {
    if (self.registryID != xeCubeDevice) return simpleBuild(self,sel,fn,error);
    return [self newComputePipelineStateWithFunction:fn options:MTLPipelineOptionNone reflection:nil error:error];
}
static void simpleAsync(id<MTLDevice> self, SEL sel, id<MTLFunction> fn, MTLNewComputePipelineStateCompletionHandler done) {
    if (!done || self.registryID != xeCubeDevice) return simpleBuildAsync(self,sel,fn,done);
    [self newComputePipelineStateWithFunction:fn options:MTLPipelineOptionNone
        completionHandler:^(id<MTLComputePipelineState> state, MTLComputePipelineReflection *, NSError *err) {
            done(state,err);
        }];
}

static bool enabled() {
    char os[32]={}; size_t size=sizeof(os);
    const char *disabled = getenv("XE_CUBE_WRITE_DISABLE");
    return (!disabled || strcmp(disabled,"1")) &&
           !sysctlbyname("kern.osversion",os,&size,nullptr,0) && !strcmp(os,"25G342");
}

static void installForDevice(id<MTLDevice> device) {
    Class dev = object_getClass(device);
    Class enc = objc_lookUpClass("MTLIGAccelComputeCommandEncoder");
    if (!dev || dev != objc_lookUpClass("MTLIGAccelDevice") || !enc) return;
    // The explicit library and the host must never wrap each other's IMPs.
    @synchronized (dev) {
        const void *key = (const void *)sel_registerName("macfieldCubeWriteInstalled");
        if (objc_getAssociatedObject(dev,key)) return;
#ifdef XE_CUBE_SYSTEM
        // Also respect the standalone release that predates the shared marker.
        Dl_info owner{};
        IMP set = class_getMethodImplementation(enc,@selector(setTexture:atIndex:));
        if (set && dladdr((const void *)set,&owner) && owner.dli_fname &&
            [@(owner.dli_fname).lastPathComponent isEqualToString:@"MacFieldCube.dylib"]) return;
#endif
        xeCubeDevice = device.registryID;
        struct Entry { Class cls; SEL sel; IMP replacement; IMP *previous; };
        const Entry entries[] = {
            {dev,@selector(newComputePipelineStateWithDescriptor:options:reflection:error:),(IMP)build,(IMP*)&descriptorBuild},
            {dev,@selector(newComputePipelineStateWithDescriptor:options:completionHandler:),(IMP)buildAsync,(IMP*)&descriptorAsync},
            {dev,@selector(newComputePipelineStateWithFunction:options:reflection:error:),(IMP)build,(IMP*)&functionBuild},
            {dev,@selector(newComputePipelineStateWithFunction:options:completionHandler:),(IMP)buildAsync,(IMP*)&functionAsync},
            {dev,@selector(newComputePipelineStateWithFunction:error:),(IMP)simple,(IMP*)&simpleBuild},
            {dev,@selector(newComputePipelineStateWithFunction:completionHandler:),(IMP)simpleAsync,(IMP*)&simpleBuildAsync},
            {enc,@selector(endEncoding),(IMP)xeCubeEnd,(IMP*)&xeEndEncoding},
            {enc,@selector(setComputePipelineState:),(IMP)xeCubePipeline,(IMP*)&xeSetPipeline},
            {enc,@selector(setTexture:atIndex:),(IMP)xeCubeTexture,(IMP*)&xeSetTexture},
            {enc,@selector(setTextures:withRange:),(IMP)xeCubeTextures,(IMP*)&xeSetTextures}
        };
        for (auto &e : entries) {
            Method method = class_getInstanceMethod(e.cls,e.sel);
            if (!method) return;
            *e.previous = method_getImplementation(method);
        }
        for (auto &e : entries) {
            Method method = class_getInstanceMethod(e.cls,e.sel);
            class_replaceMethod(e.cls,e.sel,e.replacement,method_getTypeEncoding(method));
        }
        objc_setAssociatedObject(dev,key,@YES,OBJC_ASSOCIATION_RETAIN);
    }
}

#ifdef XE_CUBE_SYSTEM
// The driver loads during device enumeration. Do not enumerate here. Observe
// runtime MSL on this Intel subclass only. Source is just an activation hint:
// actual replacement still requires a reflected write slot and a matching view.
typedef id (*Compile)(id,SEL,NSString *,MTLCompileOptions *,NSError **) NS_RETURNS_RETAINED;
using CompileAsync = void (*)(id,SEL,NSString *,MTLCompileOptions *,MTLNewLibraryCompletionHandler);
static Compile originalCompile;
static CompileAsync originalCompileAsync;

static void observeSource(id<MTLDevice> device, NSString *source) {
    if (![source containsString:@"texturecube"] || ![source containsString:@"write"]) return;
    if (!xepci::lookup(device.registryID).matches()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ installForDevice(device); });
}

static id compile(id self, SEL sel, NSString *source, MTLCompileOptions *options,
                  NSError **error) NS_RETURNS_RETAINED {
    observeSource(self,source);
    return originalCompile(self,sel,source,options,error);
}

static void compileAsync(id self, SEL sel, NSString *source, MTLCompileOptions *options,
                         MTLNewLibraryCompletionHandler done) {
    observeSource(self,source);
    originalCompileAsync(self,sel,source,options,done);
}

extern "C" void xeInstallCubeSourceHooks(Class dev) {
    if (!dev || dev != objc_lookUpClass("MTLIGAccelDevice")) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!enabled()) return;
        SEL sync = @selector(newLibraryWithSource:options:error:);
        SEL async = @selector(newLibraryWithSource:options:completionHandler:);
        Method a = class_getInstanceMethod(dev,sync), b = class_getInstanceMethod(dev,async);
        if (!a || !b) return;
        originalCompile = (Compile)method_getImplementation(a);
        originalCompileAsync = (CompileAsync)method_getImplementation(b);
        class_replaceMethod(dev,sync,(IMP)compile,method_getTypeEncoding(a));
        class_replaceMethod(dev,async,(IMP)compileAsync,method_getTypeEncoding(b));
    });
}
#else
__attribute__((constructor)) static void installCubeBridge() {
    @autoreleasepool {
        if (!enabled()) return;
        id<MTLDevice> target = nil;
        for (id<MTLDevice> device in MTLCopyAllDevices()) {
            if (!xepci::lookup(device.registryID).matches()) continue;
            if (target) return;
            target = device;
        }
        if (target) installForDevice(target);
    }
}
#endif
#ifdef XE_CUBE_OBSERVE
__attribute__((destructor)) static void finishCubeTrial() {
    fprintf(stderr,"cube reflections=%u writers=%u aliases=%u binds=%u\n",xeCubeReflections,xeCubeWriters,xeCubeViews,xeCubeBinds);
}
#endif
