#import <Metal/Metal.h>
#include <cstdio>
#include <cstring>

struct Pixel { _Float16 x,y,z,w; };
static Pixel expected(int slice, bool written) {
    return {(_Float16)(written ? 32+slice-6 : 1+slice),2,3,4};
}

static int check(const char *source,int index,Pixel actual,Pixel want) {
    if (!memcmp(&actual,&want,sizeof(Pixel))) return 0;
    printf("%s[%d] got %.1f %.1f %.1f %.1f expected %.1f %.1f %.1f %.1f\n",
           source,index,(double)actual.x,(double)actual.y,(double)actual.z,(double)actual.w,
           (double)want.x,(double)want.y,(double)want.z,(double)want.w);
    return 1;
}

int main(int argc,char **argv) {
    @autoreleasepool {
        setbuf(stdout,nullptr);
        bool swizzled = argc==3 && !strcmp(argv[2],"--swizzle");
        bool descriptor = argc==3 && !strcmp(argv[2],"--descriptor");
        if (argc!=2 && !swizzled && !descriptor) return 2;
        id<MTLDevice> gpu=nil;
        for (id<MTLDevice> d in MTLCopyAllDevices())
            if ([d.name containsString:@"Intel"]) { if (gpu) return 3; gpu=d; }
        if (!gpu) return 3;
        printf("gpu=%s\n",gpu.name.UTF8String);
        NSError *error=nil;
        NSURL *url=[NSURL fileURLWithPath:@(argv[1])];
        id<MTLLibrary> lib=[gpu newLibraryWithURL:url error:&error];
        if (!lib) { NSLog(@"%@",error); return 4; }
        auto desc=[MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                       size:1 mipmapped:NO];
        desc.textureType=MTLTextureTypeCubeArray;
        desc.arrayLength=2;
        desc.storageMode=MTLStorageModePrivate;
        desc.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite|MTLTextureUsagePixelFormatView;
        auto array=[gpu newTextureWithDescriptor:desc];
        id<MTLTexture> view=nil;
        NSRange mip=NSMakeRange(0,1), faces=NSMakeRange(6,6);
        if (descriptor) {
            if (@available(macOS 26.0,*)) {
                if (![array respondsToSelector:@selector(newTextureViewWithDescriptor:)]) return 5;
                auto vd=[MTLTextureViewDescriptor new];
                vd.pixelFormat=desc.pixelFormat;
                vd.textureType=MTLTextureTypeCube;
                vd.levelRange=mip;
                vd.sliceRange=faces;
                @try {
                    view=[array newTextureViewWithDescriptor:vd];
                } @catch (NSException *ex) {
                    fprintf(stderr,"descriptor unavailable: %s\n",ex.name.UTF8String);
                    return 5;
                }
            }
        } else if (swizzled) {
            view=[array newTextureViewWithPixelFormat:desc.pixelFormat textureType:MTLTextureTypeCube
                                                levels:mip slices:faces swizzle:MTLTextureSwizzleChannelsDefault];
        } else {
            view=[array newTextureViewWithPixelFormat:desc.pixelFormat textureType:MTLTextureTypeCube
                                                levels:mip slices:faces];
        }
        auto raw=[gpu newBufferWithLength:12*256 options:MTLResourceStorageModeShared];
        auto out=[gpu newBufferWithLength:6*sizeof(Pixel) options:MTLResourceStorageModeShared];
        auto queue=[gpu newCommandQueue];
        if (!view || !raw || !out || !queue) return 5;
        Pixel *pixels=(Pixel *)raw.contents;
        for (int i=0;i<12;i++) pixels[i*32]=expected(i,false);
        int total=0;
        for (int step=0;step<3;step++) {
            bool writing=step==1;
            auto constants=[MTLFunctionConstantValues new];
            [constants setConstantValue:&writing type:MTLDataTypeBool atIndex:0];
            auto fn=[lib newFunctionWithName:@"special" constantValues:constants error:&error];
            if (!fn) { NSLog(@"%@",error); return 6; }
            auto pso=[gpu newComputePipelineStateWithFunction:fn error:&error];
            if (!pso) { NSLog(@"%@",error); return 7; }
            auto cmd=[queue commandBuffer];
            if (!step) {
                auto upload=[cmd blitCommandEncoder];
                for (int i=0;i<12;i++)
                    [upload copyFromBuffer:raw sourceOffset:i*256 sourceBytesPerRow:256 sourceBytesPerImage:256
                                sourceSize:MTLSizeMake(1,1,1) toTexture:array destinationSlice:i
                          destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
                [upload endEncoding];
            }
            memset(out.contents,0,out.length);
            auto enc=[cmd computeCommandEncoder];
            [enc setComputePipelineState:pso];
            [enc setTexture:view atIndex:0];
            [enc setBuffer:out offset:0 atIndex:0];
            [enc dispatchThreads:MTLSizeMake(6,1,1) threadsPerThreadgroup:MTLSizeMake(6,1,1)];
            [enc endEncoding];
            auto readback=[cmd blitCommandEncoder];
            for (int i=0;i<12;i++)
                [readback copyFromTexture:array sourceSlice:i sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                               sourceSize:MTLSizeMake(1,1,1) toBuffer:raw destinationOffset:i*256
                    destinationBytesPerRow:256 destinationBytesPerImage:256];
            [readback endEncoding];
            [cmd commit];
            [cmd waitUntilCompleted];
            if (cmd.status!=MTLCommandBufferStatusCompleted) { NSLog(@"%@",cmd.error); return 8; }
            int failures=0;
            for (int i=0;i<12;i++) failures+=check("slice",i,pixels[32*i],expected(i,step>0 && i>=6));
            for (int i=0;i<6;i++) failures+=check("out",i,((Pixel *)out.contents)[i],expected(i+6,step>0));
            printf("step=%d writing=%d errors=%d/18\n",step,writing,failures);
            total+=failures;
        }
        printf("total=%d/54\n",total);
        return total ? 1 : 0;
    }
}
