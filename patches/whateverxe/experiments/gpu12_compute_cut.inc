// Winning Cut callback only. The saved context tail may lag the device.
// No MMIO, waiting, allocation or access via a previous submission's pointer.
struct ComputeReceipt {
    // status, begin/end, active, bank, context, slot, seen, sent, ring length,
    // saved head/tail, offset, flush DW0/1, store DW1, immediate, live tail,
    // live begin, equality of cpu stamp pages with a later cache sample.
    uint64_t v[20];
    enum : unsigned { None,NoImage,Owner,Missing,Changed,Other,Observed };
};
struct ComputeCut {
    ComputeReceipt proof;
    uint64_t stampPage;
    uint32_t ready;

    template<class Read>
    unsigned inspect(const GPU12Progress::Sample &s,uint64_t scheduler,uint64_t owner,Read &read) {
        using R=ComputeReceipt;
        if(s.boundary!=GPU12Progress::Cut || s.active>1 || !owner)return R::NoImage;
        // Retain the exact position. An identical value in a second bank
        // does not extend this observation to that bank.
        unsigned k=4;
        constexpr unsigned targets[]{30,24,28};
        for(auto slot:targets) {
            for(unsigned j=0;j<4;++j) {
                unsigned i=(2*s.active+j)&3U;
                if(s.banks[i].state==GPU12Progress::Image && s.banks[i].slot==slot) {
                    k=i;break;
                }
            }
            if(k<4)break;
        }
        if(k==4)return R::NoImage;
        const auto &b=s.banks[k];
        if(b.length<4096 || b.length>32768 || (b.length&(b.length-1)) ||
           b.head>=b.length || b.tail>=b.length || (b.head&3) || (b.tail&7))return R::Owner;
        struct Link {
            uint64_t stream,engine,item,ctx,desc,ring,page,gpu,mapping,bytes,cpu,lrc,view,head,tail,begin;
        } a{},z{};
        auto get=[&](uint64_t p,unsigned off,uint64_t &v,unsigned n=8){
            v=0;
            return TGLHangPending::kernelRange(p,off+n) && read(p+off,&v,n)==n;
        };
        auto is=[&](uint64_t p,unsigned off,uint64_t expected,unsigned n=8){
            uint64_t v=0;
            return get(p,off,v,n) && v==expected;
        };
        auto bind=[&](Link &x){
            return is(scheduler,0x10,owner) && get(scheduler,0xca8,x.stream) &&
                is(x.stream,0x10,owner) && is(x.stream,0x20,scheduler) &&
                get(x.stream,0x28,x.engine) && is(x.engine,0,1,1) && is(x.engine,0x25,0x1a3a0,4) &&
                is(x.stream,0x50,s.active,4) && get(x.stream,0x30+8*k,x.item) && get(x.item,0,x.ctx) &&
                is(x.ctx,0x50,owner) && is(x.ctx,0x6c,1,1) && is(x.ctx,0x7c,b.id,4) &&
                get(x.ctx,0x89,x.desc) && (x.desc&1) && ((x.desc>>37)&2047)==b.id &&
                get(x.ctx,0xb0,x.ring) && is(x.ring,0x10,owner) && is(x.ring,0x20,x.ctx) &&
                is(x.ring,0x40,1,1) && get(x.ring,0x30,x.page) && is(x.ring,0x38,b.slot,4) &&
                is(x.page,b.slot*64,b.value,4) && is(x.page,b.slot*64+8,b.submitted,4) &&
                get(x.ring,0x28,x.gpu) && x.gpu>=4096 && !(x.gpu>>48) && !(x.gpu&4095) &&
                get(x.ring,0x80,x.mapping) && is(x.ring,0x8c,b.length,4) &&
                get(x.mapping,0x20,x.bytes) && x.bytes>=b.length && get(x.mapping,0x38,x.cpu) &&
                !(x.cpu&4095) && TGLHangPending::kernelRange(x.cpu,b.length) &&
                get(x.ctx,0x98,x.lrc) && is(x.lrc,0x20,81920) && get(x.lrc,0x38,x.view) &&
                !(x.view&4095) && is(x.view,0x1010,0x1a034,4) && is(x.view,0x1018,0x1a030,4) &&
                get(x.view,0x1014,x.head,4) && !(x.head&3) && (x.head&0x1ffffc)==b.head &&
                is(x.view,0x101c,b.tail,4) && get(x.ring,0x64,x.tail,4) && get(x.ring,0x68,x.begin,4) &&
                x.tail<b.length && x.begin<b.length && !(x.tail&7) && !(x.begin&3);
        };
        if(!bind(a))return R::Owner;
        const unsigned at=(b.tail-56U)&(b.length-1);
        const unsigned n=b.length-at<56?b.length-at:56;
        auto copy=[&](uint32_t *words) {
            return read(a.cpu+at,words,n)==n && (n==56 || read(a.cpu,words+n/4,56-n)==56-n);
        };
        uint32_t first[14]{},second[14]{};
        if(!copy(first) || !copy(second))return R::Missing;
        if(memcmp(first,second,sizeof(first)) || !bind(z) || memcmp(&a,&z,sizeof(a)))return R::Changed;
        // Never search the ring. Exactly one trailer can end at saved TAIL.
        auto w=first+(first[13]!=0);
        if(GPU12Trace::match(w,a.gpu+64*b.slot,b.submitted)==GPU12Trace::Other ||
           (uint64_t(w[3])<<32|w[2])!=a.gpu-4096)return R::Other;
        auto v=proof.v;
        v[3]=s.active;v[4]=k;v[5]=b.id;v[6]=b.slot;v[7]=b.value;v[8]=b.submitted;
        v[9]=b.length;v[10]=b.head;v[11]=b.tail;v[12]=(at+4*(w-first))&(b.length-1);
        v[13]=w[0];v[14]=w[1];v[15]=w[7];v[16]=w[10];v[17]=a.tail;v[18]=a.begin;
        stampPage=a.page;
        return R::Observed;
    }
    template<class Read,class Clock>
    void take(const GPU12Progress::Sample &s,uint64_t scheduler,uint64_t owner,Read read,Clock now) {
        proof.v[1]=now();
        proof.v[0]=inspect(s,scheduler,owner,read);
        proof.v[2]=now();
        __atomic_store_n(&ready,1U,__ATOMIC_RELEASE);
    }
};
static_assert(sizeof(ComputeReceipt)==160,"compute cut ABI");
