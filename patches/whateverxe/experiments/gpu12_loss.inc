    // Optional side report. Neither its read nor its absence changes the
    // aggregate v2 drop count. No extra reads, waits or locks on success.
    enum Cause : unsigned {
        BeginBusy, BeginCopy, FinishBusy, FinishCopy, FinishSequence,
        FinishPhase, FinishTime, DelegatedUnknown, DelegatedCompute,
        MissingWake, ListBusy, ListCopy, StatusBusy, StatusCopy,
        CutBusy, CutCopy, ConcurrentStop, LiveAtSeal, Count
    };
    struct LossReport { uint64_t version, total, values[Count]; };
    static_assert(sizeof(LossReport)==160,"loss decoder ABI");
    uint64_t reasons[Count];
    void lose(Cause why) {
        __atomic_fetch_add(&lost,1,__ATOMIC_RELAXED);
        __atomic_fetch_add(&reasons[why],1,__ATOMIC_RELEASE);
    }
    bool losses(LossReport &out) const {
        if(!active())return false;
        out.version=1;
        out.total=__atomic_load_n(&lost,__ATOMIC_ACQUIRE);
        uint64_t sum=0;
        for(unsigned i=0;i<Count;++i) {
            out.values[i]=__atomic_load_n(&reasons[i],__ATOMIC_ACQUIRE);
            sum+=out.values[i];
        }
        return sum==out.total && sum==__atomic_load_n(&lost,__ATOMIC_ACQUIRE);
    }
    // A failed strong CAS reports the actual holder for this instant.
    // 2 is the existing v2 serializer. 1 is another event writer.
    bool acquire(uint32_t &holder,uint32_t role) {
        holder=0;
        return __atomic_compare_exchange_n(&writer,&holder,role,false,__ATOMIC_ACQUIRE,__ATOMIC_RELAXED);
    }
    bool enter(Cause busy,Cause copying) {
        uint32_t holder;
        if(acquire(holder,1U))return true;
        lose(holder==2U?copying:busy);
        return false;
    }
