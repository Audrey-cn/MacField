#include "Topology.h"
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <IOKit/IOKitLib.h>
extern "C" {
#include <IOKit/i2c/IOI2CInterface.h>
#include <IOKit/graphics/IOGraphicsLib.h>
}
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <unistd.h>
#if defined(__x86_64__)
#include <cpuid.h>
#include <map>
#include <mutex>
#include <sstream>
#include <thread>
#include <unistd.h>
#include <vector>

static std::string probe() {
    unsigned a, b, c, d;
    __cpuid_count(0, 0, a, b, c, d);
    const unsigned limit = a;
    if (limit < 7 || b != 0x756e6547 || d != 0x49656e69 || c != 0x6c65746e)
        return "Hybrid P/E N/A | HFI N/A | ITD N/A";
    __cpuid_count(6, 0, a, b, c, d);
    const bool hfi = a & (1u << 19);
    const bool itd = a & (1u << 23);
    const unsigned feedback = d;
    __cpuid_count(7, 0, a, b, c, d);
    const bool hybrid = d & (1u << 15);
    std::ostringstream report;
    report << "Hybrid P/E " << (hybrid ? "yes" : "no")
           << " | HFI " << (hfi ? "yes" : "no") << " | ITD " << (itd ? "yes" : "no");
    if (hfi)
        report << " | HFI caps 0x" << std::hex << (feedback & 15) << std::dec
               << " | table pages " << ((feedback >> 8 & 15) + 1);
    if (!hybrid) return report.str();
    __cpuid_count(0xb, 0, a, b, c, d);
    if (limit < 0x1a || !b) return report.str() + "\nP/E sampling unavailable";

    const long logical = sysconf(_SC_NPROCESSORS_ONLN);
    std::map<unsigned, unsigned> samples;
    std::mutex lock;
    std::vector<std::thread> workers;
    for (long i = 0; i < 2 * logical; ++i) {
        workers.emplace_back([&] {
            std::map<unsigned, unsigned> local;
            const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(200);
            while (std::chrono::steady_clock::now() < end) {
                unsigned eax, ebx, ecx, edx;
                __cpuid_count(0xb, 0, eax, ebx, ecx, edx);
                const unsigned id = edx;
                __cpuid_count(0x1a, 0, eax, ebx, ecx, edx);
                const unsigned type = eax >> 24;
                // Discard samples spanning a scheduler migration.
                __cpuid_count(0xb, 0, eax, ebx, ecx, edx);
                if (id == edx && type) local[id] = type;
            }
            std::lock_guard guard(lock);
            samples.insert(local.begin(), local.end());
        });
    }
    for (auto &worker : workers) worker.join();
    unsigned p = 0, e = 0;
    std::ostringstream ids;
    for (auto [id, type] : samples) {
        p += type == 0x40;
        e += type == 0x20;
        ids << ' ' << id << '=' << (type == 0x40 ? "P" : type == 0x20 ? "E" : "?");
    }
    report << "\nLogical CPUs sampled " << samples.size() << '/' << logical
           << " | P " << p << " | E " << e << "\nx2APIC" << ids.str();
    return report.str();
}
#endif

int xeHybridCPU() {
#if defined(__x86_64__)
    unsigned a,b,c,d;
    __cpuid_count(0,0,a,b,c,d);
    if (a < 7 || b != 0x756e6547 || d != 0x49656e69 || c != 0x6c65746e) return -1;
    __cpuid_count(7,0,a,b,c,d);
    return (d >> 15) & 1;
#else
    return -1;
#endif
}

const char *xeTopology() {
#if defined(__x86_64__)
    static thread_local std::string result;
    result = probe();
    return result.c_str();
#else
    return "Hybrid P/E N/A | HFI N/A | ITD N/A (arm64)";
#endif
}

// Zero-sudo AppleSMC / VirtualSMC live sensor reader (CPU/GPU temp, package power, voltage).
namespace {
struct SMCKeyData_vers_t { uint8_t major, minor, build, reserved; uint16_t release; };
struct SMCKeyData_pLimitData_t { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; };
struct SMCKeyData_keyInfo_t { uint32_t dataSize, dataType; uint8_t dataAttributes; };
struct SMCKeyData_t {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
};

uint32_t fourCC(const char s[4]) {
    return (uint32_t(uint8_t(s[0])) << 24) | (uint32_t(uint8_t(s[1])) << 16) |
           (uint32_t(uint8_t(s[2])) << 8) | uint32_t(uint8_t(s[3]));
}

bool readSMC(io_connect_t conn, const char key[4], double &valOut) {
    SMCKeyData_t in{}, out{};
    size_t outSize = sizeof(out);
    in.key = fourCC(key);
    in.data8 = 9; // kSMCGetKeyInfo
    if (IOConnectCallStructMethod(conn, 2, &in, sizeof(in), &out, &outSize) != KERN_SUCCESS || out.result != 0)
        return false;
    uint32_t type = out.keyInfo.dataType;
    uint32_t sz = out.keyInfo.dataSize;
    if (sz == 0 || sz > 32) return false;
    in.keyInfo.dataSize = sz;
    in.data8 = 5; // kSMCReadKey
    outSize = sizeof(out);
    if (IOConnectCallStructMethod(conn, 2, &in, sizeof(in), &out, &outSize) != KERN_SUCCESS || out.result != 0)
        return false;
    if (type == fourCC("sp78") && sz == 2) {
        int16_t raw = int16_t((uint16_t(out.bytes[0]) << 8) | out.bytes[1]);
        valOut = raw / 256.0;
        return true;
    }
    if (type == fourCC("flt ") && sz == 4) {
        float f = 0.0f;
        std::memcpy(&f, out.bytes, 4);
        valOut = double(f);
        return true;
    }
    if (type == fourCC("fpe2") && sz == 2) {
        uint16_t raw = (uint16_t(out.bytes[0]) << 8) | out.bytes[1];
        valOut = raw / 4.0;
        return true;
    }
    if (type == fourCC("sp3c") && sz == 2) {
        int16_t raw = int16_t((uint16_t(out.bytes[0]) << 8) | out.bytes[1]);
        valOut = raw / 4096.0;
        return true;
    }
    return false;
}
} // namespace

