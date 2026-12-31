bool gpu12SerializeTerminal(void *,void *,OSSerialize *serializer) {
    using Terminal=GPU12Trace::Recorder::Terminal;
    auto out=static_cast<Terminal *>(IOMalloc(sizeof(Terminal)));
    if(!out)return false;
    auto data=gpu12Recorder.terminal(*out)?OSData::withBytes(out,sizeof(*out)):nullptr;
    IOFree(out,sizeof(Terminal));
    if(!data)return false;
    const bool ok=data->serialize(serializer);data->release();return ok;
}
