// First native RCS halt, CPU-only. No allocation or new MMIO on this path.
// Page data and references never enter the serialized first-stop receipt.
namespace GPU12First {
using Page=TGLHangGraph::Page;
using Pre=TGLHangPreStop::Capture;
using History=TGLSubmitHistory::History<>;
struct Receipt {
    // Main: ABI, reason, cut, pre, freeze, end, additional start/finish,
    // witness seq/ordinal, bank+1, identity checked, stable pages, chain
    // steps, candidate, preceding control (0=other,1=plain,2=HDC),
    // observed DWORD index, history sequence, ACTHD page seen, steps.
    uint64_t q[20];
    // Late: present, detail start/end, same owner, same pages, complete.
    uint64_t late[6];
};
static_assert(sizeof(Receipt)==208,"first receipt ABI");
struct Capture {
    enum : unsigned { Empty,Writing,Early,Comparing,Final };
    enum : unsigned { Good,MissingWitness,WrongItem,WrongOwner,UnstableImage,
                      BadActive,MissingPage,WrongRing,UnknownPath,ChangedOwner };
    static constexpr unsigned MaxPages=6;
    uint32_t state;
    Receipt receipt;
    uint64_t owner[TGLHangDetail::Fields],ring;
    uint32_t window[57]; // preceding report and 224-byte envelope
    Page pages[MaxPages],scratch;
    TGLSubmitHistory::Record history[3];