// Fast path for the chart. Never substitute GPU, system or voltage keys.
double xeCPUTemperature() {
    auto svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return -1;
    io_connect_t conn = 0;
    auto kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS || !conn) return -1;
    const char *keys[] = {"TC0P", "TC0E", "TC0F", "TC0D", "Tp01"};
    double value = -1;
    for (auto key : keys) {
        double temp = 0;
        if (readSMC(conn, key, temp) && temp > 0 && temp <= 130) { value = temp; break; }
    }
    IOServiceClose(conn);
    return value;
}

const char *xeSMCSensors() {
    static thread_local std::string out;
    out.clear();
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) {
        out = "SMC sensors unavailable";
        return out.c_str();
    }
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS || !conn) {
        out = "SMC open failed";
        return out.c_str();
    }

    auto firstKey = [&](const char * const *keys, double &v) -> const char * {
        for (int i = 0; keys[i]; ++i) {
            if (readSMC(conn, keys[i], v) && v > 0.01 && v < 250.0) return keys[i];
        }
        return nullptr;
    };

    const char *cpuTempKeys[] = {"TC0P", "TC0E", "TC0F", "TC0D", "Tp01", nullptr};
    const char *gpuTempKeys[] = {"TG0P", "TG0D", "Tg05", nullptr};
    const char *pkgPwrKeys[]  = {"PCPC", "PCTR", "PSTR", nullptr};
    const char *gpuPwrKeys[]  = {"PCPG", "PGTR", nullptr};
    const char *vcoreKeys[]   = {"VC0C", nullptr};

    char buf[256];
    double v = 0;
    if (const char *k = firstKey(cpuTempKeys, v)) {
        std::snprintf(buf, sizeof(buf), "CPU Temp %.1f°C (%s)", v, k);
        out += buf;
    }
    if (const char *k = firstKey(gpuTempKeys, v)) {
        if (!out.empty()) out += "  ";
        std::snprintf(buf, sizeof(buf), "GPU Temp %.1f°C (%s)", v, k);
        out += buf;
    }
    if (const char *k = firstKey(pkgPwrKeys, v)) {
        if (!out.empty()) out += "  ";
        std::snprintf(buf, sizeof(buf), "CPU Power %.1fW (%s)", v, k);
        out += buf;
    }
    if (const char *k = firstKey(gpuPwrKeys, v)) {
        if (!out.empty()) out += "  ";
        std::snprintf(buf, sizeof(buf), "iGPU Power %.1fW (%s)", v, k);
        out += buf;
    }
    if (const char *k = firstKey(vcoreKeys, v)) {
        if (!out.empty()) out += "  ";
        std::snprintf(buf, sizeof(buf), "Vcore %.3fV (%s)", v, k);
        out += buf;
    }
    IOServiceClose(conn);
    if (out.empty()) out = "SMC active (no CPU/power keys reported)";
    return out.c_str();
}

// DDC/CI VCP 0x10 (Luminance) hardware control over IOFramebufferI2CInterface (x86_64 / Intel Xe)
int xeDDCParseVCP(const uint8_t *data, uint32_t length, uint8_t code, int *value, int *maximum) {
    // DDC/CI Get VCP Feature reply. The virtual host destination participates
    // in the checksum even though it is absent from the IOKit response bytes.
    if (!data || length != 11 || !value || !maximum || data[0] != 0x6E || data[1] != 0x88 ||
        data[2] != 0x02 || data[3] != 0 || data[4] != code || data[5] > 1) return -1;
    uint8_t check = 0x50;
    for (uint32_t i = 0; i < length; ++i) check ^= data[i];
    const int limit = (int(data[6]) << 8) | data[7];
    const int level = (int(data[8]) << 8) | data[9];
    if (check || !limit || level > limit) return -1;
    *value = level;
    *maximum = limit;
    return 0;
}
namespace {
// One ordinal per visited framebuffer/bus. Never use these ephemeral
// ordinals to pick a write target. Write progress before each blocking call.
struct DDCTrace {
    using Clock = std::chrono::steady_clock;
    const Clock::time_point started = Clock::now();
    unsigned frame = 0, bus = 0;
    void mark(const char *stage, unsigned attempt = 0, unsigned reply = 0) const {
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now()-started);
        dprintf(STDERR_FILENO, "ddc elapsed_ms=%lld frame=%u bus=%u stage=%s attempt=%u reply=%u\n",
                static_cast<long long>(elapsed.count()),frame,bus,stage,attempt,reply);
    }
};

