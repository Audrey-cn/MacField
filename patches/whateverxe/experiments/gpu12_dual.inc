// Standalone CPU telemetry. No shared ownership, MMIO, new waits, or routing.
// The original v2 sampler, force-wake, submission and CSB handlers stay intact.
namespace GPU12Dual {
constexpr unsigned Depth=64, Width=6, Lane=2+Depth*Width, Words=4+2*Lane;
struct Report { uint64_t words[Words]; };
static_assert(sizeof(Report)==6208,"dual CSB ABI");
struct Recorder {
    static constexpr uint64_t Seal=1ULL<<63;
    uint64_t gate, revision, enabled, lane[2], data[Words];
    uint64_t read(unsigned i) const {return __atomic_load_n(data+i,__ATOMIC_ACQUIRE);}
    void put(unsigned i,uint64_t v) {__atomic_store_n(data+i,v,__ATOMIC_RELEASE);}
    void arm() {
        put(0,1);
        __atomic_store_n(&enabled,1ULL,__ATOMIC_RELEASE);
    }
    bool active() const {return __atomic_load_n(&enabled,__ATOMIC_ACQUIRE)!=0;}
    void loss() {__atomic_fetch_add(data+3,1ULL,__ATOMIC_RELAXED);}
    void publish() {
        __atomic_fetch_add(&revision,1ULL,__ATOMIC_ACQ_REL);
        __atomic_fetch_sub(&gate,1ULL,__ATOMIC_RELEASE);
    }
    // Independent render and compute writers. Readers never reserve a writer.
    // The high bit stops admission before the first stop timestamp is sampled.
    bool take(unsigned i) {
        if(!active() || i>1)return false;
        if(__atomic_fetch_add(&gate,1ULL,__ATOMIC_ACQ_REL)&Seal) {
            __atomic_fetch_sub(&gate,1ULL,__ATOMIC_RELEASE);
            return false;
        }
        if(!__atomic_exchange_n(lane+i,1ULL,__ATOMIC_ACQUIRE))return true;
        loss();publish();return false;
    }
    void release(unsigned i) {
        __atomic_store_n(lane+i,0ULL,__ATOMIC_RELEASE);
        publish();
    }
    template<class Clock>
    void stop(Clock clock,unsigned why) {
        if(!active())return;
        const auto old=__atomic_fetch_or(&gate,Seal,__ATOMIC_ACQ_REL);
        if(old&Seal)return;
        if(old)loss();
        put(1,clock());
        put(2,why);
    }
    // Each lane keeps both an observer sequence and the native consumed
    // ordinal. Same ID with a new six-bit counter is a different submission.
    template<class Clock>
    uint64_t begin(unsigned i,uint64_t epoch,uint64_t native,uint64_t event,Clock clock) {
        if(!take(i))return 0;
        const unsigned b=4+i*Lane;
        const auto n=read(b);
        const unsigned prev=b+2+unsigned((n-1)%Depth)*Width;
        const unsigned pos=b+2+unsigned(n%Depth)*Width;
        const auto now=clock();
        if(!epoch || !native || !now || (event>>59) ||
           ((event>>34)&7)!=(i?5U:0U) || ((event>>37)&63) ||
           (n && (read(b+1)!=epoch || read(prev+2)+1!=native ||
                  !read(prev+4) || read(prev+4)>now))) {
            loss();release(i);return 0;
        }
        put(b,n+1);put(b+1,epoch);
        put(pos,n+1);put(pos+1,epoch);put(pos+2,native);
        put(pos+3,now);put(pos+4,0);put(pos+5,event);
        release(i);return n+1;
    }
    template<class Clock>
    void finish(unsigned i,uint64_t seq,uint64_t epoch,Clock clock) {
        if(!seq || !take(i))return;
        const unsigned b=4+i*Lane;
        const unsigned pos=b+2+unsigned((seq-1)%Depth)*Width;
        const auto now=clock();
        if(read(b)!=seq || read(pos+1)!=epoch || read(pos+4) || now<read(pos+3))loss();
        else put(pos+4,now);
        release(i);
    }
    bool copy(Report &out) const {
        if(!active())return false;
        const auto version=__atomic_load_n(&revision,__ATOMIC_ACQUIRE);
        const auto start=__atomic_load_n(&gate,__ATOMIC_ACQUIRE);
        if((start&~Seal) || (start && !read(2)))return false;
        for(unsigned i=0;i<Words;i++)out.words[i]=read(i);
        return __atomic_load_n(&gate,__ATOMIC_ACQUIRE)==start &&
               __atomic_load_n(&revision,__ATOMIC_ACQUIRE)==version;
    }
};
}
