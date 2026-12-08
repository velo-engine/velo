module main

// deflate for pngopt.v: miniz (shipped with V) at its strongest setting, with the zlib header PNG needs.

#flag -I @VEXEROOT/thirdparty/zip
#define MINIZ_NO_ZLIB_COMPATIBLE_NAMES
#include "miniz.h"

fn C.tdefl_compress_mem_to_heap(source_buf voidptr, source_buf_len usize, out_len &usize, flags int) voidptr

const tdefl_write_zlib_header = 0x01000
const deflate_probes = 1500 // miniz "uber" level (10)

fn deflate(data []u8) []u8 {
	mut out_len := usize(0)
	ptr := C.tdefl_compress_mem_to_heap(data.data, usize(data.len), &out_len,
		tdefl_write_zlib_header | deflate_probes)
	if ptr == unsafe { nil } {
		panic('deflate failed')
	}
	res := unsafe { (&u8(ptr)).vbytes(int(out_len)) }.clone()
	unsafe { C.free(ptr) }
	return res
}
