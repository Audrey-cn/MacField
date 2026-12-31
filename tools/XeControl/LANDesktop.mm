#import "StudioBridge.h"
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

// One identity across all LAN sessions, distinct from the retired local and
// streaming products. Never claim an existing screen, even after a crash.
namespace {
constexpr uint32_t vendor = 0x5845, product = 3, serial = 33;

bool identityAvailable(CGDirectDisplayID owned = 0) {
    CGDirectDisplayID ids[64];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(64, ids, &count) != kCGErrorSuccess || !count || count == 64) return false;
    bool found = false;
    for (uint32_t i = 0; i < count; ++i) {
        const auto d = ids[i];
        if (CGDisplayVendorNumber(d) != vendor || CGDisplayModelNumber(d) != product) continue;
        if (d != owned || found || CGDisplaySerialNumber(d) != serial) return false;
        found = true;
    }
    return !owned || found;
}

bool independent(CGDirectDisplayID d) {
    return d && CGDisplayIsOnline(d) && CGDisplayIsActive(d) && !CGDisplayIsMain(d) &&
        !CGDisplayIsInMirrorSet(d) && CGDisplayMirrorsDisplay(d) == kCGNullDirectDisplay;
}

// Close the race between checking the online inventory and registration.
struct Lease {
    int fd = -1;
    bool acquire(NSString *path) {
        fd = open(path.fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0) return true;
        release();
        return false;
    }
    void release() {
        if (fd >= 0) close(fd);
        fd = -1;
    }
    ~Lease() { release(); }
};
}
// Runtime-only compatibility surface. No private headers, CGS mode writes or
// permanent display configuration. Missing classes disable only this path.
@protocol XeDescriptor <NSObject>
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) uint32_t vendorID, productID, serialNum, maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint whitePoint, redPrimary, greenPrimary, bluePrimary;
@end
@protocol XeVirtualMode <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)rate;
@end
@protocol XeSettings <NSObject>
@property(nonatomic) uint32_t hiDPI;
@property(nonatomic, copy) NSArray *modes;
@end
@protocol XeScreen <NSObject>
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

@implementation XeLANDesktop {
    Lease _lease;
    id<XeScreen> _screen;
    dispatch_queue_t _queue;
}
+ (BOOL)available {
    NSDictionary *requirements = @{
        @"CGVirtualDisplayDescriptor": @[@"setName:",@"setQueue:",@"setVendorID:",@"setProductID:",
            @"setSerialNum:",@"setMaxPixelsWide:",@"setMaxPixelsHigh:",@"setSizeInMillimeters:",
            @"setWhitePoint:",@"setRedPrimary:",@"setGreenPrimary:",@"setBluePrimary:"],
        @"CGVirtualDisplaySettings": @[@"setHiDPI:",@"setModes:"],
        @"CGVirtualDisplayMode": @[@"initWithWidth:height:refreshRate:"],
        @"CGVirtualDisplay": @[@"initWithDescriptor:",@"displayID",@"applySettings:"]
    };
    for (NSString *name in requirements) {
        Class cls = NSClassFromString(name);
        for (NSString *method in requirements[name])
            if (![cls instancesRespondToSelector:NSSelectorFromString(method)]) return NO;
    }
    return YES;
}
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height {
    self = [super init];
    if (!self || !width || !height || width > 2560 || height > 1600 ||
        !NSThread.isMainThread || !XeLANDesktop.available) return nil;
    @autoreleasepool {
        @try {
            NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/XeControl"];
            if (![NSFileManager.defaultManager createDirectoryAtPath:directory
                    withIntermediateDirectories:YES attributes:nil error:nil] ||
                !_lease.acquire([directory stringByAppendingPathComponent:@"lan-desktop.lock"]) ||
                !identityAvailable()) return nil;

            id<XeDescriptor> desc = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
            id<XeSettings> settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
            id mode = [(id<XeVirtualMode>)[NSClassFromString(@"CGVirtualDisplayMode") alloc]
                       initWithWidth:width height:height refreshRate:60.0];
            if (!desc || !settings || !mode) return nil;
            _queue = dispatch_queue_create("com.xecontrol.lan-desktop", DISPATCH_QUEUE_SERIAL);
            desc.queue = _queue;
            desc.name = @"XeControl LAN";
            desc.vendorID = vendor;
            desc.productID = product;
            desc.serialNum = serial;
            // Fixed panel geometry and sRGB/D65 primaries across resolutions.
            desc.maxPixelsWide = 2560;
            desc.maxPixelsHigh = 1600;
            desc.sizeInMillimeters = CGSizeMake(512, 320);
            desc.whitePoint = CGPointMake(0.3127, 0.3290);
            desc.redPrimary = CGPointMake(0.640, 0.330);
            desc.greenPrimary = CGPointMake(0.300, 0.600);
            desc.bluePrimary = CGPointMake(0.150, 0.060);
            settings.hiDPI = 0;
            settings.modes = @[mode];
            _screen = [(id<XeScreen>)[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:desc];
            // Success precedes WindowServer registration. Only the validated
            // getter may expose this ID to the capture session.
            if (!_screen.displayID || ![_screen applySettings:settings]) {
                [self invalidate];
                return nil;
            }
        } @catch (NSException *) {
            [self invalidate];
            return nil;
        }
    }
    return self;
}
- (uint32_t)displayID {
    CGDirectDisplayID d = _screen.displayID;
    return independent(d) && identityAvailable(d) ? d : 0;
}
- (void)invalidate {
    @autoreleasepool {
        _screen = nil;
        _queue = nil;
    }
    _lease.release();
}
- (void)dealloc {
    _screen = nil;
    _queue = nil;
}
@end
