namespace {
void gpu12Boundary(GPU12Progress::Boundary where,void *owner,void *streamer,void *scheduler,
                   const TGLCSB::Event *event=nullptr) {
    if(!gpu12Recorder.open())return;
    auto observe=[&] {
        GPU12Progress::Sample s{};
        s.begin=gpu12Now();s.boundary=where;
        if(event)s.event=GPU12Progress::identity(*event);
        GPU12Progress::collect(s,reinterpret_cast<uint64_t>(scheduler),reinterpret_cast<uint64_t>(owner),
            reinterpret_cast<uint64_t>(streamer),[](uint64_t p,void *dst,unsigned n) {
                return tglVM.nofault(p,reinterpret_cast<uint64_t>(dst),n);
            });
        s.end=gpu12Now();
        if(gpu12Recorder.enter()) {
            if(where==GPU12Progress::Cut || gpu12Recorder.open())
                gpu12Recorder.data.progress.append(s);
            gpu12Recorder.leave();
        } else __atomic_fetch_add(&gpu12Recorder.lost,1,__ATOMIC_RELAXED);
        return s.end;
    };
    // Acquire the first-stop latch BEFORE sampling the banks. A racing dump
    // or reset cannot publish a second cut or add post-recovery submissions.
    if(where==GPU12Progress::Cut)gpu12Recorder.stop(observe,GPU12Trace::BeforeStop);
    else observe();
}
}
