module render

import gg
import math
import sokol.gfx
import text.shape
import velo.core

// Text: every line is laid out once (glyphs, kerning) and kept as glyph quads, and a label draws those quads as
// many offset copies (outline rings, soft shadow) as it needs in a single batch. Going through gg.draw_text would
// lay the line out again and open a new batch for every copy, and an outlined label is dozens of copies.
//
// gg keeps its glyph atlas private, so the glyphs drawn here live in an atlas of their own (GlyphAtlas).

// the most copies one line of a label draws: 5 for the shadow, the outline (see outline_plan), 1 for the text
const max_text_copies = 5 + max_outline_rings * max_outline_samples + 1

// side of the glyph atlas, in pixels
const glyph_atlas_size = 2048
// laid out lines kept; past it they are all dropped (a counter makes a new line for every number it shows)
const max_text_lines = 2048

// TextCopies: the copies of one line, collected by draw_text_fx and drawn in a single batch. Lives in the
// Renderer and is reused every frame.
struct TextCopies {
mut:
	n   int
	dx  [max_text_copies]f32
	dy  [max_text_copies]f32
	col [max_text_copies]u32
}

fn (mut t TextCopies) add(dx f32, dy f32, c gg.Color) {
	if t.n >= max_text_copies {
		return
	}
	t.dx[t.n] = dx
	t.dy[t.n] = dy
	// rgba packing, r in the low byte
	t.col[t.n] = pack_rgba(c)
	t.n++
}

fn pack_rgba(c gg.Color) u32 {
	return u32(c.r) | (u32(c.g) << 8) | (u32(c.b) << 16) | (u32(c.a) << 24)
}

fn unpack_rgba(c u32) gg.Color {
	return gg.Color{u8(c & 0xff), u8((c >> 8) & 0xff), u8((c >> 16) & 0xff), u8(c >> 24)}
}

// AtlasSlot: where a glyph's bitmap is in the atlas. w = 0: the glyph has no ink (a space).
struct AtlasSlot {
	x    int
	y    int
	w    int
	h    int
	left int
	top  int
}

// GlyphQuad: one glyph of a line, in device pixels from the line's start on its baseline, and its atlas rect.
struct GlyphQuad {
	x0 f32
	y0 f32
	x1 f32
	y1 f32
	u0 f32
	v0 f32
	u1 f32
	v1 f32
}

// TextLine: a laid out line.
@[heap]
struct TextLine {
	quads   []GlyphQuad
	width   f32
	ascent  f32 // above the baseline
	descent f32 // below it, positive
}

// GlyphAtlas: the glyphs drawn by the renderer (one byte of coverage per pixel) and the lines made of them.
struct GlyphAtlas {
mut:
	img   gfx.Image
	smp   gfx.Sampler
	data  []u8
	pen_x int
	pen_y int
	row_h int
	dirty bool // has glyphs the GPU does not have yet
	// A glyph did not fit. The quads recorded this frame point into the atlas, so it is emptied on the next one.
	full    bool
	flushed bool // the frame the atlas filled up in is over
	slots   map[string]AtlasSlot
	lines   map[u64]map[string]&TextLine // font and size -> text -> line
	n_lines int
}

fn (mut a GlyphAtlas) init() {
	a.data = []u8{len: glyph_atlas_size * glyph_atlas_size}
	img_desc := gfx.ImageDesc{
		type:         ._2d
		width:        glyph_atlas_size
		height:       glyph_atlas_size
		num_mipmaps:  1
		pixel_format: .r8
		usage:        .dynamic
	}
	a.img = gfx.make_image(&img_desc)
	smp_desc := gfx.SamplerDesc{
		min_filter: .linear
		mag_filter: .linear
		wrap_u:     .clamp_to_edge
		wrap_v:     .clamp_to_edge
	}
	a.smp = gfx.make_sampler(&smp_desc)
	a.dirty = true
}

fn (mut a GlyphAtlas) clear_lines() {
	a.lines = map[u64]map[string]&TextLine{}
	a.n_lines = 0
}

fn (mut a GlyphAtlas) reset() {
	unsafe { vmemset(a.data.data, 0, a.data.len) }
	a.pen_x = 0
	a.pen_y = 0
	a.row_h = 0
	a.full = false
	a.flushed = false
	a.dirty = true
	a.slots = map[string]AtlasSlot{}
	a.clear_lines()
}

