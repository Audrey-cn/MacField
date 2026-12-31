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
        void publish(const T &row) {
            store(tag,(row.seq<<2)|Publishing);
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
    // Reserve a producer lane before ticket allocation. A lane is held
    // only across the bounded CPU stores; never across the original call.
    // Each producer tries each lane once, without waiting or spinning.
    template<class T> struct Stream {
        struct Lane {uint32_t held;Cell<T> cells[Depth];};
        Lane lanes[3];
        Lane *enter() {
            for(auto &lane:lanes) {
                uint32_t empty=0;
                if(__atomic_compare_exchange_n(&lane.held,&empty,1U,false,
                                               __ATOMIC_ACQUIRE,__ATOMIC_RELAXED))return &lane;
            }
            return nullptr;
        }
        bool read(uint64_t i,T &row) const {
            const uint64_t ready=((i+1)<<2)|Ready;
            for(const auto &lane:lanes) {
                const auto &cell=lane.cells[i%Depth];
                if(load(cell.tag)!=ready)continue;
                cell.read(row);
                return load(cell.tag)==ready && row.seq==i+1;
            }
            return false;
        }
    };
    Stream<Row> pushes;
    Stream<GPU12Progress::Sample> edges;
    // Completion publication is disjoint from reservation, including on a
    // full lap. Failure here leaves the row pending with a counted loss.
    struct End {uint64_t tag,completion,committed;};
    End ends[Depth];
    uint64_t nPush,nEdge,nDone,cutPush,cutEdge;
    GPU12Progress::Sample firstCut;
    bool hdc;
    // At most three lane owners can pass the frontier check concurrently.
    // A racing extra increment near exhaustion never gets a ticket, cannot
    // reach Seal and must not expose a hole in a live or frozen v2 report.
    static uint64_t visible(uint64_t count) {return count<Bound?count:Bound-1;}
    void sealStreams() {
        cutPush=visible(__atomic_fetch_or(&nPush,Seal,__ATOMIC_ACQ_REL));
        cutEdge=visible(__atomic_fetch_or(&nEdge,Seal,__ATOMIC_ACQ_REL));
    }
    template<class T>
    uint64_t record(Stream<T> &stream,uint64_t &count,Cause busy,T &row) {
        auto lane=stream.enter();
        if(!lane){lose(busy);return 0;}
        const uint64_t observed=load(count);
        const uint64_t before=observed>=Bound-1?observed:
            __atomic_fetch_add(&count,1,__ATOMIC_ACQ_REL);
        uint64_t ticket=0;
        if(!(before&Seal)) {
            if(before>=Bound-1)lose(busy);
            else {
                row.seq=ticket=before+1;
                lane->cells[before%Depth].publish(row);
            }
        }
        __atomic_store_n(&lane->held,0U,__ATOMIC_RELEASE);
        return ticket;
    }
    uint64_t begin(Row &row) {
        return open()?record(pushes,nPush,BeginBusy,row):0;
    }
    void finish(uint64_t seq,uint64_t now,Phase phase) {
        if(!seq || !open())return;
        // The extra physical copies are reserved for readers only. Finishing
        // an evicted v2 ticket is still loss at 64 entries, never at 128.
        const uint64_t frontier=load(nPush);
        if(frontier&Seal)return;
        if(seq>=Bound || seq>visible(frontier) || visible(frontier)-seq>=64){lose(FinishSequence);return;}
        Row row{};
        if(!pushes.read(seq-1,row)){lose(FinishSequence);return;}
        if(now<row.ns || !now || now>=Bound || phase==Pending || phase>Stalled) {
            lose(phase==Pending || phase>Stalled?FinishPhase:FinishTime);
            return;
        }
        auto &cell=ends[(seq-1)%Depth];
        uint64_t old=load(cell.tag);
        if((old>>2)>seq){lose(FinishSequence);return;}
        if(old && (old&3)!=Final){lose(FinishBusy);return;}
        if((old>>2)==seq){lose(FinishPhase);return;}
        const uint64_t previous=old;
        if(!__atomic_compare_exchange_n(&cell.tag,&old,seq<<2,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)) {
            lose(FinishBusy);return;
        }
        if(!open()){store(cell.tag,previous);return;}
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
            if(cutEdge>=Bound){lose(busy);return;}
            sample.seq=++cutEdge;
            firstCut=sample; // dedicated, visible only after release of freeze
            return;
        }
        if(open())record(edges,nEdge,busy,sample);
    }
    // Snapshot at the nDone acquire. The counters straddle that instant.
    // Immutable pending rows and separate completion epochs let the copy
    // continue while a newer completion or up to 64 later rows arrive.
    bool copy(Report &out) const {
        if(!active())return false;
        const uint64_t cut=load(freeze);
        if(cut==UINT64_MAX)return false;
        const uint64_t lostAtStart=load(lost);
        const uint64_t p=cut?cutPush:visible(load(nPush)),e=cut?cutEdge:visible(load(nEdge));
        // Only the dedicated first cut needs no shifted tag. It can follow
        // the final representable tagged row without reusing any sequence.
        if(p>=Bound || e>Bound || (e==Bound && (!cut || firstCut.seq!=e)))return false;
        const uint64_t pb=p>64?p-64:0,eb=e>64?e-64:0;
        const uint64_t doneAt=load(nDone);
        if(!cut && (visible(load(nPush))!=p || visible(load(nEdge))!=e))return false;
        if(load(freeze)!=cut || load(lost)!=lostAtStart)return false;
        out.version=2;out.hdc=hdc;out.stop=cut&7;out.stoppedAt=cut>>3;
        out.drops=lostAtStart;out.attempts=p;out.progress.attempts=e;
        if(p<64)memset(out.rows+p,0,(64-p)*sizeof(Row));
        if(e<64)memset(out.progress.rows+e,0,(64-e)*sizeof(GPU12Progress::Sample));
        for(uint64_t i=pb;i<p;++i) {
            auto &row=out.rows[i%64];
            if(!pushes.read(i,row))return false;
            const auto &cell=ends[i%Depth];
            const uint64_t before=load(cell.tag);
            if((before>>2)>i+1)return false;
            if((before>>2)==i+1) {
                if((before&3)!=Final)return false;
                const uint64_t completed=load(cell.committed);
                if(!completed)return false;
                if(completed<=doneAt) {
                    const uint64_t result=load(cell.completion);
                    row.done=result>>2;row.phase=uint32_t(result&3);
                }
                if(load(cell.tag)!=before)return false;
            }
        }
        for(uint64_t i=eb;i<e;++i) {
            auto &row=out.progress.rows[i%64];
            if(cut && i+1==e && firstCut.seq==e) {row=firstCut;continue;}
            if(!edges.read(i,row))return false;
        }
        return load(freeze)==cut && load(lost)==lostAtStart;
    }
