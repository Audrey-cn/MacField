#pragma once
// Phase 10C: XNU Kernel-Level Intel HFI/ITD QoS-Aware Hybrid P+E Core Scheduler Hinting
//
// Target: macOS Tahoe 26.7.3 (xnu-12377.161.15.701.48~2/RELEASE_X86_64, kern.sched = dualq)
// Activation: opt-in via boot-arg `-wex-hfi-sched` (requires `-wex-hfi-enable` live HFI table).
//
// Architecture (Zero-Lock / Zero-Panic Shadow Hinting):
//   Routes `_choose_processor_smt(processor_set_t pset, processor_t processor, thread_t thread)`.
//   Rather than duplicating XNU's pset locking or idle-bitmap transitions, this hook inspects:
//     1) `thread->sched_pri` (verified offset +0x434 in xnu-12377.161.15.701.48)
//     2) Live Intel HFI/ITD hardware capability table mapped at `XeHFI::liveTable()`
//     3) `_processor_array[cpu]` state (`+0x00 == 4` PROCESSOR_IDLE) & pset ownership (`+0x28 == pset`)
//   And substitutes an optimal idle processor as the `preferred` hint before tail-calling
//   the original `_choose_processor_smt`:
//     - Realtime (`sched_pri >= 97`): untouched passthrough
//     - Foreground / Interactive (`sched_pri >= 31`): highest live HFI Perf score (Golden Turbo 3.0 P-Core -> Standard P-Core)
//     - Background / Utility (`sched_pri <= 20`): highest live HFI EE score / lowest Perf class (E-Core)
//   If the hinted processor races and leaves PROCESSOR_IDLE before XNU checks it, original
//   `_choose_processor_smt` transparently falls through to its native scan with zero risk.

#include <Headers/kern_patcher.hpp>
#include <IOKit/IORegistryEntry.h>
#include <libkern/OSAtomic.h>
#include <libkern/c++/OSSerialize.h>
#include <libkern/c++/OSData.h>
#include <i386/cpuid.h>
#include <stdint.h>

