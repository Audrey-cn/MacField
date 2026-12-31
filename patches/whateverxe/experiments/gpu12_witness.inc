// Address-free RCS transition observer. The nofault reader is injected.
// Each pair belongs to one native callback. No old work item is dereferenced.
namespace GPU12Witness {
constexpr unsigned Depth=64;
struct Point {
    uint64_t begin,end;
    uint32_t active,id,counter,count,pending,pendingCounter,pendingCount;
    uint32_t aliases,ccs,context,returned,submitted,tail;
    uint16_t flags,ccsActive;
};
struct Row {
    uint64_t seq,rcsEpoch,ccsEpoch,ordinal,event;
    Point before,after;
};
struct Packet {
    uint64_t version,why,at,lost,attempts;
    Row rows[Depth];
};
static_assert(sizeof(Point)==72 && sizeof(Row)==184 && sizeof(Packet)==11816,"witness ABI");

template<class Read>
inline bool banks(Point &p,uint64_t rcs,uint64_t owner,bool both,Read read) {
    struct View {
        uint64_t active,ref[2],ctx[2],id[2],desc[2],count[2];
    };
    auto once=[&](View &v) {
        auto get=[&](uint64_t addr,unsigned off,uint64_t &dst,unsigned n=8) {
            dst=0;
            return (addr>>47)==0x1ffff && addr<=UINT64_MAX-off-n && read(addr+off,&dst,n)==n;
        };
        uint64_t who=0;
        if(!owner || !get(rcs,0x10,who) || who!=owner || !get(rcs,0x50,v.active,4) || v.active>1)
            return false;
        for(unsigned i=0;i<(both?2U:1U);i++) {
            if(!get(rcs,0x30+16*(unsigned(v.active)^i),v.ref[i]) ||
               !get(v.ref[i],0,v.ctx[i]) || !get(v.ctx[i],0x50,who) || who!=owner ||
               !get(v.ctx[i],0x7c,v.id[i],4) || v.id[i]>=2047 ||
               !get(v.ctx[i],0x89,v.desc[i]) || !(v.desc[i]&1) ||
               ((v.desc[i]>>37)&2047)!=v.id[i] || !get(v.ctx[i],0x62,v.count[i],2))return false;
        }
        return true;
    };
    View a{},b{};
    if(!once(a) || !once(b) || memcmp(&a,&b,sizeof(a)))return false;
    p.active=uint32_t(a.active);p.id=uint32_t(a.id[0]);p.counter=uint32_t(a.desc[0]>>55)&63;
    p.count=uint32_t(a.count[0]);
    if(both) {
        p.pending=uint32_t(a.id[1]);p.pendingCounter=uint32_t(a.desc[1]>>55)&63;
        p.pendingCount=uint32_t(a.count[1]);
        p.aliases=unsigned(a.ref[0]==a.ref[1]) | (unsigned(a.ctx[0]==a.ctx[1])<<1) |
                  (unsigned(a.desc[0]==a.desc[1])<<2);
    }
    return true;
}
template<class Read>
inline void sample(Point &p,uint64_t owner,uint64_t rcs,uint64_t ccs,bool both,Read read) {
    if(banks(p,rcs,owner,both,read))p.flags=1;
    p.ccsActive=2; // unavailable, never infer bank zero
    if(!ccs)return;
    GPU12Progress::Sample s{};
    GPU12Progress::collect(s,0,owner,ccs,read);
    if(s.active>1)return;
    p.ccsActive=uint16_t(s.active);
    for(unsigned i=0;i<4;i++) {
        const auto &b=s.banks[i];
        if(b.state==GPU12Progress::Torn) {p.flags|=2;continue;}
        if(b.state<GPU12Progress::Stamp || b.slot!=30)continue;
        if(p.ccs && (p.context!=b.id || p.returned!=b.value || p.submitted!=b.submitted ||
                     p.tail!=b.tail))p.flags|=4;
        if(b.state!=GPU12Progress::Image)p.flags|=8;
        p.ccs|=1U<<i;p.context=b.id;p.returned=b.value;p.submitted=b.submitted;p.tail=b.tail;
    }
}
// Only export after seal and writer release. A stop inside a native call retains
// its before point; a stop inside a sample invalidates the cohort.
struct Recorder {
    Packet data;
    uint32_t enabled,gate;
    enum : unsigned { Busy=1, Lost=2, Sealed=4, Ready=8 };
    void arm() {data.version=2;__atomic_store_n(&enabled,1U,__ATOMIC_RELEASE);}
    bool open() const {
        return __atomic_load_n(&enabled,__ATOMIC_ACQUIRE) &&
               !(__atomic_load_n(&gate,__ATOMIC_ACQUIRE)&Sealed);
    }
    bool lock() {
        uint32_t free=0;
        if(!open())return false;
        if(__atomic_compare_exchange_n(&gate,&free,Busy,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return true;
        if(!(free&Sealed))__atomic_fetch_or(&gate,Lost,__ATOMIC_ACQ_REL);
        return false;
    }
    void release() {__atomic_fetch_and(&gate,~Busy,__ATOMIC_RELEASE);}
    template<class Clock>
    void stop(Clock clock,unsigned why) {
        if(!open())return;
        auto old=__atomic_fetch_or(&gate,Sealed,__ATOMIC_ACQ_REL);
        if(old&Sealed)return;
        data.why=why;data.at=clock();data.lost=unsigned(bool(old&(Busy|Lost)));
        __atomic_fetch_or(&gate,Ready,__ATOMIC_RELEASE);
    }
    template<class Clock,class Read>
    uint64_t mark(uint64_t token,uint64_t owner,uint64_t rcs,uint64_t ccs,
                  uint64_t re,uint64_t ce,uint64_t ordinal,uint64_t event,Clock clock,Read read) {
        if(!lock())return 0;
        const bool first=!token;
        if(first)token=++data.attempts;
        auto &r=data.rows[(token-1)%Depth];
        if(first)r=Row{token,re,ce,ordinal,event,{},{}};
        if(!token || token!=data.attempts || r.seq!=token || r.rcsEpoch!=re ||
           r.ccsEpoch!=ce || r.ordinal!=ordinal || r.event!=event || r.after.begin) {
            __atomic_fetch_or(&gate,Lost,__ATOMIC_RELAXED);
            release();return 0;
        }
        auto &p=first?r.before:r.after;
        p.begin=clock();sample(p,owner,rcs,ccs,first,read);p.end=clock();
        release();return token;
    }
    bool copy(Packet &out) const {
        auto state=__atomic_load_n(&gate,__ATOMIC_ACQUIRE);
        if(!(state&Ready) || (state&Busy))return false;
        memcpy(&out,&data,sizeof(out));
        if(state&Lost)out.lost=1;
        return true;
    }
};
}
