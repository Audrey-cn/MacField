#pragma once
// Read-only GT engine presence probe. Publishes MI_MODE / RING_CTL / CSB pointer for each of the
// six donor command-streamer IDs so an engine that does not exist (reads 0 or all-ones) can be told
// apart from one that is simply idle. Never writes engine registers. Forcewake is requested and released.
#include <Headers/kern_util.hpp>
#include <IOKit/IOLib.h>
#include <libkern/c++/OSData.h>

namespace TGLEngineProbe {

static inline uint32_t rd(volatile uint8_t *mmio, uint32_t reg) {
    return *reinterpret_cast<volatile uint32_t *>(mmio + reg);
}

struct Record {
    uint32_t magic;       // 'ENG1'
    uint32_t wake;        // bit0 render forcewake ack, bit1 media ack
    uint32_t fuse9140;    // GEN11_GT_VEBOX_VDBOX_DISABLE
    uint32_t ccsFuse;     // 0x9134 (compute slice enable on parts that have CCS)
    struct Engine { uint32_t base, ctl, head, mi_mode, csb_ptr; } e[6];
};

static inline void run(volatile uint8_t *mmio, uint64_t barSize) {
    if (!mmio || barSize < 0x1000000ULL) return;
    // Render and media forcewake, same handshake as the HuC probe.
    auto wake = [&](uint32_t req, uint32_t ack, bool on) {
        *reinterpret_cast<volatile uint32_t *>(mmio + req) = on ? 0x00010001u : 0x00010000u;
        (void)rd(mmio, req);
        if (!on) return true;
        for (int i = 0; i < 5000; ++i) { if (rd(mmio, ack) & 1u) return true; IODelay(10); }
        return false;
    };
    Record r {};
    r.magic = 0x31474E45u;
    const bool fwR = wake(0xA278, 0x0D84, true);
    const bool fwM = wake(0xA540, 0x0D50, true);
    r.wake = (fwR ? 1u : 0u) | (fwM ? 2u : 0u);
    // Donor kIGHwCsDesc order: RCS, CCS, BCS, VCS0, VCS2, VECS0.
    static const uint32_t bases[6] = {0x2000, 0x1A000, 0x22000, 0x1C0000, 0x1D0000, 0x1C8000};
    if (fwR) {
        r.fuse9140 = rd(mmio, 0x9140);
        r.ccsFuse = rd(mmio, 0x9134);
        for (unsigned i = 0; i < 6; ++i) {
            const uint32_t b = bases[i];
            r.e[i] = {b, rd(mmio, b + 0x3C), rd(mmio, b + 0x34), rd(mmio, b + 0x9C), rd(mmio, b + 0x3A0)};
        }
    }
    if (fwM) wake(0xA540, 0x0D50, false);
    if (fwR) wake(0xA278, 0x0D84, false);
    if (auto d = OSData::withBytes(&r, sizeof(r))) {
        IORegistryEntry::getRegistryRoot()->setProperty("TGLEngineProbe", d);
        d->release();
    }
}

} // namespace TGLEngineProbe