    bool copy(Receipt &out) const {
        const auto s=__atomic_load_n(&state,__ATOMIC_ACQUIRE);
        if(s<Early)return false;
        // The finalizer never rewrites q. Do not read a half-written late.
        memcpy(out.q,receipt.q,sizeof(out.q));
        if(s==Final)memcpy(out.late,receipt.late,sizeof(out.late));
        else memset(out.late,0,sizeof(out.late));
        return true;
    }
    bool identify(const GPU12Witness::Recorder &w,History &h,const Pre &pre) {
        using W=GPU12Witness::Recorder;
        auto q=receipt.q;
        const auto gate=__atomic_load_n(&w.gate,__ATOMIC_ACQUIRE);
        if(gate!=(W::Ready|W::Sealed) || !w.data.attempts || w.data.why!=1 ||
           w.data.lost || w.data.at>=q[2] || !h.stopped() || h.frozenAt!=q[4] ||
           __atomic_load_n(&h.drops,__ATOMIC_ACQUIRE))return false;
        const auto &row=w.data.rows[(w.data.attempts-1)%GPU12Witness::Depth];
        const auto n=__atomic_load_n(&h.attempts,__ATOMIC_ACQUIRE);
        if(row.seq!=w.data.attempts || !row.ordinal || !row.after.end || row.before.flags!=1 ||
           row.after.flags!=1 || row.before.active>1 || row.after.active!=1-row.before.active ||
           n<3 || !pre.q[4] || !pre.q[6] || memcmp(pre.slots[0],pre.slots[1],sizeof(pre.slots[0])))return false;
        q[8]=row.seq;q[9]=row.ordinal;q[10]=row.after.active+1;q[17]=n;
        q[1]=WrongItem;
        for(unsigned i=0;i<3;i++) {
            auto &r=history[i];
            if(History::copy(h.recent[(n-3+i)%256],r)!=n-2+i || r.q[0]!=1 ||
               r.q[4]!=i || r.q[5]!=pre.q[4] || r.q[6]!=pre.q[6] || r.q[7]!=row.rcsEpoch ||
               r.q[8]!=(i?row.after.active:row.before.active) || r.q[9] || r.q[10])return false;
        }
        const auto &a=history[0],&b=history[1],&m=history[2];
        const unsigned src=2*row.before.active,dst=2*row.after.active;
        const auto s=pre.slots[0][dst];
        if(a.q[3]!=b.q[3] || !a.q[15] || a.q[15]!=b.q[15] || m.q[3]!=UINT32_MAX ||
           a.q[11]+1!=row.ordinal || b.q[11]!=row.ordinal || m.q[11]!=row.ordinal ||
           !(a.q[1] && a.q[1]<a.q[2] && a.q[2]<row.before.begin && row.before.begin<row.before.end &&
             row.before.end<row.after.begin && row.after.begin<row.after.end && row.after.end<b.q[1] &&
             b.q[1]<b.q[2] && b.q[2]<w.data.at && q[3]<m.q[1] && m.q[1]<m.q[2] && m.q[2]<q[4]) ||
           memcmp(w.refs[0],a.slots[src],24) || memcmp(w.refs[1],a.slots[dst],24) ||
           memcmp(w.refs[2],b.slots[dst],24) || memcmp(a.slots[dst],b.slots[dst],32) ||
           memcmp(b.slots[dst],m.slots[dst],32) || !s[0] || s[0]!=w.refs[2][0] ||
           s[1]!=w.refs[2][1] || s[3]!=w.refs[2][2] || s[2]!=row.after.id ||
           s[9] || s[10]!=pre.q[4] || s[11]!=pre.q[4])return false;
        q[11]=1;ring=s[4];return true;
    }
    template<class Read,class Physical>
    unsigned collect(const Pre &pre,uint64_t expected,uint64_t direct,uint64_t limit,
                     Read &read,Physical &physical) {
        using namespace TGLHangDetail;
        auto q=receipt.q;
        auto r=pre.registers[0];
        const auto s=pre.slots[0][2*(q[10]-1)];
        auto awake=[](uint64_t ack) {return ack<UINT32_MAX && (ack&2U);};
        if(!awake(pre.q[9]) || !awake(r[26]) || !awake(pre.registers[1][26]))return BadActive;
        for(const auto &entry:history)if(!awake(entry.q[14]))return BadActive;
        constexpr unsigned positions[]{0,1,2,3,4,6,8,19,20};
        for(unsigned i:positions)
            if(r[i]!=pre.registers[1][i])return BadActive;
        if(r[6]!=0x61040001 || r[4] || r[8]!=0x0a000140 || r[19]!=0x40002098 ||
           r[20]!=(s[3]>>32) || !r[2] || !(r[3]&1))return BadActive;
        if(!ownership(owner,ring,expected,read) || owner[Context]!=s[1] ||
           owner[Owner]!=pre.q[4] || owner[Descriptor]!=s[3] || owner[ContextID]!=s[2] ||
           owner[LRCCPU]!=history[2].slots[2*(q[10]-1)][3] || owner[LRCSize]!=81920 ||
           owner[Stamps]!=s[5] || owner[StampIndex]!=s[6] ||
           owner[Retired]!=s[7] || owner[WriteIndex]!=s[8] || owner[RingLength]!=32768)return WrongOwner;
        auto exact=[&](uint64_t p,void *to,unsigned n){
            return kernelRange(p,n) && read(p,to,n)==n;
        };
        auto current=[&] {
            uint64_t now[Fields]{},item=0,ctx=0;
            uint32_t bank=2;
            return exact(pre.q[6]+0x50,&bank,4) && bank+1==q[10] &&
                   exact(pre.q[6]+0x30+16*bank,&item,8) && item==s[0] &&
                   exact(item,&ctx,8) && ctx==s[1] && ownership(now,ring,expected,read) &&
                   !memcmp(now,owner,sizeof(now));
        };
        if(!current())return ChangedOwner;
        auto page=[&](uint64_t gpu)->Page* {
            if(!gpu || gpu>>47)return nullptr;
            const auto key=gpu&~4095ULL;
            for(unsigned i=0;i<q[12];++i)if(pages[i].q[0]==key)return &pages[i];
            if(q[12]>=MaxPages)return nullptr;
            auto &p=pages[q[12]];
            auto fill=[&](Page &v) {
                v.q[0]=key;v.q[1]=1;v.q[7]=1;
                mappedPage(v,owner,direct,limit,read,physical);
                return v.q[2]==4096 && v.q[3]==1 && !v.q[4] && v.q[5]==1 && !v.q[6];
            };
            // A stable PTE alone cannot rule out mutation of the command bytes.
            memset(&scratch,0,sizeof(scratch));
            if(!fill(p) || !fill(scratch) || memcmp(&scratch,&p,sizeof(p)))return nullptr;
            ++q[12];return &p;
        };
        const uint64_t point=r[8];
        if(!page(point))return MissingPage;
        q[18]=1;
        const auto head=r[1]&0x1ffffcU,tail=r[0]&0x1ffff8U;
        if(head>=32768 || tail>=32768 || ((head-tail)&32767U)<228)return WrongRing;
        auto envelope=[&](uint32_t *dst) {
            const unsigned start=(head-228U)&32767U,first=start>32768-228?32768-start:228;
            return exact(owner[RingCPU]+start,dst,first) &&
                   (first==228 || exact(owner[RingCPU],dst+first/4,228-first));
        };
        uint32_t lrc=0;
        if(!exact(owner[LRCCPU]+0x1024,&lrc,4) || lrc!=r[2] || !envelope(window) ||
           window[0]!=0x03800000 || window[16]!=0x18900101 || window[19] ||
           window[50]!=0x7a000004 || window[51]!=0x104598 || window[53] || window[55] ||
           window[52]!=owner[StampGPU]+64*owner[StampIndex] || window[56]!=0x03800000)return WrongRing;
        uint64_t pc=uint64_t(window[17])|(uint64_t(window[18])<<32);
        uint64_t seen[3]{pc};
        unsigned previous=0;
        auto fetch=[&](uint64_t gpu,uint32_t &value){
            auto p=page(gpu);
            if(!p || (gpu&3))return false;
            value=TGLHangGraph::word(p->bytes+(gpu&4095));return true;
        };
        for(unsigned step=0;step<128;++step) {
            q[19]=step+1;
            uint32_t words[6]{};
            if(!fetch(pc,words[0]))return MissingPage;
            const auto op=words[0];
            const bool jump=op==0x18800101 || op==0x18900101;
            const unsigned n=jump || op==0x61040001?3U:
                op==0x7a000004 || op==0x7a000204?6U:
                !op || op==0x02800100 || op==0x02800101 || op==0x03800000?1U:0U;
            if(!n)return UnknownPath;
            for(unsigned i=1;i<n;++i)if(!fetch(pc+4*i,words[i]))return MissingPage;
            if(pc<=point && point<pc+4*n) {
                if(op!=0x61040001)return UnknownPath;
                q[14]=1;q[15]=previous;q[16]=(point-pc)/4;
                uint32_t again[57]{};
                return current() && envelope(again) && !memcmp(window,again,sizeof(window))?Good:ChangedOwner;
            }
            if(jump) {
                if(q[13]>=2)return UnknownPath;
                pc=uint64_t(words[1])|(uint64_t(words[2])<<32);
                for(unsigned i=0;i<=q[13];++i)if(seen[i]==pc)return UnknownPath;
                seen[++q[13]]=pc;
            } else pc+=4*n;
            previous=op==0x7a000004?1U:op==0x7a000204?2U:0U;
        }
        return UnknownPath;
    }
    template<class Read,class Physical,class Clock>
    void take(const GPU12Witness::Recorder &w,History &historyLog,const Pre &pre,
              uint64_t won,uint64_t frozen,uint64_t expected,uint64_t direct,uint64_t limit,
              Read read,Physical physical,Clock clock) {
        uint32_t zero=Empty;
        if(!won || !__atomic_load_n(&w.retain,__ATOMIC_ACQUIRE) ||
           !__atomic_compare_exchange_n(&state,&zero,Writing,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return;
        auto q=receipt.q;
        q[0]=1;q[1]=MissingWitness;q[2]=won;q[3]=pre.q[2];q[4]=frozen;q[5]=pre.q[3];q[6]=clock();
        if(won<q[3] && q[3]<q[4] && q[4]<q[5] && q[5]<q[6] && identify(w,historyLog,pre))
            q[1]=collect(pre,expected,direct,limit,read,physical);
        q[7]=clock();
        if(q[6]>=q[7])q[1]=UnstableImage;
        __atomic_store_n(&state,Early,__ATOMIC_RELEASE);
    }
    void compare(const TGLHangDetail::Capture &d) {
        uint32_t early=Early;
        if(!__atomic_compare_exchange_n(&state,&early,Comparing,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return;
        auto l=receipt.late;
        l[0]=1;l[1]=d.q[2];l[2]=d.q[3];
        if(!receipt.q[1] && !d.q[1] && receipt.q[7]<l[1] && l[1]<l[2] && d.q[4]==ring &&
           !memcmp(owner,d.before,sizeof(owner)) && !memcmp(owner,d.after,sizeof(owner)) &&
           d.graph.q[1]<=TGLHangGraph::MaxPages) {
            l[3]=1;
            for(unsigned i=0;i<receipt.q[12];++i) {
                const auto &p=pages[i];
                for(unsigned j=0;j<d.graph.q[1];++j) {
                    const auto &v=d.graph.pages[j];
                    if(memcmp(&v,&p,sizeof(Page)))continue;
                    ++l[4];break;
                }
            }
            bool same=true;
            const auto head=TGLHangPending::u32(d.regs)&0x1ffffcU;
            for(unsigned i=0;i<57;++i)
                if(TGLHangPending::u32(d.ring+((head-228+4*i)&32767U))!=window[i])same=false;
            l[5]=same && l[4]==receipt.q[12];
        }
        __atomic_store_n(&state,Final,__ATOMIC_RELEASE);
    }
};
static_assert(sizeof(Capture)<40960,"fixed first-stop budget");
}
