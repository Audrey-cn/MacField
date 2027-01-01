# SPDX-License-Identifier: LGPL-2.1-or-later
"""Prepare a private copy of DXMT v0.81's Unix source for Direct mode."""
import argparse
from pathlib import Path


def prepare(source: Path, output: Path) -> None:
    metal = (source / "src/winemetal/unix/winemetal_unix.c").read_text()

    def edit(old: str, new: str) -> None:
        nonlocal metal
        if metal.count(old) != 1:
            raise ValueError(f"Expected exactly one DXMT v0.81 site: {old}")
        metal = metal.replace(old, new)

    include = '#include "../airconv_thunks.h"'
    edit(include, include + '\n#include "DXMTSampler.h"')
    edit("[sampler gpuResourceID]._impl", "xeSamplerID(device, sampler)")
    grab = "params->ret = (obj_handle_t)[(CAMetalLayer *)params->handle nextDrawable];"
    edit(grab, "extern void xePresentLayer(CAMetalLayer *);\n  "
         "xePresentLayer((CAMetalLayer *)params->handle);\n  " + grab)

    devices = "params->ret = (obj_handle_t)MTLCopyAllDevices();"
    edit(devices, '''const char *only = getenv("XE_DXMT_INTEL_ONLY");
  if (only && strcmp(only, "1") == 0) {
    NSArray *all = MTLCopyAllDevices();
    NSMutableArray *intel = [[NSMutableArray alloc] init];
    for (id<MTLDevice> device in all)
      if ([device.name containsString:@"Intel(R) TGL"]) [intel addObject:device];
    [all release];
    params->ret = (obj_handle_t)intel;
  } else {
    ''' + devices + '''
  }''')
    with output.open("x") as stream:
        stream.write(metal)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    prepare(**vars(parser.parse_args()))
