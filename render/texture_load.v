module render

import os
import gg
import velo.assets
import velo.webp

#flag -I @VEXEROOT/thirdparty/stb_image
#include "@VMODROOT/render/image_decode_impl.c"

fn C.velo_image_decode(data &u8, len int, w &i32, h &i32) &u8
fn C.velo_image_error() &char
fn C.velo_image_alloc(size uint) voidptr
fn C.velo_image_free(p voidptr)

// DecodedImage — RGBA pixels decoded off the main thread (see decode_image), waiting to be uploaded by adopt_image.
// The pixels are in C-library memory, outside the garbage collector (see image_decode_impl.c): free them with
// free_decoded once the GPU has them.
pub struct DecodedImage {
pub:
	width  int
	height int
	data   voidptr // 4 bytes per pixel; adopt_image frees it
}

// decode_image reads and decodes an image file to RGBA. It touches no GPU state, so any thread may call it.
pub fn decode_image(path string) !DecodedImage {
	mut bytes := []u8{}
	if os.exists(path) {
		bytes = os.read_bytes(path)!
	} else {
		$if android {
			bytes = os.read_apk_asset(path)!
		} $else {
			return error('image file "${path}" not found')
		}
	}
	return decode_image_bytes(bytes, path)
}

// decode_image_bytes decodes an image already in memory (`name` is for the error message).
pub fn decode_image_bytes(bytes []u8, name string) !DecodedImage {
	if webp.is_webp(bytes) {
		// stb_image has no WebP: decode with velo.webp (lossless VP8L), then copy into C memory like the rest
		img := webp.decode(bytes)!
		buf := C.velo_image_alloc(uint(img.rgba.len))
		if buf == unsafe { nil } {
			return error('out of memory decoding "${name}"')
		}
		unsafe { vmemcpy(buf, img.rgba.data, img.rgba.len) }
		return DecodedImage{img.width, img.height, buf}
	}
	if bytes.len == 0 {
		return error('image file "${name}" is empty')
	}
	mut w, mut h := i32(0), i32(0)
	data := C.velo_image_decode(bytes.data, bytes.len, &w, &h)
	if data == unsafe { nil } {
		return error('cannot decode "${name}": ${unsafe { cstring_to_vstring(C.velo_image_error()) }}')
	}
	return DecodedImage{w, h, data}
}

// free_decoded releases the pixels (after the upload, or when they will not be uploaded after all).
pub fn free_decoded(img DecodedImage) {
	if img.data != unsafe { nil } {
		C.velo_image_free(img.data)
	}
}

// has_image: the texture (at its current version) is already on the GPU.
pub fn (r &Renderer) has_image(t &assets.Texture) bool {
	if r.atlas_has(t) {
		return true
	}
	g := r.gpu[t.id] or { return false }
	return g.version == t.version
}

// adopt_image uploads pixels decoded ahead of time, so the first draw of `t` does not read and decode the file.
pub fn (mut r Renderer) adopt_image(t &assets.Texture, decoded DecodedImage) {
	if r.has_image(t) {
		free_decoded(decoded)
		return
	}
	if reg := r.atlas_match(t) {
		// preloaded from image_source: the pixels of its atlas page
		info := r.atlas.pages[reg.page].info
		if decoded.width == info.width && decoded.height == info.height {
			if r.atlas.pages[reg.page].has_gpu {
				free_decoded(decoded)
			} else {
				r.atlas_upload(reg.page, decoded)
			}
			r.atlas.pages[reg.page].users[t.id] = true
			return
		}
	}
	r.release_gpu(t.id)
	mut img := gg.Image{
		width:          decoded.width
		height:         decoded.height
		nr_channels:    4
		ok:             true
		data:           decoded.data
		path:           t.path
		texture_filter: if t.filter == 'nearest' {
			gg.TextureFilter.nearest
		} else {
			gg.TextureFilter.linear
		}
	}
	img.init_sokol_image()
	// sokol copied the pixels into the (immutable) GPU image
	free_decoded(decoded)
	img.data = unsafe { nil }
	img.id = r.ctx.cache_image(img)
	r.gpu[t.id] = GpuImage{img, t.version}
}
