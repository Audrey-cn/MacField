// v7 observation only. Use the two pre-existing ACTHD snapshots (0x205c,
// 0x2074); the caller already checks both halves, wake and context twice.
// For the recognized non-empty CSR layout never treat an in-ring offset,
// a kernel address, or part of a DWORD as a PPGTT command address.
struct CsrCursor {
    uint32_t range,word;
    static uint64_t address(const uint32_t *r) {
        return uint64_t(r[8]) | (uint64_t(r[4]) << 32);
    }
    static bool accepts(const uint32_t *r) {
        const auto p=address(r);
        return r[6]==0x61040001 && r[19]==0x40002098 &&
               p>=32768 && !(p&3) && !(p>>47);
    }
    void record(uint64_t point) {
        // Bind page-local position to the first publication without exporting
        // an address, instruction operand or payload from the application.
        range=point>>32 ? 2 : 1;
        word=(point&4095)>>2;
    }
};
static_assert(sizeof(CsrCursor)==8,"page position ABI");
