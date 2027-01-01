// Intel 25G342: a compute write through a nonzero Cube view is flattened
// with base face 0. Give only that write slot an already flat six-face view.
// The application still owns and samples the original Cube. No copies.
#pragma once

static uint64_t xeCubeDevice;
static char xeCubeSlotsKey, xeCubeViewsKey, xeCubeFlatKey;
static void (*xeEndEncoding)(id, SEL);
static void (*xeSetPipeline)(id, SEL, id<MTLComputePipelineState>);
static void (*xeSetTexture)(id, SEL, id<MTLTexture>, NSUInteger);
static void (*xeSetTextures)(id, SEL, const id<MTLTexture> __unsafe_unretained *, NSRange);

#ifdef XE_CUBE_OBSERVE
static unsigned xeCubeReflections, xeCubeWriters, xeCubeBinds, xeCubeViews;
#define XE_CUBE_COUNT(k) ((void)__atomic_add_fetch(&k,1,__ATOMIC_RELAXED))
#else
#define XE_CUBE_COUNT(k) ((void)0)
#endif

// Inspected on the gated Intel image. The descriptor retains the actual
// specialized function. Library reflection alone can be nil even for Metal 3.
@protocol XeCubeEncoder
- (const char *)getCommandEncoder;
@end
@protocol XeCubeState
- (MTLComputePipelineDescriptor *)descriptor;
@end
@protocol XeCubeFunction
- (id)reflectionWithOptions:(NSUInteger)options;
@end

static NSIndexSet *xeCubeSlots(id<MTLComputePipelineState> pipeline) {
    if (!pipeline) return nil;
    NSIndexSet *known = objc_getAssociatedObject(pipeline,&xeCubeSlotsKey);
    if (known) return known;
    if (object_getClass(pipeline)!=objc_lookUpClass("MTLIGComputePipelineState") ||
        pipeline.device.registryID != xeCubeDevice || ![pipeline respondsToSelector:@selector(descriptor)])
        return nil;
    id<MTLFunction> fn = [(id<XeCubeState>)pipeline descriptor].computeFunction;
    if (![fn respondsToSelector:@selector(reflectionWithOptions:)]) return nil;
    id info = [(id<XeCubeFunction>)fn reflectionWithOptions:MTLPipelineOptionBindingInfo];
    if (![info respondsToSelector:@selector(bindings)]) return nil;
    XE_CUBE_COUNT(xeCubeReflections);
    NSMutableIndexSet *slots = [NSMutableIndexSet indexSet];
    for (id<MTLBinding> binding in [info bindings]) {
        if (binding.type != MTLBindingTypeTexture || binding.access != MTLBindingAccessWriteOnly)
            continue;
        id<MTLTextureBinding> tex = (id)binding;
        if (tex.textureType==MTLTextureTypeCube && tex.used && tex.arrayLength==1)
            [slots addIndex:tex.index];
    }
    if (slots.count) XE_CUBE_COUNT(xeCubeWriters);
    // Concurrent encoders may publish equivalent immutable sets. Cache empty
    // reader masks too. No shader names, resource IDs or process-wide PSO table.
    known = [slots copy];
    objc_setAssociatedObject(pipeline,&xeCubeSlotsKey,known,OBJC_ASSOCIATION_RETAIN);
    return known;
}

// The first qualifying view may be created AFTER setComputePipelineState:.
// initialize (0x1e399) clears this field. setKernel (0x1e4f2) stores the
// current PSO. Read it only during an active binding, never keep this pointer.
static NSIndexSet *xeCubeCurrent(id encoder) {
    const char *native = [(id<XeCubeEncoder>)encoder getCommandEncoder];
    if (!native) return nil;
    const void *state = nullptr;
    memcpy(&state,native+0x38,sizeof(state));
    return xeCubeSlots((__bridge id<MTLComputePipelineState>)state);
}

// An encoder can receive textures before its first PSO and keep them through
// a switch to a reader. Track only relevant views, never cache a replacement
// on the parent or modify the texture's resource ID.
static BOOL xeCubeShape(id<MTLTexture> t) {
    return t && t.textureType == MTLTextureTypeCube && t.parentRelativeSlice &&
           t.mipmapLevelCount == 1 &&
           t.pixelFormat == MTLPixelFormatRGBA16Float &&
           (t.usage & MTLTextureUsageShaderWrite) && t.storageMode == MTLStorageModePrivate;
}

