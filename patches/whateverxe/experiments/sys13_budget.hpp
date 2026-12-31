#pragma once
#include <stdint.h>

// Optional ceiling on the existing automatic policy. Never raise the physical
// cap, change legacy semantics, or accept ambiguous/truncated boot arguments.
static inline uint32_t sys13ManualMB(const char *args, uint64_t automaticMB) {
    constexpr char key[] = "wex-vram-mb=";
    uint32_t value = 0;
    bool found = false;
    if (!args) return 0;
    while (*args) {
        while (*args && *args <= ' ') ++args;
        const char *p = args;
        while (*args > ' ') ++args;
        unsigned i = 0;
        while (p < args && key[i] && *p == key[i]) { ++p; ++i; }
        if (i < sizeof(key)-2) continue;
        if (found || key[i] || p == args || *p == '0' || args-p > 5) return 0;
        found = true;
        while (p < args) {
            if (*p < '0' || *p > '9') return 0;
            value = value * 10 + (*p++ - '0');
        }
    }
    return value >= 3584 && value <= automaticMB && value <= 65024 &&
           value % 256 == 0 && value % 4096 != 0 ? value : 0;
}
