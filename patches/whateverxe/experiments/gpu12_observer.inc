namespace {
GPU12Trace::Recorder gpu12Recorder{};
uint64_t gpu12Now() {
    uint64_t t,n;clock_get_uptime(&t);absolutetime_to_nanoseconds(t,&n);return n;
}
void gpu12Freeze(GPU12Trace::Stop reason) {
    if(gpu12Recorder.open())gpu12Recorder.stop(gpu12Now,reason);
}
bool gpu12Serialize(void *,void *,OSSerialize *serializer) {
    auto snapshot=static_cast<GPU12Trace::Report *>(IOMalloc(sizeof(GPU12Trace::Report)));
    if(!snapshot)return false;
    auto data=gpu12Recorder.copy(*snapshot)?OSData::withBytes(snapshot,sizeof(*snapshot)):nullptr;
    IOFree(snapshot,sizeof(*snapshot));
    if(!data)return false;
    const bool ok=data->serialize(serializer);data->release();return ok;
}
}