bool ddcReadVCP(io_service_t svc, uint8_t vcp, int &cur, int &maxVal,
                xeDisplay::DDCScan *scan = nullptr, DDCTrace *trace = nullptr) {
    static_assert(kIOI2CSimpleTransactionType==1 && kIOI2CDDCciReplyTransactionType==2);
    if (trace) trace->mark("properties");
    CFTypeRef types=IORegistryEntryCreateCFProperty(svc,CFSTR(kIOI2CTransactionTypesKey),kCFAllocatorDefault,0);
    int32_t mask=0;
    const bool known=types && CFGetTypeID(types)==CFNumberGetTypeID() &&
        CFNumberGetValue(static_cast<CFNumberRef>(types),kCFNumberSInt32Type,&mask) && mask>=0;
    if (types) CFRelease(types);
    mach_timebase_info_data_t units{};
    if (!xeDisplay::ddcReply(mask,known,0) || mach_timebase_info(&units)!=KERN_SUCCESS ||
        !units.numer || !units.denom) return false;
    if (trace) trace->mark("open");
    IOI2CConnectRef conn = nullptr;
    if (IOI2CInterfaceOpen(svc, kNilOptions, &conn) != KERN_SUCCESS || !conn) return false;
    if (scan) scan->opened = true;
    uint8_t sendBuf[5] = {0x51, 0x82, 0x01, vcp, 0x00};
    uint8_t chk = 0x6E;
    for (int i = 0; i < 4; ++i) chk ^= sendBuf[i];
    sendBuf[4] = chk;

    bool ok = false;
    for (int attempt = 0; attempt < 2 && !ok; ++attempt) {
        uint8_t replyBuf[11] = {};
        IOI2CRequest req{};
        req.commFlags = 0;
        req.sendAddress = 0x6E;
        req.sendTransactionType = kIOI2CSimpleTransactionType;
        req.sendBuffer = (vm_address_t)sendBuf;
        req.sendBytes = sizeof(sendBuf);
        req.replyAddress = 0x6F;
        req.replyTransactionType = xeDisplay::ddcReply(mask,known,attempt);
        req.replyBuffer = (vm_address_t)replyBuf;
        req.replyBytes = sizeof(replyBuf);
        req.minReplyDelay = (40000000ULL * units.denom + units.numer - 1) / units.numer;

        if (trace) trace->mark("request",attempt+1,req.replyTransactionType);
        const auto call=IOI2CSendRequest(conn, kNilOptions, &req);
        if (call == KERN_SUCCESS && req.result == KERN_SUCCESS) {
            if (scan) scan->observe(replyBuf, req.replyBytes > sizeof(replyBuf) ? sizeof(replyBuf) : req.replyBytes);
            ok = xeDDCParseVCP(replyBuf, req.replyBytes, vcp, &cur, &maxVal) == 0;
        } else if (scan && (call == kIOReturnNotResponding ||
                            (call == KERN_SUCCESS && req.result == kIOReturnNotResponding))) {
            scan->notResponding = true;
        }
        if (trace) {
            const bool noAck = call==kIOReturnNotResponding ||
                (call==KERN_SUCCESS && req.result==kIOReturnNotResponding);
            trace->mark(ok ? "valid" : noAck ? "no-ack" :
                        call || req.result ? "transport-error" : "invalid-reply",
                        attempt+1,req.replyTransactionType);
        }
        if (!ok) usleep(30000);
    }
    if (trace) trace->mark("close");
    IOI2CInterfaceClose(conn, kNilOptions);
    return ok;
}

bool ddcWriteVCP(io_service_t svc, uint8_t vcp, uint16_t val) {
    IOI2CConnectRef conn = nullptr;
    if (IOI2CInterfaceOpen(svc, kNilOptions, &conn) != KERN_SUCCESS || !conn) return false;
    uint8_t sendBuf[7] = {
        0x51, 0x84, 0x03, vcp,
        uint8_t((val >> 8) & 0xFF), uint8_t(val & 0xFF), 0x00
    };
    uint8_t chk = 0x6E;
    for (int i = 0; i < 6; ++i) chk ^= sendBuf[i];
    sendBuf[6] = chk;

    IOI2CRequest req{};
    req.commFlags = 0;
    req.sendAddress = 0x6E;
    req.sendTransactionType = kIOI2CSimpleTransactionType;
    req.sendBuffer = (vm_address_t)sendBuf;
    req.sendBytes = sizeof(sendBuf);
    req.replyTransactionType = kIOI2CNoTransactionType;

    kern_return_t kr = IOI2CSendRequest(conn, kNilOptions, &req);
    IOI2CInterfaceClose(conn, kNilOptions);
    return kr == KERN_SUCCESS && req.result == KERN_SUCCESS;
}
} // namespace

