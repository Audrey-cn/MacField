#pragma once
#include <CoreFoundation/CFByteOrder.h>
#include <IOKit/IOKitLib.h>
#include <cstdint>
#include <cstring>

namespace xepci {
struct Chip {
    uint64_t entry=0;
    uint32_t vendor=0,product=0,revision=0,classCode=0;
    bool matches() const {
        return vendor==0x8086 && product==0xa780 && revision==4 && classCode==0x030000;
    }
};
inline bool field(io_registry_entry_t o,CFStringRef name,uint32_t &v) {
    auto data=IORegistryEntryCreateCFProperty(o,name,kCFAllocatorDefault,0);
    if (!data) return false;
    bool good=CFGetTypeID(data)==CFDataGetTypeID() && CFDataGetLength((CFDataRef)data)==4;
    if (good) {
        memcpy(&v,CFDataGetBytePtr((CFDataRef)data),sizeof(v));
        v=CFSwapInt32LittleToHost(v);
    }
    CFRelease(data);
    return good;
}
inline Chip lookup(uint64_t identifier) {
    if (!identifier) return {};
    auto node=IOServiceGetMatchingService(kIOMainPortDefault,IORegistryEntryIDMatching(identifier));
    while (node) {
        if (IOObjectConformsTo(node,"IOPCIDevice")) {
            Chip c;
            bool good=IORegistryEntryGetRegistryEntryID(node,&c.entry)==KERN_SUCCESS && field(node,CFSTR("vendor-id"),c.vendor) && field(node,CFSTR("device-id"),c.product) &&
                      field(node,CFSTR("revision-id"),c.revision) && field(node,CFSTR("class-code"),c.classCode);
            IOObjectRelease(node);
            return good?c:Chip{};
        }
        io_registry_entry_t parent=IO_OBJECT_NULL;
        auto status=IORegistryEntryGetParentEntry(node,kIOServicePlane,&parent);
        IOObjectRelease(node);
        if (status!=KERN_SUCCESS) return {};
        node=parent;
    }
    return {};
}
}
