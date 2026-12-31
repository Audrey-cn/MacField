// Injected inside kern_xe.cpp's anonymous namespace, after TGLCSBIO.
// The donor scheduler serializes streamer lifetime and quiesces work for reset.
// Never hold a spin lock across native reset, CSB replay or scheduler resume.
namespace GPU12 {
using TGLRecovery::field;
enum Phase : uint32_t { Idle, Snapshotting, Waiting, Cleared, Restoring, Replay, Failed };
constexpr uint32_t hwsReg[] {0x2080, 0x1a080};
constexpr uint32_t modeReg[] {0x229c, 0x1a29c};
constexpr uint32_t ptrReg[] {0x23a0, 0x1a3a0};
constexpr uint32_t rcuReg = 0x14800;
constexpr uint32_t resetPtr = TGLCSB::pointerResetWrite(TGLCSB::ResetIndex);
static_assert(resetPtr == 0x0f0f0b0b && TGLCSB::Capacity == 12, "CSB12 layout");

struct Pair {
    bool post, paired;
    uint32_t phase;
    uint64_t generation, restores, reads, failures, synced[2];
    void *ring, *owner, *scheduler, *stream[2];
    volatile uint8_t *hwsp[2];
    volatile uint32_t *bar;
    uint32_t hws[2], mode[2], rcu;
    bool multi;
} g {};

// Native processGPUReset starts with two cursor stores. Enter its replay
// body only after the pair has been synchronized once. Check the original
// frame and continuation before installTGLCSB12 routes the function.
extern "C" {
__attribute__((used)) uintptr_t tglGPU12ReplayBody;
__attribute__((naked,used)) void tglGPU12Replay(void *) {
    asm volatile("pushq %rbp\nmovq %rsp,%rbp\npushq %r15\npushq %r14\n"
                 "pushq %r13\npushq %r12\npushq %rbx\npushq %rax\n"
                 "jmpq *_tglGPU12ReplayBody(%rip)\n");
}
}

void qualifyReplay(mach_vm_address_t address, size_t size) {
    static const uint8_t entry[] {
        0x55,0x48,0x89,0xe5,0x41,0x57,0x41,0x56,0x41,0x55,0x41,0x54,0x53,0x50,
        0xb8,7,0,0,0,0x89,0x87,4,0x1c,0,0,0x48,0x8b,0x4f,0x68,0x89,0x81,0xbc,0,0,0,
        0x8b,0x47,0x50,0x48,0xc1,0xe0,4
    };
    static const uint8_t dispatch[] {
        0x55,0x48,0x89,0xe5,0x89,0xf0,0x48,0x8b,0xbc,0xc7,0xa0,0x0c,0,0,0x5d,
        0xe9,0xaa,0x22,0,0
    };
    tglGPU12ReplayBody = size >= 0x3a396 + sizeof(entry) &&
        !memcmp(reinterpret_cast<void *>(address + 0x3a396), entry, sizeof(entry)) &&
        !memcmp(reinterpret_cast<void *>(address + 0x380d8), dispatch, sizeof(dispatch))
        ? address + 0x3a3b9 : 0;
}

uint32_t phase() { return __atomic_load_n(&g.phase, __ATOMIC_ACQUIRE); }
void publish(Phase p) { __atomic_store_n(&g.phase, p, __ATOMIC_RELEASE); }
void count(uint64_t &n) { __atomic_fetch_add(&n, 1ULL, __ATOMIC_RELAXED); }

// Read-only little-endian u64s. No BAR access from an IORegistry reader.
bool serialize(void *, void *, OSSerialize *serializer) {
    const uint64_t out[] {
        __atomic_load_n(&g.generation, __ATOMIC_ACQUIRE),
        __atomic_load_n(&g.restores, __ATOMIC_RELAXED),
        __atomic_load_n(&g.reads, __ATOMIC_RELAXED),
        __atomic_load_n(&g.failures, __ATOMIC_RELAXED), phase()
    };
    auto data = OSData::withBytes(out, sizeof(out));
    if (!data) return false;
    const bool ok = data->serialize(serializer);
    data->release();
    return ok;
}

void admit(KernelPatcher &patcher, bool scope) {
    const bool post = checkKernelArgument("-wex-gpu12-postread");
    const bool paired = checkKernelArgument("-wex-gpu12-paired-reset");
    auto root = IORegistryEntry::getRegistryRoot();
    if ((post || paired) && scope && tglCSB12Enabled && tglCSBForceWake[0]) {
        auto build = reinterpret_cast<const char *>(patcher.solveSymbol(KernelPatcher::KernelID, "_osversion"));
        patcher.clearError();
        if (build && !memcmp(build, "25G342", sizeof("25G342"))) {
            if (auto live = OSSerializer::forTarget(nullptr, serialize)) {
                if (root->setProperty("TGLGPU12PairedResetLive", live)) {
                    g.post = post;
                    g.paired = paired && tglGPU12ReplayBody;
                }
                live->release();
            }
        }
    }
    root->setProperty("TGLGPU12PostRead", g.post);
    root->setProperty("TGLGPU12PairedReset", g.paired);
}

// B1. Caller still holds the matching counted Render reference.
void postRead(void *render, void *aux, unsigned engine) {
    if (!g.post || (!render && (!aux || engine != 1))) return;
    auto base = tglHostBase();
    if (!base || (render ? render : aux) != tglHost.owner) {
        count(g.failures);
        return;
    }
    const auto status = *reinterpret_cast<volatile uint32_t *>(base + (render ? 0x2234 : 0x1a234));
    count(g.reads);
    if (status == UINT32_MAX) count(g.failures);
}

bool member(void *s) {
    return s == tglCSBEngines[0].streamer || s == tglCSBEngines[1].streamer;
}
bool blocked(void *s) {
    if (!g.paired || !member(s)) return false;
    const auto p = phase();
    return p != Idle && p != Replay;
}

bool awake() {
    const auto ack = g.bar[0xd84 / 4];
    return ack != UINT32_MAX && (ack & 2U);
}

// Reject a replaced scheduler, BAR, streamer, descriptor or HWSP before writes.
bool bound() {
    if (g.owner != tglHost.owner || !g.bar ||
        g.bar != reinterpret_cast<volatile uint32_t *>(tglHostBase()) ||
        field<void *>(g.ring, 0x10) != g.owner || field<volatile uint32_t *>(g.ring, 0x50) != g.bar ||
        !g.scheduler || field<void *>(g.owner, 0x1250) != g.scheduler ||
        field<void *>(g.scheduler, 0x10) != g.owner) return false;
    for (unsigned i = 0; i < 2; ++i) {
        auto s = g.stream[i];
        if (!s || s != tglCSBEngines[i].streamer || field<void *>(g.scheduler, 0xca0 + i*8) != s ||
            field<void *>(s, 0x10) != g.owner || field<void *>(s, 0x20) != g.scheduler ||
            !g.hwsp[i] || (reinterpret_cast<uintptr_t>(g.hwsp[i]) & 63) ||
            field<volatile uint8_t *>(s, 0x68) != g.hwsp[i]) return false;
        auto d = field<uint8_t *>(s, 0x28);
        uint32_t ptr, mode;
        if (!d || d[0] != i) return false;
        memcpy(&ptr, d + 0x25, 4);
        memcpy(&mode, d + 0x39, 4);
        if (ptr != ptrReg[i] || mode != modeReg[i]) return false;
    }
    return g.hwsp[0] != g.hwsp[1];
}

bool snapshot() {
    if (!bound() || !awake()) return false;
    g.rcu = g.bar[rcuReg / 4];
    for (unsigned i = 0; i < 2; ++i) {
        g.hws[i] = g.bar[hwsReg[i] / 4];
        g.mode[i] = g.bar[modeReg[i] / 4];
        if (!g.hws[i] || (g.hws[i] & 0xfffU) || g.mode[i] == UINT32_MAX) return false;
    }
    return g.rcu != UINT32_MAX && g.hws[0] != g.hws[1];
}

// One masked pointer store per side. Flush HWSP before exposing the reset
// cursors, without TGLCSB::initialize's second store or interrupt wake client.
bool syncCursor(unsigned i, uint64_t generation) {
    if (g.synced[i] >= generation) return false;
    g.synced[i] = generation;
    auto &e = tglCSBEngines[i];
    TGLCSBIO io(g.stream[i], 0);
    e.state.error = TGLCSB::Error::NotInitialized;
    io.writeTail(TGLCSB::ResetIndex);
    for (unsigned j = 0; j < TGLCSB::Capacity; ++j) io.writeEntry(j, TGLCSB::Sentinel);
    io.flushEntriesAndTail();
    g.bar[ptrReg[i] / 4] = resetPtr;
    e.state.head = TGLCSB::ResetIndex;
    field<uint32_t>(io.streamer, 0x1c04) = e.state.head;
    return true;
}

bool verify(unsigned i) {
    auto &e = tglCSBEngines[i];
    TGLCSBIO io(g.stream[i], 0);
    const auto mode = g.bar[modeReg[i] / 4];
    if (mode == UINT32_MAX || !(mode & 8U) || g.bar[hwsReg[i] / 4] != g.hws[i] ||
        (g.bar[ptrReg[i] / 4] & 0x0f0fU) != 0x0b0bU ||
        field<volatile uint32_t>(io.streamer, 0x1c04) != TGLCSB::ResetIndex ||
        e.state.head != TGLCSB::ResetIndex ||
        *reinterpret_cast<volatile uint32_t *>(io.hwsp + 0xbc) != TGLCSB::ResetIndex) return false;
    for (unsigned j = 0; j < TGLCSB::Capacity; ++j)
        if (io.readEntry(j) != TGLCSB::Sentinel) return false;
    e.modeAtInit = mode;
    return true;
}

bool restore() {
    if (!bound() || !awake()) return false;
    const auto rcu = g.bar[rcuReg / 4];
    if (rcu == UINT32_MAX) return false;
    if (g.multi && !(rcu & 1U)) g.bar[rcuReg / 4] = 0x00010001;
    const auto enabled = g.bar[rcuReg / 4];
    if (enabled == UINT32_MAX || (g.multi && !(enabled & 1U))) return false;
    for (unsigned i = 0; i < 2; ++i) g.bar[hwsReg[i] / 4] = g.hws[i];
    for (unsigned i = 0; i < 2; ++i) g.bar[modeReg[i] / 4] = 0x00080008;
    const auto generation = __atomic_load_n(&g.generation, __ATOMIC_ACQUIRE);
    if (!syncCursor(0, generation) || !syncCursor(1, generation) ||
        !verify(0) || !verify(1) || !awake()) return false;
    for (unsigned i = 0; i < 2; ++i) {
        auto &e = tglCSBEngines[i];
        e.state.error = TGLCSB::Error::None;
        ++e.resets;
        e.hardwareReady = true;
    }
    return true;
}

// The +0x4377e poll only authorizes the next phase. Native +0x43832
// still overwrites the initiating side's HWS_PGA and GFX_MODE.
bool afterPoll(void *ring, uint32_t mask, bool cleared) {
    if (!g.paired || mask != 2U || !cleared) return cleared;
    uint32_t expected = Waiting;
    return phase() == Waiting && g.ring == ring &&
        __atomic_compare_exchange_n(&g.phase, &expected, Cleared, false,
                                    __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}

// +0x4385b -> scheduler5 +0x380d8 -> routed streamer +0x3a396.
// Still inside both counted wake brackets, before native resubmission.
bool beforeReplay(void *streamer) {
    uint32_t expected = Cleared;
    if (!__atomic_compare_exchange_n(&g.phase, &expected, Restoring, false,
                                     __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return false;
    const auto engine = field<uint8_t>(g.ring, 0x40);
    if (engine > 1 || streamer != g.stream[engine] || !restore()) return false;
    publish(Replay);
    return true;
}

// Only the shared domain replaces resetAndResume. Native reset can return
// true without ever asserting GDRST. Require the matching poll and both
// verifications before authorizing resume. No synthetic stamps or retries.
TGLRecovery::Result recover(void *channel) {
    if (!g.paired) return TGLRecovery::resetAndResume(channel, tglRecoveryStamp);
    auto ring = field<void *>(channel, 0x130);
    if (field<uint32_t>(ring, 0x70) != 2U && phase() == Idle)
        return TGLRecovery::resetAndResume(channel, tglRecoveryStamp);

    auto context = field<void *>(ring, 0x20);
    auto affected = field<void *>(context, 0xb8);
    TGLRecovery::Result r {};
    r.ring = reinterpret_cast<uintptr_t>(ring);
    r.context = reinterpret_cast<uintptr_t>(context);
    r.affected = reinterpret_cast<uintptr_t>(affected);
    r.engine = field<uint8_t>(ring, 0x40);
    if (affected) {
        r.index = field<uint32_t>(affected, 0x20);
        r.failuresBefore = field<uint32_t>(affected, 0x17c);
    }
    uint32_t expected = Idle;
    if (__atomic_compare_exchange_n(&g.phase, &expected, Snapshotting, false,
                                    __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
        g.ring = ring;
        g.owner = field<void *>(channel, 0x18);
        g.bar = field<volatile uint32_t *>(ring, 0x50);
        for (unsigned i = 0; i < 2; ++i) {
            tglCSBEngines[i].hardwareReady = false;
            g.stream[i] = tglCSBEngines[i].streamer;
            g.hwsp[i] = g.stream[i] ? field<volatile uint8_t *>(g.stream[i], 0x68) : nullptr;
        }
        if (g.owner && g.owner == tglHost.owner && r.engine <= 1 &&
            field<uint32_t>(ring, 0x70) == 2U &&
            __atomic_load_n(&g.generation, __ATOMIC_RELAXED) != UINT64_MAX) {
            count(g.generation);
            const auto flags = field<uint64_t>(g.owner, 0x1190);
            g.multi = (flags & (1ULL << 33)) != 0;
            g.scheduler = field<void *>(g.owner, 0x1250);
            if ((flags & 0x1800) == 0x800 && bound()) {
                tglCSBForceWake[0](g.owner, true, 1);
                if (snapshot()) {
                    publish(Waiting);
                    using Reset = bool (*)(void *, void *);
                    const bool ok = field<Reset>(field<void *>(ring, 0), 0x168)(ring, context);
                    r.resetOK = ok && phase() == Replay && bound() && awake();
                }
                tglCSBForceWake[0](g.owner, false, 1);
            }
        }
        if (r.resetOK) {
            count(g.restores);
            using Resume = void (*)(void *);
            field<Resume>(field<void *>(g.scheduler, 0), 0x180)(g.scheduler);
            publish(Idle);
        } else {
            tglCSBEngines[0].hardwareReady = tglCSBEngines[1].hardwareReady = false;
            publish(Failed);
        }
    }
    if (!r.resetOK) {
        count(g.failures);
        if (affected) ++field<uint32_t>(affected, 0x17c);
    }
    if (affected) r.failuresAfter = field<uint32_t>(affected, 0x17c);
    return r;
}
}
