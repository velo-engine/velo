module main

import math
import stbi
import hash.crc32

// PNG optimizer, in V with no external tool. It decodes the image the way the engine does (stb_image, 8-bit
// RGBA), then writes the smallest PNG that decodes to it:
//   lossless  the smallest color type that holds the pixels exactly (palette of 1/2/4/8 bits, gray, gray+alpha,
//             RGB or RGBA), the best of several row filters, and the strongest deflate of miniz
//   lossy     (images with more than 256 colors) a 256-color palette made by median cut + k-means, kept only if
//             the whole image AND every 16x16 tile stay above the quality bar (PSNR over visible pixels), so a
//             small detail cannot be spoiled behind a large flat or transparent area
// The result is decoded again and compared with the pixels it must hold before it is used. Metadata chunks
// (text, gamma, color profile, time) are dropped: the engine and the WebGL runtime ignore them.

const png_signature = [u8(0x89), `P`, `N`, `G`, 0x0d, 0x0a, 0x1a, 0x0a]
const tile_size = 16
const hopeless_db = 4.0 // median cut this far below the bar: k-means will not make it, give up early
const tile_slack_db = 6.0 // a tile may be this much below the bar (4x the error) — dithering-free banding stays local

struct PngOptions {
	lossy    bool = true
	min_psnr f64  = 40.0 // dB over the visible pixels; 40 ≈ an RMS error of 2.5/255
}

fn (o PngOptions) key() string {
	return if o.lossy { 'q${o.min_psnr:.1f}' } else { 'lossless' }
}

struct PngResult {
	data  []u8 // the optimized file; empty when it would not be smaller than the original
	lossy bool // palette-quantized (otherwise the pixels are exactly the original's)
	psnr  f64  // of the lossy result
}

// optimize_png returns a smaller PNG holding the same image (or, when allowed, a visually equal one).
fn optimize_png(orig []u8, o PngOptions) !PngResult {
	if !is_optimizable_png(orig) {
		return PngResult{}
	}
	img := stbi.load_from_memory(orig.data, orig.len, desired_channels: 4)!
	w, h := img.width, img.height
	n := w * h
	rgba := unsafe { (&u8(img.data)).vbytes(n * 4) }.clone()
	img.free()
	if n == 0 {
		return PngResult{}
	}

	// histogram, counted per run of equal pixels (big flat areas cost one map access per run)
	mut hist := map[u32]int{}
	mut opaque := true
	mut gray := true
	mut run_c := pix(rgba, 0)
	mut run_n := 0
	for i in 0 .. n {
		c := pix(rgba, i)
		if c != run_c {
			hist[run_c] += run_n
			run_c = c
			run_n = 0
		}
		run_n++
		r, g, b, a := rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2], rgba[i * 4 + 3]
		if a != 255 {
			opaque = false
		}
		if r != g || g != b {
			gray = false
		}
	}
	hist[run_c] += run_n

	mut best := []u8{}
	mut best_lossy := false
	mut best_psnr := 0.0
	mut mapping := map[u32]u32{}
	if hist.len <= 256 {
		pal := order_palette(hist.keys(), hist)
		best = encode_indexed(w, h, rgba, pal, map[u32]u32{})
	} else {
		best = encode_truecolor(w, h, rgba, opaque, gray)
		if o.lossy {
			pal, m := quantize(hist, 256, o.min_psnr - hopeless_db) or {
				[]u32{}, map[u32]u32{}
			}
			psnr := if pal.len > 0 { quality_ok(w, h, rgba, m, o.min_psnr) or { 0.0 } } else { 0.0 }
			if psnr > 0 {
				cand := encode_indexed(w, h, rgba, pal, m)
				if cand.len < best.len {
					best = unsafe { cand }
					best_lossy = true
					best_psnr = psnr
					mapping = m.clone()
				}
			}
		}
	}
	if best.len >= orig.len {
		return PngResult{}
	}
	// what the engine will see must be what we meant to write
	check := stbi.load_from_memory(best.data, best.len, desired_channels: 4)!
	got := unsafe { (&u8(check.data)).vbytes(check.width * check.height * 4) }.clone()
	cw, ch := check.width, check.height
	check.free()
	if cw != w || ch != h {
		return error('re-encoded PNG has another size')
	}
	if best_lossy {
		// every pixel must decode to the palette color its original color was mapped to
		for i in 0 .. n {
			if pix(got, i) != mapping[pix(rgba, i)] {
				return error('quantized PNG does not decode to its palette')
			}
		}
	} else if got != rgba {
		return error('re-encoded PNG does not decode to the same pixels')
	}
	return PngResult{best, best_lossy, best_psnr}
}