// pack copies a glyph into the atlas with an empty pixel around it, so copies drawn between pixels have smooth
// edges and no neighbour bleeds in. None when the atlas is full.
fn (mut a GlyphAtlas) pack(w int, h int, coverage []u8) ?(int, int) {
	if a.pen_x + w + 2 > glyph_atlas_size {
		a.pen_x = 0
		a.pen_y += a.row_h
		a.row_h = 0
	}
	if w + 2 > glyph_atlas_size || a.pen_y + h + 2 > glyph_atlas_size {
		return none
	}
	x := a.pen_x + 1
	y := a.pen_y + 1
	for row in 0 .. h {
		unsafe {
			vmemcpy(&a.data[(y + row) * glyph_atlas_size + x], &coverage[row * w], w)
		}
	}
	a.pen_x += w + 2
	a.row_h = math.max(a.row_h, h + 2)
	a.dirty = true
	return x, y
}

// flush uploads the new glyphs. sokol allows one update of an image per frame.
fn (mut a GlyphAtlas) flush() {
	if a.full {
		a.flushed = true
	}
	if !a.dirty || a.data.len == 0 {
		return
	}
	mut d := gfx.ImageData{}
	d.subimage[0][0] = gfx.Range{
		ptr:  a.data.data
		size: uint(a.data.len)
	}
	gfx.update_image(a.img, &d)
	a.dirty = false
}

// font_em converts a font size to the em size V's text modules take. A size is the height of a line of the font
// (ascent + descent), as in gg before its text moved to those modules; taken as the em, text would come out
// larger than the scenes were laid out for.
fn font_em(f &shape.Font, size f32) f64 {
	h := f.ascent(1) + f.descent(1)
	return if h > 0 { f64(size) / h } else { f64(size) }
}

// text_scale: device pixels per logical pixel.
fn text_scale(ctx &gg.Context) f32 {
	return if ctx.ft.scale <= 0 { f32(1) } else { ctx.ft.scale }
}

// text_font selects the font of `cfg` in gg and returns its id, 0 when there is none.
fn text_font(ctx &gg.Context, cfg gg.TextCfg) int {
	if !ctx.font_inited || ctx.ft == unsafe { nil } {
		return 0
	}
	ctx.set_text_cfg(cfg)
	id := ctx.ft.current
	return if id > 0 && id < ctx.ft.fonts.len { id } else { 0 }
}

// measure_text returns the width of a line in logical pixels.
fn measure_text(ctx &gg.Context, s string, cfg gg.TextCfg) f32 {
	id := text_font(ctx, cfg)
	if id == 0 || s == '' {
		return 0
	}
	scale := text_scale(ctx)
	em := font_em(ctx.ft.fonts[id], f32(cfg.size) * scale)
	_, width := place_glyphs(ctx.ft.fonts[id], s, em)
	return f32(width) / scale
}

// PlacedGlyph: a glyph of a line and where its pen is, in device pixels from the line's start.
struct PlacedGlyph {
	gid u16
	x   f64
}

// place_glyphs lays out a line, one glyph per character with the font's kerning, and returns its width too.
//
// Not text.layout: it decomposes the text (NFD) and puts back together only Hangul, so with a font that has the
// composed characters but not the combining marks (any subset font) Japanese が and ボ came out as boxes.
fn place_glyphs(f &shape.Font, text string, em f64) ([]PlacedGlyph, f64) {
	mut out := []PlacedGlyph{cap: text.len}
	per_unit := em / f64(f.units_per_em())
	mut x := f64(0)
	mut prev := u16(0)
	for ch in text.runes_iterator() {
		gid := f.glyph_index(ch)
		if prev != 0 && gid != 0 {
			if k := f.kern_offset(prev, gid, 'latn', '') {
				x += f64(k.x) * per_unit
			}
		}
		out << PlacedGlyph{gid, x}
		x += f.glyph_advance(gid, em)
		prev = gid
	}
	return out, x
}