namespace {
template <typename Visitor>
int visitDDC(Visitor visitor, DDCTrace *trace = nullptr) {
    if (trace) trace->mark("enumerate");
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOFramebuffer"), &it) != KERN_SUCCESS)
        return -1;
    bool done = false;
    for (;;) {
        if (trace) trace->mark("next");
        io_service_t fb = IOIteratorNext(it);
        if (!fb) break;
        if (trace) { ++trace->frame; trace->bus = 0; trace->mark("count"); }
        IOItemCount count = 0;
        if (IOFBGetI2CInterfaceCount(fb, &count) == KERN_SUCCESS) {
            for (IOOptionBits bus = 0; bus < count && !done; ++bus) {
                if (trace) { trace->bus = bus+1; trace->mark("interface"); }
                io_service_t i2c = 0;
                if (IOFBCopyI2CInterfaceForBus(fb, bus, &i2c) != KERN_SUCCESS || !i2c) continue;
                if (trace) trace->mark("identity");
                uint64_t endpoint = 0;
                if (IORegistryEntryGetRegistryEntryID(i2c, &endpoint) == KERN_SUCCESS && endpoint)
                    done = visitor(i2c, endpoint, fb);
                if (trace) trace->mark("release");
                IOObjectRelease(i2c);
            }
        }
        if (trace) trace->mark("release-frame");
        IOObjectRelease(fb);
        if (done) break;
    }
    const bool valid = IOIteratorIsValid(it);
    IOObjectRelease(it);
    return valid ? 0 : -1;
}

int probeDDC(XeDDCReading *output, int capacity, int *diagnostic, DDCTrace *trace) {
    if (!diagnostic) return -1;
    *diagnostic = XE_DDC_SCAN_FAILED;
    if (!output || capacity <= 0) return -1;
    xeDisplay::DDCScan scan;
    int found = 0;
    const int status = visitDDC([&](io_service_t i2c, uint64_t endpoint, io_service_t) {
        int cur = 0, mx = 0;
        if (ddcReadVCP(i2c, 0x10, cur, mx, &scan, trace)) {
            if (found < capacity) output[found] = XeDDCReading{endpoint, cur, mx};
            ++found;
        }
        return found > capacity;
    }, trace);
    const int count = status == 0 && found <= capacity ? found : -1;
    *diagnostic = scan.diagnostic(count);
    return count;
}

} // namespace

int xeDDCProbe(XeDDCReading *output, int capacity, int *diagnostic) {
    return probeDDC(output,capacity,diagnostic,nullptr);
}

int xeDDCProbeTrace(XeDDCReading *output, int capacity, int *diagnostic) {
    DDCTrace trace;
    const int count = probeDDC(output,capacity,diagnostic,&trace);
    trace.mark(count<0 ? "aborted" : "complete");
    return count;
}

int xeDDCRead(XeDDCReading *output, int capacity) {
    int diagnostic = 0;
    return xeDDCProbe(output, capacity, &diagnostic);
}

// Re-check the same endpoint, not the first device to reply. Use the raw
// target for readback because some displays have fewer than 100 steps.
int xeDDCApply(XeDDCReading expected, int percent, int *readback) {
    return xeDDCApplyChecked(expected, percent, readback, nullptr, nullptr);
}

static int readFeature(uint8_t code, uint64_t endpoint, XeDDCReading *output) {
    if (!endpoint || !output) return -1;
    bool found = false;
    int status = visitDDC([&](io_service_t bus, uint64_t id, io_service_t) {
        if (id != endpoint) return false;
        int current = 0, maximum = 0;
        found = ddcReadVCP(bus, code, current, maximum);
        if (found) *output = XeDDCReading{id, current, maximum};
        return true;
    });
    return status == 0 && found ? 0 : -1;
}

int xeDDCReadBrightness(uint64_t endpoint, XeDDCReading *output) {
    return readFeature(0x10, endpoint, output);
}

int xeDDCReadContrast(uint64_t endpoint, XeDDCReading *output) {
    return readFeature(0x12, endpoint, output);
}

static int adjustFeature(uint8_t code, XeDDCReading expected, int percent, int *readback,
                         XeDDCWanted wanted, void *context) {
    if (!expected.endpoint || !readback || percent < 0 || percent > 100) return -1;
    *readback = -1;
    int status = -1;
    visitDDC([&](io_service_t i2c, uint64_t endpoint, io_service_t) {
        if (endpoint != expected.endpoint) return false;
        status = xeDisplay::adjust(expected, endpoint, percent, readback,
            [&](int &cur, int &mx){ return ddcReadVCP(i2c, code, cur, mx); },
            [&](uint16_t value){ return (!wanted || wanted(context)) && ddcWriteVCP(i2c, code, value); },
            []{ usleep(300000); });
        return true;
    });
    return status;
}

int xeDDCApplyChecked(XeDDCReading expected, int percent, int *readback, XeDDCWanted wanted, void *context) {
    return adjustFeature(0x10, expected, percent, readback, wanted, context);
}

int xeDDCApplyContrastChecked(XeDDCReading expected, int percent, int *readback, XeDDCWanted wanted, void *context) {
    return adjustFeature(0x12, expected, percent, readback, wanted, context);
}

#include <libproc.h>
#include <dlfcn.h>

// Optional on newer systems. Compare live registry objects, never scan order.
uint64_t xeDisplayFramebuffer(uint32_t display) {
    using Port = io_service_t (*)(uint32_t);
    static auto port = reinterpret_cast<Port>(dlsym(RTLD_DEFAULT, "CGDisplayIOServicePort"));
    io_service_t fb = port ? port(display) : 0; // borrowed
    uint64_t result = 0;
    return fb && IOObjectConformsTo(fb, "IOFramebuffer") &&
        IORegistryEntryGetRegistryEntryID(fb, &result) == KERN_SUCCESS ? result : 0;
}

uint64_t xeDDCFramebuffer(uint64_t endpoint, char *path, uint32_t capacity) {
    if (!endpoint || !path || !capacity) return 0;
    uint64_t result = 0;
    unsigned matches = 0;
    const int status = visitDDC([&](io_service_t i2c, uint64_t key, io_service_t fb) {
        if (key != endpoint) return false;
        ++matches;
        io_string_t route = {};
        if (IORegistryEntryGetPath(i2c, kIOServicePlane, route) == KERN_SUCCESS &&
            route[0] && strlen(route) < capacity &&
            IORegistryEntryGetRegistryEntryID(fb, &result) == KERN_SUCCESS)
            memcpy(path, route, strlen(route) + 1);
        else result = 0;
        return false;
    });
    return status == 0 && matches == 1 ? result : 0;
}

