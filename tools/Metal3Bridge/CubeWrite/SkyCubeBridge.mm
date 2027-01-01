// Explicit per-process Metal compatibility layer. Never install into a GPU bundle.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <sys/sysctl.h>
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

__attribute__((constructor)) static void installCubeBridge() {
    @autoreleasepool {
        char os[32]={}; size_t size=sizeof(os);
        const char *disabled = getenv("XE_CUBE_WRITE_DISABLE");
        if ((disabled && !strcmp(disabled,"1")) || sysctlbyname("kern.osversion",os,&size,NULL,0) ||
            strcmp(os,"25G342")) return;
        Class dev = Nil;
        for (id<MTLDevice> device in MTLCopyAllDevices()) {
            if (!xepci::lookup(device.registryID).matches()) continue;
            if (dev) return;
            dev = object_getClass(device);
            xeCubeDevice = device.registryID;
        }
        Class enc = objc_lookUpClass("MTLIGAccelComputeCommandEncoder");
        if (!dev || dev != objc_lookUpClass("MTLIGAccelDevice") || !enc) return;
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
    }
}
#ifdef XE_CUBE_OBSERVE
__attribute__((destructor)) static void finishCubeTrial() {
    fprintf(stderr,"cube reflections=%u writers=%u aliases=%u binds=%u\n",xeCubeReflections,xeCubeWriters,xeCubeViews,xeCubeBinds);
}
#endif
