#pragma once
#include "Topology.h"
#import "../Metal3Bridge/Studio/Frame.h"

// A session owns its independent LAN display until invalidation or deallocation.
@interface XeLANDesktop : NSObject
@property(class, nonatomic, readonly) BOOL available;
@property(nonatomic, readonly) uint32_t displayID;
- (nullable instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height;
- (nonnull instancetype)init NS_UNAVAILABLE;
- (void)invalidate;
@end