@[inline]
fn pix(rgba []u8, i int) u32 {
	return u32(rgba[i * 4]) << 24 | u32(rgba[i * 4 + 1]) << 16 | u32(rgba[i * 4 + 2]) << 8 | u32(rgba[
		i * 4 + 3])
}

// is_optimizable_png: a PNG that is not animated (an APNG keeps its frames: we would drop them).
fn is_optimizable_png(b []u8) bool {
	if b.len < 33 || b[..8] != png_signature {
		return false
	}
	mut pos := 8
	for pos + 8 <= b.len {
		size := int(u32(b[pos]) << 24 | u32(b[pos + 1]) << 16 | u32(b[pos + 2]) << 8 | u32(b[pos + 3]))
		typ := b[pos + 4..pos + 8].bytestr()
		if typ == 'acTL' {
			return false
		}
		if typ == 'IDAT' || typ == 'IEND' {
			return true
		}
		pos += 12 + size
	}
	return false
}

// order_palette puts the translucent colors first (the tRNS chunk then stops at the last of them), each group
// by decreasing use.
fn order_palette(colors []u32, hist map[u32]int) []u32 {
	mut pal := colors.clone()
	pal.sort_with_compare(fn [hist] (a &u32, b &u32) int {
		ta, tb := (*a & 0xff) != 0xff, (*b & 0xff) != 0xff
		if ta != tb {
			return if ta { -1 } else { 1 }
		}
		na, nb := hist[*a] or { 0 }, hist[*b] or { 0 }
		if na != nb {
			return if na > nb { -1 } else { 1 }
		}
		return if *a < *b {
			-1
		} else if *a > *b {
			1
		} else {
			0
		}
	})
	return pal
}

// encode_indexed writes a palette PNG. `mapping` takes each original color to its palette color (empty: the
// palette holds every color exactly).
fn encode_indexed(w int, h int, rgba []u8, pal []u32, mapping map[u32]u32) []u8 {
	mut index := map[u32]u8{}
	for i, c in pal {
		index[c] = u8(i)
	}
	depth := if pal.len <= 2 {
		1
	} else if pal.len <= 4 {
		2
	} else if pal.len <= 16 {
		4
	} else {
		8
	}
	stride := (w * depth + 7) / 8
	mut raw := []u8{len: stride * h}
	mut last_c := u32(0)
	mut last_i := u8(0)
	mut have := false
	for y in 0 .. h {
		for x in 0 .. w {
			c := pix(rgba, y * w + x)
			if !have || c != last_c {
				pc := if mapping.len > 0 { mapping[c] } else { c }
				last_i = index[pc]
				last_c = c
				have = true
			}
			bit := x * depth
			raw[y * stride + bit / 8] |= last_i << (8 - depth - bit % 8)
		}
	}
	mut plte := []u8{cap: pal.len * 3}
	mut trns := []u8{}
	for c in pal {
		plte << [u8(c >> 24), u8(c >> 16), u8(c >> 8)]
		if (c & 0xff) != 0xff {
			trns << u8(c)
		}
	}
	return encode_png(w, h, 3, depth, 1, raw, stride, plte, trns)
}

