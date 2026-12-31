    // Ring eviction must not turn a prior Torn/unknown into a clean boot.
    // One immutable slot per existing exclusive edge lane and one for STOP.
    // Sequence order is reservation order, not timestamp or completion order.
    struct Failure {
        uint64_t seq,begin,end,boundary,active,tornMask;
        GPU12Progress::Reasons reasons;
    };
    struct FirstReject {
        uint64_t version,push,progress,drops,freeze,hdc;
        Failure first;
    };
    static_assert(sizeof(Failure)==56 && sizeof(FirstReject)==104,"first rejection ABI");
    static_assert(sizeof(edges.lanes)/sizeof(edges.lanes[0])==3,"edge lane count");
    Failure firstFailure[4];
    void remember(const Row &,unsigned) {}
    void remember(const GPU12Progress::Sample &s,unsigned lane) {
        auto &f=firstFailure[lane];
        if(load(f.seq))return;
        unsigned mask=0;
        for(unsigned i=0;i<4;++i)if(s.banks[i].state==GPU12Progress::Torn)mask|=1U<<i;
        if(!mask && s.active!=2)return;
        f.begin=s.begin;f.end=s.end;f.boundary=s.boundary;f.active=s.active;f.tornMask=mask;
        for(unsigned i=0;i<4;++i) {
            const auto code=s.banks[i].id;
            f.reasons.code[i]=(mask&(1U<<i)) && code<=65535?uint16_t(code):0;
        }
        store(f.seq,s.seq); // immutable after release
    }
    bool earliest(FirstReject &out) const {
        if(!active())return false;
        const uint64_t cut=load(freeze);
        if(cut==UINT64_MAX)return false;
        const uint64_t lostAtStart=load(lost);
        const uint64_t p=cut?cutPush:visible(load(nPush)),e=cut?cutEdge:visible(load(nEdge));
        if(p>=Bound || e>Bound || (e==Bound && (!cut || firstCut.seq!=e)))return false;
        out={1,p,e,lostAtStart,cut,hdc,{}};
        // A preempted owner might still hold an earlier unpublished ticket,
        // even if 64 later tickets have already displaced it from the ring.
        for(const auto &lane:edges.lanes)
            if(__atomic_load_n(&lane.held,__ATOMIC_ACQUIRE))return false;
        for(unsigned i=0;i<(cut?4U:3U);++i) {
            const auto &f=firstFailure[i];
            const uint64_t seq=load(f.seq);
            if(!seq)continue;
            if(seq>e || f.active>2 || (f.active==2)!=(f.tornMask==0))return false;
            for(unsigned j=0;j<4;++j)
                if(bool(f.tornMask&(1U<<j))!=bool(f.reasons.code[j]))return false;
            if(!out.first.seq || seq<out.first.seq)out.first=f;
        }
        return load(freeze)==cut && load(lost)==lostAtStart &&
               (cut || (visible(load(nPush))==p && visible(load(nEdge))==e));
    }
