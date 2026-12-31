// Two native pre-stop reads of BB_ADDR, independent of ACTHD. Preserve
// the original short limit if the values differ or cannot bound a prefix.
struct Anchor {
    // version, published, shape, delta, span pages, observed position
    // (1=header,2=operand,3=past BBS), packet ordinal, jump to ACTHD
    // page, used longer walk, stable prefix pages through this position.
    uint64_t a[10];
    static constexpr unsigned Short=128,Span=4,Extended=4096;
    void measure(const Pre &pre,uint64_t root) {
        const auto x=pre.registers[0],y=pre.registers[1];
        if(x[12]!=y[12] || x[14]!=y[14]){a[2]=1;return;}
        const auto bb=uint64_t(x[12])|(uint64_t(x[14])<<32);
        if(root<4096 || bb<root || bb>>47 || ((root|bb)&3) ||
           ((bb>>12)-(root>>12))>=Span){a[2]=2;return;}
        a[2]=3;a[3]=bb-root;a[4]=1+(bb>>12)-(root>>12);
    }
    bool admit(unsigned step,uint64_t pc,uint64_t root,unsigned hops) {
        if(step<Short)return true;
        if(a[2]!=3)return false;
        // Only the first linear extent is enlarged. A branch must end
        // exactly at the saved BB_ADDR or contain it to merit extra steps.
        if(hops || pc>root+a[3]) {
            if(!a[6] || step>=a[6]+Short)return false;
        }
        a[8]=1;
        return true;
    }
    void observe(unsigned step,uint64_t pc,uint64_t root,unsigned hops,
                 const uint32_t *words,unsigned n,bool jump,uint64_t active) {
        if(a[2]!=3 || hops || a[5])return;
        const uint64_t bb=root+a[3],end=pc+4*n;
        if(bb<pc || bb>end || (bb==end && !jump))return;
        a[5]=bb==end?3:bb==pc?1:2;a[6]=step+1;
        if(jump) {
            const auto target=uint64_t(words[1])|(uint64_t(words[2])<<32);
            a[7]=!(target&3) && (target>>12)==(active>>12);
        }
        // Do not claim the next page for a one-past address at 4 KiB.
        a[9]=1+((bb-(bb==end))>>12)-(root>>12);
    }
};
struct Publication {
    Receipt first;
    Anchor anchor;
};
static_assert(sizeof(Publication)==288,"anchor receipt ABI");
