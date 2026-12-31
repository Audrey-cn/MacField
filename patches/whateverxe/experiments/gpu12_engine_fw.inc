// Default-off per-engine ForceWake bracket for Gen12 non-RCS command streamers.
// Stock AppleIntelTGLGraphics submitExecList (0x3A861/0x3AA40) gates SafeForceWake(7)
// on accel+0xF72 bit 5 (_WA_TABLE+0x44), which InitTglLpHwWaTable leaves 0.
// WhateverXe wrapTGLHostSubmit originally woke FORCEWAKE_RENDER (1) only for RCS
// (engine 0), leaving CCS0 (engine 1, 0x1A000 -> Render 1), BCS0 (engine 2,
// 0x22000 -> GT 4), and VCS0/VCS2/VECS0 (engines 3..5 -> Media 2) unwoken when
// submitted from RC6 idle.
//
// Boot arguments (both disabled by default):
//   -wex-ccs-fw     : wake Render (1) for CCS0 (engine 1) only (strict single-variable GPU-12 test)
//   -wex-engine-fw  : wake Render (1) for CCS0 (1), GT (4) for BCS0 (2), Media (2) for VCS/VECS (3..5)
static uint32_t tglEngineForceWakeMask = 0;
static uint64_t tglEngineForceWakeCounts[6] {};

static inline constexpr unsigned tglEngineForceWakeDomain(unsigned engine) {
    if (engine <= 1U) return 1U;
    if (engine == 2U) return 4U;
    if (engine <= 5U) return 2U;
    return 0U;
}

static bool tglEngineForceWakeSerialize(void *, void *, OSSerialize *serializer) {
    uint64_t out[6];
    for (unsigned i = 0; i < 6; ++i)
        out[i] = __atomic_load_n(&tglEngineForceWakeCounts[i], __ATOMIC_RELAXED);
    auto data = OSData::withBytes(out, sizeof(out));
    if (!data) return false;
    const bool ok = data->serialize(serializer);
    data->release();
    return ok;
}
