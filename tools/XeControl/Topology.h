#pragma once
#ifdef __cplusplus
extern "C" {
#endif
const char *xeTopology(void);
int xeHybridCPU(void);
double xeCPUTemperature(void);
const char *xeSMCSensors(void);
// DDC/CI external monitor hardware brightness (VCP 0x10) via IOFramebufferI2CInterface
#include <stdint.h>
typedef struct {
    uint64_t endpoint;
    int current, maximum;
} XeDDCReading;
int xeDDCParseVCP(const uint8_t *data, uint32_t length, uint8_t code, int *value, int *maximum);
enum {
    XE_DDC_READY = 0, XE_DDC_NO_BUS = 1, XE_DDC_NO_REPLY = 2,
    XE_DDC_INVALID_REPLY = 3, XE_DDC_SCAN_FAILED = 4, XE_DDC_NULL_REPLY = 5,
    XE_DDC_NO_ACK = 6
};
int xeDDCProbe(XeDDCReading *output, int capacity, int *diagnostic);
// Same read-only path. Emits stage, relative elapsed time and scan ordinals
// to stderr. No registry IDs, addresses, payload or write operation.
int xeDDCProbeTrace(XeDDCReading *output, int capacity, int *diagnostic);
int xeDDCRead(XeDDCReading *output, int capacity);
int xeDDCApply(XeDDCReading expected, int percent, int *readback);
typedef int (*XeDDCWanted)(void *);
int xeDDCApplyChecked(XeDDCReading expected, int percent, int *readback, XeDDCWanted wanted, void *context);
int xeDDCReadBrightness(uint64_t endpoint, XeDDCReading *output);
int xeDDCReadContrast(uint64_t endpoint, XeDDCReading *output);
int xeDDCApplyContrastChecked(XeDDCReading expected, int percent, int *readback, XeDDCWanted wanted, void *context);
uint64_t xeDisplayFramebuffer(uint32_t display);
uint64_t xeDDCFramebuffer(uint64_t endpoint, char *path, uint32_t capacity);
#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif
#include <stdint.h>
typedef struct {
    uint64_t birth, tick, cpu, footprint, readBytes, writtenBytes;
    // CPU that other processes spent on this one's behalf (voucher billing),
    // in Mach ticks. Kept apart from cpu: a bundled helper can appear in both.
    uint64_t billed;
} XeAppCounters;
int xeReadAppCounters(int pid, XeAppCounters *out);
// Transient identities for interval matching only. No arguments, file names
// or identities leave the live sampler or enter a stored workload summary.
typedef struct {
    int pid, parent;
    uint64_t parentBirth, image0, image1;
    XeAppCounters counters;
} XeAppMember;
// On-demand, same-user build roots only. No command lines or project names.
int xeBuildRoots(XeAppMember *out, int capacity);
// One descriptor per candidate list. Close on release. Poll under the
// owning lock and remember every invalidated PID for this list's lifetime.
int xeBuildWatch(XeAppMember *entries, int count);
int xeBuildPoll(int descriptor, XeAppMember expected, XeAppCounters *out,
                int *invalid, int capacity);
// Only a verified direct launch, not exclusive ownership of the child's work.
typedef struct {
    XeAppMember member;
    int appBundle;
} XeExternalLink;
int xeReadAppLinks(int pid, uint64_t birth, XeAppMember *out, int capacity,
                   int *incomplete, int *outside, XeExternalLink *links,
                   int linkCapacity, int *linkCount, int *linkIncomplete);
// Explicit opt-in. Follow one additional cross-bundle edge only.
int xeReadRelays(int pid, uint64_t birth, const XeExternalLink *links, int count,
                 XeExternalLink *relays, int capacity, int *incomplete);
int xeReadAppMembers(int pid, uint64_t birth, XeAppMember *out, int capacity,
                     int *incomplete, int *outside);
#ifdef __cplusplus
}
#endif

