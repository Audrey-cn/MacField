#pragma once
#include <IOKit/IORegistryEntry.h>
#include <IOKit/IOBufferMemoryDescriptor.h>
#include <libkern/OSAtomic.h>
#include <kern/clock.h>
#include "kern_huc_fw_blobs.hpp"

namespace TGLHuCAuth {

static inline uint32_t rd32(volatile uint8_t *mmio, uint32_t reg) {
    return *reinterpret_cast<volatile uint32_t *>(mmio + reg);
}
static inline void wr32(volatile uint8_t *mmio, uint32_t reg, uint32_t val) {
    *reinterpret_cast<volatile uint32_t *>(mmio + reg) = val;
}
static inline uint64_t rd64(volatile uint8_t *mmio, uint32_t reg) {
    return *reinterpret_cast<volatile uint64_t *>(mmio + reg);
}
static inline void wr64(volatile uint8_t *mmio, uint32_t reg, uint64_t val) {
    *reinterpret_cast<volatile uint64_t *>(mmio + reg) = val;
}

static bool forceWakeDomain(volatile uint8_t *mmio, uint32_t reqReg, uint32_t ackReg, bool enable) {
    wr32(mmio, reqReg, enable ? 0x00010001u : 0x00010000u);
    (void)rd32(mmio, reqReg);
    if (!enable) return true;
    for (int i = 0; i < 5000; i++) {
        if ((rd32(mmio, ackReg) & 1u) != 0) return true;
        IODelay(10);
    }
    return false;
}

static bool waitDmaDone(volatile uint8_t *mmio) {
    for (int i = 0; i < 10000; i++) {
        if ((rd32(mmio, 0xC314) & 1u) == 0) return true;
        IODelay(10);
    }
    return false;
}

constexpr uint32_t kGgttBase = 0xFE300000u;
constexpr uint32_t kTotalBuf = 0x910000u;
constexpr uint32_t kGgttPages = kTotalBuf / 4096u;
constexpr uint32_t kPteBase = 0x800000u + 8u * (kGgttBase >> 12);
constexpr uint32_t kCtbOff = 0x819000u;
constexpr uint32_t kRsaOff = 0x81F000u;
constexpr uint32_t kHucOff = 0x820000u;
constexpr uint32_t kGucOff = kHucOff + 0x94000u;
static_assert(kGgttBase + kTotalBuf < 0xFEE00000u, "GuC address limit");
static_assert(kTglHuCFWSize == 0x8FF40u + 256u && kGucOff + kTglGuC70FWSize <= kTotalBuf,
              "Firmware staging layout");

static uint32_t sendHxg(volatile uint8_t *mmio, const uint32_t *words, uint32_t count) {
    bool resend = true;
    for (unsigned poll = 0; poll < 2000; ++poll) {
        if (resend) {
            for (uint32_t i = 0; i < count; ++i)
                wr32(mmio, 0x190240 + 4 * i, words[i]);
            (void)rd32(mmio, 0x190240 + 4 * (count - 1));
            wr32(mmio, 0x1901F0, 1);
            resend = false;
        }
        const uint32_t response = rd32(mmio, 0x190240);
        if (response & 0x80000000u) {
            const uint32_t type = (response >> 28) & 7u;
            if (type == 5) resend = true;
            else if (type != 3) return response;
        }
        IODelay(100);
    }
    return 0;
}

static bool enableCtb(volatile uint8_t *mmio, uint32_t &status) {
    constexpr uint32_t base = kGgttBase + kCtbOff;
    const uint32_t config[][2] = {
        {0x09060002, base + 0x800}, {0x09050002, base + 0x2000}, {0x09070001, 0x4000},
        {0x09030002, base}, {0x09020002, base + 0x1000}, {0x09040001, 0x1000}
    };
    for (const auto &entry : config) {
        const uint32_t request[] = {0x0508, entry[0], entry[1], 0};
        status = sendHxg(mmio, request, 4);
        if (status != 0xF0000001u) return false;
    }
    const uint32_t enable[] = {0x4509, 1};
    status = sendHxg(mmio, enable, 2);
    return status == 0xF0000000u;
}

static uint32_t authenticate(volatile uint8_t *mmio, uint8_t *ctb) {
    auto *tx = reinterpret_cast<volatile uint32_t *>(ctb);
    auto *rx = reinterpret_cast<volatile uint32_t *>(ctb + 0x800);
    auto *request = reinterpret_cast<volatile uint32_t *>(ctb + 0x1000);
    auto *ring = reinterpret_cast<volatile uint32_t *>(ctb + 0x2000);
    request[0] = (1u << 16) | 2u;
    request[1] = 0x4000u;
    request[2] = kGgttBase + kRsaOff;
    __sync_synchronize();
    tx[1] = 3;
    __sync_synchronize();
    wr32(mmio, 0x1901F0, 1);

    constexpr uint32_t mask = 0x4000 / 4 - 1;
    for (unsigned poll = 0; poll < 2000; ++poll) {
        const uint32_t head = rx[0], tail = rx[1];
        if (head > mask || tail > mask) break;
        if (head != tail) {
            __sync_synchronize();
            const uint32_t header = ring[head];
            const uint32_t length = header & 0xffu;
            if (length >= ((tail - head) & mask)) break;
            const uint32_t response = ring[(head + 1) & mask];
            __sync_synchronize();
            rx[0] = (head + 1 + length) & mask;
            if (length && (header >> 16) == 1 && (header & 0xf00u) == 0 &&
                (response & 0x80000000u) && ((response >> 28) & 7u) != 3)
                return response;
        }
        IODelay(100);
    }
    return 0;
}

static void runProbeAndOptionalAuth(volatile uint8_t *mmio, uint64_t barSize, bool doAuth) {
    if (!mmio || barSize < 0x1000000ULL) return;

    // 1. ForceWake Render + GT + Media VDBOX0 so GT exits RC6
    const bool fwRender = forceWakeDomain(mmio, 0xA278, 0x0D84, true);
    const bool fwGT     = forceWakeDomain(mmio, 0xA188, 0x130044, true);
    const bool fwMedia  = forceWakeDomain(mmio, 0xA540, 0x0D50, true);

    uint32_t probe[17] {};
    probe[0] = (fwRender ? 1u : 0u) | (fwGT ? 2u : 0u) | (fwMedia ? 4u : 0u) | (doAuth ? 0x100u : 0u);
    probe[1] = rd32(mmio, 0xC000);   // GUC_STATUS before
    probe[2] = rd32(mmio, 0xC050);   // GUC_WOPCM_SIZE before
    probe[3] = rd32(mmio, 0xC340);   // DMA_GUC_WOPCM_OFFSET before
    probe[4] = rd32(mmio, 0xD3B0);   // HUC_STATUS2 before
    probe[5] = rd32(mmio, 0xC314);   // DMA_CTRL before
    probe[6] = rd32(mmio, 0xC064);   // GUC_SHIM_CONTROL before
    probe[7] = rd32(mmio, 0x145998); // RP_STATE_CAP

    for (uint32_t i = 0; i < kGgttPages; ++i)
        if (rd64(mmio, kPteBase + i * 8) & 1ULL) ++probe[8];

    static IOBufferMemoryDescriptor *persistent = nullptr;
    if (doAuth && fwRender && fwGT && fwMedia && !persistent) {
        if (!(probe[2] & 1u)) wr32(mmio, 0xC050, 0x163000u);
        probe[9] = rd32(mmio, 0xC050);
        if ((probe[9] & 1u) && !(probe[3] & 1u)) wr32(mmio, 0xC340, 0x94002u);
        probe[10] = rd32(mmio, 0xC340);

        IOBufferMemoryDescriptor *buf = nullptr;
        if (probe[9] == 0x163001u && probe[10] == 0x94003u) {
            buf = IOBufferMemoryDescriptor::inTaskWithOptions(kernel_task,
                kIODirectionInOut | kIOMemoryKernelUserShared | kIOMemoryMapperNone,
                kTotalBuf, 4096);
        }
        if (buf && buf->prepare(kIODirectionInOut) == kIOReturnSuccess) {
            auto *dst = static_cast<uint8_t *>(buf->getBytesNoCopy());
            static uint64_t savedPtes[kGgttPages];
            uint32_t mapped = 0;
            for (; dst && mapped < kGgttPages; ++mapped) {
                IOByteCount length = 0;
                const addr64_t phys = buf->getPhysicalSegment(mapped * 4096u, &length, 0);
                if (!phys || (phys & 0xfffu) || length < 4096) break;
                const uint32_t reg = kPteBase + mapped * 8;
                savedPtes[mapped] = rd64(mmio, reg);
                wr64(mmio, reg, phys | 1ULL);
            }
            if (mapped == kGgttPages) {
                bzero(dst, kTotalBuf);
                memcpy(dst + kHucOff, kTglHuCFW, kTglHuCFWSize);
                memcpy(dst + kRsaOff, kTglHuCFW + 0x8FF40, 256);
                memcpy(dst + kGucOff, kTglGuC70FW, kTglGuC70FWSize);
                __sync_synchronize();
                (void)rd64(mmio, kPteBase + (mapped - 1) * 8);
                wr32(mmio, 0xCEE8, 1);
                (void)rd32(mmio, 0xCEE8);

                // 4. DMA upload HuC (size = file - 256B RSA sig, offset 0 -> WOPCM 0)
                wr32(mmio, 0xC300, kGgttBase + kHucOff);
                wr32(mmio, 0xC304, 0u);
                wr32(mmio, 0xC308, 0u);
                wr32(mmio, 0xC30C, 7u << 16); // DMA_ADDRESS_SPACE_WOPCM
                wr32(mmio, 0xC310, static_cast<uint32_t>(kTglHuCFWSize - 256u));
                wr32(mmio, 0xC314, (0x0201u << 16) | 0x0201u); // HUC_UKERNEL(bit9) | START_DMA(bit0)
                const bool hucDmaOK = waitDmaDone(mmio);
                wr32(mmio, 0xC314, 0x0200u << 16); // Disable HUC_UKERNEL after DMA (exact i915 uc_fw_xfer)

                // CSS private_data occupies the first 0x801000 bytes.
                constexpr uint32_t kLogOff = 0x810000, kAdsOff = 0x814000;
                constexpr uint32_t kPolOff = 0x816000, kSysOff = 0x817000;
                constexpr uint32_t nullCapGgtt = kGgttBase + 0x818000;
                constexpr uint32_t logGgtt = kGgttBase + kLogOff;
                constexpr uint32_t adsGgtt = kGgttBase + kAdsOff;

                // struct guc_ads offsets (GUC_MAX_ENGINE_CLASSES=16, GUC_MAX_INSTANCES_PER_CLASS=32):
                // 0x1004: scheduler_policies, 0x1008: gt_system_info, 0x1094: private_data
                // 0x109C: capture_instance[2][16] (32 u32s), 0x111C: capture_class[2][16] (32 u32s), 0x119C: capture_global[2] (2 u32s)
                auto *adsU32 = reinterpret_cast<uint32_t *>(dst + kAdsOff);
                adsU32[0x1004u / 4u] = kGgttBase + kPolOff;
                adsU32[0x1008u / 4u] = kGgttBase + kSysOff;
                adsU32[0x1094u / 4u] = kGgttBase;
                for (uint32_t i = 0; i < 66u; i++) {
                    adsU32[0x109Cu / 4u + i] = nullCapGgtt;
                }

                // struct guc_policies: [16] dpc_promote_time, [17] is_valid, [18] max_num_work_items
                auto *polU32 = reinterpret_cast<uint32_t *>(dst + kPolOff);
                polU32[16] = 500000u;
                polU32[17] = 1u;
                polU32[18] = 15u;

                // struct guc_gt_system_info: mapping_table[16][32] (512B = 0x200), engine_enabled_masks[16] @ 0x200,
                // generic_gt_sysinfo[16] @ 0x240
                auto *mapping = dst + kSysOff;
                memset(mapping, 0x20, 512);
                const uint32_t fuse = rd32(mmio, 0x9140);
                const uint32_t vcsMask = (~fuse) & 5u;
                const uint32_t vecsMask = ((~fuse) >> 16) & 1u;
                auto *masks = reinterpret_cast<uint32_t *>(mapping + 0x200);
                masks[0] = masks[3] = 1;
                masks[1] = vcsMask ? vcsMask : 1;
                masks[2] = vecsMask ? vecsMask : 1;
                for (unsigned cls = 0; cls < 4; ++cls) {
                    unsigned logical = 0;
                    for (unsigned phys = 0; phys < 32; ++phys)
                        if (masks[cls] & (1u << phys)) mapping[cls * 32 + logical++] = static_cast<uint8_t>(phys);
                }
                auto *generic = reinterpret_cast<uint32_t *>(mapping + 0x240);
                generic[0] = 1;
                generic[1] = masks[1];
                generic[2] = ((rd32(mmio, 0xD08) >> 16) & 0xffu) + 1u;

                const uint32_t scratch[15] = {
                    0, logGgtt | 3u, 0x00444000u, 0x4000u, 0x40u,
                    (adsGgtt >> 12) << 1, 0xA7800004u
                };
                __sync_synchronize();
                for (unsigned i = 0; i < 15; ++i) wr32(mmio, 0xC180 + i * 4, scratch[i]);

                // 6. Write GuC RSA-2048 signature (tail 256B) to UOS_RSA_SCRATCH_0..63 (0xC200..0xC2FC)
                const auto *gucRsa = reinterpret_cast<const uint32_t *>(kTglGuC70FW + kTglGuC70FWSize - 256u);
                for (uint32_t i = 0; i < 64u; i++) {
                    wr32(mmio, 0xC200u + i * 4u, gucRsa[i]);
                }

                // 7. Configure GUC_SHIM_CONTROL (0xC064) + RPL-S doorbell (0x13816C) & DMA upload GuC @ WOPCM +0x2000 (8KB!)
                wr32(mmio, 0xC064, 0x00008607u);
                wr32(mmio, 0x13816C, 1u);
                wr32(mmio, 0xC300, kGgttBase + kGucOff);
                wr32(mmio, 0xC304, 0u);
                wr32(mmio, 0xC308, 0x2000u); // CRITICAL: GuC uCode MUST be loaded at 8KB (0x2000) WOPCM offset!
                wr32(mmio, 0xC30C, 7u << 16); // DMA_ADDRESS_SPACE_WOPCM (HW adds DMA_GUC_WOPCM_OFFSET for GuC)
                wr32(mmio, 0xC310, static_cast<uint32_t>(kTglGuC70FWSize - 256u));
                wr32(mmio, 0xC314, (0x0011u << 16) | 0x0011u); // UOS_MOVE(bit4) | START_DMA(bit0)
                const bool gucDmaOK = waitDmaDone(mmio);
                wr32(mmio, 0xC314, 0x0010u << 16); // Disable UOS_MOVE after DMA

                // 8. Poll GUC_STATUS (0xC000) for up to 200ms using real Gen12 shifts (GS_UKERNEL = bits 15:8)
                uint32_t gucSt = 0;
                for (int i = 0; i < 2000; i++) {
                    gucSt = rd32(mmio, 0xC000);
                    uint32_t uk = (gucSt >> 8) & 0xFFu;
                    if (uk == 0xF0u || uk == 0x71u) break;
                    IODelay(100);
                }

                probe[11] = (hucDmaOK ? 1u : 0u) | (gucDmaOK ? 2u : 0u);
                probe[12] = gucSt;
                if (((gucSt >> 8) & 0xffu) == 0xf0u) {
                    persistent = buf;
                    if (enableCtb(mmio, probe[13])) {
                        probe[14] = authenticate(mmio, dst + kCtbOff);
                        for (unsigned i = 0; i < 500; ++i) {
                            if (rd32(mmio, 0xC1DC) & 1u) break;
                            IODelay(100);
                        }
                    }
                }
            }
            if (!persistent) {
                for (uint32_t i = 0; i < mapped; ++i)
                    wr64(mmio, kPteBase + i * 8, savedPtes[i]);
                if (mapped) {
                    (void)rd64(mmio, kPteBase);
                    wr32(mmio, 0xCEE8, 1);
                    (void)rd32(mmio, 0xCEE8);
                }
                buf->complete(kIODirectionInOut);
            }
        }
        if (buf && !persistent) buf->release();
    }
    probe[15] = rd32(mmio, 0xC1DC);
    probe[16] = rd32(mmio, 0xD3B0);

    // Release ForceWake
    forceWakeDomain(mmio, 0xA540, 0x0D50, false);
    forceWakeDomain(mmio, 0xA188, 0x130044, false);
    forceWakeDomain(mmio, 0xA278, 0x0D84, false);

    IORegistryEntry::getRegistryRoot()->setProperty("TGLHuCProbe", probe, sizeof(probe));
}

} // namespace TGLHuCAuth
