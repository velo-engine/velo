module render

import gg
import velo.core

#include "@VMODROOT/render/text_batch.h"

fn C.velo_text_copies(ctx voidptr, x f32, y f32, str &char, len int, dx &f32, dy &f32, cols &u32, ncopies int, oscale f32) int

// the most copies one line of a label draws: 5 for the shadow, the outline (see outline_plan), 1 for the text
const max_text_copies = 5 + max_outline_rings * max_outline_samples + 1

// TextCopies: the copies of one line, collected by draw_text_fx and drawn in a single batch. Lives in the
// Renderer and is reused, so drawing text allocates nothing.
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
	t.col[t.n] = u32(c.r) | (u32(c.g) << 8) | (u32(c.b) << 16) | (u32(c.a) << 24)
	t.n++
}

fn unpack_rgba(c u32) gg.Color {
	return gg.Color{u8(c & 0xff), u8((c >> 8) & 0xff), u8((c >> 16) & 0xff), u8(c >> 24)}
}

// draw_text_copies draws `t` (offsets from p, logical pixels) for one line of text: in one batch when it can,
// else copy by copy through draw_text_f (macOS native text, a line too long for the batch).
fn (mut r Renderer) draw_text_copies(p core.Vec2, text string, cfg gg.TextCfg, t &TextCopies) {
	r.draw_calls += t.n
	mut batched := false
	$if macos {
		if r.ctx.native_rendering {
			batched = false
		} else {
			batched = r.batch_text_copies(p, text, cfg, t)
		}
	} $else {
		batched = r.batch_text_copies(p, text, cfg, t)
	}
	if batched {
		return
	}
	for i in 0 .. t.n {
		r.draw_text_f(p.x + t.dx[i], p.y + t.dy[i], text, gg.TextCfg{
			...cfg
			color: unpack_rgba(t.col[i])
		})
	}
}

fn (mut r Renderer) batch_text_copies(p core.Vec2, text string, cfg gg.TextCfg, t &TextCopies) bool {
	if !r.ctx.font_inited {
		return true // nothing to draw with, as draw_text_f
	}
	r.ctx.set_text_cfg(cfg)
	scale := if r.ctx.ft.scale == 0 { f32(1) } else { r.ctx.ft.scale }
	return C.velo_text_copies(voidptr(r.ctx.ft.fons), p.x * scale, p.y * scale, &char(text.str),
		text.len, &t.dx[0], &t.dy[0], &t.col[0], t.n, scale) != 0
}
