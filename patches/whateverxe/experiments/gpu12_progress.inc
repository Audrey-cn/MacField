// Diagnostic acquisition only. Read current native bank items, never a saved
// pointer from an earlier enqueue. No new MMIO, waits, wake leases or writes.
namespace GPU12Progress {
enum Boundary : uint32_t { List=1, Status=2, Cut=3 };
enum State : uint32_t { Empty, Torn, Stamp, Image };
struct Bank {
    uint32_t state, id, slot, value, submitted, length, head, tail;
};
struct Sample {
    uint64_t seq, begin, end, event;
    uint32_t boundary, active;
    Bank banks[4];
};
struct Window {
    uint64_t attempts;
    Sample rows[64];
    void append(Sample &sample) {
        sample.seq=++attempts;
        rows[(sample.seq-1)%64]=sample;
    }
};
static_assert(sizeof(Sample)==168 && sizeof(Window)==10760,"progress ABI");
// Only export defined event fields. No raw reserved bits or native arguments.
inline uint64_t identity(const TGLCSB::Event &e) {
    return uint64_t(e.away.id) | uint64_t(e.away.counter)<<11 |
           uint64_t(e.to.id)<<17 | uint64_t(e.to.counter)<<28 |
           uint64_t(e.engineClass)<<34 | uint64_t(e.engineInstance)<<37 |
           uint64_t(e.kind)<<43 | uint64_t(e.detail)<<47 |
           uint64_t(e.waitDetail)<<51 | uint64_t(e.semaphoreWaitMode)<<58;
}
template<class Read>
inline void collect(Sample &s,uint64_t scheduler,uint64_t owner,uint64_t stream,Read read) {
    s.active=2; // unknown, never treat a failed read as an idle engine
    auto field=[&](uint64_t p,unsigned off,uint64_t &v,unsigned n=8) {
        v=0;return (p>>47)==0x1ffff && p<=UINT64_MAX-off-n && read(p+off,&v,n)==n;
    };
    uint64_t v=0;
    auto same=[&](uint64_t p,unsigned off,uint64_t want,unsigned n=8) {
        return field(p,off,v,n) && v==want;
    };
    // compute stream comes either from native callbacks or the scheduler at STOP
    if(!stream && !field(scheduler,0xca8,stream))return;
    if(!scheduler && !field(stream,0x20,scheduler))return;
    uint64_t desc=0,active=0;
    auto current=[&] {
        return same(scheduler,0x10,owner) && same(scheduler,0xca8,stream) &&
               same(stream,0x10,owner) && same(stream,0x20,scheduler) &&
               same(stream,0x28,desc) && same(desc,0,1,1) && same(desc,0x25,0x1a3a0,4) &&
               same(stream,0x50,active,4);
    };
    if(!owner || !field(stream,0x28,desc) || !field(stream,0x50,active,4) || active>1 || !current())return;
    for(unsigned i=0;i<4;++i) {
        auto &b=s.banks[i];b.state=Torn;
        uint64_t item=0,ctx=0,id=0,descriptor=0,ring=0,page=0,index=0,returned=0,submitted=0;
        const unsigned off=0x30+8*i;
        if(!field(stream,off,item))continue;
        if(!item) { if(same(stream,off,0))b.state=Empty;continue; }
        auto stable=[&] {
            return same(stream,off,item) && same(item,0,ctx) && same(ctx,0x50,owner) &&
                same(ctx,0x6c,1,1) && same(ctx,0x7c,id,4) && same(ctx,0x89,descriptor) &&
                same(ctx,0xb0,ring) && same(ring,0x10,owner) && same(ring,0x20,ctx) &&
                same(ring,0x40,1,1) && same(ring,0x30,page) && same(ring,0x38,index,4);
        };
        if(!field(item,0,ctx) || !field(ctx,0x7c,id,4) || id>=2047 ||
           !field(ctx,0x89,descriptor) || !(descriptor&1) || ((descriptor>>37)&2047)!=id ||
           !field(ctx,0xb0,ring) || !field(ring,0x30,page) || !field(ring,0x38,index,4) ||
           index<24 || index>31 || !stable())continue;
        const unsigned pos=unsigned(index)*64;
        if(!field(page,pos,returned,4) || !field(page,pos+8,submitted,4))continue;
        uint64_t mapping=0,size=0,cpu=0,length=0,head=0,tail=0;
        // Saved LRC offsets can lag a running engine. Require both register
        // names and a stable pair of values. Never expose the ring address.
        const bool image=field(ctx,0x98,mapping) && field(mapping,0x20,size) && size==81920 &&
            field(mapping,0x38,cpu) && !(cpu&4095) && field(ring,0x8c,length,4) &&
            length>=4096 && length<=32768 && !(length&(length-1)) &&
            same(cpu,0x1010,0x1a034,4) && same(cpu,0x1018,0x1a030,4) &&
            field(cpu,0x1014,head,4) && field(cpu,0x101c,tail,4) &&
            !(head&3) && !(tail&7) && (head&0x1ffffc)<length && tail<length &&
            same(cpu,0x1014,head,4) && same(cpu,0x101c,tail,4) &&
            same(cpu,0x1010,0x1a034,4) && same(cpu,0x1018,0x1a030,4) &&
            same(ctx,0x98,mapping) && same(mapping,0x20,size) &&
            same(mapping,0x38,cpu) && same(ring,0x8c,length,4);
        if(!same(page,pos,returned,4) || !same(page,pos+8,submitted,4) || !stable())continue;
        b.state=Stamp;b.id=uint32_t(id);b.slot=uint32_t(index);
        b.value=uint32_t(returned);b.submitted=uint32_t(submitted);
        if(image) {
            b.state=Image;b.length=uint32_t(length);
            b.head=uint32_t(head&0x1ffffc);b.tail=uint32_t(tail);
        }
    }
    if(current())s.active=uint32_t(active);
    else memset(s.banks,0,sizeof(s.banks));
}
}
