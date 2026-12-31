# WhateverXe source patches

The upstream project is [b00t0x/WhateverXe](https://github.com/b00t0x/WhateverXe). Each patch targets a separate source tree.

- [Z690 reference](reference/whateverxe-z690-beyond-mac.patch) uses the four headers and pinned commits in [z690.json](z690.json). Follow the [local build instructions](../../machines/z690-13900-rpl/README.en.md).
- [Z690 experiments](whateverxe-z690-beyond-mac.patch) add engine probes and CCS controls. They require the extra [engine header](kern_engine_probe.hpp). The [experiments](experiments/) include isolated tests and a separate manual memory budget patch. Keep experimental changes off the reference build.
- [CF-SV1 v1.0](whateverxe-sv1-v1.0.patch) targets WhateverXe 0.8.5 on Tiger Lake. It covers DKL PLL, Type-C, HDMI and EDID handling. Run `git apply --check -p1` with the patch path in a clean upstream checkout before applying it.

The reference manifest retains source and build digests. Supply the firmware locally and keep generated headers, build products and signing material private.