namespace XeHFISched {

// Cross-version dynamic XNU struct offsets (discovered from _choose_processor_smt at boot;
// zero-panic guardrail refuses to hook if a future macOS changes layout).
static constexpr size_t kProcStateOff         = 0x00;  // int32_t processor->state (4 = PROCESSOR_IDLE)
static constexpr int32_t kProcessorIdle       = 4;
static constexpr int16_t kPriRealtime         = 97;    // BASEPRI_RTQUEUES (0x61)
static constexpr int16_t kPriForegroundMin    = 31;    // BASEPRI_DEFAULT
static constexpr int16_t kPriBackgroundMax    = 20;    // BASEPRI_UTILITY
static constexpr int32_t kMaxCpus             = 64;

struct Offsets {
    size_t threadSchedPri = 0;
    size_t procPset       = 0;
    size_t procCpuId      = 0;
    size_t psetCpuLow     = 0;
    size_t psetCpuHi      = 0;
};

static inline bool discoverOffsets(const uint8_t *fn, size_t maxBytes, Offsets &out) {
    if (!fn) return false;
    out = {};
    for (size_t i = 0; i + 10 < maxBytes; ++i) {
        // cmpw $0x61, disp32(%r12): 66 41 83 bc 24 <u32> 61
        if (!out.threadSchedPri &&
            fn[i] == 0x66 && fn[i + 1] == 0x41 && fn[i + 2] == 0x83 &&
            fn[i + 3] == 0xbc && fn[i + 4] == 0x24 && fn[i + 9] == 0x61) {
            uint32_t disp = 0;
            memcpy(&disp, fn + i + 5, 4);
            if (disp >= 0x100 && disp < 0x1000) out.threadSchedPri = disp;
        }
        // movq disp8(%r14), %rbx: 49 8b 5e <u8>
        if (!out.procPset && fn[i] == 0x49 && fn[i + 1] == 0x8b && fn[i + 2] == 0x5e) {
            out.procPset = fn[i + 3];
        }
        // movl disp8(%r14), %edx: 41 8b 56 <u8>
        if (!out.procCpuId && fn[i] == 0x41 && fn[i + 1] == 0x8b && fn[i + 2] == 0x56) {
            out.procCpuId = fn[i + 3];
        }
        // movl disp8(%r13), %edi; movl disp8(%r13), %esi: 41 8b 7d <lo> 41 8b 75 <hi>
        if (!out.psetCpuLow &&
            fn[i] == 0x41 && fn[i + 1] == 0x8b && fn[i + 2] == 0x7d &&
            fn[i + 4] == 0x41 && fn[i + 5] == 0x8b && fn[i + 6] == 0x75) {
            out.psetCpuLow = fn[i + 3];
            out.psetCpuHi  = fn[i + 7];
        }
    }
    return out.threadSchedPri && out.procPset && out.procCpuId && out.psetCpuLow && out.psetCpuHi;
}

using ChooseProcFn = void *(*)(void *pset, void *processor, void *thread);
using CpuNumberFn  = int (*)(void);
using MpRendezFn   = void (*)(void (*)(void *), void *);

struct State {
    ChooseProcFn origChooseProc = nullptr;
    CpuNumberFn  fnCpuNumber    = nullptr;
    void **processorArray       = nullptr;
    Offsets off                 = {};
    const volatile uint8_t *hfiTable = nullptr;
    uint32_t hfiStride          = 8;  // 8 bytes/CPU when ITD supported, 2 bytes/CPU for HFI-only
    uint32_t hfiEntries         = 32; // logical CPU entries in 4 KiB table
    uint8_t  coreType[kMaxCpus] = {}; // 0x40 = P-core, 0x20 = E-core (via CPUID 0x1A)
    uint16_t hfiRow[kMaxCpus]   = {}; // Intel HFI table row (via CPUID 0x06.EDX[31:16])
    uint32_t pCoreCount         = 0;
    uint32_t eCoreCount         = 0;
    volatile int64_t pCoreHints = 0;
    volatile int64_t eCoreHints = 0;
    volatile int64_t passthroughs = 0;
    volatile int64_t lastLowHi  = 0;
    bool active                 = false;
};

static State gState;

static bool serializeStats(void *, void *, OSSerialize *serializer) {
    int64_t out[4] {
        __atomic_load_n(&gState.pCoreHints, __ATOMIC_RELAXED),
        __atomic_load_n(&gState.eCoreHints, __ATOMIC_RELAXED),
        __atomic_load_n(&gState.passthroughs, __ATOMIC_RELAXED),
        __atomic_load_n(&gState.lastLowHi, __ATOMIC_RELAXED),
    };
    auto data = OSData::withBytes(out, sizeof(out));
    if (!data) return false;
    const bool ok = data->serialize(serializer);
    data->release();
    return ok;
}

static void probeCpuTopology(void *) {
    if (!gState.fnCpuNumber) return;
    const int cpu = gState.fnCpuNumber();
    if (cpu < 0 || cpu >= kMaxCpus) return;
    uint32_t regs[4] = {};
    do_cpuid(0x1a, regs);
    const uint8_t ct = static_cast<uint8_t>(regs[eax] >> 24);
    do_cpuid(0x06, regs);
    const uint16_t row = static_cast<uint16_t>(regs[edx] >> 16);
    gState.coreType[cpu] = ct;
    gState.hfiRow[cpu]   = row;
}

static inline bool readHfiScores(int32_t cpuId, uint8_t &perfOut, uint8_t &eeOut) {
    if (!gState.hfiTable || cpuId < 0 || cpuId >= kMaxCpus) return false;
    const uint32_t row = gState.hfiRow[cpuId];
    if (row < gState.hfiEntries) {
        const size_t off = 16u + static_cast<size_t>(row) * gState.hfiStride;
        if (off + 1 < 4096u) {
            perfOut = gState.hfiTable[off];
            eeOut   = gState.hfiTable[off + 1];
            if (perfOut > 0) return true;
        }
    }
    // Fallback to CPUID 0x1A hardware core type if HFI row is unpopulated
    if (gState.coreType[cpuId] == 0x40) { perfOut = 68; eeOut = 92; return true; }
    if (gState.coreType[cpuId] == 0x20) { perfOut = 42; eeOut = 100; return true; }
    return false;
}

static void *selectIdleCandidate(void *pset, bool preferPerformance) {
    if (!pset || !gState.processorArray) return nullptr;
    const auto *psetBytes = static_cast<const uint8_t *>(pset);
    int32_t low = *reinterpret_cast<const int32_t *>(psetBytes + gState.off.psetCpuLow);
    int32_t hi  = *reinterpret_cast<const int32_t *>(psetBytes + gState.off.psetCpuHi);
    __atomic_store_n(&gState.lastLowHi, (static_cast<int64_t>(low) << 32) | static_cast<uint32_t>(hi), __ATOMIC_RELAXED);
    if (low < 0) low = 0;
    if (hi >= kMaxCpus) hi = kMaxCpus - 1;
    if (low > hi) return nullptr;

    void *bestProc = nullptr;
    int32_t bestScore = -1;

    for (int32_t cpu = low; cpu <= hi; ++cpu) {
        void *proc = gState.processorArray[cpu];
        if (!proc) continue;
        const auto *pb = static_cast<const uint8_t *>(proc);
        if (*reinterpret_cast<const int32_t *>(pb + kProcStateOff) != kProcessorIdle) continue;
        if (*reinterpret_cast<void *const *>(pb + gState.off.procPset) != pset) continue;

        const int32_t cpuId = *reinterpret_cast<const int32_t *>(pb + gState.off.procCpuId);
        if (cpuId < 0 || cpuId >= kMaxCpus) continue;
        // Strict cluster preference when hardware core types are known:
        // Background -> E-cores (0x20); Foreground -> P-cores (0x40).
        const uint8_t ct = gState.coreType[cpuId];
        if (!preferPerformance && gState.eCoreCount > 0 && ct != 0x20) continue;
        if (preferPerformance && gState.pCoreCount > 0 && ct != 0x40) continue;

        uint8_t perf = 0, ee = 0;
        if (!readHfiScores(cpuId, perf, ee)) continue;

        // Foreground/Interactive: maximize Perf (Golden P=72 > Standard P=68 > E=42), tie-break by EE.
        // Background/Utility:     maximize EE (E=100 > P=92) and prefer lower Perf class to keep P-cores free.
        const int32_t score = preferPerformance
            ? (static_cast<int32_t>(perf) * 256 + static_cast<int32_t>(ee))
            : (static_cast<int32_t>(ee) * 256 + (255 - static_cast<int32_t>(perf)));

        if (score > bestScore) {
            bestScore = score;
            bestProc = proc;
        }
    }
    return bestProc;
}

static void *hookedChooseProcessorSMT(void *pset, void *processor, void *thread) {
    if (gState.active && pset && thread) {
        const int16_t pri = *reinterpret_cast<const int16_t *>(
            static_cast<const uint8_t *>(thread) + gState.off.threadSchedPri);
        if (pri < kPriRealtime) {
            if (pri >= kPriForegroundMin) {
                if (void *bestP = selectIdleCandidate(pset, true)) {
                    OSIncrementAtomic64(&gState.pCoreHints);
                    return bestP;
                }
            } else if (pri <= kPriBackgroundMax) {
                if (void *bestE = selectIdleCandidate(pset, false)) {
                    OSIncrementAtomic64(&gState.eCoreHints);
                    return bestE;
                }
            }
        }
    }
    OSIncrementAtomic64(&gState.passthroughs);
    return gState.origChooseProc(pset, processor, thread);
}

inline bool install(KernelPatcher &patcher, IORegistryEntry *gpu,
                    const volatile uint8_t *liveHfiTable, bool itdSupported) {
    if (!liveHfiTable) {
        SYSLOG("igfx", "HFI sched: skipped (live HFI table unavailable)");
        return false;
    }
    auto procArr = reinterpret_cast<void **>(
        patcher.solveSymbol(KernelPatcher::KernelID, "_processor_array"));
    if (!procArr) {
        patcher.clearError();
        SYSLOG("igfx", "HFI sched: missing _processor_array");
        return false;
    }
    gState.processorArray = procArr;
    gState.hfiTable       = liveHfiTable;
    gState.hfiStride      = itdSupported ? 8u : 2u;
    gState.hfiEntries     = (4096u - 16u) / gState.hfiStride;

    // Capture exact CPUID 0x1A core type & CPUID 0x06.EDX HFI row on all online logical CPUs
    gState.fnCpuNumber = reinterpret_cast<CpuNumberFn>(
        patcher.solveSymbol(KernelPatcher::KernelID, "_cpu_number"));
    auto fnMpRendez = reinterpret_cast<MpRendezFn>(
        patcher.solveSymbol(KernelPatcher::KernelID, "_mp_rendezvous_no_intrs"));
    patcher.clearError();
    if (gState.fnCpuNumber && fnMpRendez) {
        fnMpRendez(probeCpuTopology, nullptr);
    }
    gState.pCoreCount = 0;
    gState.eCoreCount = 0;
    for (int i = 0; i < kMaxCpus; ++i) {
        if (gState.coreType[i] == 0x40) ++gState.pCoreCount;
        else if (gState.coreType[i] == 0x20) ++gState.eCoreCount;
    }

    auto chooseSym = reinterpret_cast<const uint8_t *>(
        patcher.solveSymbol(KernelPatcher::KernelID, "_choose_processor_smt"));
    if (!chooseSym || !discoverOffsets(chooseSym, 0x140, gState.off)) {
        patcher.clearError();
        SYSLOG("igfx", "HFI sched: dynamic offset scan did not match this XNU build; skipping safely");
        return false;
    }

    KernelPatcher::RouteRequest route {
        "_choose_processor_smt",
        hookedChooseProcessorSMT,
        gState.origChooseProc
    };
    if (!patcher.routeMultiple(KernelPatcher::KernelID, &route, 1)) {
        SYSLOG("igfx", "HFI sched: failed to route _choose_processor_smt");
        return false;
    }
    gState.active = true;
    if (gpu) {
        gpu->setProperty("XeHFISchedActive", true);
        gpu->setProperty("XeHFISchedOffsetsAuto", true);
        gpu->setProperty("XeHFISchedStride", gState.hfiStride, 32);
        gpu->setProperty("XeHFISchedPCores", gState.pCoreCount, 32);
        gpu->setProperty("XeHFISchedECores", gState.eCoreCount, 32);
        if (auto live = OSSerializer::forTarget(nullptr, serializeStats)) {
            gpu->setProperty("XeHFISchedStats", live);
            live->release();
        }
    }
    SYSLOG("igfx", "HFI sched: Phase 10C QoS P/E active (stride=%u P=%u E=%u)",
           gState.hfiStride, gState.pCoreCount, gState.eCoreCount);
    return true;
}

} // namespace XeHFISched