#include "AppBoundary.hpp"
#include <mach/mach_time.h>
#include <sys/resource.h>
#include <sys/event.h>
#include <fcntl.h>

// One unprivileged snapshot. Times are Mach ticks, compared against the
// same clock, and include neither the process's children nor file names.
extern "C" int xeReadAppCounters(int pid, XeAppCounters *out) {
    if (pid <= 0 || !out) return 0;
    rusage_info_v4 info{};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, reinterpret_cast<rusage_info_t*>(&info)) != 0 ||
        info.ri_proc_start_abstime == 0 || info.ri_proc_exit_abstime != 0 ||
        UINT64_MAX - info.ri_user_time < info.ri_system_time) return 0;
    *out = {info.ri_proc_start_abstime, mach_absolute_time(),
            info.ri_user_time + info.ri_system_time, info.ri_phys_footprint,
            info.ri_diskio_bytesread, info.ri_diskio_byteswritten,
            info.ri_billed_system_time};
    return 1;
}

#include <cerrno>
#include <cstdlib>
#include <limits.h>

// A bounded walk of the selected process only. An app name, bundle ID, vendor
// or common executable alone never establishes ownership. System services
// hosted outside this bundle and helpers launched by launchd are out of scope.
namespace {
bool xeMember(int pid, XeAppMember& item, std::string& path) {
    proc_bsdinfo bsd{};
    rusage_info_v2 info{};
    char executable[PROC_PIDPATHINFO_MAXSIZE]{}, canonical[PATH_MAX]{};
    XeAppCounters before{};
    if (!xeReadAppCounters(pid, &before) ||
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sizeof bsd) != sizeof bsd ||
        bsd.pbi_pid != uint32_t(pid) || bsd.pbi_uid != getuid() || bsd.pbi_ruid != getuid() ||
        proc_pidpath(pid, executable, sizeof executable) <= 0 || !realpath(executable, canonical) ||
        proc_pid_rusage(pid, RUSAGE_INFO_V2, reinterpret_cast<rusage_info_t*>(&info)) ||
        before.birth != info.ri_proc_start_abstime || info.ri_proc_exit_abstime) return false;
    item = {};
    item.pid = pid;
    item.parent = int(bsd.pbi_ppid);
    item.counters = before;
    memcpy(&item.image0, info.ri_uuid, 8);
    memcpy(&item.image1, info.ri_uuid + 8, 8);
    path = canonical;
    return item.image0 || item.image1;
}
}

extern "C" int xeBuildRoots(XeAppMember *out,int capacity) {
    if (!out || capacity<1 || capacity>64) return -1;
    int pids[4096]{};
    const int bytes=proc_listpids(PROC_UID_ONLY,getuid(),pids,sizeof pids);
    if (bytes<=0 || bytes>=int(sizeof pids) || bytes%int(sizeof(int))) return -1;
    int n=0;
    for (int i=0;i<bytes/int(sizeof(int));++i) {
        const int pid=pids[i];
        char path[PROC_PIDPATHINFO_MAXSIZE]{};
        if (pid<=1 || proc_pidpath(pid,path,sizeof path)<=0 || !strstr(path,"/xcodebuild")) continue;
        XeAppMember m{};
        std::string actual;
        if (!xeMember(pid,m,actual) || !xeBoundary::buildImage(actual)) continue;
        if (n==capacity) return -1;
        out[n++]=m;
    }
    return n;
}

// A second exec of the very same binary can preserve PID, birth, path
// and image UUID. Watch exec and exit even between consecutive readings.
extern "C" int xeBuildWatch(XeAppMember *entries,int count) {
    if (!entries || count<1 || count>64) return -1;
    const int fd=kqueue();
    if (fd<0) return -1;
    if (fcntl(fd,F_SETFD,FD_CLOEXEC)<0) { close(fd); return -1; }
    for (int i=0;i<count;++i) {
        auto& m=entries[i];
        if (m.pid<=1 || !m.counters.birth) { close(fd); return -1; }
        struct kevent change{};
        EV_SET(&change,m.pid,EVFILT_PROC,EV_ADD|EV_ONESHOT,NOTE_EXEC|NOTE_EXIT,0,nullptr);
        if (kevent(fd,&change,1,nullptr,0,nullptr)<0) {
            if (errno==ESRCH) { m.pid=0; continue; }
            close(fd);
            return -1;
        }
    }
    return fd;
}

extern "C" int xeBuildPoll(int fd,XeAppMember expected,XeAppCounters *out,int *invalid,int capacity) {
    if (fd<0 || expected.pid<=1 || !out || !invalid || capacity<64) return -1;
    XeAppMember current{};
    std::string path;
    *out={};
    const bool live=xeMember(expected.pid,current,path) && xeBoundary::buildImage(path) &&
        current.counters.birth==expected.counters.birth && current.parent==expected.parent &&
        current.image0==expected.image0 && current.image1==expected.image1;
    struct kevent events[64]{};
    const timespec zero{};
    int n=kevent(fd,nullptr,0,events,64,&zero);
    if (n<0) return -1;
    bool valid=live;
    for (int i=0;i<n;++i) {
        const auto& event=events[i];
        if (event.filter!=EVFILT_PROC || event.flags&EV_ERROR || event.ident>INT_MAX) return -1;
        invalid[i]=int(event.ident);
        if (invalid[i]==expected.pid) valid=false;
    }
    if (valid) *out=current.counters;
    return n;
}

extern "C" int xeReadAppMembers(int pid, uint64_t birth, XeAppMember *out, int capacity,
                                int *incomplete, int *outside) {
    return xeReadAppLinks(pid,birth,out,capacity,incomplete,outside,nullptr,0,nullptr,nullptr);
}

