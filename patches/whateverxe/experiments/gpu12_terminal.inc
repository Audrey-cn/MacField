    // The v2 window stays at 64. Every pending native call reserves a full
    // address-free start row. A late completion keeps its reservation for
    // this boot. Extra cells protect ordinary recent v2 snapshots only.
    static constexpr unsigned Capacity=256,Physical=Capacity+Depth;
    struct Terminal {
        uint64_t version,attempts,drops,stop,stoppedAt,hdc,pendingCount,finishedCount;
        Row rows[Capacity];
    };
    static_assert(sizeof(Terminal)==22592,"terminal side ABI");
    struct End : Cell<Row> {uint64_t completion,committed,retained;};
    End ends[Physical];
    uint64_t charged,cutDone;

    static unsigned home(uint64_t seq) {return unsigned((seq-1)%Physical);}
    static unsigned probe(unsigned first,unsigned j) {
        // Alternate halves rather than chasing the next producer's cursor.
        // 193 and 384 are coprime, so every candidate is visited at most once.
        static_assert(Physical==384,"recheck terminal probe stride");
        return (first+193*j)%Physical;
    }
    const End *findEnd(uint64_t seq) const {
        const unsigned first=home(seq);
        for(unsigned j=0;j<Physical;++j) {
            const auto &e=ends[probe(first,j)];
            if((load(e.tag)>>2)==seq)return &e;
        }
        return nullptr;
    }
    End *reserveEnd(uint64_t frontier,uint64_t &saved) {
        // Probe each distinct physical cell at most once. A writer owns
        // metadata, never a lock needed to admit another native call.
        const unsigned first=home(frontier+1);
        for(unsigned j=0;j<Physical;++j) {
            auto &e=ends[probe(first,j)];
            uint64_t prior=load(e.tag);
            // The caller may have been preempted for several laps. Its
            // original cursor is just a hint; eligibility is checked now.
            if(prior) {
                if((prior&3)!=Final || load(e.retained))continue;
                const uint64_t current=visible(load(nPush));
                if((prior>>2)>current || current-(prior>>2)<Depth-1)continue;
            }
            saved=prior;
            if(__atomic_compare_exchange_n(&e.tag,&prior,Publishing,false,
                                            __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return &e;
        }
        return nullptr;
    }
    uint64_t begin(Row &row) {
        if(!open())return 0;
        uint64_t saved=0;
        const uint64_t occupied=__atomic_fetch_add(&charged,1,__ATOMIC_ACQ_REL);
        End *e=occupied<Capacity?reserveEnd(visible(load(nPush)),saved):nullptr;
        if(!e) {
            __atomic_fetch_sub(&charged,1,__ATOMIC_RELEASE);
            lose(BeginBusy);
            return 0;
        }
        const uint64_t seq=record(pushes,nPush,BeginBusy,row);
        if(!seq) {
            store(e->tag,saved);
            __atomic_fetch_sub(&charged,1,__ATOMIC_RELEASE);
            return 0;
        }
        e->publish(row);
        return seq;
    }
    void finish(uint64_t seq,uint64_t now,Phase phase) {
        if(!seq || !open())return;
        const uint64_t frontier=load(nPush);
        if(frontier&Seal)return;
        if(seq>=Bound || seq>visible(frontier)){lose(FinishSequence);return;}
        auto *entry=const_cast<End *>(findEnd(seq));
        if(!entry){lose(FinishSequence);return;}
        auto &cell=*entry;
        const uint64_t ready=(seq<<2)|Ready;
        uint64_t prior=ready;
        if(!__atomic_compare_exchange_n(&cell.tag,&prior,seq<<2,false,
                                        __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)) {
            lose((prior>>2)!=seq?FinishSequence:(prior&3)==Final?FinishPhase:FinishBusy);
            return;
        }
        if(!open()){store(cell.tag,ready);return;}
        if(now<load(cell.words[1]) || !now || now>=Bound || phase==Pending || phase>Stalled) {
            lose(phase==Pending || phase>Stalled?FinishPhase:FinishTime);
            store(cell.tag,ready);
            return;
        }
        store(cell.completion,(now<<2)|phase);
        // Seal and completion commit share one atomic order. Recovery can
        // never complete a ticket from the pre-stop epoch.
        const uint64_t before=__atomic_fetch_add(&nDone,1,__ATOMIC_ACQ_REL);
        if(before&Seal){store(cell.tag,ready);return;}
        store(cell.committed,before+1);
        // Publish before deciding whether the row left v2. An undecided
        // row is pinned against reuse, and never emitted by the side report.
        // The zero-add is an acquire/release RMW ordered with push tickets.
        // Either eviction precedes it and is retained, or a later ticket
        // observes the already-readable final record.
        store(cell.retained,2);
        store(cell.tag,(seq<<2)|Final);
        const uint64_t high=__atomic_fetch_add(&nPush,0,__ATOMIC_ACQ_REL);
        const bool late=visible(high&~Seal)-seq>=64;
        store(cell.retained,late?1:0);
        if(!late)__atomic_fetch_sub(&charged,1,__ATOMIC_RELEASE);
    }
    static bool applyEnd(const End &entry,uint64_t tag,uint64_t doneAt,Row &row) {
        if((tag>>2)!=row.seq || !(tag&Ready))return false;
        if((tag&3)==Final) {
            const uint64_t completed=load(entry.committed);
            if(!completed)return false;
            if(completed<=doneAt) {
                const uint64_t value=load(entry.completion);
                row.done=value>>2;row.phase=uint32_t(value&3);
                if(!row.phase || !row.done || row.done<row.ns)return false;
            }
        }
        return load(entry.tag)==tag;
    }
    bool terminal(Terminal &out) const {
        if(!active())return false;
        const uint64_t cut=load(freeze);
        if(cut==UINT64_MAX)return false;
        const uint64_t lostAtStart=load(lost);
        const uint64_t p=cut?cutPush:visible(load(nPush));
        const uint64_t doneAt=cut?cutDone:load(nDone);
        if(doneAt&Seal)return false;
        out.version=1;out.attempts=p;out.drops=lostAtStart;
        out.stop=cut&7;out.stoppedAt=cut>>3;out.hdc=hdc;
        out.pendingCount=out.finishedCount=0;
        unsigned used=0;
        // Fixed-size local row, not a kernel-stack copy of the whole report.
        for(const auto &e:ends) {
            const uint64_t tag=load(e.tag),seq=tag>>2;
            if(!tag)continue;
            if(!seq || seq>p || !(tag&Ready))return false;
            if(p-seq<64)continue;
            if((tag&3)==Final) {
                const uint64_t retained=load(e.retained);
                if(retained>1)return false;
                if(!retained)continue;
            }
            if(used>=Capacity)return false;
            Row row{};
            e.read(row);
            if(row.seq!=seq || !applyEnd(e,tag,doneAt,row))return false;
            // Sort only the displaced subset. Each partition is ascending.
            unsigned at=used;
            while(at) {
                const auto &prev=out.rows[at-1];
                if(bool(prev.phase)<bool(row.phase) ||
                   (bool(prev.phase)==bool(row.phase) && prev.seq<row.seq))break;
                out.rows[at]=prev;
                --at;
            }
            out.rows[at]=row;
            ++used;
            if(row.phase)++out.finishedCount;
            else ++out.pendingCount;
        }
        if(used<Capacity)memset(out.rows+used,0,(Capacity-used)*sizeof(Row));
        return load(freeze)==cut && load(lost)==lostAtStart &&
               (cut || (visible(load(nPush))==p && load(nDone)==doneAt));
    }
