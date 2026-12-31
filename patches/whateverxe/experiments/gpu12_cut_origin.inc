// Private addresses are equality keys, never inputs to a later dereference.
// Only v[] leaves the driver. One winning Cut, no second writer.
struct OriginReceipt {
    // render start/copied/recheck/end, status, bank, witness seq/ordinal,
    // latest push seq, association, matching callback masks before/after,
    // match in original Cut bank, equal RCS/CCS stamp page, later check,
    // common stamp GPU address.
    uint64_t v[16];
    enum : unsigned { NoWitness=1,Owner,Missing,Changed,Stable };
    enum : unsigned { NoPacket,NoTicket,Unaccepted,DifferentPacket,DifferentObjects,Match };
    enum : unsigned { Skipped,LaterOwner,LaterWindow,LaterCache,Same };
};
static_assert(sizeof(OriginReceipt)==128,"origin ABI");
struct Origin {
    using R=OriginReceipt;
    using W=GPU12Witness::Recorder;
    using T=GPU12Trace::Recorder;
    using Key=GPU12Progress::Key;
    struct Link {
        uint64_t scheduler,stream,item,ring,fields[TGLHangDetail::Fields];
    } render;
    Key banks[4];
    OriginReceipt proof;
    uint8_t commands[32768],cache[2048];
    uint32_t ready;