// encode_truecolor writes the image as gray, gray+alpha, RGB or RGBA, whichever holds it exactly.
fn encode_truecolor(w int, h int, rgba []u8, opaque bool, gray bool) []u8 {
	channels, color_type := if gray && opaque {
		1, u8(0)
	} else if gray {
		2, u8(4)
	} else if opaque {
		3, u8(2)
	} else {
		4, u8(6)
	}
	stride := w * channels
	mut raw := []u8{len: stride * h}
	n := w * h
	match channels {
		1 {
			for i in 0 .. n {
				raw[i] = rgba[i * 4]
			}
		}
		2 {
			for i in 0 .. n {
				raw[i * 2] = rgba[i * 4]
				raw[i * 2 + 1] = rgba[i * 4 + 3]
			}
		}
		3 {
			for i in 0 .. n {
				raw[i * 3] = rgba[i * 4]
				raw[i * 3 + 1] = rgba[i * 4 + 1]
				raw[i * 3 + 2] = rgba[i * 4 + 2]
			}
		}
		else {
			raw = rgba.clone()
		}
	}

	return encode_png(w, h, color_type, 8, channels, raw, stride, []u8{}, []u8{})
}

// encode_png filters the rows (no filter, and the per-row choice of the smallest sum of absolute values), deflates
// both and keeps the smaller one.
fn encode_png(w int, h int, color_type u8, depth int, bpp int, raw []u8, stride int, plte []u8, trns []u8) []u8 {
	mut best := []u8{}
	for adaptive in [false, true] {
		filtered := filter_rows(raw, stride, h, bpp, adaptive)
		z := deflate(filtered)
		if best.len == 0 || z.len < best.len {
			best = unsafe { z }
		}
	}
	mut out := []u8{cap: best.len + plte.len + trns.len + 64}
	out << png_signature
	mut ihdr := []u8{}
	put_u32(mut ihdr, u32(w))
	put_u32(mut ihdr, u32(h))
	ihdr << [u8(depth), color_type, 0, 0, 0]
	put_chunk(mut out, 'IHDR', ihdr)
	if plte.len > 0 {
		put_chunk(mut out, 'PLTE', plte)
	}
	if trns.len > 0 {
		put_chunk(mut out, 'tRNS', trns)
	}
	put_chunk(mut out, 'IDAT', best)
	put_chunk(mut out, 'IEND', []u8{})
	return out
}

fn filter_rows(raw []u8, stride int, h int, bpp int, adaptive bool) []u8 {
	mut out := []u8{len: (stride + 1) * h}
	mut cand := [][]u8{len: 5, init: []u8{len: stride}}
	zero := []u8{len: stride}
	for y in 0 .. h {
		row := raw[y * stride..(y + 1) * stride]
		prev := if y > 0 { raw[(y - 1) * stride..y * stride] } else { zero }
		base := y * (stride + 1)
		if !adaptive {
			out[base] = 0
			for i in 0 .. stride {
				out[base + 1 + i] = row[i]
			}
			continue
		}
		mut best_f := 0
		mut best_sum := u64(max_u64)
		for f in 0 .. 5 {
			mut sum := u64(0)
			for i in 0 .. stride {
				a := if i >= bpp { int(row[i - bpp]) } else { 0 }
				b := int(prev[i])
				c := if i >= bpp { int(prev[i - bpp]) } else { 0 }
				x := int(row[i])
				v := u8(match f {
					0 { x }
					1 { x - a }
					2 { x - b }
					3 { x - (a + b) / 2 }
					else { x - paeth(a, b, c) }
				})
				cand[f][i] = v
				sum += if v < 128 { u64(v) } else { u64(256 - int(v)) }
			}
			if sum < best_sum {
				best_sum = sum
				best_f = f
			}
		}
		out[base] = u8(best_f)
		for i in 0 .. stride {
			out[base + 1 + i] = cand[best_f][i]
		}
	}
	return out
}

@[inline]
fn paeth(a int, b int, c int) int {
	p := a + b - c
	pa := math.abs(p - a)
	pb := math.abs(p - b)
	pc := math.abs(p - c)
	if pa <= pb && pa <= pc {
		return a
	}
	return if pb <= pc { b } else { c }
}

fn put_u32(mut b []u8, v u32) {
	b << [u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)]
}

fn put_chunk(mut out []u8, typ string, data []u8) {
	put_u32(mut out, u32(data.len))
	mut body := typ.bytes()
	body << data
	out << body
	put_u32(mut out, crc32.sum(body))
}

// --- lossy: 256-color palette ---------------------------------------------------------------------------------

