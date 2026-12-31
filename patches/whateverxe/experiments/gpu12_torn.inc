// CPU-only evidence for the first mandatory bank check which rejects a row.
// No raw values, pointers, page contents, extra physical reads or retries.
struct Reasons { uint16_t code[4]; };
struct ReasonRow { uint64_t seq,begin,end; Reasons reasons; };
struct ReasonReport {
    uint64_t version,push,progress,drops,freeze,hdc;
    ReasonRow rows[64];
};
static_assert(sizeof(Reasons)==8 && sizeof(ReasonReport)==2096,"bank reason ABI");
// Only the stored raw edge has a reason in the unused id of a Torn bank.
// The native call, witnesses and pre-stop cut have already inspected Sample.
// The existing public v2 trace always sees zero in that field.
inline void encode(Sample &s,const Reasons &why) {
    for(unsigned i=0;i<4;++i)if(s.banks[i].state==Torn)s.banks[i].id=why.code[i];
}
inline bool project(Sample &s,ReasonRow *out) {
    if(out) {out->seq=s.seq;out->begin=s.begin;out->end=s.end;}
    for(unsigned i=0;i<4;++i)if(s.banks[i].state==Torn) {
        const auto code=s.banks[i].id;
        if(!code || code>65535)return false;
        if(out)out->reasons.code[i]=uint16_t(code);
        s.banks[i].id=0;
    }
    return true;
}
