module editor

import gg
import velo.core
import velo.serialize

// Color picker: a popup with R, G, B, A sliders under a color field's swatch. Dragging a slider changes the
// component live; one drag is one undo step.

struct ColorPicker {
mut:
	open    bool
	anchor  Rect
	node    &core.Node = unsafe { nil }
	comp    int
	field   string
	color   core.Color
	channel int // slider being dragged
	depth   int // undo depth when the drag started
	rect    Rect
}

fn (mut e Editor) open_color_picker(anchor Rect, n &core.Node, comp int, field string, c core.Color) {
	if e.picker.open && e.picker.node == n && e.picker.comp == comp && e.picker.field == field {
		e.picker.open = false
		return
	}
	e.commit_edit()
	e.close_menu()
	e.dd_open = false
	e.picker = ColorPicker{
		open:   true
		anchor: anchor
		node:   unsafe { n }
		comp:   comp
		field:  field
		color:  c
	}
}

fn channel_of(c core.Color, i int) u8 {
	return match i {
		0 { c.r }
		1 { c.g }
		2 { c.b }
		else { c.a }
	}
}

fn with_channel(c core.Color, i int, v u8) core.Color {
	return match i {
		0 { core.rgba(v, c.g, c.b, c.a) }
		1 { core.rgba(c.r, v, c.b, c.a) }
		2 { core.rgba(c.r, c.g, v, c.a) }
		else { core.rgba(c.r, c.g, c.b, v) }
	}
}

fn hex2(v u8) string {
	return '${v:02X}'
}

fn (mut e Editor) draw_color_picker() {
	if !e.picker.open {
		return
	}
	if e.play != unsafe { nil } || e.modal != .none || !e.doc.has_selection()
		|| voidptr(e.doc.selected) != voidptr(e.picker.node) || e.picker.comp >= e.picker.node.components.len {
		e.picker.open = false
		return
	}
	// follow the value (undo, typing in the field)
	if e.drag != .color {
		tname := core.short_type_name(e.picker.node.components[e.picker.comp].type_name())
		if ct := e.registry.get(tname) {
			if v := ct.dump(e.picker.node.components[e.picker.comp])[e.picker.field] {
				e.picker.color = v.as_color() or { e.picker.color }
			}
		}
	}
	w := f32(250)
	h := f32(4 * 24 + 64)
	mut x := e.picker.anchor.x + e.picker.anchor.w - w
	if x < 4 {
		x = 4
	}
	mut y := e.picker.anchor.y + e.picker.anchor.h + 2
	if y + h > e.ui.win_h - 4 {
		y = e.picker.anchor.y - h - 2
	}
	r := Rect{x, y, w, h}
	e.picker.rect = r
	e.ui.overlay_next = r
	e.ui.layer = 1
	e.ui.reset_clip()
	e.ui.fill(Rect{r.x + 3, r.y + 3, r.w, r.h}, gg.Color{0, 0, 0, 90})
	e.ui.fill(r, c_header)
	e.ui.outline(r, c_accent)
	c := e.picker.color
	e.ui.color_swatch(Rect{r.x + 10, r.y + 10, 64, 36}, gg.Color{c.r, c.g, c.b, c.a})
	e.ui.text(r.x + 86, r.y + 12, '#${hex2(c.r)}${hex2(c.g)}${hex2(c.b)}${hex2(c.a)}', c_text)
	e.ui.text(r.x + 86, r.y + 30, '${c.r}, ${c.g}, ${c.b}, ${c.a}', c_dim)
	names := ['R', 'G', 'B', 'A']
	for i in 0 .. 4 {
		ry := r.y + 56 + f32(i) * 24
		e.ui.text_in(Rect{r.x + 10, ry, 16, 20}, names[i], axis_color_rgba(i), 0)
		bar := Rect{r.x + 28, ry + 3, w - 80, 14}
		// the bar shows the color with this channel going from 0 to 255
		steps := 24
		for s in 0 .. steps {
			v := u8(s * 255 / (steps - 1))
			sc := with_channel(c, i, v)
			shown := if i == 3 {
				gg.Color{u8(int(c.r) * v / 255), u8(int(c.g) * v / 255), u8(int(c.b) * v / 255), 255}
			} else {
				gg.Color{sc.r, sc.g, sc.b, 255}
			}
			e.ui.fill(Rect{bar.x + bar.w * f32(s) / f32(steps), bar.y, bar.w / f32(steps) + 1, bar.h},
				shown)
		}
		e.ui.outline(bar, c_border)
		kx := bar.x + bar.w * f32(channel_of(c, i)) / 255
		e.ui.fill(Rect{kx - 2, bar.y - 3, 4, bar.h + 6}, c_text)
		e.ui.outline(Rect{kx - 2, bar.y - 3, 4, bar.h + 6}, c_border)
		e.ui.text_in(Rect{bar.x + bar.w + 8, ry, 40, 20}, '${channel_of(c, i)}', c_text, 0)
		grab := Rect{bar.x - 4, ry, bar.w + 8, 20}
		if e.drag == .none && e.ui.click(grab) {
			e.drag = .color
			e.picker.channel = i
			e.picker.depth = e.doc.undo_depth()
		}
	}
	if e.drag == .color {
		i := e.picker.channel
		bar := Rect{r.x + 28, 0, w - 80, 0}
		v := u8(int(clampf((e.ui.mouse.x - bar.x) / bar.w, 0, 1) * 255 + 0.5))
		if v != channel_of(e.picker.color, i) {
			e.picker.color = with_channel(e.picker.color, i, v)
			mut n := e.picker.node
			e.doc.set_field(mut n, e.picker.comp, e.picker.field, serialize.color_value(e.picker.color)) or {
				e.report(err)
			}
			e.doc.collapse_undo(e.picker.depth)
		}
	}
	e.ui.layer = 0
	if e.ui.pressed && !e.ui.consumed && !r.has(e.ui.mouse) && !e.picker.anchor.has(e.ui.mouse) {
		e.picker.open = false
	}
}

fn axis_color_rgba(i int) gg.Color {
	return match i {
		0 { gg.Color{240, 110, 110, 255} }
		1 { gg.Color{120, 210, 120, 255} }
		2 { gg.Color{110, 150, 245, 255} }
		else { c_dim }
	}
}