// text_line returns `text` laid out in the font `id` at `size` device pixels.
fn (mut r Renderer) text_line(id int, size f32, text string) &TextLine {
	mut a := &r.glyphs
	if a.data.len == 0 {
		a.init()
	}
	if a.full && a.flushed {
		a.reset()
	}
	key := (u64(id) << 32) | u64(math.f32_bits(size))
	if key in a.lines {
		line := unsafe { a.lines[key][text] }
		if line != unsafe { nil } {
			return line
		}
	}
	f := r.ctx.ft.fonts[id]
	em := font_em(f, size)
	glyphs, width := place_glyphs(f, text, em)
	mut quads := []GlyphQuad{cap: glyphs.len}
	mut complete := true
	for g in glyphs {
		px := math.floor(g.x)
		sub_x := i32((g.x - px) * 4) // quarter of a pixel
		slot_key := shape.new_cache_key(u64(id), g.gid, em, sub_x, 0).str()
		slot := a.slots[slot_key] or {
			bm := f.rasterize(g.gid, em, sub_x, 0)
			mut s := AtlasSlot{}
			if !bm.is_empty() {
				x, y := a.pack(bm.width, bm.height, bm.coverage) or {
					a.full = true
					complete = false
					continue
				}
				s = AtlasSlot{x, y, bm.width, bm.height, bm.left, bm.top}
			}
			a.slots[slot_key] = s
			s
		}
		if slot.w == 0 {
			continue
		}
		// the quad takes the empty pixel around the glyph along
		x0 := f32(px) - f32(slot.left) - 1
		y0 := -f32(slot.top) - 1
		quads << GlyphQuad{
			x0: x0
			y0: y0
			x1: x0 + f32(slot.w + 2)
			y1: y0 + f32(slot.h + 2)
			u0: f32(slot.x - 1) / glyph_atlas_size
			v0: f32(slot.y - 1) / glyph_atlas_size
			u1: f32(slot.x + slot.w + 1) / glyph_atlas_size
			v1: f32(slot.y + slot.h + 1) / glyph_atlas_size
		}
	}
	line := &TextLine{
		quads:   quads
		width:   f32(width)
		ascent:  f32(f.ascent(em))
		descent: f32(f.descent(em))
	}
	if complete {
		if a.n_lines >= max_text_lines {
			a.clear_lines()
		}
		unsafe {
			a.lines[key][text] = line
		}
		a.n_lines++
	}
	return line
}

// draw_text_copies draws `t` (offsets from p, logical pixels) for one line of text, in one batch; with macOS
// native text, copy by copy through gg.
fn (mut r Renderer) draw_text_copies(p core.Vec2, text string, cfg gg.TextCfg, t &TextCopies) {
	r.draw_calls += t.n
	$if macos {
		if r.ctx.native_rendering {
			for i in 0 .. t.n {
				r.ctx.draw_text(int(p.x + t.dx[i] + 0.5), int(p.y + t.dy[i] + 0.5), text, gg.TextCfg{
					...cfg
					color: unpack_rgba(t.col[i])
				})
			}
			return
		}
	}
	id := text_font(r.ctx, cfg)
	if id == 0 || text == '' || t.n == 0 {
		return
	}
	scale := text_scale(r.ctx)
	line := r.text_line(id, f32(cfg.size) * scale, text)
	if line.quads.len == 0 {
		return
	}
	mut x := p.x * scale
	match cfg.align {
		.left {}
		.center { x -= line.width / 2 }
		.right { x -= line.width }
	}
	mut y := p.y * scale
	match cfg.vertical_align {
		.top { y += line.ascent }
		.middle { y += (line.ascent - line.descent) / 2 }
		.bottom { y -= line.descent }
		.baseline {}
	}
	// the text itself sits on whole device pixels, which keeps it sharp; its copies do not have to
	x = math.floorf(x)
	y = math.floorf(y)

	c := r.ctx.r
	c.enable_texture()
	c.texture(r.glyphs.img, r.glyphs.smp)
	previous := c.current_pipeline()
	c.load_pipeline(r.ctx.pipeline.font)
	c.begin_triangles()
	for i in 0 .. t.n {
		ox := x + t.dx[i] * scale
		oy := y + t.dy[i] * scale
		col := t.col[i]
		for q in line.quads {
			x0, y0, x1, y1 := ox + q.x0, oy + q.y0, ox + q.x1, oy + q.y1
			c.v2f_t2f_c1i(x0, y0, q.u0, q.v0, col)
			c.v2f_t2f_c1i(x1, y0, q.u1, q.v0, col)
			c.v2f_t2f_c1i(x1, y1, q.u1, q.v1, col)
			c.v2f_t2f_c1i(x0, y0, q.u0, q.v0, col)
			c.v2f_t2f_c1i(x1, y1, q.u1, q.v1, col)
			c.v2f_t2f_c1i(x0, y1, q.u0, q.v1, col)
		}
	}
	c.end()
	c.load_pipeline(previous)
	c.disable_texture()
}

// draw_text draws one plain line of text at a fractional position.
fn (mut r Renderer) draw_text(x f32, y f32, text string, cfg gg.TextCfg) {
	mut t := &r.text_copies
	t.n = 0
	t.add(0, 0, cfg.color)
	r.draw_text_copies(core.vec2(x, y), text, cfg, t)
}