struct QColor {
	c u32
	n int
	v [4]int // r g b a
}

struct QBox {
	start int
	end   int // exclusive, in the colors array
	err   f64 // weighted squared distance to the mean: the box to split next is the worst one
	axis  int // channel of the largest spread
}

// quantize makes a palette of at most `k` colors from a histogram and the mapping of every color to its entry;
// none when the median cut alone is below `give_up_psnr` (k-means then rarely gains enough, and is the slow part).
fn quantize(hist map[u32]int, k int, give_up_psnr f64) ?([]u32, map[u32]u32) {
	mut colors := []QColor{cap: hist.len}
	for c, n in hist {
		colors << QColor{c, n, [int(c >> 24), int((c >> 16) & 0xff), int((c >> 8) & 0xff),
			int(c & 0xff)]!}
	}
	// median cut
	mut boxes := [make_box(mut colors, 0, colors.len)]
	for boxes.len < k {
		mut worst := -1
		for i, b in boxes {
			if b.end - b.start > 1 && (worst < 0 || b.err > boxes[worst].err) {
				worst = i
			}
		}
		if worst < 0 || boxes[worst].err <= 0 {
			break
		}
		b := boxes[worst]
		axis := b.axis
		mut part := unsafe { colors[b.start..b.end] } // sorts that range of `colors` in place
		sort_by_channel(mut part, axis)
		// cut where the two halves have the least total squared error (over all channels)
		mut tot_n := 0.0
		mut tot_s := [4]f64{}
		mut tot_q := 0.0
		for c in part {
			tot_n += c.n
			for ch in 0 .. 4 {
				x := f64(c.v[ch])
				tot_s[ch] += x * c.n
				tot_q += x * x * c.n
			}
		}
		mut acc_n := 0.0
		mut acc_s := [4]f64{}
		mut acc_q := 0.0
		mut cut := b.start + 1
		mut best_sse := math.max_f64
		for i in b.start .. b.end - 1 {
			c := colors[i]
			acc_n += c.n
			for ch in 0 .. 4 {
				x := f64(c.v[ch])
				acc_s[ch] += x * c.n
				acc_q += x * x * c.n
			}
			if colors[i + 1].v[axis] == c.v[axis] {
				continue // cut only between different values of the axis
			}
			rest_n := tot_n - acc_n
			mut sse := acc_q + (tot_q - acc_q)
			for ch in 0 .. 4 {
				rs := tot_s[ch] - acc_s[ch]
				sse -= acc_s[ch] * acc_s[ch] / acc_n + rs * rs / rest_n
			}
			if sse < best_sse {
				best_sse = sse
				cut = i + 1
			}
		}
		boxes[worst] = make_box(mut colors, b.start, cut)
		boxes << make_box(mut colors, cut, b.end)
	}
	mut pal := [][4]f64{}
	mut cut_err := 0.0
	mut pixels := 0
	for b in boxes {
		pal << mean_of(colors[b.start..b.end])
		cut_err += b.err
	}
	for c in colors {
		pixels += c.n
	}
	if psnr_of(cut_err, pixels) < give_up_psnr {
		return none
	}
	// k-means refinement
	mut assign := []int{len: colors.len}
	for iter in 0 .. 3 {
		for i, c in colors {
			assign[i] = nearest(pal, c.v)
		}
		if iter == 2 {
			break
		}
		mut sums := [][4]f64{len: pal.len}
		mut counts := []f64{len: pal.len}
		for i, c in colors {
			j := assign[i]
			for ch in 0 .. 4 {
				sums[j][ch] += f64(c.v[ch]) * c.n
			}
			counts[j] += c.n
		}
		for j in 0 .. pal.len {
			if counts[j] > 0 {
				for ch in 0 .. 4 {
					pal[j][ch] = sums[j][ch] / counts[j]
				}
			}
		}
	}
	mut entries := []u32{len: pal.len}
	for j, p in pal {
		entries[j] = u32(clamp255(p[0])) << 24 | u32(clamp255(p[1])) << 16 | u32(clamp255(p[2])) << 8 | u32(clamp255(p[3]))
	}
	mut mapping := map[u32]u32{}
	mut used := map[u32]int{}
	for i, c in colors {
		e := entries[assign[i]]
		mapping[c.c] = e
		used[e] += c.n
	}
	return order_palette(used.keys(), used), mapping
}