extern "C" int xeReadAppLinks(int pid, uint64_t birth, XeAppMember *out, int capacity,
                              int *incomplete, int *outside, XeExternalLink *links,
                              int linkCapacity, int *linkCount, int *linkIncomplete) {
    constexpr int limit = 128;
    if (links) {
        if (linkCapacity < 1 || linkCapacity > limit || !linkCount || !linkIncomplete) return -1;
        *linkCount = *linkIncomplete = 0;
    }
    std::string externalPaths[limit];
    if (!birth || !out || capacity < 1 || capacity > limit || !incomplete || !outside) return -1;
    *incomplete = 0;
    *outside = 0;
    std::string paths[limit];
    if (!xeMember(pid, out[0], paths[0]) || out[0].counters.birth != birth) return -1;
    const auto bundle = xeBoundary::selectedRoot(paths[0]);
    if (!bundle) return -1;
    int count = 1, inspected = 0;
    for (int i = 0; i < count; ++i) {
        int children[limit+1]{};
        errno = 0;
        const int bytes = proc_listpids(PROC_PPID_ONLY, uint32_t(out[i].pid), children, sizeof children);
        if (bytes < 0 || (!bytes && errno) || bytes % int(sizeof(int)) || bytes >= int(sizeof children)) {
            *incomplete = 1;
            continue;
        }
        for (int j = 0; j < bytes/int(sizeof(int)); ++j) {
            if (++inspected > limit || count >= capacity) { *incomplete = 1; break; }
            const int child = children[j];
            bool seen = false;
            for (int k = 0; k < count; ++k) if (out[k].pid == child) seen = true;
            auto& candidate = out[count];
            if (child <= 0 || seen || !xeMember(child, candidate, paths[count]) ||
                candidate.parent != out[i].pid || candidate.counters.birth < out[i].counters.birth) {
                *incomplete = 1;
                continue;
            }
            candidate.parentBirth = out[i].counters.birth;
            // A second xcodebuild starts its own selectable tree, even in
            // the same installation. Never walk or bill that subtree here.
            if (xeBoundary::buildCommand(paths[count]) &&
                (xeBoundary::within(bundle,paths[count]) || xeBoundary::alternative(bundle,paths[count]))) continue;
            if (!xeBoundary::within(bundle,paths[count])) {
                if (xeBoundary::alternative(bundle,paths[count])) {
                    *incomplete=1;
                    if (links) *linkIncomplete=1;
                    continue;
                }
                ++*outside;
                if (links) {
                    if (*linkCount >= linkCapacity) { *linkIncomplete = 1; continue; }
                    // Stop at the first bundle boundary. Extra depth requires
                    // a separate explicit xeReadRelays call.
                    const bool app = bool(xeBoundary::mainImage(paths[count]));
                    externalPaths[*linkCount] = paths[count];
                    links[(*linkCount)++] = {candidate, app};
                }
                continue;
            }
            ++count;
        }
        if (inspected > limit) break;
    }
    // Close races with exit, exec, PID reuse and reparenting. If any edge
    // changed, abandon that branch, including descendants of a stale parent.
    bool valid[limit]{};
    for (int i = 0; i < count; ++i) {
        XeAppMember current{};
        std::string path;
        auto& item = out[i];
        valid[i] = xeMember(item.pid, current, path) && xeBoundary::sameImagePath(path,paths[i]) &&
            current.counters.birth == item.counters.birth && current.parent == item.parent &&
            current.image0 == item.image0 && current.image1 == item.image1;
        if (!i && !valid[i]) return -1;
        if (i) {
            bool found = false;
            for (int k = 0; k < i; ++k)
                if (out[k].pid == item.parent && out[k].counters.birth == item.parentBirth && valid[k])
                    found = true;
            valid[i] = valid[i] && found && xeBoundary::within(bundle,path);
        }
        if (!valid[i]) *incomplete = 1;
    }
    if (links) {
        int stable = 0;
        for (int i = 0; i < *linkCount; ++i) {
            const auto& child = links[i].member;
            bool parent = false;
            for (int j = 0; j < count; ++j)
                if (valid[j] && out[j].pid == child.parent && out[j].counters.birth == child.parentBirth)
                    parent = true;
            XeAppMember current{};
            std::string path;
            if (!parent || !xeMember(child.pid,current,path) || !xeBoundary::sameImagePath(path,externalPaths[i]) ||
                xeBoundary::within(bundle,path) ||
                current.parent != child.parent || current.counters.birth != child.counters.birth ||
                current.image0 != child.image0 || current.image1 != child.image1) {
                *linkIncomplete = 1;
                continue;
            }
            links[stable++] = links[i];
        }
        *linkCount = stable;
    }
    int kept = 0;
    for (int i = 0; i < count; ++i) if (valid[i]) out[kept++] = out[i];
    return kept;
}

