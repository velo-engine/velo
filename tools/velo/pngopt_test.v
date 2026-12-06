module main

import stbi

// Tests of pngopt.v: `v test tools/velo/pngopt_test.v` (from the engine repo).

fn decode_rgba(png []u8) ([]u8, int, int) {
	img := stbi.load_from_memory(png.data, png.len, desired_channels: 4) or { panic(err) }
	px := unsafe { (&u8(img.data)).vbytes(img.width * img.height * 4) }.clone()
	w, h := img.width, img.height
	img.free()
	return px, w, h
}

// unoptimized writes the pixels as a plain RGBA PNG (no filter, weak deflate), like a careless exporter.
fn unoptimized(w int, h int, rgba []u8) []u8 {
	mut raw := []u8{}
	for y in 0 .. h {
		raw << u8(0)
		raw << rgba[y * w * 4..(y + 1) * w * 4]
	}
	mut out := png_signature.clone()
	mut ihdr := []u8{}
	put_u32(mut ihdr, u32(w))
	put_u32(mut ihdr, u32(h))
	ihdr << [u8(8), 6, 0, 0, 0]
	put_chunk(mut out, 'IHDR', ihdr)
	put_chunk(mut out, 'tEXt', 'Comment\0made by a test with a long comment to drop'.bytes())
	put_chunk(mut out, 'IDAT', stored_zlib(raw))
	put_chunk(mut out, 'IEND', []u8{})
	return out
}

// stored_zlib: zlib stream of uncompressed blocks.
fn stored_zlib(data []u8) []u8 {
	mut out := [u8(0x78), 0x01]
	mut i := 0
	for {
		n := if data.len - i > 65535 { 65535 } else { data.len - i }
		last := i + n >= data.len
		out << u8(if last { 1 } else { 0 })
		out << [u8(n), u8(n >> 8), u8(~n), u8((~n) >> 8)]
		out << data[i..i + n]
		i += n
		if last {
			break
		}
	}
	mut a := u32(1)
	mut b := u32(0)
	for x in data {
		a = (a + x) % 65521
		b = (b + a) % 65521
	}
	put_u32(mut out, b << 16 | a)
	return out
}

fn image(w int, h int, f fn (x int, y int) [4]u8) []u8 {
	mut px := []u8{cap: w * h * 4}
	for y in 0 .. h {
		for x in 0 .. w {
			c := f(x, y)
			px << [c[0], c[1], c[2], c[3]]
		}
	}
	return px
}

fn check_lossless(name string, w int, h int, px []u8, want_type u8, want_depth u8) {
	orig := unoptimized(w, h, px)
	res := optimize_png(orig, PngOptions{}) or { panic('${name}: ${err}') }
	assert res.data.len > 0, '${name}: not smaller'
	assert res.data.len < orig.len
	assert !res.lossy, name
	got, gw, gh := decode_rgba(res.data)
	assert gw == w && gh == h
	assert got == px, '${name}: pixels changed'
	assert res.data[24] == want_depth, '${name}: bit depth ${res.data[24]}'
	assert res.data[25] == want_type, '${name}: color type ${res.data[25]}'
}

fn test_lossless_color_types() {
	// 2 colors with transparency -> 1-bit palette
	check_lossless('two', 64, 64, image(64, 64, fn (x int, y int) [4]u8 {
		return if (x / 8 + y / 8) % 2 == 0 { [u8(255), 0, 0, 255]! } else { [u8(0), 0, 0, 0]! }
	}), 3, 1)
	// 12 colors -> 4-bit palette
	check_lossless('twelve', 48, 40, image(48, 40, fn (x int, y int) [4]u8 {
		return [u8(x / 4 * 20), 100, 50, 255]!
	}), 3, 4)
	// many opaque colors -> RGB
	check_lossless('rgb', 300, 64, image(300, 64, fn (x int, y int) [4]u8 {
		return [u8(x), u8(y * 4), u8(x ^ y), 255]!
	}), 2, 8)
}

fn test_lossy_palette_keeps_quality() {
	// a soft-shaded sprite: > 256 colors, but a 256-color palette is visually equal
	w, h := 128, 128
	px := image(w, h, fn (x int, y int) [4]u8 {
		dx, dy := x - 64, y - 64
		d := dx * dx + dy * dy
		if d > 60 * 60 {
			return [u8(0), 0, 0, 0]!
		}
		return [u8(200 - d / 40), u8(120 + x / 4), u8(40 + y / 3), 255]!
	})
	orig := unoptimized(w, h, px)
	res := optimize_png(orig, PngOptions{}) or { panic(err) }
	assert res.data.len > 0 && res.data.len < orig.len
	if res.lossy {
		assert res.psnr >= 40.0
		got, _, _ := decode_rgba(res.data)
		// every pixel within a small error, nothing visible changed to invisible
		for i in 0 .. w * h {
			assert (got[i * 4 + 3] == 0) == (px[i * 4 + 3] == 0)
		}
	}
	// lossless only: exact pixels
	res2 := optimize_png(orig, PngOptions{ lossy: false }) or { panic(err) }
	got2, _, _ := decode_rgba(res2.data)
	assert !res2.lossy && got2 == px
}

fn test_noise_is_never_quantized() {
	// random colors everywhere: a palette would be visibly worse, so it must stay lossless
	mut seed := u32(7)
	mut px := []u8{len: 96 * 96 * 4}
	for i in 0 .. px.len {
		seed = seed * 1103515245 + 12345
		px[i] = if i % 4 == 3 { u8(255) } else { u8(seed >> 16) }
	}
	res := optimize_png(unoptimized(96, 96, px), PngOptions{}) or { panic(err) }
	assert !res.lossy
	if res.data.len > 0 {
		got, _, _ := decode_rgba(res.data)
		assert got == px
	}
}

fn test_not_png_and_apng_are_left_alone() {
	assert optimize_png('GIF89a not a png'.bytes(), PngOptions{}) or { panic(err) }.data.len == 0
	mut apng := png_signature.clone()
	mut ihdr := []u8{}
	put_u32(mut ihdr, 1)
	put_u32(mut ihdr, 1)
	ihdr << [u8(8), 6, 0, 0, 0]
	put_chunk(mut apng, 'IHDR', ihdr)
	put_chunk(mut apng, 'acTL', [u8(0), 0, 0, 1, 0, 0, 0, 0])
	put_chunk(mut apng, 'IDAT', stored_zlib([u8(0), 1, 2, 3, 4]))
	put_chunk(mut apng, 'IEND', []u8{})
	assert optimize_png(apng, PngOptions{}) or { panic(err) }.data.len == 0
}

fn test_skip_optimize_path() {
	assert skip_optimize_path('examples', '/demo/build/webgl/assets/a.png')
	assert !skip_optimize_path('examples', '/demo/assets/sprites/a.png')
	assert !skip_optimize_path('examples', '/demo/assets/build/a.png')
	assert skip_optimize_path('examples', '/demo/assets/library/atlas/a.png')
	assert !skip_optimize_path('examples', '/demo/assets/ui/library/a.png')
	assert skip_optimize_path('examples', '/demo/assets/.hidden/a.png')
}
