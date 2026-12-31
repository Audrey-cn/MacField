// This separately published observation precedes the page walk. The CPU
// stamp pair is seen through the render ring and does not identify a writer.
struct CacheProof {
    // status, layout, render slot, previous and latest immediates, seen, submitted,
    // cache index + 1, second slot, seen, submitted, wait marker present, operand,
    // HEAD equals TAIL, previous notify, producer pending delta fits signed range.
    uint64_t v[16];
    enum : unsigned { Skipped,Owner,ReadFail,Changed,Unknown,NoRow,Observed };
    static bool completion(const uint32_t *w,uint64_t base,bool notify) {
        return base>=4096 && !(base&4095) && base<=0xffffe000ULL &&
               w[0]==0x7a000204 && w[1]==(notify?0x50107021U:0x40107021U) &&
               w[2]==base-4096 && !(w[3]|w[4]|w[5]) && w[6]==0x7a000004 &&
               w[7]==(notify?0x104598U:0x104498U) && w[8]==base+64 &&
               !w[9] && !w[11] && w[12]==0x03800000;
    }
    static bool fence(const uint32_t *w) {
        if(!w[2] || (w[2]&3) || w[2]>0xfffffff4)return false;
        for(unsigned i=0;i<3;i++,w+=4)
            if(w[0]!=0x12400002 || w[1]!=(i==1?0x2358U:0x235cU) || w[3] ||
               (i && w[2]!=w[-2]+4))return false;
        return true;
    }
    // Exactly 100 DWORDs ending immediately before HEAD. No backward search.
    static unsigned layout(const uint32_t *w,uint64_t base,bool empty) {
        const unsigned p=empty?7:31;
        if(!completion(w+87,base,true) || !completion(w+p,base,empty) ||
           w[p+10]+1U!=w[97] || w[59]!=0x18900101 || (w[60]&3) ||
           (!w[60]&&!w[61]) || w[61]>=32768 || w[62] || w[55]!=0x12400002 ||
           w[56]!=0x2358 || w[58] || w[57]+4U!=w[77] ||
           !fence(w+63) || !fence(w+75))return 0;
        const auto prefix=w+p+13;
        if(prefix[0] || prefix[1] || prefix[2] || prefix[3]!=0x02800101 ||
           prefix[4]!=0x7a000004 || prefix[5]!=0x144000 || prefix[6]!=base-4096 ||
           prefix[7] || prefix[8] || prefix[9] || prefix[10]!=0x02800100)return 0;
        if(!empty)return 1;
        // The branch prior to the wait can leave the retained ring.
        // Record both operands, never infer a sequential execution.
        return w[31]==0x18800101 && w[32] && !(w[32]&3) && !w[33] && !w[34] &&
               w[35]==0x10000003 && w[36] && !(w[36]&3) && !(w[37]|w[38]|w[39]) &&
               w[40]==0x7a000004 && w[41]==0x4000 && w[42]==base+4096+64 && !w[43] &&
               w[44]==w[47] && w[45]==24 && w[46]==0x0e009002 && w[48]==base+24*64 &&
               !w[49] && w[50]==0x03800000 && !(w[51]|w[52]|w[53]|w[54]) ? 2 : 0;
    }
    template<class Read>
    void observe(const Pre &pre,const TGLSubmitHistory::Record (&history)[3],
                 uint64_t bank,uint64_t expected,uint32_t (&windows)[2][100],
                 uint8_t (&scratch)[4096],Read &read) {
        using namespace TGLHangDetail;
        auto ack=[](uint64_t x){return x<UINT32_MAX && (x&2);};
        if(bank>1 || !ack(pre.q[9]))return;
        for(const auto &item:history)if(!ack(item.q[14]))return;
        const auto r=pre.registers[0];
        constexpr unsigned indices[]{0,1,2,3,4,6,8,19,20};
        for(auto k:indices)if(r[k]!=pre.registers[1][k])return;
        if(!ack(r[26]) || !ack(pre.registers[1][26]) || r[4] || !(r[3]&1) || !r[2])return;
        const uint32_t head=r[1]&0x1ffffc,tail=r[0]&0x1ffff8;
        const bool empty=head==tail;
        if(head>=32768 || tail>=32768 ||
           (empty ? r[6]!=0x03800000 || r[1]!=r[8] || r[19]!=0x2098 :
           ((head-tail)&32767U)<400 || r[6]!=0x61040001 || r[8]!=0x0a000140 || r[19]!=0x40002098))return;
        v[0]=Owner;
        auto slot=pre.slots[0][2*bank];
        const auto ring=slot[4];
        if(!ring || slot[6]!=1 || slot[8]>=64 || r[20]!=(slot[3]>>32))return;
        auto get=[&](uint64_t addr,void *dest,unsigned n){
            return kernelRange(addr,n) && read(addr,dest,n)==n;
        };
        uint64_t first[Fields]{};
        uint32_t stamp[2][2][3]{};
        for(unsigned pass=0;pass<2;++pass) {
            uint64_t owner[Fields]{},item=0,ctx=0;
            uint32_t active=2,lrc=0;
            v[0]=Owner;
            if(!get(pre.q[6]+0x50,&active,4) || active!=bank ||
               !get(pre.q[6]+0x30+16*bank,&item,8) || item!=slot[0] ||
               !get(item,&ctx,8) || ctx!=slot[1] || !ownership(owner,ring,expected,read) ||
               owner[Owner]!=pre.q[4] || owner[Context]!=ctx || owner[ContextID]!=slot[2] ||
               owner[Descriptor]!=slot[3] || owner[Stamps]!=slot[5] || owner[StampIndex]!=1 ||
               owner[Retired]!=slot[7] || owner[WriteIndex]!=slot[8] ||
               owner[LRCCPU]!=history[2].slots[2*bank][3] || owner[LRCSize]!=81920 ||
               owner[RingLength]!=32768 || !get(owner[LRCCPU]+0x1024,&lrc,4) || lrc!=r[2])return;
            if(!pass)memcpy(first,owner,sizeof(first));
            else if(memcmp(first,owner,sizeof(first))){v[0]=Changed;return;}
            const unsigned start=(head-400U)&32767U,n=start>32768-400?32768-start:400;
            v[0]=ReadFail;
            if(!get(owner[RingCPU]+start,windows[pass],n) ||
               (n<400 && !get(owner[RingCPU],windows[pass]+n/4,400-n)) ||
               !get(ring+0xa0,scratch+2048*pass,2048) ||
               !get(owner[Stamps]+64,stamp[pass][0],12) ||
               !get(owner[Stamps]+64*(empty?24:30),stamp[pass][1],12))return;
        }
        v[0]=Changed;
        if(memcmp(windows[0],windows[1],400) || memcmp(scratch,scratch+2048,2048) ||
           memcmp(stamp[0],stamp[1],24) || stamp[0][0][0]!=slot[7])return;
        uint32_t bankEnd=2;
        uint64_t itemEnd=0,last[Fields]{};
        if(!get(pre.q[6]+0x50,&bankEnd,4) || bankEnd!=bank ||
           !get(pre.q[6]+0x30+16*bank,&itemEnd,8) || itemEnd!=slot[0] ||
           !ownership(last,ring,expected,read) || memcmp(last,first,sizeof(first)))return;
        auto w=windows[0];
        v[0]=Unknown;
        const auto kind=layout(w,first[StampGPU],empty);
        if(!kind)return;
        v[0]=NoRow;
        const uint64_t root=uint64_t(w[60])|(uint64_t(w[61])<<32);
        unsigned index=0;
        for(unsigned i=0;i<64;i++) {
            const auto row=scratch+32*i;
            if(TGLHangPending::u32(row)!=w[97])continue;
            // Reusing a stamp for another root does not identify a batch.
            if(index || TGLHangPending::u64(row+8)!=root)return;
            index=i+1;
        }
        if(!index)return;
        v[0]=Observed;v[1]=kind;v[2]=1;v[3]=w[empty?17:41];v[4]=w[97];
        v[5]=stamp[0][0][0];v[6]=stamp[0][0][2];v[7]=index;v[8]=empty?24:30;
        v[9]=stamp[0][1][0];v[10]=stamp[0][1][2];v[11]=empty;v[12]=empty?w[44]:0;
        v[13]=empty;v[14]=empty;v[15]=uint32_t(v[10]-v[9])<0x80000000U;
    }
};
