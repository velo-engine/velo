// stb_image compiled into the game a second time, for velo's texture decoding, with every allocation made by the
// C library instead of the garbage collector. Guarded: V can emit a #include more than once.
//
// V's own stbi module allocates through V's malloc, which under `-gc boehm` is GC_MALLOC: memory the collector
// scans for pointers. A decoded image is megabytes of pixels (16 MB for a 2048x2048 atlas page), and V's free()
// does nothing under Boehm, so those pixels, and stb_image's temporary buffers (the inflated PNG data), stayed in
// the GC heap until a collection found them unreachable. Every collection then scanned them, and on a 32-bit
// phone almost any 4 bytes of pixel data look like a pointer into the heap, so they also kept each other (and
// other garbage) alive: ~100 MB of "live" heap and 300+ ms full collections on a low-end phone, which froze the
// game and starved the audio thread. Pixels decoded here never touch the GC heap and are freed as soon as the
// GPU has them (see texture_load.v).
//
// The public functions are renamed (velo_stbi_*) and made static, so this copy does not clash with V's (in
// stbi.o, or declared by V's stbi module in the same C file).
#ifndef VELO_IMAGE_DECODE_IMPL_C
#define VELO_IMAGE_DECODE_IMPL_C
#include <stdlib.h>
#include <string.h>
// V's declarations first, under their own names (a no-op when V's stbi module already included the header)
#include "stb_image.h"

static void* velo_stbi_malloc(size_t sz) { return (malloc)(sz); }
static void* velo_stbi_realloc(void* p, size_t sz) { return (realloc)(p, sz); }
static void velo_stbi_free(void* p) { (free)(p); }

#pragma push_macro("STBIDEF")
#undef STBIDEF
#define STBIDEF static
#undef STBI_MALLOC
#undef STBI_REALLOC
#undef STBI_FREE
#define STBI_MALLOC(sz) velo_stbi_malloc(sz)
#define STBI_REALLOC(p, sz) velo_stbi_realloc(p, sz)
#define STBI_FREE(p) velo_stbi_free(p)
#define STBI_NO_STDIO // velo hands it file bytes, never a FILE*
#define STBI_NO_THREAD_LOCALS
#define stbi_convert_iphone_png_to_rgb velo_stbi_convert_iphone_png_to_rgb
#define stbi_convert_iphone_png_to_rgb_thread velo_stbi_convert_iphone_png_to_rgb_thread
#define stbi_convert_wchar_to_utf8 velo_stbi_convert_wchar_to_utf8
#define stbi_failure_reason velo_stbi_failure_reason
#define stbi_hdr_to_ldr_gamma velo_stbi_hdr_to_ldr_gamma
#define stbi_hdr_to_ldr_scale velo_stbi_hdr_to_ldr_scale
#define stbi_image_free velo_stbi_image_free
#define stbi_info velo_stbi_info
#define stbi_info_from_callbacks velo_stbi_info_from_callbacks
#define stbi_info_from_file velo_stbi_info_from_file
#define stbi_info_from_memory velo_stbi_info_from_memory
#define stbi_is_16_bit velo_stbi_is_16_bit
#define stbi_is_16_bit_from_callbacks velo_stbi_is_16_bit_from_callbacks
#define stbi_is_16_bit_from_file velo_stbi_is_16_bit_from_file
#define stbi_is_16_bit_from_memory velo_stbi_is_16_bit_from_memory
#define stbi_is_hdr velo_stbi_is_hdr
#define stbi_is_hdr_from_callbacks velo_stbi_is_hdr_from_callbacks
#define stbi_is_hdr_from_file velo_stbi_is_hdr_from_file
#define stbi_is_hdr_from_memory velo_stbi_is_hdr_from_memory
#define stbi_ldr_to_hdr_gamma velo_stbi_ldr_to_hdr_gamma
#define stbi_ldr_to_hdr_scale velo_stbi_ldr_to_hdr_scale
#define stbi_load velo_stbi_load
#define stbi_load_16 velo_stbi_load_16
#define stbi_load_16_from_callbacks velo_stbi_load_16_from_callbacks
#define stbi_load_16_from_memory velo_stbi_load_16_from_memory
#define stbi_load_from_callbacks velo_stbi_load_from_callbacks
#define stbi_load_from_file velo_stbi_load_from_file
#define stbi_load_from_file_16 velo_stbi_load_from_file_16
#define stbi_load_from_memory velo_stbi_load_from_memory
#define stbi_load_gif_from_memory velo_stbi_load_gif_from_memory
#define stbi_loadf velo_stbi_loadf
#define stbi_loadf_from_callbacks velo_stbi_loadf_from_callbacks
#define stbi_loadf_from_file velo_stbi_loadf_from_file
#define stbi_loadf_from_memory velo_stbi_loadf_from_memory
#define stbi_set_flip_vertically_on_load velo_stbi_set_flip_vertically_on_load
#define stbi_set_flip_vertically_on_load_thread velo_stbi_set_flip_vertically_on_load_thread
#define stbi_set_unpremultiply_on_load velo_stbi_set_unpremultiply_on_load
#define stbi_set_unpremultiply_on_load_thread velo_stbi_set_unpremultiply_on_load_thread
#define stbi_zlib_decode_buffer velo_stbi_zlib_decode_buffer
#define stbi_zlib_decode_malloc velo_stbi_zlib_decode_malloc
#define stbi_zlib_decode_malloc_guesssize velo_stbi_zlib_decode_malloc_guesssize
#define stbi_zlib_decode_malloc_guesssize_headerflag velo_stbi_zlib_decode_malloc_guesssize_headerflag
#define stbi_zlib_decode_noheader_buffer velo_stbi_zlib_decode_noheader_buffer
#define stbi_zlib_decode_noheader_malloc velo_stbi_zlib_decode_noheader_malloc
#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"
#undef STB_IMAGE_IMPLEMENTATION
#pragma pop_macro("STBIDEF")

// velo_image_decode: RGBA pixels of an encoded image (PNG, JPEG, BMP, TGA, ...) in C-library memory, or NULL
// (velo_image_error says why). Free with velo_image_free.
static unsigned char* velo_image_decode(const unsigned char* data, int len, int* w, int* h) {
	int comp = 0;
	return velo_stbi_load_from_memory(data, len, w, h, &comp, 4);
}

static const char* velo_image_error(void) { return velo_stbi_failure_reason(); }

static void* velo_image_alloc(size_t size) { return (malloc)(size); }

static void velo_image_free(void* p) { (free)(p); }
#endif
