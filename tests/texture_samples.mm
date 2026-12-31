#include "../tools/Metal3Bridge/Render/PrivateCopy.hpp"
#include <cassert>
#include <vector>

int main() {
    constexpr size_t width = 256, height = 256, pitch = width * 4 + 32;
    std::vector<uint8_t> buf(pitch * height, 0);
    auto noisy = [&] { return xe_copy::noisyBGRA(buf.data(), buf.size(), pitch, width, height); };
    assert(!noisy());
    for (int mode = 0; mode < 5; ++mode) {
        uint32_t state = 29;
        for (size_t y = 0; y < height; ++y) {
            for (size_t x = 0; x < width; ++x) {
                auto *p = buf.data() + y * pitch + x * 4;
                state ^= state << 13;
                state ^= state >> 17;
                state ^= state << 5;
                p[3] = (mode == 4) ? 255 : state >> 24;
                for (int i = 0; i < 3; ++i) {
                    if (mode == 0) p[i] = 60;                        // alpha only
                    if (mode == 1) p[i] = (x + y) / 2;               // ramp
                    if (mode == 2) p[i] = ((x + y) & 1) ? 255 : 0;   // checker
                    if (mode == 3) p[i] = (x & 1) ? x : (255 - x);  // stripes
                    if (mode == 4) p[i] = state >> (8 * i);          // opaque noise
                }
            }
        }
        assert(noisy() == (mode == 4));
    }
    using xe_copy::noisyBGRA;
    assert(!noisyBGRA(nullptr, buf.size(), pitch, width, height));
    assert(!noisyBGRA(buf.data(), buf.size(), width * 4 - 1, width, height));
    assert(!noisyBGRA(buf.data(), buf.size() - 33, pitch, width, height));
    assert(!noisyBGRA(buf.data(), buf.size(), pitch, SIZE_MAX, height));
    assert(!noisyBGRA(buf.data(), buf.size(), pitch, width, SIZE_MAX));
}
