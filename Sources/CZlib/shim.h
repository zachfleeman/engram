#ifndef ENGRAM_CZLIB_SHIM_H
#define ENGRAM_CZLIB_SHIM_H
#include <zlib.h>

static inline int engram_deflate_init_raw(z_streamp strm) {
    return deflateInit2(strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY);
}

static inline int engram_inflate_init_raw(z_streamp strm) {
    return inflateInit2(strm, -MAX_WBITS);
}
#endif
