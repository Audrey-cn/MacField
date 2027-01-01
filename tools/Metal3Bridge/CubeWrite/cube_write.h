// Intel 25G342: a compute write through a nonzero Cube view is flattened
// with base face 0. Give only that write slot an already flat six-face view.
// The application still owns and samples the original Cube. No copies.
#pragma once

static uint64_t xeCubeDevice;
static char xeCubeSlotsKey, xeCubeCurrentKey, xeCubeViewsKey, xeCubeFlatKey;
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

static void xeCubeReflect(id<MTLComputePipelineState> pipeline, MTLComputePipelineReflection *info) {
    if (!info || pipeline.device.registryID != xeCubeDevice) return;
    XE_CUBE_COUNT(xeCubeReflections);
    NSMutableIndexSet *slots = nil;
    for (id<MTLBinding> binding in info.bindings) {
        if (binding.type != MTLBindingTypeTexture || binding.access != MTLBindingAccessWriteOnly)
            continue;
        id<MTLTextureBinding> tex = (id)binding;
        if (tex.textureType != MTLTextureTypeCube || !tex.used || tex.arrayLength != 1) continue;
        if (!slots) slots = [NSMutableIndexSet indexSet];
        [slots addIndex:tex.index];
    }
    if (slots) {
        XE_CUBE_COUNT(xeCubeWriters);
        objc_setAssociatedObject(pipeline,&xeCubeSlotsKey,slots,OBJC_ASSOCIATION_COPY);
    }
}

// An encoder can receive textures before its first PSO and keep them through
// a switch to a reader. Track only relevant views, never cache a replacement
// on the parent or modify the texture's resource ID.
static BOOL xeCubeCandidate(id<MTLTexture> t) {
    return t && t.textureType == MTLTextureTypeCube && t.parentRelativeSlice &&
           t.device.registryID == xeCubeDevice && t.mipmapLevelCount == 1 &&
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
    NSIndexSet *writes = objc_getAssociatedObject(pipeline,&xeCubeSlotsKey);
    NSIndexSet *old = objc_getAssociatedObject(encoder,&xeCubeCurrentKey);
    if (old == writes) return;
    NSDictionary *views = objc_getAssociatedObject(encoder,&xeCubeViewsKey);
    for (NSNumber *key in views) {
        NSUInteger i = key.unsignedIntegerValue;
        if ([old containsIndex:i] != [writes containsIndex:i])
            xeCubeApply(encoder,views[key],i,writes);
    }
    objc_setAssociatedObject(encoder,&xeCubeCurrentKey,writes,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL xeCubeTrack(id encoder, id<MTLTexture> t, NSUInteger i) {
    NSMutableDictionary *views = objc_getAssociatedObject(encoder,&xeCubeViewsKey);
    if (!xeCubeCandidate(t)) {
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
        xeCubeApply(encoder,texture,i,objc_getAssociatedObject(encoder,&xeCubeCurrentKey));
    else
        xeSetTexture(encoder,sel,texture,i);
}

static void xeCubeTextures(id encoder, SEL sel, const id<MTLTexture> __unsafe_unretained *textures, NSRange range) {
    // Batch bindings without Cube writers retain the native bulk path.
    NSIndexSet *writes = objc_getAssociatedObject(encoder,&xeCubeCurrentKey);
    if ([writes intersectsIndexesInRange:range]) {
        for (NSUInteger j=0; j<range.length; ++j)
            xeCubeTexture(encoder,@selector(setTexture:atIndex:),textures[j],range.location+j);
        return;
    }
    xeSetTextures(encoder,sel,textures,range);
    for (NSUInteger j=0; j<range.length; ++j) xeCubeTrack(encoder,textures[j],range.location+j);
}

static void xeCubeEnd(id encoder, SEL sel) {
    xeEndEncoding(encoder,sel);
    objc_setAssociatedObject(encoder,&xeCubeViewsKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(encoder,&xeCubeCurrentKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
#undef XE_CUBE_COUNT
