// Isolated CPU experiment. Not routed, compiled into a kext, or used by admission.
// Supply a bounded read callback over a snapshot. Never call a native method.
// Read only the current first item. Never dereference an earlier sample.
namespace GPU12Origin {
enum Stage : unsigned { Entry, FirstUpdate, QueueDone, EndReset, BeforeSubmit };
struct Sample {
    unsigned stage, bank, id, counter, slot, index, retired, dispatched, published;
    unsigned flags, stamp, queuedTail, writerTail, head, tail, sent, returned;
    unsigned outstandingItem, dispatchedItem;
};
static_assert(sizeof(Sample)==19*4,"only bounded logical fields");
constexpr unsigned Mask=511;

template<class Read>
bool observe(Sample &out,Stage stage,uint64_t owner,uint64_t stream,Read read) {
    out={};
    if(stage>BeforeSubmit || !owner || !stream)return false;
    // All native identities are local to a single pair of reads, never exported.
    struct View {
        uint64_t desc,scheduler,bank,item,ctx,channel,ring,map,image,page,queue,descriptor;
        uint64_t id,size,length,slot,index,r,d,p,flags,stamp,queuedTail,writerTail,head,tail,sent,returned;
    };
    auto scan=[&](View &s) {
        auto get=[&](uint64_t base,unsigned off,uint64_t &value,unsigned width=8) {
            value=0;
            return (base>>47)==0x1ffff && base<=UINT64_MAX-off-width &&
                   read(base+off,&value,width)==width;
        };
        auto eq=[&](uint64_t base,unsigned off,uint64_t expected,unsigned width=8) {
            uint64_t got;
            return get(base,off,got,width) && got==expected;
        };
        if(!eq(stream,0x10,owner) || !get(stream,0x20,s.scheduler) ||
           !eq(s.scheduler,0x10,owner) || !eq(s.scheduler,0xca8,stream) ||
           !get(stream,0x28,s.desc) || !eq(s.desc,0,1,1) || !eq(s.desc,0x25,0x1a3a0,4) ||
           !get(stream,0x50,s.bank,4) || s.bank>1)return false;
        // Only submitExecList selects the opposite bank. It may be unrelated.
        const unsigned chosen=unsigned(s.bank) ^ unsigned(stage==BeforeSubmit);
        if(!get(stream,0x30+chosen*16,s.item) || !get(s.item,0,s.ctx) ||
           !eq(s.ctx,0x50,owner) || !eq(s.ctx,0x6c,1,1) ||
           !get(s.ctx,0x7c,s.id,4) || s.id>=2047 ||
           !get(s.ctx,0x89,s.descriptor) || !(s.descriptor&1) ||
           ((s.descriptor>>37)&2047)!=s.id || !get(s.ctx,0xb8,s.channel) ||
           !get(s.ctx,0xb0,s.ring) || !eq(s.channel,0x130,s.ring) ||
           !eq(s.ring,0x10,owner) || !eq(s.ring,0x20,s.ctx) || !eq(s.ring,0x40,1,1) ||
           !get(s.ring,0x38,s.slot,4) || s.slot!=30 || !eq(s.channel,0x20,s.slot,4) ||
           !get(s.scheduler,0xaa0+8*30,s.queue) || !s.queue || s.item<s.queue ||
           s.item-s.queue>=0x4000 || ((s.item-s.queue)&31))return false;
        s.index=(s.item-s.queue)/32;
        if(!get(s.queue,0x4000,s.r) || !get(s.queue,0x4040,s.d) || !get(s.queue,0x4048,s.p) ||
           (s.r|s.d|s.p)>Mask || ((s.d-s.r)&Mask)>((s.p-s.r)&Mask) ||
           !get(s.item,0x1c,s.flags,4) || !get(s.item,0x18,s.stamp,4) ||
           !get(s.item,8,s.queuedTail,4) || !get(s.ring,0x64,s.writerTail,4) ||
           !get(s.ring,0x30,s.page) || !get(s.page,30*64,s.returned,4) ||
           !get(s.page,30*64+8,s.sent,4) || !get(s.ctx,0x98,s.map) ||
           !get(s.map,0x20,s.size) || s.size!=81920 || !get(s.map,0x38,s.image) ||
           (s.image&4095) || !get(s.ring,0x8c,s.length,4) ||
           s.length<4096 || s.length>32768 || (s.length&(s.length-1)) ||
           !eq(s.image,0x1010,0x1a034,4) || !eq(s.image,0x1018,0x1a030,4) ||
           !get(s.image,0x1014,s.head,4) || !get(s.image,0x101c,s.tail,4) ||
           (s.head&3) || (s.head&0x1ffffc)>=s.length ||
           ((s.tail|s.writerTail|s.queuedTail)&7) || s.tail>=s.length ||
           s.queuedTail>=s.length || s.writerTail>=s.length)return false;
        return true;
    };
    View a{},b{};
    static_assert(sizeof(View)==28*8,"view has no padding");
    if(!scan(a) || !scan(b) || memcmp(&a,&b,sizeof(a)))return false;
    const unsigned age=unsigned(a.index-a.r)&Mask;
    out={unsigned(stage),unsigned(a.bank) ^ unsigned(stage==BeforeSubmit),
         unsigned(a.id),unsigned(a.descriptor>>55)&63,30,unsigned(a.index),
         unsigned(a.r),unsigned(a.d),unsigned(a.p),unsigned(a.flags)&15,unsigned(a.stamp),
         unsigned(a.queuedTail),unsigned(a.writerTail),unsigned(a.head)&0x1ffffc,
         unsigned(a.tail),unsigned(a.sent),unsigned(a.returned),
         unsigned(age<((a.p-a.r)&Mask)),unsigned(age<((a.d-a.r)&Mask))};
    return true;
}
}
