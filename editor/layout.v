module editor

import gg
import time
import sokol.gfx
import velo.core
import velo.render
import velo.render3d

// Window layout:
//
//   +--------------------------------------------------------------------------+
//   | toolbar: file, undo / redo           Play              document title     |
//   +--------------+--------------------------------------------+--------------+
//   | Hierarchy    | view bar: 2D/3D, tools, Local, Grid, Lights | Inspector    |
//   |              +--------------------------------------------+              |
//   |--------------| scene view                                 |              |
//   | Assets       |                                            |              |
//   +--------------+--------------------------------------------+--------------+
//   | status                                                    hints / stats  |
//   +--------------------------------------------------------------------------+
//
// The borders between the columns and between Hierarchy and Assets can be dragged.

const toolbar_h = f32(38)
const status_h = f32(24)
const view_bar_h = f32(30)
const split_grab = f32(4)

// Pass3 — a 3D view queued for the end of the frame.
struct Pass3 {
	scene &core.Scene = unsafe { nil }
	opts  render3d.ViewOptions
}

fn render_rect(r Rect) render.Rect {
	return render.Rect{r.x, r.y, r.w, r.h}
}

// use_overlay_layer: what is drawn from here on goes over the 3D pass (gizmos, panels, menus).
fn (mut e Editor) use_overlay_layer() {
	e.renderer.use_hud_layer()
}

fn (mut e Editor) layout_and_draw() {
	w := e.ui.win_w
	h := e.ui.win_h
	e.left_w = clampf(e.left_w, 180, w * 0.4)
	e.right_w = clampf(e.right_w, 240, w * 0.45)
	e.hier_frac = clampf(e.hier_frac, 0.2, 0.85)
	body_y := toolbar_h
	body_h := h - toolbar_h - status_h
	hier_h := f32(int(body_h * e.hier_frac))
	center := Rect{e.left_w, body_y, w - e.left_w - e.right_w, body_h}
	e.view_bar = Rect{center.x, center.y, center.w, view_bar_h}
	e.view_rect = Rect{center.x, center.y + view_bar_h, center.w, center.h - view_bar_h}

	// the scene view first: its world goes to layer 0, under the 3D pass; everything after it goes over
	if e.mode == .d3 {
		e.draw_scene_view3(e.view_rect)
		e.handle_scene_view_input3(e.view_rect)
	} else {
		e.draw_scene_view(e.view_rect)
	}
	e.use_overlay_layer()
	e.ui.reset_clip()
	e.draw_view_bar(e.view_bar)
	e.draw_hierarchy(Rect{0, body_y, e.left_w, hier_h})
	e.draw_assets(Rect{0, body_y + hier_h, e.left_w, body_h - hier_h})
	e.draw_inspector(Rect{w - e.right_w, body_y, e.right_w, body_h})
	e.handle_splitters(body_y, body_h, hier_h)
	e.draw_toolbar(Rect{0, 0, w, toolbar_h})
	e.draw_status(Rect{0, h - status_h, w, status_h})
	e.draw_drag_ghost()
	e.draw_menu()
	e.draw_dropdown()
	e.draw_color_picker()
	e.draw_modal()
}

// end_frame_pass ends gg's frame by hand: the 2D world (layer 0), the queued 3D view, then the overlays and
// panels (layer 1) — like velo.app does for games with a 3D world.
fn (mut e Editor) end_frame_pass() {
	e.renderer.flush_text()
	pass := gg.create_default_pass(e.ctx.clear_pass)
	gfx.begin_pass(&pass)
	e.renderer.draw_world_layer()
	if e.pass3.scene != unsafe { nil } && e.r3d != unsafe { nil } {
		e.r3d.draw_view(e.pass3.scene, e.pass3.opts)
	}
	e.renderer.draw_hud_layer()
	gfx.end_pass()
	gfx.commit()
}

// ---------- Splitters ----------

fn (mut e Editor) handle_splitters(body_y f32, body_h f32, hier_h f32) {
	w := e.ui.win_w
	zones := [
		Rect{e.left_w - split_grab, body_y, split_grab * 2, body_h},
		Rect{w - e.right_w - split_grab, body_y, split_grab * 2, body_h},
		Rect{0, body_y + hier_h - split_grab, e.left_w, split_grab * 2},
	]
	if e.drag == .split {
		match e.split_kind {
			0 { e.left_w = e.ui.mouse.x }
			1 { e.right_w = w - e.ui.mouse.x }
			else { e.hier_frac = (e.ui.mouse.y - body_y) / body_h }
		}
	}
	for i, z in zones {
		active := (e.drag == .split && e.split_kind == i) || (e.drag == .none && e.ui.hover(z))
		if active {
			e.ui.fill(if i < 2 {
				Rect{z.x + split_grab - 1, z.y, 2, z.h}
			} else {
				Rect{z.x, z.y + split_grab - 1, z.w, 2}
			}, c_accent)
		}
		if e.drag == .none && e.ui.click(z) {
			e.drag = .split
			e.split_kind = i
		}
	}
}

// ---------- Toolbar ----------