static id<MTLTexture> xeCubeAlias(id<MTLTexture> t) {
    id<MTLTexture> flat = objc_getAssociatedObject(t,&xeCubeFlatKey);
    if (flat) return flat;
    // Parent and child may be used by multiple command encoders at once.
    // Never replace a published alias under an unretained command buffer.
    @synchronized (t) {
        flat = objc_getAssociatedObject(t,&xeCubeFlatKey);
        if (flat) return flat;
        id<MTLTexture> parent = t.parentTexture;
        if (parent.textureType != MTLTextureType2DArray && parent.textureType != MTLTextureTypeCubeArray)
            return nil;
        NSRange slices = NSMakeRange(t.parentRelativeSlice,6);
        NSRange mips = NSMakeRange(t.parentRelativeLevel,t.mipmapLevelCount);
        flat = [parent newTextureViewWithPixelFormat:t.pixelFormat textureType:MTLTextureType2DArray
                                             levels:mips slices:slices];
        if (!flat) return nil;
        // The sibling must live as long as the original even for command
        // buffers using unretained references. The parent does not own its views.
        objc_setAssociatedObject(t,&xeCubeFlatKey,flat,OBJC_ASSOCIATION_RETAIN);
        XE_CUBE_COUNT(xeCubeViews);
        return flat;
    }
}

static void xeCubeApply(id encoder, id<MTLTexture> view, NSUInteger i, NSIndexSet *writes) {
    id<MTLTexture> alias = [writes containsIndex:i] ? xeCubeAlias(view) : nil;
    if (alias) XE_CUBE_COUNT(xeCubeBinds);
    xeSetTexture(encoder,@selector(setTexture:atIndex:),alias ?: view,i);
}

static void xeCubePipeline(id encoder, SEL sel, id<MTLComputePipelineState> pipeline) {
    xeSetPipeline(encoder,sel,pipeline);
    NSDictionary *views = objc_getAssociatedObject(encoder,&xeCubeViewsKey);
    if (!views.count) return;
    NSIndexSet *writes = xeCubeSlots(pipeline);
    for (NSNumber *key in views)
        xeCubeApply(encoder,views[key],key.unsignedIntegerValue,writes);
}

static BOOL xeCubeTrack(id encoder, id<MTLTexture> t, NSUInteger i) {
    NSMutableDictionary *views = objc_getAssociatedObject(encoder,&xeCubeViewsKey);
    if (!xeCubeShape(t) || t.device.registryID != xeCubeDevice) {
        if (views) [views removeObjectForKey:@(i)];
        return NO;
    }
    if (!views) {
        views = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(encoder,&xeCubeViewsKey,views,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    views[@(i)] = t;
    return YES;
}

static void xeCubeTexture(id encoder, SEL sel, id<MTLTexture> texture, NSUInteger i) {
    if (xeCubeTrack(encoder,texture,i))
        xeCubeApply(encoder,texture,i,xeCubeCurrent(encoder));
    else
        xeSetTexture(encoder,sel,texture,i);
}

static void xeCubeTextures(id encoder, SEL sel, const id<MTLTexture> __unsafe_unretained *textures, NSRange range) {
    // Preserve the native bulk bind. Override only eligible writer slots.
    xeSetTextures(encoder,sel,textures,range);
    for (NSUInteger j=0; j<range.length; ++j) {
        NSUInteger i = range.location+j;
        if (xeCubeTrack(encoder,textures[j],i)) {
            NSIndexSet *writes = xeCubeCurrent(encoder);
            if ([writes containsIndex:i]) xeCubeApply(encoder,textures[j],i,writes);
        }
    }
}

static void xeCubeEnd(id encoder, SEL sel) {
    xeEndEncoding(encoder,sel);
    if (objc_getAssociatedObject(encoder,&xeCubeViewsKey))
        objc_setAssociatedObject(encoder,&xeCubeViewsKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
#undef XE_CUBE_COUNT
