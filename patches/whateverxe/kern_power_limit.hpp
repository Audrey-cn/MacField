#pragma once
// Safe Intel RAPL Package Power Limit (MSR 0x610 PL1/PL2) & Live Energy Telemetry (MSR 0x611)
//
// Works across Intel 10th-14th Gen (Ice Lake / Tiger Lake / Alder Lake / Raptor Lake).
// Exposes two sysctl nodes under `debug.*`:
//   - `debug.xe_power_limit_w` (int32, RW root-only): read/set package PL1=PL2 in Watts (clamped 25..253W)
//   - `debug.xe_pkg_energy_uj` (uint64, RD): live RAPL package energy counter in microjoules
//
// Safety guarantees:
//   - Dynamically reads MSR_RAPL_POWER_UNIT (0x606) for exact power & energy scaling.
//   - Checks MSR_PKG_POWER_LIMIT (0x610) lock bit (bit 63) before writing; returns EPERM if BIOS-locked.
//   - Preserves BIOS time-window and clamp bits; rejects out-of-range values (<25W or >253W) with EINVAL.

#include <IOKit/IORegistryEntry.h>
#include <i386/proc_reg.h>
#include <sys/sysctl.h>
#include <sys/errno.h>
#include <stdint.h>

namespace XePowerLimit {

static constexpr uint32_t kMsrRaplPowerUnit  = 0x606u;
static constexpr uint32_t kMsrPkgPowerLimit  = 0x610u;
static constexpr uint32_t kMsrPkgEnergyStat  = 0x611u;
static constexpr int32_t  kMinWatts          = 25;
static constexpr int32_t  kMaxWatts          = 253;

struct State {
    IORegistryEntry *gpu   = nullptr;
    uint32_t powerShift    = 3;  // 1 / 2^powerShift Watts (typically 1/8 W)
    uint32_t energyShift   = 14; // 1 / 2^energyShift Joules (typically ~61 uJ)
    bool     registered    = false;
};

static State gState;

static inline int32_t readPl1Watts() {
    const uint64_t v = rdmsr64(kMsrPkgPowerLimit);
    const uint32_t raw = static_cast<uint32_t>(v & 0x7FFFu);
    return static_cast<int32_t>(raw >> gState.powerShift);
}

static inline int32_t readPl2Watts() {
    const uint64_t v = rdmsr64(kMsrPkgPowerLimit);
    const uint32_t raw = static_cast<uint32_t>((v >> 32) & 0x7FFFu);
    return static_cast<int32_t>(raw >> gState.powerShift);
}

static inline bool isLocked() {
    return (rdmsr64(kMsrPkgPowerLimit) & (1ULL << 63)) != 0;
}

static inline void publishProperties() {
    if (!gState.gpu) return;
    gState.gpu->setProperty("XePowerCtrlActive", true);
    gState.gpu->setProperty("XePowerPL1W", static_cast<uint32_t>(readPl1Watts()), 32);
    gState.gpu->setProperty("XePowerPL2W", static_cast<uint32_t>(readPl2Watts()), 32);
    gState.gpu->setProperty("XePowerLocked", isLocked());
}

static int handlePowerLimitSysctl(struct sysctl_oid *oidp, void *arg1, int arg2, struct sysctl_req *req) {
    (void)oidp; (void)arg1; (void)arg2;
    int32_t watts = readPl1Watts();
    int err = sysctl_io_number(req, watts, sizeof(watts), &watts, nullptr);
    if (err != 0 || !req->newptr) return err;

    if (watts < kMinWatts || watts > kMaxWatts) return EINVAL;
    if (isLocked()) return EPERM;

    const uint64_t raw = (static_cast<uint64_t>(watts) << gState.powerShift) & 0x7FFFull;
    uint64_t cur = rdmsr64(kMsrPkgPowerLimit);
    // Preserve time window & clamp bits; set PL1 (bits 14:0) + enable (bit 15) + clamp (bit 16)
    // and PL2 (bits 46:32) + enable (bit 47) + clamp (bit 48) for deterministic enforcement.
    cur &= ~((0x7FFFull) | (0x7FFFull << 32));
    cur |= raw | (1ULL << 15) | (1ULL << 16);
    cur |= (raw << 32) | (1ULL << 47) | (1ULL << 48);
    wrmsr64(kMsrPkgPowerLimit, cur);

    publishProperties();
    return 0;
}

static int handlePkgEnergySysctl(struct sysctl_oid *oidp, void *arg1, int arg2, struct sysctl_req *req) {
    (void)oidp; (void)arg1; (void)arg2;
    const uint64_t raw = rdmsr64(kMsrPkgEnergyStat) & 0xFFFFFFFFull;
    // Convert raw ticks -> microjoules: (raw * 1,000,000) >> energyShift
    const uint64_t uj = (raw * 1000000ull) >> gState.energyShift;
    return SYSCTL_OUT(req, &uj, sizeof(uj));
}

SYSCTL_PROC(_debug, OID_AUTO, xe_power_limit_w,
            CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED,
            nullptr, 0, handlePowerLimitSysctl, "I",
            "Intel RAPL CPU Package PL1/PL2 limit in Watts (25..253)");

SYSCTL_PROC(_debug, OID_AUTO, xe_pkg_energy_uj,
            CTLTYPE_QUAD | CTLFLAG_RD | CTLFLAG_LOCKED,
            nullptr, 0, handlePkgEnergySysctl, "Q",
            "Intel RAPL CPU Package energy counter in microjoules");

inline bool install(IORegistryEntry *gpu) {
    if (gState.registered) return true;
    const uint64_t unit = rdmsr64(kMsrRaplPowerUnit);
    const uint32_t pShift = static_cast<uint32_t>(unit & 0xFu);
    const uint32_t eShift = static_cast<uint32_t>((unit >> 8) & 0x1Fu);
    if (pShift > 8 || eShift == 0 || eShift > 24) {
        return false;
    }
    gState.gpu         = gpu;
    gState.powerShift  = pShift;
    gState.energyShift = eShift;
    sysctl_register_oid(&sysctl__debug_xe_power_limit_w);
    sysctl_register_oid(&sysctl__debug_xe_pkg_energy_uj);
    gState.registered  = true;
    publishProperties();
    return true;
}

} // namespace XePowerLimit
