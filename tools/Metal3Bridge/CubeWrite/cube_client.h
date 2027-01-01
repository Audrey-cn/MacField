#pragma once
#import <Metal/Metal.h>
#include <cstring>
#include <cstdio>

// An explicitly selected metallib must succeed on its own. Never fall back to MSL.
struct CubeLibrary {
    const char *path = nullptr;
    bool data = false;

    CubeLibrary(int &argc, char **argv) {
        if (argc>=4 && (!strcmp(argv[argc-2],"--metallib-url") ||
                        !strcmp(argv[argc-2],"--metallib-data"))) {
            data = !strcmp(argv[argc-2],"--metallib-data");
            path = argv[argc-1];
            argc -= 2;
        }
    }

    id<MTLLibrary> load(id<MTLDevice> gpu, const char *source, NSError **err) const {
        if (!path) return [gpu newLibraryWithSource:@(source) options:nil error:err];
        printf("library=%s\n",data ? "data" : "url");
        NSURL *url = [NSURL fileURLWithPath:@(path)];
        if (!data) return [gpu newLibraryWithURL:url error:err];
        NSData *bytes = [NSData dataWithContentsOfURL:url options:0 error:err];
        if (!bytes.length) return nil;
        dispatch_data_t contents = dispatch_data_create(bytes.bytes,bytes.length,
            dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        return [gpu newLibraryWithData:contents error:err];
    }
};
