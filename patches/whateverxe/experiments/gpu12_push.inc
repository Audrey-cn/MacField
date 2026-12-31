    // The backpressure helper can take several samples. Use a lower
    // bound on all reads, including the fast path's first snapshot.
    const uint64_t sampleStart=gpu12Recorder.open()?gpu12Now():0;
    const auto result=TGLPushWait::wait(ops);
    uint64_t ticket=0;
    const auto &s=result.last;
    const auto interested=[](const TGLPushWait::Snapshot &sample) {
        return (sample.index>=24 && sample.index<32) ||
            (sample.dependent && sample.dependency>=24 && sample.dependency<32);
    };
    if(sampleStart && gpu12Recorder.open() && result.delegated &&
       (!result.first.state || interested(result.first) || interested(s))) {
        __atomic_fetch_add(&gpu12Recorder.lost,1,__ATOMIC_RELAXED);
    }
    if(sampleStart && gpu12Recorder.open() && !result.delegated && interested(s)) {
        GPU12Trace::Row row{};
        row.ns=sampleStart;row.slot=s.index;row.returned=s.own;row.retired=uint32_t(s.retired);row.pushed=uint32_t(s.pushed);
        row.wait=s.dependent?s.dependency:64;
        if(s.dependent){row.goal=s.target;row.seen=s.observed;}
        // The donor passes current tail first, previous tail second.
        row.flags=unsigned(first)|(unsigned(last)<<1);row.tail=start;row.begin=end;
        GPU12Trace::inspect(row,s,reinterpret_cast<uint64_t>(context),
            [](uint64_t p,void *to,unsigned n) {
                return tglVM.nofault(p,reinterpret_cast<uint64_t>(to),n);
            });
        ticket=gpu12Recorder.begin(row);
    }
    const bool blocked=result.decision==TGLPushWait::Decision::NoProgress;
    const bool accepted=!blocked && FunctionCast(wrapTGLSchedulerPush,callbackXE->orgTGLSchedulerPush)(scheduler,context,start,end,first,last);
    if(ticket)gpu12Recorder.finish(ticket,gpu12Now(),blocked?GPU12Trace::Stalled:
        (accepted?GPU12Trace::Accepted:GPU12Trace::Refused));
    return accepted;