// sort_by_channel orders colors by one channel (a counting sort: the values are bytes).
fn sort_by_channel(mut part []QColor, ch int) {
	mut start := []int{len: 257}
	for c in part {
		start[c.v[ch] + 1]++
	}
	for i in 1 .. 257 {
		start[i] += start[i - 1]
	}
	src := part.clone()
	for c in src {
		part[start[c.v[ch]]] = c
		start[c.v[ch]]++
	}
}

fn make_box(mut colors []QColor, start int, end int) QBox {
	m := mean_of(colors[start..end])
	mut err := 0.0
	mut spread := [4]f64{}
	for c in colors[start..end] {
		for ch in 0 .. 4 {
			d := f64(c.v[ch]) - m[ch]
			spread[ch] += d * d * c.n
			err += d * d * c.n
		}
	}
	mut axis := 0
	for ch in 1 .. 4 {
		if spread[ch] > spread[axis] {
			axis = ch
		}
	}
	return QBox{start, end, err, axis}
}

fn mean_of(colors []QColor) [4]f64 {
	mut s := [4]f64{}
	mut t := 0.0
	for c in colors {
		for ch in 0 .. 4 {
			s[ch] += f64(c.v[ch]) * c.n
		}
		t += c.n
	}
	if t > 0 {
		for ch in 0 .. 4 {
			s[ch] /= t
		}
	}
	return s
}

@[inline]
fn nearest(pal [][4]f64, v [4]int) int {
	mut best := 0
	mut best_d := math.max_f64
	for j, p in pal {
		d0 := f64(v[0]) - p[0]
		mut d := d0 * d0
		if d >= best_d {
			continue
		}
		d1 := f64(v[1]) - p[1]
		d2 := f64(v[2]) - p[2]
		d3 := f64(v[3]) - p[3]
		d += d1 * d1 + d2 * d2 + d3 * d3
		if d < best_d {
			best_d = d
			best = j
		}
	}
	return best
}

@[inline]
fn clamp255(x f64) int {
	r := int(math.round(x))
	return if r < 0 {
		0
	} else if r > 255 {
		255
	} else {
		r
	}
}

// quality_ok returns the PSNR of the mapped image over its visible pixels (alpha > 0 in the original), or none
// when the image or any 16x16 tile of it falls below the bar.
fn quality_ok(w int, h int, rgba []u8, mapping map[u32]u32, min_psnr f64) ?f64 {
	tiles_x := (w + tile_size - 1) / tile_size
	tiles_y := (h + tile_size - 1) / tile_size
	mut tile_err := []f64{len: tiles_x * tiles_y}
	mut tile_n := []int{len: tiles_x * tiles_y}
	mut total_err := 0.0
	mut total_n := 0
	for y in 0 .. h {
		for x in 0 .. w {
			i := y * w + x
			c := pix(rgba, i)
			if (c & 0xff) == 0 && mapping[c] & 0xff == 0 {
				continue // invisible before and after
			}
			m := mapping[c]
			mut e := 0.0
			for sh in [24, 16, 8, 0] {
				d := f64(int((c >> u32(sh)) & 0xff) - int((m >> u32(sh)) & 0xff))
				e += d * d
			}
			t := (y / tile_size) * tiles_x + x / tile_size
			tile_err[t] += e
			tile_n[t]++
			total_err += e
			total_n++
		}
	}
	if total_n == 0 {
		return none
	}
	psnr := psnr_of(total_err, total_n)
	if psnr < min_psnr {
		return none
	}
	for t in 0 .. tile_err.len {
		if tile_n[t] > 0 && psnr_of(tile_err[t], tile_n[t]) < min_psnr - tile_slack_db {
			return none
		}
	}
	return psnr
}

fn psnr_of(err f64, pixels int) f64 {
	mse := err / f64(pixels * 4)
	if mse <= 0 {
		return 99.0
	}
	return 10.0 * math.log10(255.0 * 255.0 / mse)
}