fn (mut e Editor) draw_toolbar(r Rect) {
	playing := e.play != unsafe { nil }
	e.ui.fill(r, if playing { c_play } else { c_header })
	e.ui.ctx.draw_line(r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h - 1, c_border)
	y := r.y + 6
	h := r.h - 12
	editing := !playing
	mut x := r.x + 8
	for item in [
		ToolItem{'New', 50, 'new'},
		ToolItem{'Save', 50, 'save'},
		ToolItem{'Save as…', 80, 'save_as'},
	] {
		if e.ui.button(Rect{x, y, item.w, h}, item.label, editing) {
			e.run_action(item.action)
		}
		x += item.w + 3
	}
	x += 10
	if e.ui.button(Rect{x, y, 56, h}, 'Undo', editing && e.doc.can_undo()) {
		e.undo()
	}
	x += 59
	if e.ui.button(Rect{x, y, 56, h}, 'Redo', editing && e.doc.can_redo()) {
		e.redo()
	}
	x += 70
	if e.ui.button(Rect{x, y, 78, h}, '+ Create', editing) {
		e.open_create_menu(core.vec2(x, y + h + 2), e.create_parent())
	}
	// Play / Stop centered over the scene view
	pw := f32(96)
	px := e.view_bar.x + (e.view_bar.w - pw) / 2
	if e.ui.toggle_button(Rect{px, y, pw, h}, if playing { 'Stop' } else { 'Play' },
		playing, c_ok)
	{
		if playing {
			e.stop_play()
		} else {
			e.start_play()
		}
	}
	title := if e.doc.dirty { '● ' + e.doc.title() } else { e.doc.title() }
	e.ui.ctx.draw_text(int(r.x + r.w - 12), int(r.y + r.h / 2), title,
		color:          if e.doc.dirty { c_override } else { c_text }
		size:           font_size
		align:          .right
		vertical_align: .middle
	)
}

struct ToolItem {
	label  string
	w      f32
	action string
}

// draw_view_bar: the scene view's own toolbar — 2D / 3D, transform tools, axes mode and view options.
fn (mut e Editor) draw_view_bar(r Rect) {
	e.ui.fill(r, c_panel)
	e.ui.ctx.draw_line(r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h - 1, c_border)
	y := r.y + 4
	h := r.h - 8
	playing := e.play != unsafe { nil }
	mut x := r.x + 6
	// 2D / 3D segmented switch
	for m in [ViewMode.d2, .d3] {
		label := if m == .d2 { '2D' } else { '3D' }
		if e.ui.toggle_button(Rect{x, y, 34, h}, label, e.mode == m, c_select) && !playing {
			e.set_view_mode(m)
		}
		x += 34
	}
	x += 12
	tools := if e.mode == .d3 {
		[GizmoTool.move, .rotate, .scale]
	} else {
		[GizmoTool.move, .rotate, .scale, .anchor, .size]
	}
	for t in tools {
		label, key := match t {
			.move { 'Move', 'W' }
			.rotate { 'Rotate', 'E' }
			.scale { 'Scale', 'R' }
			.anchor { 'Anchor', 'Y' }
			.size { 'Size', 'U' }
		}
		bw := e.ui.text_width(label) + 30
		if e.ui.toggle_button(Rect{x, y, bw, h}, '', e.tool == t, c_select) {
			e.set_tool(t)
		}
		e.ui.text_in(Rect{x, y, bw, h}, label, c_text, 7)
		e.ui.ctx.draw_text(int(x + bw - 7), int(y + h / 2), key,
			color:          c_dim
			size:           11
			align:          .right
			vertical_align: .middle
		)
		x += bw + 2
	}
	x += 6
	if e.ui.toggle_button(Rect{x, y, 64, h}, if e.tool_local { 'Local' } else { 'Global' },
		e.tool_local, c_select)
	{
		e.tool_local = !e.tool_local
	}
	x += 76
	if e.mode == .d3 {
		if e.ui.toggle_button(Rect{x, y, 48, h}, 'Grid', e.show_grid, c_select) {
			e.show_grid = !e.show_grid
		}
		x += 52
		if e.ui.button(Rect{x, y, 56, h}, 'Frame', true) {
			e.frame_selected3()
		}
	} else {
		if e.ui.toggle_button(Rect{x, y, 56, h}, 'Lights', e.lights_2d, c_select) {
			e.lights_2d = !e.lights_2d
		}
		x += 60
		if e.ui.button(Rect{x, y, 56, h}, 'Frame', true) {
			e.frame_selected()
		}
	}
	// right side: what the view shows
	info := if e.mode == .d3 {
		'pivot ${fmt_v3(e.cam3.target)} · dist ${fmt_f(e.cam3.dist)}'
	} else {
		'zoom ${int(e.zoom * 100)}%'
	}
	e.ui.ctx.draw_text(int(r.x + r.w - 10), int(r.y + r.h / 2), info,
		color:          c_dim
		size:           12
		align:          .right
		vertical_align: .middle
	)
}

fn (mut e Editor) draw_status(r Rect) {
	e.ui.fill(r, c_header)
	e.ui.ctx.draw_line(r.x, r.y, r.x + r.w, r.y, c_border)
	if e.status != '' && time.ticks() - e.status_time < 8000 {
		e.ui.text_in(r, e.status, if e.status_error { c_error } else { c_ok }, 8)
	}
	hint := if e.play != unsafe { nil } {
		'Esc / Ctrl+P stop'
	} else if e.mode == .d3 {
		'RMB orbit · MMB pan · wheel zoom · RMB+WASD fly · F frame · Shift snap · ${e.r3d.draw_calls} draws, ${e.r3d.triangles} tris'
	} else {
		'RMB/MMB pan · wheel zoom · F frame · Shift snap · Ctrl+D duplicate · F2 rename · ${e.db.len()} assets'
	}
	e.ui.ctx.draw_text(int(r.x + r.w - 10), int(r.y + r.h / 2), hint,
		color:          c_dim
		size:           12
		align:          .right
		vertical_align: .middle
	)
}

// create_parent: where new nodes go — the selection, or the scene root.
fn (e &Editor) create_parent() &core.Node {
	return if e.doc.has_selection() { e.doc.selected } else { e.doc.scene.root }
}