// Read only children of previously verified direct launch targets. No
// launchd matching, graph search, service ownership or per-request inference.
extern "C" int xeReadRelays(int pid, uint64_t birth, const XeExternalLink *links, int count,
                            XeExternalLink *relays, int capacity, int *incomplete) {
    constexpr int limit=64;
    if (pid<=1 || !birth || !links || count<0 || count>limit || !relays ||
        capacity<1 || capacity>limit || !incomplete) return -1;
    *incomplete=0;
    XeAppMember root{};
    std::string rootPath;
    if (!xeMember(pid,root,rootPath) || root.counters.birth!=birth) return -1;
    const auto original=xeBoundary::selectedRoot(rootPath);
    if (!original) return -1;
    auto same=[](const XeAppMember& a,const XeAppMember& b) {
        return a.pid==b.pid && a.parent==b.parent && a.counters.birth==b.counters.birth &&
               a.image0==b.image0 && a.image1==b.image1;
    };
    int n=0,scanned=0;
    for (int i=0;i<count && scanned<=limit;++i) {
        const auto& link=links[i].member;
        XeAppMember middle{},previous{},parentCheck{};
        std::string path,previousPath,parentPath;
        if (link.pid<=1 || link.pid==pid || link.parent<=1 ||
            !xeMember(link.pid,middle,path) || !same(middle,link) ||
            !xeMember(link.parent,previous,previousPath) || previous.counters.birth!=link.parentBirth ||
            !xeBoundary::within(original,previousPath) || xeBoundary::within(original,path)) {
            *incomplete=1;
            continue;
        }
        auto receiver=xeBoundary::mainImage(path);
        int children[limit+1]{};
        errno=0;
        const int bytes=proc_listpids(PROC_PPID_ONLY,uint32_t(link.pid),children,sizeof children);
        if (bytes<0 || (!bytes && errno) || bytes%int(sizeof(int)) || bytes>=int(sizeof children)) {
            *incomplete=1;
            continue;
        }
        const auto begin=n;
        for (int j=0;j<bytes/int(sizeof(int));++j) {
            if (++scanned>limit || n>=capacity) { *incomplete=1;break; }
            XeAppMember item{},check{};
            std::string file,again;
            if (children[j]<=1 || children[j]==pid || !xeMember(children[j],item,file) ||
                item.parent!=link.pid || item.counters.birth<link.counters.birth) {
                *incomplete=1;continue;
            }
            // Internal helpers of the receiving app are visible by selecting
            // that app directly. They do not form another cross-app edge.
            if (receiver && xeBoundary::within(receiver,file)) continue;
            if (xeBoundary::buildCommand(file) &&
                (xeBoundary::within(original,file) || xeBoundary::alternative(original,file))) continue;
            if (xeBoundary::alternative(receiver,file) || xeBoundary::alternative(original,file) ||
                xeBoundary::within(original,file) || !xeMember(item.pid,check,again) ||
                !same(item,check) || !xeBoundary::sameImagePath(file,again)) {
                *incomplete=1;continue;
            }
            item.parentBirth=link.counters.birth;
            relays[n++]={item,bool(xeBoundary::mainImage(file))};
        }
        XeAppMember current{};
        std::string again;
        if (!xeMember(link.pid,current,again) || !same(current,middle) ||
            !xeBoundary::sameImagePath(path,again) || !xeMember(link.parent,parentCheck,parentPath) ||
            !same(parentCheck,previous) || !xeBoundary::sameImagePath(previousPath,parentPath)) {
            n=begin;*incomplete=1;
        }
    }
    XeAppMember finalRoot{};
    std::string finalPath;
    if (!xeMember(pid,finalRoot,finalPath) || !same(finalRoot,root) ||
        !xeBoundary::sameImagePath(rootPath,finalPath)) return -1;
    return n;
}

namespace {
// XNU bsd/sys/proc_info_private.h (PROC_PIDCOALITIONINFO) and
// osfmk/mach/coalition.h (COALITION_TYPE_RESOURCE). This optional query
// has no public SDK compatibility promise. Fail closed on unknown sizes.
uint64_t xeResourceGroup(int pid) {
    constexpr int resourceInfo = 20;
    uint64_t record[5]{};
    const int size = proc_pidinfo(pid,resourceInfo,0,record,sizeof record);
    return size == int(sizeof record) ? record[0] : 0;
}
}

extern "C" int xeReadSharedServices(int pid, uint64_t birth, XeAppService *services,
                                      int capacity, int *incomplete) {
    if (!birth || pid <= 0 || !services || !incomplete || capacity < 1 || capacity > 64) return -1;
    *incomplete = 0;
    const auto group = xeResourceGroup(pid);
    XeAppMember rootMember{};
    std::string rootPath;
    if (!group || !xeMember(pid, rootMember, rootPath) || rootMember.counters.birth != birth) return -1;
    const auto rootLayout = xeBoundary::selectedRoot(rootPath);
    int pids[4096]{};
    const int bytes = proc_listpids(PROC_UID_ONLY,getuid(),pids,sizeof pids);
    if (bytes <= 0 || bytes >= int(sizeof pids) || bytes % int(sizeof(int))) return -1;
    int count = 0;
    for (int i=0; i<bytes/int(sizeof(int)); ++i) {
        const int other = pids[i];
        if (other <= 1 || other == pid || xeResourceGroup(other) != group) continue;
        // Limit supplemental reading to system XPC services or this app's own
        // bundled XPCServices in the same resource group, launched at/after root.
        char path[PROC_PIDPATHINFO_MAXSIZE]{};
        if (proc_pidpath(other,path,sizeof path) <= 0 ||
            !strstr(path,".xpc/Contents/MacOS/")) continue;
        XeAppMember member{};
        std::string resolved;
        if (!xeMember(other,member,resolved)) { *incomplete = 1; continue; }
        const bool sysXpc =
            resolved.rfind("/System/Library/",0) == 0 ||
            resolved.rfind("/System/Volumes/Preboot/Cryptexes/OS/System/Library/",0) == 0;
        const bool appXpc =
            bool(rootLayout) &&
            xeBoundary::within(rootLayout, resolved) &&
            resolved.find("/Contents/XPCServices/") != std::string::npos;
        if (member.counters.birth < birth || member.parent != 1 ||
            (!sysXpc && !appXpc) ||
            resolved.find(".xpc/Contents/MacOS/") == std::string::npos) continue;
        if (count == capacity) { *incomplete=1; break; }
        if (xeResourceGroup(other) != group) { *incomplete=1; continue; }
        services[count++] = {member, resolved.find("/com.apple.WebKit.") != std::string::npos};
    }
    XeAppCounters check{};
    if (!xeReadAppCounters(pid,&check) || check.birth != birth || xeResourceGroup(pid)!=group) return -1;
    return count;
}