// One write at most. Recheck a slow display without reissuing the command.
enum {
    XE_DDC_UNCHANGED = -1, XE_DDC_VERIFIED = 0, XE_DDC_DIFFERENT = 1, XE_DDC_UNCONFIRMED = 2
};
#ifdef __cplusplus
namespace xeDisplay {
// IOI2CTransactionTypes is a per-bus bit mask. 1 is Simple and 2 is
// DDCciReply. A missing property preserves the existing first choice.
constexpr unsigned ddcReply(unsigned mask, bool known, unsigned attempt) {
    if (attempt>1 || (known && !(mask & (1u<<1)))) return 0;
    return !attempt && (!known || (mask & (1u<<2))) ? 2u : 1u;
}
// Preserve the furthest completed stage without inferring the connected
// hardware type. A valid port remains usable beside other silent ports.
struct DDCScan {
    bool opened = false;
    bool payload = false, nullReply = false, notResponding = false;
    void observe(const uint8_t *bytes, uint32_t count) {
        if (!bytes || !count) return;
        // A DDC/CI NULL response can be padded to the I/O buffer length.
        if (count >= 3 && bytes[0] == 0x6e && bytes[1] == 0x80 && bytes[2] == 0xbe) {
            nullReply = true;
            return;
        }
        for (uint32_t i = 0; i < count; ++i) payload |= bytes[i] != 0;
    }
    int diagnostic(int found) const {
        if (found < 0) return XE_DDC_SCAN_FAILED;
        if (found) return XE_DDC_READY;
        if (!opened) return XE_DDC_NO_BUS;
        if (payload) return XE_DDC_INVALID_REPLY;
        if (nullReply) return XE_DDC_NULL_REPLY;
        return notResponding ? XE_DDC_NO_ACK : XE_DDC_NO_REPLY;
    }
};

template <typename Read, typename Write, typename Pause>
int adjust(XeDDCReading expected, uint64_t endpoint, int percent, int *readback,
           Read read, Write write, Pause pause) {
    if (!readback) return XE_DDC_UNCHANGED;
    *readback = -1;
    if (!endpoint || expected.endpoint != endpoint || percent < 0 || percent > 100 ||
        expected.maximum < 1 || expected.maximum > 65535 || expected.current < 0 ||
        expected.current > expected.maximum) return XE_DDC_UNCHANGED;
    int current = 0, maximum = 0;
    if (!read(current, maximum) || current != expected.current || maximum != expected.maximum)
        return XE_DDC_UNCHANGED;
    const uint16_t target = uint16_t((percent * maximum + 50) / 100);
    if (target == current) { *readback = current; return XE_DDC_VERIFIED; }
    if (!write(target)) return XE_DDC_UNCONFIRMED;
    for (int attempt = 0; attempt < 3; ++attempt) {
        pause();
        if (!read(current, maximum)) continue;
        if (maximum != expected.maximum || current < 0 || current > maximum) return XE_DDC_UNCONFIRMED;
        if (current == target) { *readback = current; return XE_DDC_VERIFIED; }
        if (attempt == 2) { *readback = current; return XE_DDC_DIFFERENT; }
    }
    return XE_DDC_UNCONFIRMED;
}
}
#endif

// Optional same-resource-group context. These XPC processes may be shared.
// They must never be added to the selected app's totals.
typedef struct {
    XeAppMember member;
    int webKit;
} XeAppService;
#ifdef __cplusplus
extern "C" {
#endif
int xeReadSharedServices(int pid, uint64_t birth, XeAppService *services,
                         int capacity, int *incomplete);
#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif
// Same-user, caller-selected pair. No addresses or descriptor IDs escape.
int xeLocalPair(int pid, uint64_t birth, int other, uint64_t otherBirth);
// Caller passes exactly seven words. Never persist this material directly.
int xeComparisonImage(int pid, uint64_t birth, uint64_t *words, int count);
#ifdef __cplusplus
}
#endif
