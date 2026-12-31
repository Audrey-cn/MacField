    // Two independent streams. One extra generation protects the published
    // 64-row v2 window from being recycled during the payload copy. An older
    // reader may fail; it never owns a cell. No retry or spin on either side.
    static_assert(__atomic_always_lock_free(8,nullptr),"native 64-bit atomics required");
    static constexpr uint64_t Bound=uint64_t(1)<<62;
    static constexpr unsigned Depth=128;
    enum Stage : uint64_t { Finishing=0, Publishing=1, Ready=2, Final=3 };
    static uint64_t load(const uint64_t &x) {return __atomic_load_n(&x,__ATOMIC_ACQUIRE);}
    static void store(uint64_t &x,uint64_t n) {__atomic_store_n(&x,n,__ATOMIC_RELEASE);}
    template<class T> struct Cell {
        static_assert(sizeof(T)%8==0,"whole words only");
        uint64_t tag, words[sizeof(T)/8];
        // Zero denotes unused. No ABA across slot generations. A writer delayed
        // for an entire physical ring must never overwrite its successor.
        bool claim(uint64_t seq,uint64_t &cursor) {
            uint64_t old=load(tag);
            if(old && (!(old&Ready) || (old>>2)>=seq))return false;
            if(!__atomic_compare_exchange_n(&tag,&old,(seq<<2)|Publishing,false,
                                            __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return false;
            // Reserve the physical slot BEFORE making its ticket visible.
            // No hole if a full lap catches a preempted writer, or if sealed.
            uint64_t expected=seq-1;
            if(__atomic_compare_exchange_n(&cursor,&expected,seq,false,
                                            __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return true;
            store(tag,old);
            return false;
        }
        void publish(const T &row) {
            for(unsigned i=0;i<sizeof(T)/8;++i) {
                uint64_t value;
                memcpy(&value,reinterpret_cast<const uint8_t *>(&row)+8*i,8);
                store(words[i],value);
            }
            store(tag,(row.seq<<2)|Ready);
        }
        // A concurrent reuse is caught by tag validation after the copy.
        // Use atomic words even on rejection; a racy memcpy is still UB.
        void read(T &row) const {
            for(unsigned i=0;i<sizeof(T)/8;++i) {
                const uint64_t value=load(words[i]);
                memcpy(reinterpret_cast<uint8_t *>(&row)+8*i,&value,8);
            }
        }
    };
    struct Push : Cell<Row> {uint64_t completion,committed;};
    Push pushes[Depth];
    Cell<GPU12Progress::Sample> edges[Depth];
    uint64_t nPush,nEdge,nDone,cutPush,cutEdge;
    GPU12Progress::Sample firstCut;
    bool hdc;
    void sealStreams() {
        cutPush=__atomic_fetch_or(&nPush,Seal,__ATOMIC_ACQ_REL);
        cutEdge=__atomic_fetch_or(&nEdge,Seal,__ATOMIC_ACQ_REL);
    }
    template<class Slot>
    uint64_t reserve(Slot *cells,uint64_t &count,Cause busy) {
        const uint64_t prior=load(count);
        if(prior&Seal)return 0;
        if(prior<Bound-1 && cells[prior%Depth].claim(prior+1,count))return prior+1;
        // If a competing producer already advanced, try exactly one different
        // slot. Never retry the same reservation and never wait for a writer.
        const uint64_t next=load(count);
        if(next&Seal)return 0;
        if(next>prior && next<Bound-1 && cells[next%Depth].claim(next+1,count))return next+1;
        lose(busy);
        return 0;
    }
    uint64_t begin(Row &row) {
        if(!open())return 0;
        row.seq=reserve(pushes,nPush,BeginBusy);
        if(!row.seq)return 0;
        pushes[(row.seq-1)%Depth].publish(row);
        return row.seq;
    }
    void finish(uint64_t seq,uint64_t now,Phase phase) {
        if(!seq || !open())return;
        // The extra physical copies are reserved for readers only. Finishing
        // an evicted v2 ticket is still loss at 64 entries, never at 128.
        const uint64_t frontier=load(nPush);
        if(frontier&Seal)return;
        if(seq>=Bound || seq>frontier || frontier-seq>=64){lose(FinishSequence);return;}
        auto &cell=pushes[(seq-1)%Depth];
        const uint64_t ready=(seq<<2)|Ready;
        uint64_t old=ready;
        if(!__atomic_compare_exchange_n(&cell.tag,&old,seq<<2,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)) {
            lose((old>>2)!=seq?FinishSequence:(old&3)==Final?FinishPhase:FinishBusy);
            return;
        }
        if(!open()){store(cell.tag,ready);return;}
        // The original pending row never changes. A header taken before
        // completion can still read that exact row without inferring success.
        if(now<load(cell.words[1]) || !now || now>=Bound || phase==Pending || phase>Stalled) {
            lose(phase==Pending || phase>Stalled?FinishPhase:FinishTime);
            store(cell.tag,ready);
            return;
        }
        store(cell.completion,(now<<2)|phase);
        store(cell.committed,__atomic_fetch_add(&nDone,1,__ATOMIC_ACQ_REL)+1);
        store(cell.tag,(seq<<2)|Final);
    }
    void append(GPU12Progress::Sample &sample) {
        const bool isCut=sample.boundary==GPU12Progress::Cut;
        const Cause busy=isCut?CutBusy:sample.boundary==GPU12Progress::List?ListBusy:StatusBusy;
        // The sole stop publisher owns the cut position. A scoped writer
        // delayed until after the seal cannot reserve another visible ticket.
        if(isCut) {
            if(cutEdge>=Bound-1){lose(busy);return;}
            sample.seq=++cutEdge;
            firstCut=sample; // dedicated, visible only after release of freeze
            return;
        } else {
            if(!open())return;
            sample.seq=reserve(edges,nEdge,busy);
            if(!sample.seq)return;
        }
        edges[(sample.seq-1)%Depth].publish(sample);
    }
    // Snapshot at the nDone acquire. The counters straddle that instant.
    // Immutable pending rows and separate completion epochs let the copy
    // continue while a newer completion or up to 64 later rows arrive.
    bool copy(Report &out) const {
        if(!active())return false;
        const uint64_t cut=load(freeze);
        if(cut==UINT64_MAX)return false;
        const uint64_t lostAtStart=load(lost);
        const uint64_t p=cut?cutPush:load(nPush),e=cut?cutEdge:load(nEdge);
        if(p>=Bound || e>=Bound)return false;
        const uint64_t pb=p>64?p-64:0,eb=e>64?e-64:0;
        const uint64_t doneAt=load(nDone);
        if(!cut && (load(nPush)!=p || load(nEdge)!=e))return false;
        if(load(freeze)!=cut || load(lost)!=lostAtStart)return false;
        out.version=2;out.hdc=hdc;out.stop=cut&7;out.stoppedAt=cut>>3;
        out.drops=lostAtStart;out.attempts=p;out.progress.attempts=e;
        if(p<64)memset(out.rows+p,0,(64-p)*sizeof(Row));
        if(e<64)memset(out.progress.rows+e,0,(64-e)*sizeof(GPU12Progress::Sample));
        for(uint64_t i=pb;i<p;++i) {
            auto &row=out.rows[i%64];
            const auto &cell=pushes[i%Depth];
            const uint64_t before=load(cell.tag);
            if((before>>2)!=i+1 || !(before&Ready))return false;
            cell.read(row);
            if((before&3)==Final) {
                const uint64_t completed=load(cell.committed);
                if(!completed)return false;
                if(completed<=doneAt) {
                    const uint64_t result=load(cell.completion);
                    row.done=result>>2;row.phase=uint32_t(result&3);
                }
            }
            if((load(cell.tag)>>2)!=i+1 || row.seq!=i+1)return false;
        }
        for(uint64_t i=eb;i<e;++i) {
            auto &row=out.progress.rows[i%64];
            if(cut && i+1==e && firstCut.seq==e) {row=firstCut;continue;}
            const auto &cell=edges[i%Depth];
            const uint64_t ready=((i+1)<<2)|Ready;
            if(load(cell.tag)!=ready)return false;
            cell.read(row);
            if(load(cell.tag)!=ready || row.seq!=i+1)return false;
        }
        return load(freeze)==cut && load(lost)==lostAtStart;
    }
