#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
NS_ASSUME_NONNULL_BEGIN
// Published frames are immutable. All GPU writes finish before publication.
NS_SWIFT_SENDABLE
@interface XeFrame : NSObject
@property(readonly,nullable) CGImageRef before;
@property(readonly,nullable) CGImageRef after;
@property(readonly) NSString *message;
@property(readonly) double elapsedMS;
@end

FOUNDATION_EXPORT XeFrame *XeLoad(NSURL *_Nullable url, XeFrame *_Nullable previous, unsigned preset);
FOUNDATION_EXPORT CGImageRef _Nullable XeCompare(XeFrame *, float) CF_RETURNS_RETAINED;
// Check two GPU readbacks against the immutable built-in frame. No file access.
FOUNDATION_EXPORT BOOL XeCheckSplit(XeFrame *);
FOUNDATION_EXPORT int XeChecks(NSString *mode);
NS_ASSUME_NONNULL_END