    // The winning stop seals the witness gate before invoking this code.
    static bool witnessed(const W &w) {
        return __atomic_load_n(&w.gate,__ATOMIC_ACQUIRE)==(W::Ready|W::Sealed) &&
               w.data.attempts && !w.data.lost && w.data.why==1;
    }
    template<class Read>
    bool bind(Link &a,const W &w,uint64_t scheduler,uint64_t owner,uint64_t expected,Read &read) {
        using namespace TGLHangDetail;
        auto get=[&](uint64_t base,unsigned off,uint64_t &x,unsigned n=8){
            x=0;return kernelRange(base,off+n) && read(base+off,&x,n)==n;
        };
        auto same=[&](uint64_t base,unsigned off,uint64_t value,unsigned n=8){
            uint64_t x=0;return get(base,off,x,n) && x==value;
        };
        const auto &ref=w.refs[2];
        uint64_t ctx=0;
        const auto f=a.fields;
        const unsigned bank=unsigned(proof.v[5]);
        a.scheduler=scheduler;
        return owner && same(scheduler,0x10,owner) && get(scheduler,0xca0,a.stream) &&
            same(a.stream,0x10,owner) && same(a.stream,0x20,scheduler) &&
            same(a.stream,0x50,bank,4) && get(a.stream,0x30+16*bank,a.item) && a.item==ref[0] &&
            get(a.item,0,ctx) && ctx==ref[1] && same(ctx,0x6c,0,1) && get(ctx,0xb0,a.ring) &&
            ownership(f,a.ring,expected,read) && f[Context]==ctx && f[Owner]==owner &&
            f[Descriptor]==ref[2] && f[ContextID]==((ref[2]>>37)&2047) &&
            f[LRCSize]==81920 && f[StampIndex]==1 && f[RingLength]==sizeof(commands);
    }
    template<class Read>
    void sample(const W &w,uint64_t scheduler,uint64_t owner,uint64_t expected,
                uint8_t *scratch,Read &read,bool second) {
        using namespace TGLHangDetail;
        auto v=proof.v;
        if(!second) {
            v[4]=R::NoWitness;
            if(!witnessed(w) || !w.data.at || w.data.at>=v[0])return;
            const auto &r=w.data.rows[(w.data.attempts-1)%GPU12Witness::Depth];
            if(r.seq!=w.data.attempts || !r.ordinal || !r.after.end || r.after.end>=w.data.at ||
               r.after.flags!=1 || r.before.flags!=1 || r.after.active>1 ||
               r.before.active!=1-r.after.active)return;
            v[5]=r.after.active;v[6]=r.seq;v[7]=r.ordinal;
        } else if(v[4]!=R::Stable)return;
        Link start{},end{};
        v[4]=R::Owner;
        if(!bind(start,w,scheduler,owner,expected,read))return;
        if(second && memcmp(&start,&render,sizeof(start))){v[4]=R::Changed;return;}
        // HEAD is unavailable until recovery wake. Save one whole CPU ring
        // privately, then compare page by page using existing fixed scratch.
        auto block=[&](uint64_t src,uint8_t *dest,unsigned n) {
            v[4]=R::Missing;
            if(!kernelRange(src,n) || read(src,second?scratch:dest,n)!=n)return false;
            v[4]=R::Changed;
            return !second || !memcmp(dest,scratch,n);
        };
        for(unsigned i=0;i<sizeof(commands);i+=4096)
            if(!block(start.fields[RingCPU]+i,commands+i,4096))return;
        if(!block(start.ring+0xa0,cache,sizeof(cache)) ||
           !bind(end,w,scheduler,owner,expected,read) || memcmp(&start,&end,sizeof(start)))return;
        if(!second)render=start;
        v[4]=R::Stable;
    }
    void correlate(const W &w,const T &t,const ComputeCut &c,uint64_t begin) {
        const auto p=c.proof.v;
        if(p[0]!=ComputeReceipt::Observed)return;
        auto v=proof.v;
        if(v[4]==R::Stable) {
            v[13]=render.fields[TGLHangDetail::Stamps]==c.stampPage;
            v[15]=render.fields[TGLHangDetail::StampGPU]==c.source.v[4];
        }
        v[12]=!memcmp(&c.key,&banks[p[4]],sizeof(Key));
        if(witnessed(w) && p[6]==30) {
            for(unsigned side=0;side<2;++side)
                for(unsigned i=0;i<4;++i)
                    if(!memcmp(&c.key,&w.keys[side][i],sizeof(Key)))v[10+side]|=1U<<i;
        }
        v[9]=R::NoTicket;
        if(T::load(t.lost))return;
        for(uint64_t i=t.cutPush;i && t.cutPush-i<64;--i) {
            GPU12Trace::Row row{};
            if(!t.pushes.read(i-1,row))return;
            if(row.slot!=p[6])continue;
            const auto e=t.findEnd(i);
            if(!e)return;
            const uint64_t tag=T::load(e->tag);
            if(!T::applyEnd(*e,tag,t.cutDone,row))return;
            GPU12Trace::Source value{};
            for(unsigned k=0;k<8;k++)value.v[k]=T::load(e->source.v[k]);
            if(tag!=T::load(e->tag))return;
            v[8]=i;v[9]=R::Unaccepted;
            if(row.phase!=GPU12Trace::Accepted || row.done>=begin)return;
            v[9]=R::DifferentPacket;
            // match() fixes every other DWORD including the write address,
            // report and pad. source also includes the first flush address.
            if(row.packet!=GPU12Trace::Plain || p[13]!=0x7a000004 ||
               row.stamp!=p[8] || row.tail!=p[11] || row.offset!=p[12] ||
               row.length!=p[9] || row.context!=p[5] || bool(row.flags&4)!=bool(p[14]&(1U<<28)))return;
            v[9]=memcmp(&value,&c.source,sizeof(value))?R::DifferentObjects:R::Match;
            return;
        }
    }
    unsigned later(const Pre &pre,const CacheProof &post,const uint32_t *window,
                   const uint8_t *rows,const uint64_t *owner,uint64_t bank) const {
        if(proof.v[4]!=R::Stable || post.v[0]!=CacheProof::Observed)return R::Skipped;
        const auto s=pre.slots[0][2*bank];
        if(bank!=proof.v[5] || render.scheduler!=pre.q[5] || render.stream!=pre.q[6] ||
           render.item!=s[0] || render.ring!=s[4] ||
           memcmp(render.fields,owner,sizeof(render.fields)))return R::LaterOwner;
        const unsigned head=pre.registers[0][1]&0x1ffffc;
        const unsigned start=(head-400U)&32767U,n=start>32768-400?32768-start:400;
        if(memcmp(commands+start,window,n) || (n<400 && memcmp(commands,window+n/4,400-n)))
            return R::LaterWindow;
        return memcmp(cache,rows,sizeof(cache))?R::LaterCache:R::Same;
    }
};
static_assert(sizeof(Origin)<36864,"fixed private origin budget");
