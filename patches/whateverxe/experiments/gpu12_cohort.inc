// A cut and a later RCS dump need not originate from the same halt call.
// Publish only if this invocation won BOTH the trace CAS and native RCS latch.
namespace GPU12Cohort {
struct Header {
    uint64_t version,cutEnd,preBegin,historyEnd,preEnd;
};
struct Bundle {
    Header link;
    GPU12Witness::Packet observer;
    GPU12Trace::Report trace;
    GPU12Trace::Recorder::LossReport loss;
    GPU12Trace::Recorder::Terminal terminal;
};
static_assert(sizeof(Bundle)==51048,"cohort report ABI");
struct Link {
    Header link;
    uint32_t ready;
    // The native RCS state latch has exactly one publisher per boot.
    void publish(uint64_t won,const uint64_t *pre,uint64_t frozen) {
        if(!won || pre[1] || pre[7] || pre[8]!=7 || pre[10] || pre[11] ||
           !(won<pre[2] && pre[2]<frozen && frozen<pre[3]))return;
        link={1,won,pre[2],frozen,pre[3]};
        __atomic_store_n(&ready,1U,__ATOMIC_RELEASE);
    }
    bool copy(Bundle &out,const GPU12Witness::Recorder &observer,
              const GPU12Trace::Recorder &trace) const {
        if(!__atomic_load_n(&ready,__ATOMIC_ACQUIRE))return false;
        out.link=link;
        if(!observer.copy(out.observer) || out.observer.why!=1 || !trace.copy(out.trace) ||
           out.trace.stop!=GPU12Trace::BeforeStop || out.trace.hdc ||
           out.trace.stoppedAt!=link.cutEnd || !trace.terminal(out.terminal) ||
           !trace.losses(out.loss))return false;
        return out.terminal.stoppedAt==link.cutEnd &&
               out.terminal.attempts==out.trace.attempts &&
               out.terminal.drops==out.trace.drops && out.loss.total==out.trace.drops;
    }
};
}
