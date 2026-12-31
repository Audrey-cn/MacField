#pragma once

#include <Headers/kern_patcher.hpp>
#include <IOKit/IORegistryEntry.h>
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <kern/task.h>
#include <i386/cpuid.h>
#include <i386/proc_reg.h>

namespace XeHFI {

static const volatile uint8_t *gLiveTable = nullptr;
static bool gItdSupported = false;
static inline const volatile uint8_t *liveTable() { return gLiveTable; }
static inline bool itdSupported() { return gItdSupported; }

static bool probe(KernelPatcher &patcher, IORegistryEntry *gpu, bool enableTable = false) {
    uint32_t regs[4];
    do_cpuid(0, regs);
    const uint32_t maxLeaf = regs[eax];
    if (maxLeaf < 6 || regs[ebx] != 0x756e6547 || regs[edx] != 0x49656e69 ||
        regs[ecx] != 0x6c65746e) return false; // GenuineIntel

    do_cpuid(1, regs);
    if ((regs[ecx] & (1u << 31)) || !(regs[edx] & (1u << 5))) return false;

    do_cpuid(6, regs);
    const bool supported = (regs[eax] & (1u << 19)) != 0;
    const bool itd = (regs[eax] & (1u << 23)) != 0;
    const uint32_t caps = supported ? regs[edx] & 0xf : 0;
    const uint32_t pages = supported ? ((regs[edx] >> 8) & 0xf) + 1 : 0;

    // Core type describes the logical CPU executing this snapshot.
    uint32_t coreType = 0;
    if (maxLeaf >= 7) {
        do_cpuid(7, regs);
        if ((regs[edx] & (1u << 15)) && maxLeaf >= 0x1a) {
            do_cpuid(0x1a, regs);
            coreType = regs[eax] >> 24; // 0x40 P-core, 0x20 E-core
        }
    }

    uint64_t ptr = 0, config = 0;
    IOBufferMemoryDescriptor *table = nullptr;
    decltype(&rdmsr_carefully) read = nullptr;
    auto snapshot = [&]() {
        uint32_t lo, hi;
        if (read(0x17d0, &lo, &hi)) return false;
        const uint64_t pointer = (static_cast<uint64_t>(hi) << 32) | lo;
        if (read(0x17d1, &lo, &hi)) return false;
        ptr = pointer;
        config = (static_cast<uint64_t>(hi) << 32) | lo;
        return true;
    };
    if (supported) {
        // XNU declares this routine but may omit it from the kext KPI.
        read = reinterpret_cast<decltype(&rdmsr_carefully)>(
            patcher.solveSymbol(KernelPatcher::KernelID, "_rdmsr_carefully"));
        if (read) {
            if (!snapshot()) return false;
        } else {
            patcher.clearError();
            if (enableTable) {
                SYSLOG("igfx", "HFI activation refused: missing _rdmsr_carefully");
                return false;
            }
            ptr = rdmsr64(0x17d0);
            config = rdmsr64(0x17d1);
        }
    }

    if (enableTable && supported && ptr == 0) {
        // XNU osfmk/x86_64/locore.s passes the full value in RSI.
        using WriteMSR = int (*)(uint32_t, uint64_t);
        auto write = reinterpret_cast<WriteMSR>(
            patcher.solveSymbol(KernelPatcher::KernelID, "_wrmsr_carefully"));
        if (!write) {
            patcher.clearError();
            SYSLOG("igfx", "HFI activation refused: missing _wrmsr_carefully");
            return false;
        }
        const IOByteCount size = pages * 4096;
        table = IOBufferMemoryDescriptor::inTaskWithPhysicalMask(
            kernel_task, kIODirectionInOut | kIOMemoryPhysicallyContiguous,
            size, 0x0000FFFFFFFFF000ULL);
        if (!table || table->prepare() != kIOReturnSuccess) {
            if (table) table->release();
            SYSLOG("igfx", "HFI table allocation or preparation failed");
            return false;
        }
        IOByteCount segLen = 0;
        const uint64_t physAddr = table->getPhysicalSegment(0, &segLen);
        void *bytes = table->getBytesNoCopy();
        if (!bytes || !physAddr || (physAddr & 0xfff) || segLen < size) {
            table->complete();
            table->release();
            SYSLOG("igfx", "HFI invalid physical segment");
            return false;
        }
        bzero(bytes, size);
        if (!snapshot() || ptr || write(0x17d0, physAddr | 1ULL)) {
            table->complete();
            table->release();
            SYSLOG("igfx", "HFI pointer installation failed or already owned");
            return false;
        }
        // Hardware owns this address for the kernel lifetime, even on partial failure.
        if (write(0x17d1, 1ULL))
            SYSLOG("igfx", "HFI config write failed");
        IODelay(5000);
        if (!snapshot() || ptr != (physAddr | 1ULL)) {
            SYSLOG("igfx", "HFI pointer readback failed or changed");
            return false;
        }
    }

    const bool enabled = (config & 1u) != 0;
    gpu->setProperty("XeHFIEnabled", enabled);
    gpu->setProperty("XeHFICaps", caps, 32);
    gpu->setProperty("XeITDSupported", itd);
    gpu->setProperty("XeHFIPtr", ptr, 64);
    gpu->setProperty("XeHFIConfig", config, 64);
    gpu->setProperty("XeHybridCoreType", coreType, 32);
    if (table && enabled) {
        const volatile uint8_t *live = static_cast<const uint8_t *>(table->getBytesNoCopy());
        gLiveTable = live;
        gItdSupported = itd;
        uint8_t head[128];
        for (size_t i = 0; i < sizeof(head); ++i) head[i] = live[i];
        uint64_t timestamp;
        memcpy(&timestamp, head, sizeof(timestamp));
        gpu->setProperty("XeHFITimestamp", timestamp, 64);
        gpu->setProperty("XeHFITableHead", head, sizeof(head));
        SYSLOG("igfx", "HFI timestamp=%llu changed=%u/%u", timestamp, head[8], head[9]);
        if (caps == 3)
            SYSLOG("igfx", "HFI perf/ee rows 0-2: %u/%u %u/%u %u/%u",
                   head[16], head[17], head[18], head[19], head[20], head[21]);
        else if (itd)
            SYSLOG("igfx", "HFI class bytes: %u %u %u %u", head[16], head[17], head[18], head[19]);
    }
    SYSLOG("igfx", "HFI supported=%u enabled=%u caps=%x pages=%u ITD=%u core=%02x ptr=%llx config=%llx",
           supported, enabled, caps, pages, itd, coreType, ptr, config);
    return true;
}

} // namespace XeHFI
