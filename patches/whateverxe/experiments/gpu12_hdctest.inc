// Included only in a separate, non-distribution build of our Z690 plugin.
// Isolate DW0.HDC Pipeline Flush. Do not copy render-only DW1.Depth Stall.
// Never modify the timestamp write, notification, address, wait, or retry.
{
    constexpr uint32_t computeCommit = 0x4E424;
    constexpr uint32_t computeFlush = 0x4E4B9;
    constexpr uint32_t computeEnd = 0x4E636;
    constexpr uint8_t before[] = {0x48,0xB8,0x04,0x00,0x00,0x7A,0x21,0x50,0x10,0x40};
    constexpr uint8_t after[]  = {0x48,0xB8,0x04,0x02,0x00,0x7A,0x21,0x50,0x10,0x40};
    static_assert(sizeof(before)==sizeof(after) && computeFlush+sizeof(before)<computeEnd,"packet");
    const bool requested = checkKernelArgument("-wex-gpu12-hdc");
    bool ready = false;
    if(requested && tglAcceleratorReady && tahoeTrialScope && hostOK && flushOK && tglTahoeDisabledTrials==31 &&
       !xeProfile.overridden() && xeProfile.identity==0xA7808086 && xeProfile.revision==4 && size>=computeEnd) {
        const auto method = patcher.solveSymbol<mach_vm_address_t>(index,
            "__ZN27IGHardwareRingBufferCompute18commitStampCommandEjb",address,size);
        patcher.clearError();
        if(method==address+computeCommit) {
            unsigned hits=0;
            for(unsigned i=computeCommit;i+sizeof(before)<=computeEnd;++i) {
                if(!memcmp(reinterpret_cast<const void *>(address+i),before,sizeof(before)))++hits;
            }
            auto computeSite=reinterpret_cast<uint8_t *>(address+computeFlush);
            if(hits==1 && !memcmp(computeSite,before,sizeof(before))) {
                KernelPatcher::LookupPatch patch {currentGraphics,before,after,sizeof(before),1};
                patcher.applyLookupPatch(&patch,computeSite,sizeof(before)+1);
                ready=patcher.getError()==KernelPatcher::Error::NoError && !memcmp(computeSite,after,sizeof(after));
                patcher.clearError();
            }
        }
    }
    IORegistryEntry::getRegistryRoot()->setProperty("TGLGPU12HDCRequested",requested);
    IORegistryEntry::getRegistryRoot()->setProperty("TGLGPU12HDCReady",ready);
}