#include <sys/attr.h>
#include <sys/socket.h>
#include <set>
#include <array>

namespace {
bool comparisonVolume(const std::string& path, uint64_t& lo, uint64_t& hi) {
    attrlist al{};
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_RETURNED_ATTRS;
    al.volattr = ATTR_VOL_INFO | ATTR_VOL_UUID;
    struct __attribute__((packed)) {
        uint32_t length;
        attribute_set_t returned;
        uint8_t uuid[16];
    } buf{};
    if (getattrlist(path.c_str(), &al, &buf, sizeof buf, 0) != 0 ||
        buf.length < sizeof buf || !(buf.returned.volattr & ATTR_VOL_UUID)) return false;
    memcpy(&lo, buf.uuid, sizeof lo);
    memcpy(&hi, buf.uuid + sizeof lo, sizeof hi);
    return lo || hi;
}
}

extern "C" int xeComparisonImage(int pid,uint64_t birth,uint64_t* words,int count) {
    if (!words || count!=7 || pid<=1 || !birth) return 0;
    XeAppMember a{},b{};
    std::string path,current;
    struct stat first{},last{};
    uint64_t vol0=0,vol1=0,vol0Last=0,vol1Last=0;
    if (!xeMember(pid,a,path) || a.counters.birth!=birth || stat(path.c_str(),&first) ||
        !S_ISREG(first.st_mode) || !comparisonVolume(path,vol0,vol1) ||
        !xeMember(pid,b,current) || b.counters.birth!=birth ||
        a.image0!=b.image0 || a.image1!=b.image1 || !xeBoundary::sameImagePath(path,current) ||
        stat(current.c_str(),&last) || first.st_dev!=last.st_dev || first.st_ino!=last.st_ino ||
        first.st_mtimespec.tv_sec!=last.st_mtimespec.tv_sec ||
        first.st_mtimespec.tv_nsec!=last.st_mtimespec.tv_nsec ||
        !comparisonVolume(current,vol0Last,vol1Last) ||
        vol0!=vol0Last || vol1!=vol1Last) return 0;
    // Use the persistent volume UUID rather than stat.st_dev: APFS BSD device
    // minor numbers shift across reboots and disk additions.
    words[0]=a.image0;words[1]=a.image1;words[2]=vol0;words[3]=vol1;
    words[4]=first.st_ino;words[5]=first.st_mtimespec.tv_sec;words[6]=first.st_mtimespec.tv_nsec;
    return 1;
}
namespace {
// Only AF_UNIX stream metadata, bounded to two explicitly selected processes.
// Match reciprocal endpoints and require a second snapshot. No payload,
// peer name, endpoint path, remote host, direction or work estimate.
using LocalEnds=std::set<std::pair<uint64_t,uint64_t>>;
bool localEnds(int pid,LocalEnds& pairs) {
    proc_fdinfo fds[1025]{};
    const int bytes=proc_pidinfo(pid,PROC_PIDLISTFDS,0,fds,sizeof(fds));
    if (bytes<=0 || bytes>=int(sizeof fds) || bytes%sizeof(proc_fdinfo)) return false;
    int budget=128;
    for (size_t i=0;i<bytes/sizeof(proc_fdinfo);i++) {
        if (fds[i].proc_fdtype!=PROX_FDTYPE_SOCKET) continue;
        socket_fdinfo data{};
        if (--budget<0 || proc_pidfdinfo(pid,fds[i].proc_fd,PROC_PIDFDSOCKETINFO,&data,sizeof data)!=sizeof data) return false;
        const auto& s=data.psi;
        if (s.soi_family!=AF_UNIX || s.soi_type!=SOCK_STREAM || s.soi_kind!=SOCKINFO_UN) continue;
        const auto peer=s.soi_proto.pri_un.unsi_conn_so;
        if (!s.soi_so || (peer && peer==s.soi_so)) return false;
        if (peer) pairs.emplace(s.soi_so,peer);
    }
    return true;
}
}
extern "C" int xeLocalPair(int pid,uint64_t birth,int other,uint64_t otherBirth) {
    std::array<uint64_t,7> a{},b{},aa{},bb{};
    if (pid==other || !xeComparisonImage(pid,birth,a.data(),7) ||
        !xeComparisonImage(other,otherBirth,b.data(),7)) return -1;
    LocalEnds left,right,again,check;
    if (!localEnds(pid,left) || !localEnds(other,right) ||
        !localEnds(pid,again) || !localEnds(other,check) || left!=again || right!=check ||
        !xeComparisonImage(pid,birth,aa.data(),7) || a!=aa ||
        !xeComparisonImage(other,otherBirth,bb.data(),7) || b!=bb) return -1;
    int found=0;
    for (auto [x,y]:left) {
        if (!right.count({y,x})) continue;
        if (left.count({y,x}) || right.count({x,y})) return -1;
        found++;
    }
    return found;
}
