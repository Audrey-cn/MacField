// GPU-12, diagnostic variant only. Observe typed scheduler arguments before
// native notify. No addresses, descriptors or application bytes in the output.
// The short writer lease is never held while calling the driver or reading
// ring storage. A missed sample is preferable to delaying enqueue or reset.
namespace GPU12Trace {
enum Phase : uint32_t { Pending, Accepted, Refused, Stalled };
enum Packet : uint32_t { Unavailable, Other, Plain, HDC };
enum Stop : uint32_t { BeforeStop=1, RingDump, Recovery, StreamReset };
struct Row {
    uint64_t seq, ns, done;
    uint32_t slot, returned, retired, pushed, wait, goal, seen, context;
    uint32_t stamp, tail, begin, length, offset, packet, phase, flags;
};
struct Report {
    uint64_t version, attempts, drops, stop, stoppedAt, hdc;
    Row rows[64];
};
static_assert(sizeof(Row)==88 && sizeof(Report)==5680,"CPU decoder ABI");
struct Recorder {
    Report data;
    uint32_t enabled, writer;
    uint64_t lost, freeze;
    bool active() const { return __atomic_load_n(&enabled,__ATOMIC_ACQUIRE)!=0; }
    bool enter() {
        uint32_t empty=0;
        return __atomic_compare_exchange_n(&writer,&empty,1U,false,__ATOMIC_ACQUIRE,__ATOMIC_RELAXED);
    }
    void leave() { __atomic_store_n(&writer,0U,__ATOMIC_RELEASE); }
    void arm(bool candidate) {
        data.version=1; data.hdc=candidate;
        __atomic_store_n(&enabled,1U,__ATOMIC_RELEASE);
    }
    template<class Clock> void stop(Clock clock,Stop why) {
        if(!active())return;
        uint64_t empty=0;
        // Block new writers before reading the clock. A preempted
        // stopper must never publish a timestamp older than a valid row.
        if(!__atomic_compare_exchange_n(&freeze,&empty,UINT64_MAX,false,__ATOMIC_ACQ_REL,__ATOMIC_RELAXED))return;
        const uint64_t now=clock();
        if(now && !(now>>61))__atomic_store_n(&freeze,(now<<3)|why,__ATOMIC_RELEASE);
    }
    bool open() const { return active() && !__atomic_load_n(&freeze,__ATOMIC_ACQUIRE); }
    uint64_t begin(Row &r) {
        if(!open())return 0;
        if(!enter()) { __atomic_fetch_add(&lost,1,__ATOMIC_RELAXED);return 0; }
        if(!open()){leave();return 0;}
        r.seq=++data.attempts;
        data.rows[(r.seq-1)%64]=r;
        leave();return r.seq;
    }
    void finish(uint64_t seq,uint64_t now,Phase phase) {
        if(!seq || !open())return;
        if(!enter()){__atomic_fetch_add(&lost,1,__ATOMIC_RELAXED);return;}
        auto &r=data.rows[(seq-1)%64];
        if(open() && r.seq==seq && r.phase==Pending && now>=r.ns){r.phase=phase;r.done=now;}
        else if(open())__atomic_fetch_add(&lost,1,__ATOMIC_RELAXED);
        leave();
    }
    bool copy(Report &out) {
        if(!active() || !enter())return false;
        memcpy(&out,&data,sizeof(out));
        const uint64_t cut=__atomic_load_n(&freeze,__ATOMIC_ACQUIRE);
        if(cut==UINT64_MAX){leave();return false;}
        out.stop=cut&7;out.stoppedAt=cut>>3;
        out.drops=__atomic_load_n(&lost,__ATOMIC_RELAXED);
        leave();return true;
    }
};
// A single, exact two-packet completion and its terminal MI_REPORT_HEAD.
// The optional alignment DWORD belongs to this submission. Never search
// outside [begin,tail), e.g. into a similar tuple from an earlier job.
inline Packet match(const uint32_t *w,uint64_t gpu,uint32_t stamp) {
    if((w[0]&~0x200U)!=0x7a000004 || (w[1]&~0x10000000U)!=0x40105021 || (w[2]&3) ||
       w[3]>0xffff || w[4] || w[5] || w[6]!=0x7a000004 || w[7]!=(0x00104498|((w[1]>>20)&0x100)) ||
       (uint64_t(w[9])<<32|w[8])!=gpu || w[10]!=stamp || w[11] || w[12]!=0x03800000)
        return Other;
    return (w[0]&0x200)?HDC:Plain;
}
template<class Read>
inline void inspect(Row &r,const TGLPushWait::Snapshot &s,uint64_t context,Read read) {
    // Same bounded, nofault storage contract as TGLHangDetail. Recheck
    // identity, stamp, offsets and bytes after the copy. No live MMIO.
    auto get=[&](uint64_t p,uint32_t off,uint64_t &out,unsigned n=8) {
        out=0;return (p>>47)==0x1ffff && p+off+n>p && read(p+off,&out,n)==n;
    };
    uint64_t ring=0,mapping=0,cpu=0,size=0,length=0,base=0,stamp=0,id=0,v=0;
    auto equal=[&](uint64_t p,uint32_t off,uint64_t expected,unsigned n=8) {
        return get(p,off,v,n) && v==expected;
    };
    auto stable=[&] {
        return equal(context,0xb8,s.state) && equal(s.state,0x130,ring) && equal(context,0xb0,ring) &&
            equal(context,0x50,s.owner) && equal(context,0x7c,id,4) && equal(context,0x6c,1,1) &&
            equal(ring,0x10,s.owner) && equal(ring,0x20,context) && equal(ring,0x40,1,1) &&
            equal(ring,0x30,s.stamps) && equal(ring,0x38,r.slot,4) && equal(ring,0x28,base) &&
            equal(ring,0x44,stamp,4) && equal(s.stamps,64*r.slot+8,stamp,4) &&
            equal(ring,0x64,r.tail,4) && equal(ring,0x68,r.begin,4) &&
            equal(ring,0x80,mapping) && equal(ring,0x8c,length,4) &&
            equal(mapping,0x38,cpu) && equal(mapping,0x20,size);
    };
    if(r.slot<24 || r.slot>31 || r.slot!=s.index || !(r.flags&1) ||
       !get(s.state,0x130,ring) || !get(context,0x7c,id,4) || id>=2048 ||
       !get(ring,0x44,stamp,4) || !get(ring,0x28,base) || !base || base>>48 || (base&4095) ||
       !get(ring,0x80,mapping) || !get(mapping,0x38,cpu) || !get(mapping,0x20,size) ||
       !get(ring,0x8c,length,4) || length<4096 || length>32768 || (length&(length-1)) ||
       size<length || (cpu>>47)!=0x1ffff || cpu+length<=cpu || (cpu&4095) ||
       r.tail>=length || r.begin>=length || (r.tail&7) || (r.begin&3) || !stable())return;
    const uint32_t span=(r.tail-r.begin)&(length-1);
    if(span<52)return;
    const unsigned bytes=span>=56?56:52;
    const unsigned at=(r.tail-bytes)&(length-1);
    auto take=[&](uint32_t *w) {
        const unsigned one=length-at<bytes?unsigned(length-at):bytes;
        return read(cpu+at,w,one)==one && (one==bytes || read(cpu,w+one/4,bytes-one)==bytes-one);
    };
    uint32_t a[14]{},b[14]{};
    if(!take(a) || !take(b) || memcmp(a,b,bytes) || !stable())return;
    r.context=uint32_t(id);r.stamp=uint32_t(stamp);r.length=uint32_t(length);r.packet=Other;
    const unsigned pad=(a[bytes/4-1]==0)?1:0;
    if(bytes<52+4*pad)return;
    const auto kind=match(a+bytes/4-13-pad,base+64*r.slot,r.stamp);
    if(kind!=Other){r.packet=kind;if(a[bytes/4-12-pad]&0x10000000U)r.flags|=4;r.offset=(r.tail-52-4*pad)&(length-1);}
}
}
