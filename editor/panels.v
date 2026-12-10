module editor

import gg
import math
import velo.core
import velo.assets
import velo.serialize
import velo.render

// ---------- Scene view ----------

// view_matrix: world -> screen. `cam` is the world point at the center of the view.
fn (e &Editor) view_matrix() core.Affine2 {
	center := core.vec2(e.view_rect.x + e.view_rect.w / 2, e.view_rect.y + e.view_rect.h / 2)
	return core.Affine2.trs(center - e.cam.mul(e.zoom), 0, core.vec2(e.zoom, e.zoom))
}

fn (e &Editor) screen_to_world(p core.Vec2) core.Vec2 {
	return e.view_matrix().inverse().apply(p)
}

// frame_all: fits the game screen into the view.
fn (mut e Editor) frame_all() {
	e.cam = core.vec2(f32(e.cfg.game_width) / 2, f32(e.cfg.game_height) / 2)
	vw := if e.view_rect.w > 0 { e.view_rect.w } else { f32(e.cfg.width - 610) }
	vh := if e.view_rect.h > 0 { e.view_rect.h } else { f32(e.cfg.height - 60) }
	zx := (vw - 40) / f32(e.cfg.game_width)
	zy := (vh - 40) / f32(e.cfg.game_height)
	e.zoom = if zx < zy { zx } else { zy }
	if e.zoom <= 0.05 {
		e.zoom = 1
	}
}

fn (mut e Editor) frame_selected() {
	if !e.doc.has_selection() || voidptr(e.doc.selected) == voidptr(e.doc.scene.root) {
		e.frame_all()
		return
	}
	e.cam = e.doc.selected.world_position()
}

fn (e &Editor) current_root() &core.Node {
	return if e.play != unsafe { nil } { e.play.root } else { e.doc.scene.root }
}

fn (mut e Editor) draw_scene_view(r Rect) {
	e.ui.fill(r, gg.Color{28, 28, 32, 255})
	e.ui.set_clip(r)
	view := e.view_matrix()
	e.draw_grid(r, view)
	// game screen frame
	tl := view.apply(core.vec2(0, 0))
	br := view.apply(core.vec2(f32(e.cfg.game_width), f32(e.cfg.game_height)))
	e.ui.ctx.draw_rect_filled(tl.x, tl.y, br.x - tl.x, br.y - tl.y, gg.Color{40, 40, 50, 255})
	e.renderer.base_clip = render.Rect{r.x, r.y, r.w, r.h}
	if e.play != unsafe { nil } {
		e.renderer.draw_scene(e.play, view) // with its 2D lights, like the game
	} else if e.lights_2d {
		e.renderer.draw_tree_lit(e.doc.scene, view, core.Affine2.identity())
	} else {
		e.renderer.draw_tree(e.doc.scene.root, view, core.Affine2.identity())
	}
	e.ui.ctx.draw_rect_empty(tl.x, tl.y, br.x - tl.x, br.y - tl.y, gg.Color{200, 200, 210, 120})
	if e.play == unsafe { nil } {
		e.draw_camera_frames(e.doc.scene.root, view)
		sel := if e.doc.has_selection() { e.doc.selected } else { unsafe { &core.Node(nil) } }
		e.draw_component_gizmos(e.doc.scene.root, view, sel, e.nav_selected())
	} else {
		e.draw_component_gizmos(e.play.root, view.mul(e.play_camera()), unsafe { nil }, false)
	}

	if e.play == unsafe { nil } && e.doc.has_selection() {
		e.draw_selection(e.doc.selected, view)
		e.draw_slice_guides(e.doc.selected, view)
		if n := e.gizmo_target() {
			e.draw_gizmo(n)
		}
		e.draw_tile_overlay(view)
	} else if e.play != unsafe { nil } && e.play_selected != unsafe { nil }
		&& !e.play_selected.destroyed {
		cam := if e.play_selected.in_canvas() { core.Affine2.identity() } else { e.play_camera() }
		e.draw_selection(e.play_selected, view.mul(cam))
	}
	if e.drag == .asset && e.drag_active && e.ui.hover(r) {
		e.ui.outline(r.shrink(2), c_accent)
	}
	e.ui.reset_clip()

	if e.play != unsafe { nil } {
		e.ui.text(r.x + 10, r.y + 8, 'PLAYING', c_ok)
	}
	e.handle_scene_view_input(r)
}

// play_camera: world -> game screen for the running scene; identity while editing (the scene view shows the world).
fn (e &Editor) play_camera() core.Affine2 {
	return if e.play != unsafe { nil } { e.play.view_matrix() } else { core.Affine2.identity() }
}

// draw_camera_frames outlines what each Camera shows (the game screen at its position, zoom and rotation).
fn (e &Editor) draw_camera_frames(n &core.Node, view core.Affine2) {
	if !n.active {
		return
	}
	if cam := n.get_component[core.Camera]() {
		z := if cam.zoom > 0.001 { cam.zoom } else { f32(1) }
		w := f32(e.cfg.game_width) / z
		h := f32(e.cfg.game_height) / z
		wm := n.world_matrix()
		m := view.mul(core.Affine2.trs(wm.position(), wm.rotation_deg(), core.vec2(1, 1)))
		col := if cam.enabled { gg.Color{190, 140, 255, 220} } else { gg.Color{190, 140, 255, 90} }
		e.draw_quad(m, -w / 2, -h / 2, w, h, col)
		p := m.position()
		e.ui.ctx.draw_line(p.x - 8, p.y, p.x + 8, p.y, col)
		e.ui.ctx.draw_line(p.x, p.y - 8, p.x, p.y + 8, col)
	}
	for ch in n.children {
		e.draw_camera_frames(ch, view)
	}
}

fn (e &Editor) draw_grid(r Rect, view core.Affine2) {
	mut step := f32(50)
	for step * e.zoom < 24 {
		step *= 2
	}
	for step * e.zoom > 160 {
		step /= 2
	}
	w0 := e.screen_to_world(core.vec2(r.x, r.y))
	w1 := e.screen_to_world(core.vec2(r.x + r.w, r.y + r.h))
	col := gg.Color{255, 255, 255, 14}
	mut x := f32(math.floor(w0.x / step)) * step
	for x <= w1.x {
		p := view.apply(core.vec2(x, 0))
		e.ui.ctx.draw_line(p.x, r.y, p.x, r.y + r.h, col)
		x += step
	}
	mut y := f32(math.floor(w0.y / step)) * step
	for y <= w1.y {
		p := view.apply(core.vec2(0, y))
		e.ui.ctx.draw_line(r.x, p.y, r.x + r.w, p.y, col)
		y += step
	}
}

// draw_selection outlines `n`; `view` maps the node's world to the window.
fn (e &Editor) draw_selection(n &core.Node, view core.Affine2) {
	m := view.mul(n.world_matrix())
	if rc := render.node_rect(n) {
		e.draw_quad(m, rc.x, rc.y, rc.w, rc.h, c_override)
	} else {
		e.draw_quad(m, -12, -12, 24, 24, gg.Color{255, 200, 90, 120})
	}
	p := m.position()
	e.ui.ctx.draw_circle_filled(p.x, p.y, 4, c_override)
}

fn (e &Editor) draw_quad(m core.Affine2, x f32, y f32, w f32, h f32, c gg.Color) {
	a := m.apply(core.vec2(x, y))
	b := m.apply(core.vec2(x + w, y))
	d := m.apply(core.vec2(x + w, y + h))
	f := m.apply(core.vec2(x, y + h))
	e.ui.ctx.draw_line(a.x, a.y, b.x, b.y, c)
	e.ui.ctx.draw_line(b.x, b.y, d.x, d.y, c)
	e.ui.ctx.draw_line(d.x, d.y, f.x, f.y, c)
	e.ui.ctx.draw_line(f.x, f.y, a.x, a.y, c)
}

// poly_outline / fill_poly: a convex polygon given in node space (a tile map cell), under `m`.
fn (e &Editor) poly_outline(m core.Affine2, pts []core.Vec2, c gg.Color) {
	for i, p in pts {
		a := m.apply(p)
		b := m.apply(pts[(i + 1) % pts.len])
		e.ui.ctx.draw_line(a.x, a.y, b.x, b.y, c)
	}
}

fn (e &Editor) fill_poly(m core.Affine2, pts []core.Vec2, c gg.Color) {
	mut xy := []f32{}
	for p in pts {
		q := m.apply(p)
		xy << q.x
		xy << q.y
	}
	e.ui.ctx.draw_convex_poly(xy, c)
}

fn (e &Editor) fill_quad(m core.Affine2, x f32, y f32, w f32, h f32, c gg.Color) {
	a := m.apply(core.vec2(x, y))
	b := m.apply(core.vec2(x + w, y))
	d := m.apply(core.vec2(x + w, y + h))
	f := m.apply(core.vec2(x, y + h))
	e.ui.ctx.draw_convex_poly([a.x, a.y, b.x, b.y, d.x, d.y, f.x, f.y], c)
}

fn (mut e Editor) handle_scene_view_input(r Rect) {
	if !e.ui.hover(r) {
		return
	}
	// zoom around the cursor
	if e.ui.scroll != 0 {
		before := e.screen_to_world(e.ui.mouse)
		factor := f32(math.pow(1.1, e.ui.scroll))
		e.zoom = clampf(e.zoom * factor, 0.05, 20)
		after := e.screen_to_world(e.ui.mouse)
		e.cam = e.cam + (before - after)
	}
	// pan: right/middle mouse, or Alt + left mouse
	if e.drag == .none && (e.ui.right_down || e.ui.middle_down || (e.ui.pressed && e.ui.alt())) {
		e.drag = .pan
		e.drag_start = e.ui.mouse
		e.drag_offset = e.cam
		e.ui.consumed = true
		return
	}
	if e.play != unsafe { nil } || !e.ui.click(r) {
		return
	}
	// a tile tool paints when the click is on the selected TileMap
	if e.begin_tile_stroke() {
		return
	}
	// gizmo handles of the selected node take priority over picking
	if n := e.gizmo_target() {
		h := e.gizmo_hit(n, e.ui.mouse)
		if h == .anchor_preset {
			mut sel := e.doc.selected
			e.click_anchor_preset(mut sel)
			return
		}
		if h != .none {
			e.begin_transform_drag(.gizmo, n, h)
			return
		}
	}
	world := e.screen_to_world(e.ui.mouse)
	hit := e.pick(world) or {
		e.doc.selected = unsafe { nil }
		return
	}
	e.doc.select(hit)
	// dragging the node's body moves it freely (Move tool only, so rotating/scaling can't nudge it by accident)
	if voidptr(hit) != voidptr(e.doc.scene.root) && e.tool == .move {
		e.begin_transform_drag(.move_node, hit, .none)
		e.drag_offset = world - hit.world_position()
	}
}

// pick: the topmost node (drawn last, so z_index and y_sort count) whose rectangle (UITransform or Sprite)
// contains the point `world`; without one, the topmost node whose debug outline (particle emitter, collider)
// is under the point. Clicking a child of a prefab instance selects the instance root.
fn (mut e Editor) pick(world core.Vec2) ?&core.Node {
	order := render.draw_order(e.doc.scene.root)
	pad := pick_pad / e.zoom
	mut shape_hit_node := ?&core.Node(none)
	mut found := ?&core.Node(none)
	for i := order.len - 1; i >= 0; i-- {
		if render.hit_test_world(order[i], world) {
			found = order[i]
			break
		}
		if shape_hit_node == none && shape_hit(order[i], world, pad) {
			shape_hit_node = order[i]
		}
	}
	mut n := found or {
		shape_hit_node or {
			// nothing drawn there: a node whose center is close (lights, nav agents, empty groups)
			mut best := Pick3{
				t: 9
			}
			e.pick_center(e.doc.scene.root, e.view_matrix(), e.ui.mouse, mut best)
			if best.node == unsafe { nil } {
				return none
			}
			best.node
		}
	}
	for n.parent != unsafe { nil } && e.doc.is_prefab_owned(n) {
		n = n.parent
	}
	return n
}

const pick_pad = f32(8) // screen pixels around a debug outline that still select its node

// shape_hit: nodes drawn without a rectangle (particle emitters, colliders) are picked by the
// world-space bounds of their debug outline, grown by `pad` so a point emitter can still be clicked.
fn shape_hit(n &core.Node, world core.Vec2, pad f32) bool {
	m := n.world_matrix()
	for c in n.components {
		if c is render.DebugShape {
			pts := c.debug_outline()
			if pts.len == 0 {
				continue
			}
			first := m.apply(pts[0])
			mut x0, mut y0, mut x1, mut y1 := first.x, first.y, first.x, first.y
			for p in pts {
				q := m.apply(p)
				x0 = math.min(x0, q.x)
				y0 = math.min(y0, q.y)
				x1 = math.max(x1, q.x)
				y1 = math.max(y1, q.y)
			}
			if world.x >= x0 - pad && world.x <= x1 + pad && world.y >= y0 - pad
				&& world.y <= y1 + pad {
				return true
			}
		}
	}
	return false
}

// finish_drag updates / ends the drag operation (called every frame after drawing).
fn (mut e Editor) finish_drag() {
	match e.drag {
		.none {
			return
		}
		.pan {
			d := e.ui.mouse - e.drag_start
			e.cam = e.drag_offset - d.mul(1 / e.zoom)
			if !e.ui.right_down && !e.ui.middle_down && !e.ui.mouse_down {
				e.drag = .none
			}
			return
		}
		.move_node {
			if e.doc.contains(e.drag_node) && e.ui.mouse_down {
				if !e.drag_active && e.ui.mouse.distance(e.drag_start) > 3 {
					e.drag_active = true
					e.doc.checkpoint() or {}
				}
				if e.drag_active {
					mut n := e.drag_node
					mut p := e.screen_to_world(e.ui.mouse) - e.drag_offset
					if e.ui.shift() {
						p = core.vec2(f32(math.round(p.x / 10) * 10),
							f32(math.round(p.y / 10) * 10))
					}
					n.set_world_position(p)
				}
				return
			}
		}
		.gizmo {
			if e.doc.contains(e.drag_node) && e.ui.mouse_down {
				if !e.drag_active && e.ui.mouse.distance(e.drag_start) > 2 {
					e.drag_active = true
					e.doc.checkpoint() or {}
				}
				if e.drag_active {
					e.apply_gizmo()
				}
				return
			}
		}
		.paint {
			if e.doc.contains(e.drag_node) && e.ui.mouse_down {
				e.continue_tile_stroke()
				return
			}
		}
		.slice {
			if e.doc.contains(e.drag_node) && e.ui.mouse_down {
				e.drag_slice_border()
				return
			}
		}
		.gizmo3 {
			if e.doc.contains(e.drag_node) && e.ui.mouse_down {
				if !e.drag_active && e.ui.mouse.distance(e.drag_start) > 2 {
					e.drag_active = true
					e.doc.checkpoint() or {}
				}
				if e.drag_active {
					e.apply_gizmo3()
				}
				return
			}
		}
		.orbit, .pan3 {
			if e.drag_camera3() {
				return
			}
		}
		.split, .color {
			if e.ui.mouse_down {
				return
			}
		}
		.hier_node, .asset {
			if e.ui.mouse_down {
				if !e.drag_active && e.ui.mouse.distance(e.drag_start) > 4 {
					e.drag_active = true
				}
				return
			}
			if e.drag_active {
				e.drop()
			}
		}
	}

	e.drag = .none
	e.drag_node = unsafe { nil }
	e.drag_active = false
	e.drop_indicator = Rect{}
}

// drop handles a drop: node -> reparent/reorder; asset -> add to the scene (under the node below the cursor or at the position in the scene view).
fn (mut e Editor) drop() {
	target := e.hier_drop_target()
	if e.drag == .hier_node {
		if !e.doc.contains(e.drag_node) {
			return
		}
		mut n := e.drag_node
		if t := target {
			mut parent := t.parent
			e.doc.reparent(mut n, mut parent, t.index) or { e.report(err) }
		}
		return
	}
	// asset
	if e.view_rect.has(e.ui.mouse) && e.modal == .none {
		mut parent := if e.doc.has_selection()
			&& voidptr(e.doc.selected) != voidptr(e.doc.scene.root) {
			e.doc.selected.parent
		} else {
			e.doc.scene.root
		}
		if e.mode == .d3 {
			e.add_asset_at(e.drag_asset, mut parent, none, e.ground_point(e.ui.mouse))
			return
		}
		e.add_asset_to_scene(e.drag_asset, mut parent, e.screen_to_world(e.ui.mouse))
	} else if t := target {
		mut parent := t.parent
		e.add_asset_to_scene(e.drag_asset, mut parent, none)
	}
}

fn (mut e Editor) draw_drag_ghost() {
	if !e.drag_active || e.drag !in [.hier_node, .asset] {
		return
	}
	label := if e.drag == .hier_node && e.doc.contains(e.drag_node) {
		e.drag_node.name
	} else {
		e.db.path_of(e.drag_asset) or { '' }
	}
	if e.drop_indicator.w > 0 {
		e.ui.fill(e.drop_indicator, c_accent)
	}
	w := e.ui.text_width(label) + 16
	r := Rect{e.ui.mouse.x + 12, e.ui.mouse.y + 4, w, 20}
	e.ui.fill(r, gg.Color{64, 132, 230, 200})
	e.ui.text_in(r, label, c_text, 8)
}

// ---------- Hierarchy ----------

struct HierRow {
	node  &core.Node
	depth int
	rect  Rect
}

struct DropTarget {
	parent &core.Node
	index  int
}

fn (mut e Editor) panel_header(r Rect, title string) {
	e.ui.fill(r, c_header)
	e.ui.ctx.draw_line(r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h - 1, c_border)
	e.ui.ctx.draw_text(int(r.x + 10), int(r.y + r.h / 2), title,
		color:          c_text
		size:           13
		vertical_align: .middle
	)
}

// search_field: a one-line filter box; returns the filter as typed so far (the list follows while typing).
fn (mut e Editor) search_field(id string, r Rect, value string, placeholder string) string {
	focused := e.ui.focus == id
	live := if focused { e.ui.buf.string() } else { value }
	shown := if live == '' && !focused { placeholder } else { live }
	if e.ui.draw_field(id, Rect{r.x, r.y, r.w - if live != '' { f32(24) } else { f32(0) }, r.h}, shown,
		if live == '' { c_dim } else { c_text }, true)
	{
		e.commit_edit()
		e.ui.focus_field(id, r, value, EditTarget{
			kind:  .search
			field: id
		})
	}
	if live != '' {
		xr := Rect{r.x + r.w - 22, r.y, 22, r.h}
		if e.ui.button(xr, 'x', true) {
			if focused {
				e.ui.unfocus()
			}
			e.set_search(id, '')
			return ''
		}
	}
	return live
}

fn (mut e Editor) set_search(id string, text string) {
	match id {
		'hier_search' { e.hier_filter = text }
		'asset_search' { e.asset_filter = text }
		else {}
	}
}

fn (mut e Editor) draw_hierarchy(r Rect) {
	playing := e.play != unsafe { nil }
	e.ui.fill(r, c_panel)
	e.ui.ctx.draw_line(r.x + r.w - 1, r.y, r.x + r.w - 1, r.y + r.h, c_border)
	head := Rect{r.x, r.y, r.w, 26}
	e.panel_header(head, if playing { 'Hierarchy — playing' } else { 'Hierarchy' })
	if !playing {
		cb := Rect{r.x + r.w - 76, r.y + 3, 70, 20}
		if e.ui.button(cb, '+ Create', true) {
			e.open_create_menu(core.vec2(cb.x, cb.y + cb.h + 2), e.create_parent())
		}
	}
	by := r.y + 32
	filter := e.search_field('hier_search', Rect{r.x + 6, by, r.w - 12, 22}, e.hier_filter,
		'Search nodes…').to_lower()

	list := Rect{r.x, by + 28, r.w, r.h - (by + 28 - r.y)}
	e.ui.set_clip(list)
	if e.ui.hover(list) && e.ui.scroll != 0 {
		e.hier_scroll = clampf(e.hier_scroll - e.ui.scroll * 30, 0, 1e9)
	}
	mut rows := []HierRow{}
	y := e.layout_rows(e.current_root(), 0, list, list.y + 2 - e.hier_scroll, filter, mut rows)
	e.hier_rows = rows
	e.hier_list = list
	if e.drag_active && e.drag in [.hier_node, .asset] {
		e.update_drop_indicator()
	}
	content_h := y + e.hier_scroll - list.y
	if content_h < list.h {
		e.hier_scroll = 0
	}

	selected := if playing { e.play_selected } else { e.doc.selected }
	for row in rows {
		mut n := row.node
		rr := row.rect
		if rr.y + rr.h < list.y || rr.y > list.y + list.h {
			continue
		}
		if voidptr(n) == voidptr(selected) {
			e.ui.fill(rr, c_select)
		} else if e.ui.hover(rr) {
			e.ui.fill(rr, gg.Color{60, 60, 68, 255})
		}
		tx := rr.x + 6 + f32(row.depth) * 14
		if n.children.len > 0 && filter == '' {
			open := !e.collapsed[e.row_key(n)]
			e.ui.triangle(tx, rr.y + 7, open, c_dim)
			if e.ui.click(Rect{tx - 3, rr.y, 16, rr.h}) {
				e.collapsed[e.row_key(n)] = open
				continue
			}
		}
		// active toggle (right edge)
		cbx := Rect{rr.x + rr.w - 22, rr.y, 18, rr.h}
		if e.ui.checkbox(cbx, n.active, !playing && voidptr(n) != voidptr(e.doc.scene.root)) {
			toggled := !n.active
			e.doc.set_node_prop(mut n, 'active', serialize.Value(toggled), true) or {
				e.report(err)
			}
			continue
		}
		color := if !n.is_active_in_hierarchy() {
			c_dim
		} else if !playing && e.doc.is_instance_root(n) {
			c_prefab
		} else if !playing && e.doc.is_prefab_owned(n) {
			c_prefab_owned
		} else {
			c_text
		}
		name_w := e.ui.text_width(n.name)
		e.ui.text_in(Rect{tx + 12, rr.y, rr.w, rr.h}, n.name, color, 0)
		tag := node_tag(n)
		if tag != '' && tx + 12 + name_w + 8 + e.ui.text_width(tag) < rr.x + rr.w - 28 {
			e.ui.ctx.draw_text(int(rr.x + rr.w - 28), int(rr.y + rr.h / 2), tag,
				color:          tag_color(tag)
				size:           11
				align:          .right
				vertical_align: .middle
			)
		}
		if !playing && e.ui.right_pressed && e.ui.hover(rr) && !e.ui.consumed {
			e.ui.consumed = true
			e.doc.select(n)
			e.open_node_menu(e.ui.mouse, n)
			continue
		}
		if e.ui.click(rr) {
			if playing {
				e.play_selected = n
			} else {
				e.doc.select(n)
				if e.ui.double {
					if e.mode == .d3 {
						e.frame_selected3()
					} else {
						e.frame_selected()
					}
				} else if voidptr(n) != voidptr(e.doc.scene.root) {
					e.drag = .hier_node
					e.drag_node = n
					e.drag_start = e.ui.mouse
					e.drag_active = false
				}
			}
		}
	}
	// click on empty space: deselect; right click: create
	if !playing && e.ui.right_pressed && e.ui.hover(list) && !e.ui.consumed {
		e.ui.consumed = true
		e.open_create_menu(e.ui.mouse, e.doc.scene.root)
	}
	if e.ui.click(list) && !playing {
		e.doc.selected = unsafe { nil }
	}
	e.ui.reset_clip()
}

// node_tag: a short word for what the node is, shown at the right of its Hierarchy row.
fn node_tag(n &core.Node) string {
	if n.prefab_id != '' {
		return 'prefab'
	}
	for c in n.components {
		name := core.short_type_name(c.type_name())
		if name in ['Transform3D', 'UITransform'] {
			continue
		}
		return name.replace('Renderer3D', '3D').replace('System', '')
	}
	if n.components.len > 0 {
		return core.short_type_name(n.components[0].type_name()).replace('Transform', '')
	}
	return ''
}

fn tag_color(tag string) gg.Color {
	return if tag == 'prefab' {
		c_prefab
	} else if tag.ends_with('3D') || tag == 'Model3D' {
		gg.Color{120, 170, 240, 200}
	} else if tag.contains('Light') || tag == 'Lighting' {
		gg.Color{230, 200, 110, 200}
	} else {
		gg.Color{140, 140, 150, 200}
	}
}

fn (e &Editor) row_key(n &core.Node) string {
	return if e.play != unsafe { nil } { 'play:' + n.path() } else { e.doc.rel_path(n) }
}

// subtree_matches: the node or one of its descendants has `filter` in its name.
fn subtree_matches(n &core.Node, filter string) bool {
	if n.name.to_lower().contains(filter) {
		return true
	}
	for c in n.children {
		if subtree_matches(c, filter) {
			return true
		}
	}
	return false
}

fn (e &Editor) layout_rows(n &core.Node, depth int, list Rect, y0 f32, filter string, mut rows []HierRow) f32 {
	if n.destroyed {
		return y0
	}
	if filter != '' && n.parent != unsafe { nil } && !subtree_matches(n, filter) {
		return y0
	}
	rows << HierRow{n, depth, Rect{list.x, y0, list.w, row_h}}
	mut y := y0 + row_h
	if filter == '' && e.collapsed[e.row_key(n)] {
		return y
	}
	for c in n.children {
		y = e.layout_rows(c, depth + 1, list, y, filter, mut rows)
	}
	return y
}

// drop_zone: drop in the top 1/4 of a row = insert before, bottom 1/4 = insert after, middle = make child.
fn (e &Editor) drop_zone(row HierRow) (DropTarget, Rect) {
	n := row.node
	rr := row.rect
	rel := (e.ui.mouse.y - rr.y) / rr.h
	indent := rr.x + 18 + f32(row.depth) * 14
	if n.parent != unsafe { nil } && rel < 0.25 {
		return DropTarget{n.parent, n.child_index()}, Rect{indent, rr.y - 1, rr.w - indent, 2}
	}
	if n.parent != unsafe { nil } && rel > 0.75
		&& (n.children.len == 0 || e.collapsed[e.row_key(n)]) {
		return DropTarget{n.parent, n.child_index() + 1}, Rect{indent, rr.y + rr.h - 1, rr.w - indent, 2}
	}
	return DropTarget{n, -1}, Rect{rr.x + 2, rr.y + rr.h - 2, rr.w - 4, 2}
}

fn (e &Editor) hier_drop_target() ?DropTarget {
	if !e.hier_list.has(e.ui.mouse) || e.play != unsafe { nil } {
		return none
	}
	for row in e.hier_rows {
		if row.rect.has(e.ui.mouse) {
			t, _ := e.drop_zone(row)
			return t
		}
	}
	return DropTarget{e.doc.scene.root, -1}
}

fn (mut e Editor) update_drop_indicator() {
	e.drop_indicator = Rect{}
	for row in e.hier_rows {
		if row.rect.has(e.ui.mouse) && e.hier_list.has(e.ui.mouse) {
			_, r := e.drop_zone(row)
			e.drop_indicator = r
			return
		}
	}
}

// ---------- Assets ----------

fn asset_tag(kind assets.AssetKind) (string, gg.Color) {
	return match kind {
		.scene { 'scene', c_prefab }
		.texture { 'image', c_ok }
		.audio { 'audio', c_override }
		.text { 'text', c_dim }
		.font { 'font', c_text }
		.shader { 'glsl', c_slice }
		.model { '3d', gg.Color{120, 170, 240, 255} }
		.unknown { '?', c_dim }
	}
}

fn (mut e Editor) draw_assets(r Rect) {
	e.ui.fill(r, c_panel)
	e.ui.ctx.draw_line(r.x + r.w - 1, r.y, r.x + r.w - 1, r.y + r.h, c_border)
	head := Rect{r.x, r.y, r.w, 26}
	e.panel_header(head, 'Assets')

	editing := e.play == unsafe { nil }
	sel := e.db.entry(e.selected_asset) or { unsafe { nil } }
	can_open := sel != unsafe { nil } && sel.kind == .scene
	can_add := sel != unsafe { nil } && sel.kind in [.scene, .texture, .model]
	if e.ui.button(Rect{r.x + r.w - 104, r.y + 3, 48, 20}, 'Open', editing && can_open) {
		e.request(.open_asset, e.selected_asset)
	}
	if e.ui.button(Rect{r.x + r.w - 54, r.y + 3, 48, 20}, 'Add', editing && can_add) {
		mut parent := e.create_parent()
		e.add_asset_to_scene(e.selected_asset, mut parent, none)
	}
	by := r.y + 32
	filter := e.search_field('asset_search', Rect{r.x + 6, by, r.w - 12, 22}, e.asset_filter,
		'Search assets…').to_lower()

	list := Rect{r.x, by + 28, r.w, r.h - (by + 28 - r.y)}
	e.ui.set_clip(list)
	if e.ui.hover(list) && e.ui.scroll != 0 {
		e.asset_scroll = clampf(e.asset_scroll - e.ui.scroll * 30, 0, 1e9)
	}
	mut y := list.y + 2 - e.asset_scroll
	for a in e.db.all() {
		if filter != '' && !a.path.to_lower().contains(filter) {
			continue
		}
		rr := Rect{list.x, y, list.w, row_h}
		y += row_h
		if rr.y + rr.h < list.y || rr.y > list.y + list.h {
			continue
		}
		is_sel := a.id == e.selected_asset
		if is_sel {
			e.ui.fill(rr, c_select)
		} else if e.ui.hover(rr) {
			e.ui.fill(rr, gg.Color{60, 60, 68, 255})
		}
		tag, tag_col := asset_tag(a.kind)
		tr := Rect{rr.x + 6, rr.y + 3, 40, rr.h - 6}
		e.ui.fill(tr, gg.Color{tag_col.r / 4, tag_col.g / 4, tag_col.b / 4, 255})
		e.ui.text_center(tr, tag, tag_col)
		is_open := a.id == e.doc.asset_id
		file := a.path.all_after_last('/')
		folder := if a.path.contains('/') { a.path.all_before_last('/') } else { '' }
		e.ui.text_in(Rect{rr.x + 52, rr.y, rr.w - 52, rr.h}, file, if is_open {
			c_override
		} else {
			c_text
		}, 0)
		if folder != '' {
			fx := rr.x + 52 + e.ui.text_width(file) + 8
			e.ui.ctx.draw_text(int(fx), int(rr.y + rr.h / 2), folder,
				color:          c_dim
				size:           11
				vertical_align: .middle
			)
		}
		if e.ui.click(rr) {
			e.selected_asset = a.id
			if e.ui.double && a.kind == .scene && editing {
				e.request(.open_asset, a.id)
			} else if e.ui.double && a.kind in [.texture, .model] && editing {
				mut parent := e.create_parent()
				e.add_asset_to_scene(a.id, mut parent, none)
			} else if editing && a.kind in [.scene, .texture, .model] {
				e.drag = .asset
				e.drag_asset = a.id
				e.drag_start = e.ui.mouse
				e.drag_active = false
			}
		}
	}
	if y + e.asset_scroll - list.y < list.h {
		e.asset_scroll = 0
	}
	e.ui.reset_clip()
}

// ---------- Inspector ----------

const label_w = f32(104)

fn (mut e Editor) draw_inspector(r Rect) {
	e.ui.fill(r, c_panel)
	e.ui.ctx.draw_line(r.x, r.y, r.x, r.y + r.h, c_border)
	head := Rect{r.x, r.y, r.w, 26}
	e.panel_header(head, 'Inspector')

	body := Rect{r.x, r.y + 26, r.w, r.h - 26}
	e.ui.set_clip(body)
	if e.ui.hover(body) && e.ui.scroll != 0 {
		e.insp_scroll = clampf(e.insp_scroll - e.ui.scroll * 30, 0, 1e9)
	}
	mut y := body.y + 8 - e.insp_scroll
	x := body.x + 10
	w := body.w - 20

	playing := e.play != unsafe { nil }
	mut n := if playing { e.play_selected } else { e.doc.selected }
	if n == unsafe { nil } || n.destroyed || (!playing && !e.doc.contains(n)) {
		lines := if e.mode == .d3 {
			['Select a node in the Hierarchy or the 3D view.', '',
				'Right drag: orbit · middle drag: pan · wheel: zoom',
				'Right button held + W A S D Q E: fly', 'F: frame the selection',
				'Click X / Y / Z (top right): look along an axis', '',
				'W move · E rotate · R scale · T local / global',
				'Shift while dragging: snap · Esc: cancel', '',
				'+ Create (toolbar / Hierarchy): cubes, lights, cameras…',
				'Drag a 3D model or an image from Assets into the view.']
		} else {
			['Select a node in the Hierarchy or the scene.', '',
				'Right / middle drag: pan · wheel: zoom · F: frame',
				'W move · E rotate · R scale · Y anchor · U size',
				'T local / global · Shift: snap · Esc: cancel', '',
				'TileMap: B paint · X erase · G fill · I pick', '',
				'+ Create (toolbar / Hierarchy): sprites, UI, lights…',
				'Right click a node in the Hierarchy for more.']
		}
		for l in lines {
			e.ui.text(x, y, l, c_dim)
			y += if l == '' { f32(8) } else { f32(20) }
		}
		e.ui.reset_clip()
		return
	}
	ro := playing // read-only while playing
	id := '${voidptr(n)}'

	// ---- Node ----
	e.ui.text_in(Rect{x, y, label_w, row_h}, 'Name', c_dim, 0)
	owned := !ro && e.doc.is_prefab_owned(n)
	if e.ui.draw_field('${id}/name', Rect{x + label_w, y, w - label_w - 70, row_h}, n.name, c_text,

		!ro && !owned)
	{
		e.begin_edit('${id}/name', n.name, EditTarget{ kind: .node_name, node: n })
	}
	if e.ui.checkbox(Rect{x + w - 64, y, 64, row_h}, n.active, !ro) {
		toggled := !n.active
		e.doc.set_node_prop(mut n, 'active', serialize.Value(toggled), true) or { e.report(err) }
	}
	e.ui.text_in(Rect{x + w - 46, y, 46, row_h}, 'active', if !ro
		&& e.doc.node_prop_overridden(n, 'active') {
		c_override
	} else {
		c_dim
	}, 0)
	y += row_h + 6

	if !ro {
		if e.doc.is_instance_root(n) {
			path := e.db.path_of(n.prefab_id) or { n.prefab_id }
			e.ui.text_in(Rect{x, y, w, row_h}, 'Prefab: ${path}', c_prefab, 0)
			y += row_h
			bw := (w - 6) / 3
			if e.ui.button(Rect{x, y, bw, row_h}, 'Open prefab', true) {
				e.request(.open_asset, n.prefab_id)
			}
			if e.ui.button(Rect{x + bw + 3, y, bw, row_h}, 'Select file', true) {
				e.selected_asset = n.prefab_id
			}
			if e.ui.button(Rect{x + 2 * (bw + 3), y, bw, row_h}, 'Unpack prefab', true) {
				e.doc.unpack(mut n) or { e.report(err) }
			}
			y += row_h + 6
		} else if owned {
			e.ui.text_in(Rect{x, y, w, row_h}, 'Owned by the source prefab (values only)',
				c_prefab_owned, 0)
			y += row_h + 6
		}
		if voidptr(n) != voidptr(e.doc.scene.root) && !owned {
			if e.ui.button(Rect{x, y, w, row_h}, 'Create prefab from this node…', true) {
				e.open_modal(.make_prefab, 'prefabs/${n.name.to_lower().replace(' ', '_')}.scene')
			}
			y += row_h + 6
		}
	}

	// ---- Transform (2D; folded on 3D nodes, whose Transform3D is what matters) ----
	is_3d := is_3d_node(n)
	tkey := if is_3d { 'Transform:3d' } else { 'Transform' }
	t_open := if is_3d { e.insp_closed[tkey] } else { !e.insp_closed[tkey] }
	mut hy := y
	y = e.section(Rect{x - 10, y, w + 20, row_h}, if is_3d { 'Node 2D' } else { 'Transform' },
		'', false, t_open)
	if e.ui.click(Rect{x - 10, hy, w + 20, row_h}) {
		e.insp_closed[tkey] = !e.insp_closed[tkey]
	}
	if t_open {
		y = e.node_transform_rows(x, y, w, id, mut n, ro)
	}
	y += 6

	// ---- Component ----
	for ci in 0 .. n.components.len {
		c := n.components[ci]
		tname := core.short_type_name(c.type_name())
		t := e.registry.get(tname) or {
			y = e.section(Rect{x - 10, y, w + 20, row_h}, tname, '', false, true)
			e.ui.text_in(Rect{x, y, w, row_h}, 'not registered with the Registry', c_error, 0)
			y += row_h + 6
			continue
		}
		in_prefab := !ro && e.doc.component_in_prefab(n, tname)
		added := !ro && !in_prefab && e.doc.reference_of(n) != none
		title := if added { '${tname}  (+ override)' } else { tname }
		removable := !ro && !in_prefab
		open := !e.insp_closed[tname]
		hy = y
		y = e.section(Rect{x - 10, y, w + 20, row_h}, title, 'x', removable, open)
		if removable && e.ui.click(Rect{x + w - 14, hy, 24, row_h}) {
			e.doc.remove_component(mut n, ci) or { e.report(err) }
			break
		}
		if e.ui.click(Rect{x - 10, hy, w + 20, row_h}) {
			e.insp_closed[tname] = open
		}
		if !open {
			y += 2
			continue
		}
		values := t.dump(c)
		for f in t.fields {
			v := values[f.name] or { continue }
			y = e.field_row(x, y, w, id, n, ci, f, v, ro)
		}
		if c is render.TileMap {
			y = e.draw_tile_palette(x, y + 2, w, n, ro)
		} else if c is render.Sprite {
			y = e.draw_slice_editor(x, y + 2, w, n, ro)
		} else if c is render.ParticleSystem {
			y = e.draw_particle_tools(x, y + 2, w, n, ro)
		}
		y += 6
	}

	if !ro {
		br := Rect{x + 30, y + 6, w - 60, row_h + 4}
		if e.ui.button(br, 'Add component', true) {
			if e.menu.open && e.add_menu_open {
				e.close_menu()
			} else {
				e.open_component_menu(core.vec2(br.x, br.y + br.h + 2), n)
			}
		}
		y += row_h + 16
	}
	content_h := y + e.insp_scroll - body.y
	if content_h < body.h {
		e.insp_scroll = 0
	}
	e.ui.reset_clip()
}

// section draws a group's header bar (with a fold arrow) and returns the next y.
fn (mut e Editor) section(r Rect, title string, action string, action_enabled bool, open bool) f32 {
	e.ui.fill(r, if e.ui.hover(r) { gg.Color{70, 70, 80, 255} } else { c_header })
	e.ui.ctx.draw_line(r.x, r.y, r.x + r.w, r.y, c_border)
	e.ui.triangle(r.x + 8, r.y + 7, open, c_dim)
	e.ui.text_in(r, title, if title.contains('override') { c_override } else { c_text }, 22)
	if action != '' && action_enabled {
		ar := Rect{r.x + r.w - 24, r.y, 24, r.h}
		e.ui.text_center(ar, action, if e.ui.hover(ar) { c_error } else { c_dim })
	}
	return r.y + r.h + 4
}

fn (mut e Editor) begin_edit(id string, value string, target EditTarget) {
	e.commit_edit()
	e.ui.focus_field(id, e.ui.focus_rect, value, target)
}

fn (mut e Editor) prop_label(x f32, y f32, name string, overridden bool) {
	if overridden {
		e.ui.fill(Rect{x - 8, y + 3, 3, row_h - 6}, c_override)
	}
	e.ui.text_in(Rect{x, y, label_w, row_h}, name, if overridden { c_override } else { c_dim }, 0)
}

fn (mut e Editor) is_overridden(n &core.Node, comp int, field string, ro bool) bool {
	if ro {
		return false
	}
	return if comp < 0 {
		e.doc.node_prop_overridden(n, field)
	} else {
		e.doc.field_overridden(n, comp, field)
	}
}

fn target_for(n &core.Node, comp int, field string, part int, kind ValueKind) EditTarget {
	return EditTarget{
		kind:  if comp < 0 { .node_prop } else { .comp_field }
		node:  n
		comp:  comp
		field: field
		part:  part
		value: kind
	}
}

fn (mut e Editor) vec2_row(x f32, y f32, w f32, id string, n &core.Node, comp int, field string, v serialize.Value, ro bool) f32 {
	e.prop_label(x, y, field, e.is_overridden(n, comp, field, ro))
	parts := v as []serialize.Value
	fw := (w - label_w - 4) / 2
	for i in 0 .. 2 {
		fr := Rect{x + label_w + f32(i) * (fw + 4), y, fw, row_h}
		fid := '${id}/${comp}/${field}/${i}'
		shown := parts[i].to_text()
		axis, axis_color := if i == 0 { 'x', c_axis_x } else { 'y', c_axis_y }
		e.number_input(fid, fr, axis, axis_color, parts[i].as_f64() or { 0.0 }, shown, target_for(n,
			comp, field, i, .number), ro)
	}
	return y + row_h + 3
}

fn (mut e Editor) vec3_row(x f32, y f32, w f32, id string, n &core.Node, comp int, field string, v serialize.Value, ro bool) f32 {
	e.prop_label(x, y, field, e.is_overridden(n, comp, field, ro))
	parts := v as []serialize.Value
	fw := (w - label_w - 6) / 3
	for i in 0 .. 3 {
		fr := Rect{x + label_w + f32(i) * (fw + 3), y, fw, row_h}
		fid := '${id}/${comp}/${field}/${i}'
		shown := fmt_f(f32(parts[i].as_f64() or { 0.0 }))
		e.number_input(fid, fr, ['x', 'y', 'z'][i], axis_color(i), parts[i].as_f64() or { 0.0 },
			shown, target_for(n, comp, field, i, .number), ro)
	}
	return y + row_h + 3
}

fn (mut e Editor) number_row(x f32, y f32, w f32, id string, n &core.Node, comp int, field string, v serialize.Value, ro bool) f32 {
	e.prop_label(x, y, field, e.is_overridden(n, comp, field, ro))
	fid := '${id}/${comp}/${field}'
	shown := v.to_text()
	e.number_input(fid, Rect{x + label_w, y, w - label_w, row_h}, '', c_dim, v.as_f64() or { 0.0 },
		shown, target_for(n, comp, field, -1, .number), ro)
	return y + row_h + 3
}

// number_input: a numeric field. Click to type; drag left/right to scrub the value
// (Shift = coarse, Alt = fine). The change is applied once, on release (a single undo step).
fn (mut e Editor) number_input(fid string, r Rect, tag string, tag_color gg.Color, value f64, shown string, target EditTarget, ro bool) {
	scrubbing := e.scrub_id == fid
	mut text := shown
	if scrubbing {
		if e.ui.mouse_down {
			dx := e.ui.mouse.x - e.scrub_x
			if dx > 3 || dx < -3 {
				e.scrub_moved = true
			}
			if e.scrub_moved {
				mut step := f64(1)
				if e.ui.shift() {
					step = 10
				} else if e.ui.alt() {
					step = 0.1
				}
				v := f64(int((e.scrub_start + f64(dx) * step) * 10000 + if e.scrub_start + f64(dx) * step < 0 {
					-0.5
				} else {
					0.5
				})) / 10000
				text = serialize.Value(v).to_text()
			}
		} else {
			e.scrub_id = ''
			if e.scrub_moved {
				e.apply_edit(e.scrub_target, text) or { e.report(err) }
			} else {
				e.ui.focus_rect = r
				e.begin_edit(fid, shown, e.scrub_target)
			}
			return
		}
	}
	col := if scrubbing && e.scrub_moved { c_accent } else { c_text }
	if e.ui.draw_field_tagged(fid, r, tag, tag_color, text, col, !ro) {
		e.commit_edit()
		e.scrub_id = fid
		e.scrub_x = e.ui.mouse.x
		e.scrub_start = value
		e.scrub_moved = false
		e.scrub_target = target
	}
}

fn (mut e Editor) field_row(x f32, y f32, w f32, id string, n &core.Node, comp int, f serialize.FieldInfo, v serialize.Value, ro bool) f32 {
	mut nn := unsafe { n }
	match v {
		bool {
			e.prop_label(x, y, f.name, e.is_overridden(n, comp, f.name, ro))
			if e.ui.checkbox(Rect{x + label_w, y, 40, row_h}, v, !ro) {
				toggled := !v
				e.doc.set_field(mut nn, comp, f.name, serialize.Value(toggled)) or { e.report(err) }
			}
			return y + row_h + 3
		}
		f64 {
			return e.number_row(x, y, w, id, n, comp, f.name, v, ro)
		}
		string {
			if f.choices.len > 0 {
				return e.choice_row(x, y, w, n, comp, f, v, ro)
			}
			e.prop_label(x, y, f.name, e.is_overridden(n, comp, f.name, ro))
			fid := '${id}/${comp}/${f.name}'
			if e.ui.draw_field(fid, Rect{x + label_w, y, w - label_w, row_h}, v, c_text, !ro) {
				e.begin_edit(fid, v, target_for(n, comp, f.name, -1, .text))
			}
			return y + row_h + 3
		}
		serialize.AssetId {
			return e.asset_row(x, y, w, id, n, comp, f, v.id, ro)
		}
		[]serialize.Value {
			if f.is_list {
				// []int (e.g. TileMap.tiles): long, edited by tools rather than typed
				e.prop_label(x, y, f.name, e.is_overridden(n, comp, f.name, ro))
				e.ui.draw_field('${id}/${comp}/${f.name}', Rect{x + label_w, y, w - label_w, row_h},
					'${v.len} values', c_dim, false)
				return y + row_h + 3
			}
			if v.len == 2 {
				return e.vec2_row(x, y, w, id, n, comp, f.name, v, ro)
			}
			if v.len == 3 {
				return e.vec3_row(x, y, w, id, n, comp, f.name, v, ro)
			}
			e.prop_label(x, y, f.name, e.is_overridden(n, comp, f.name, ro))
			fid := '${id}/${comp}/${f.name}'
			shown := serialize.Value(v).to_text()
			mut fw := w - label_w
			if v.len == 4 {
				// color swatch: click for the color picker
				nums := serialize.Value(v).as_number_list() or { [0.0, 0, 0, 0] }
				sw := Rect{x + w - 34, y + 1, 34, row_h - 2}
				gc := gg.Color{u8(nums[0]), u8(nums[1]), u8(nums[2]), u8(nums[3])}
				e.ui.color_swatch(sw, gc)
				if !ro && e.ui.hover(sw) {
					e.ui.outline(sw, c_accent)
				}
				if !ro && e.ui.click(sw) {
					e.open_color_picker(sw, n, comp, f.name, core.rgba(gc.r, gc.g, gc.b, gc.a))
				}
				fw -= 38
			}
			if e.ui.draw_field(fid, Rect{x + label_w, y, fw, row_h}, shown, c_text, !ro) {
				e.begin_edit(fid, shown, target_for(n, comp, f.name, -1, .raw))
			}
			return y + row_h + 3
		}
	}
}

// choice_row: a string field with @[choices], picked from a dropdown list.
fn (mut e Editor) choice_row(x f32, y f32, w f32, n &core.Node, comp int, f serialize.FieldInfo, v string, ro bool) f32 {
	e.prop_label(x, y, f.name, e.is_overridden(n, comp, f.name, ro))
	fid := '${voidptr(n)}/${comp}/${f.name}'
	r := Rect{x + label_w, y, w - label_w, row_h}
	if e.ui.dropdown_button(r, v, c_text, e.dd_open && e.dd_id == fid, !ro) {
		e.toggle_dropdown(fid, r, f.choices, f.choices, v, n, comp, f.name)
	}
	return y + row_h + 3
}

fn (mut e Editor) asset_row(x f32, y f32, w f32, id string, n &core.Node, comp int, f serialize.FieldInfo, asset_id string, ro bool) f32 {
	mut nn := unsafe { n }
	e.prop_label(x, y, f.name, e.is_overridden(n, comp, f.name, ro))
	fid := '${id}/${comp}/${f.name}'
	shown := if asset_id == '' {
		'(none)'
	} else {
		e.db.path_of(asset_id) or { '${asset_id} (not found!)' }
	}
	color := if asset_id == '' {
		c_dim
	} else if e.db.entry(asset_id) == none {
		c_error
	} else {
		c_text
	}
	fw := w - label_w - 48
	ar := Rect{x + label_w, y, fw, row_h}
	if e.ui.dropdown_button(ar, shown, color, e.dd_open && e.dd_id == fid, !ro) {
		mut labels := ['(none)']
		mut values := ['']
		for a in e.db.all() {
			if a.kind == f.asset_kind {
				labels << a.path
				values << a.id
			}
		}
		e.toggle_dropdown(fid, ar, labels, values, asset_id, n, comp, f.name)
	}
	// assign the asset selected in the Assets panel (if the kind matches)
	sel_kind := if ent := e.db.entry(e.selected_asset) { ent.kind } else { assets.AssetKind.unknown }
	can_assign := !ro && sel_kind == f.asset_kind && e.selected_asset != asset_id
	if e.ui.button(Rect{x + w - 44, y, 44, row_h}, 'Assign', can_assign) {
		e.doc.set_field(mut nn, comp, f.name, serialize.Value(e.selected_asset)) or {
			e.report(err)
		}
	}
	return y + row_h + 3
}

// ---------- Dropdown list ----------

const dd_max_rows = 12

fn (mut e Editor) toggle_dropdown(id string, anchor Rect, labels []string, values []string, cur string, n &core.Node, comp int, field string) {
	if e.dd_open && e.dd_id == id {
		e.dd_open = false
		return
	}
	e.add_menu_open = false
	e.dd_open = true
	e.dd_id = id
	e.dd_anchor = anchor
	e.dd_labels = labels
	e.dd_values = values
	e.dd_cur = cur
	e.dd_node = unsafe { n }
	e.dd_comp = comp
	e.dd_field = field
	// start with the current value in view
	idx := values.index(cur)
	e.dd_scroll = if idx > dd_max_rows - 1 { f32(idx - dd_max_rows / 2) * row_h } else { 0 }
}

fn (mut e Editor) draw_dropdown() {
	if !e.dd_open {
		return
	}
	if e.play != unsafe { nil } || !e.doc.has_selection() || e.doc.selected != e.dd_node
		|| e.modal != .none {
		e.dd_open = false
		return
	}
	mut wmax := e.dd_anchor.w
	for l in e.dd_labels {
		tw := e.ui.text_width(l) + 24
		if tw > wmax {
			wmax = tw
		}
	}
	w := if wmax > 420 { f32(420) } else { wmax }
	rows := if e.dd_labels.len > dd_max_rows { dd_max_rows } else { e.dd_labels.len }
	h := f32(rows) * row_h + 4
	mut x := e.dd_anchor.x
	if x + w > e.ui.win_w - 4 {
		x = e.ui.win_w - w - 4
	}
	mut y := e.dd_anchor.y + e.dd_anchor.h + 1
	if y + h > e.ui.win_h - 4 {
		y = e.dd_anchor.y - h - 1
	}
	r := Rect{x, y, w, h}
	e.ui.overlay_next = r
	e.ui.layer = 1
	e.ui.reset_clip()
	max_scroll := f32(e.dd_labels.len - rows) * row_h
	if e.ui.hover(r) && e.ui.scroll != 0 {
		e.dd_scroll = clampf(e.dd_scroll - e.ui.scroll * 30, 0, max_scroll)
	} else if e.ui.scroll != 0 {
		e.dd_open = false // the inspector is scrolling under the list
	}
	e.dd_scroll = clampf(e.dd_scroll, 0, max_scroll)
	e.ui.fill(Rect{r.x + 2, r.y + 2, r.w, r.h}, gg.Color{0, 0, 0, 90})
	e.ui.fill(r, c_header)
	e.ui.outline(r, c_accent)
	e.ui.set_clip(Rect{r.x, r.y + 1, r.w, r.h - 2})
	mut picked := -1
	for i, label in e.dd_labels {
		rr := Rect{r.x + 2, r.y + 2 + f32(i) * row_h - e.dd_scroll, r.w - 4, row_h}
		if rr.y + rr.h < r.y || rr.y > r.y + r.h {
			continue
		}
		cur := e.dd_values[i] == e.dd_cur
		if e.ui.hover(rr) {
			e.ui.fill(rr, c_select)
		} else if cur {
			e.ui.fill(rr, c_field)
		}
		e.ui.text_in(rr, label, if cur {
			c_accent
		} else if label == '(none)' {
			c_dim
		} else {
			c_text
		}, 8)
		if e.ui.click(rr) {
			picked = i
		}
	}
	// scrollbar
	if max_scroll > 0 {
		th := h * h / (h + max_scroll)
		ty := r.y + (h - th) * e.dd_scroll / max_scroll
		e.ui.fill(Rect{r.x + r.w - 4, ty, 3, th}, c_button_hover)
	}
	e.ui.reset_clip()
	if picked >= 0 {
		mut nn := e.dd_node
		e.doc.set_field(mut nn, e.dd_comp, e.dd_field, serialize.Value(e.dd_values[picked])) or {
			e.report(err)
		}
		e.dd_open = false
	} else if e.ui.pressed && !e.ui.consumed && !r.has(e.ui.mouse) {
		e.dd_open = false
	}
	e.ui.layer = 0
}

fn clampf(v f32, lo f32, hi f32) f32 {
	return if v < lo {
		lo
	} else if v > hi {
		hi
	} else {
		v
	}
}

// node_transform_rows: the node's 2D transform and flags.
fn (mut e Editor) node_transform_rows(x f32, y0 f32, w f32, id string, mut n core.Node, ro bool) f32 {
	mut y := y0
	y = e.vec2_row(x, y, w, id, n, -1, 'position', serialize.vec2_value(n.position), ro)
	y = e.number_row(x, y, w, id, n, -1, 'rotation', serialize.Value(f64(n.rotation)), ro)
	y = e.vec2_row(x, y, w, id, n, -1, 'scale', serialize.vec2_value(n.scale), ro)
	y = e.number_row(x, y, w, id, n, -1, 'z_index', serialize.Value(f64(n.z_index)), ro)
	e.prop_label(x, y, 'y_sort', e.is_overridden(n, -1, 'y_sort', ro))
	if e.ui.checkbox(Rect{x + label_w, y, 40, row_h}, n.y_sort, !ro) {
		toggled := !n.y_sort
		e.doc.set_node_prop(mut n, 'y_sort', serialize.Value(toggled), true) or { e.report(err) }
	}
	y += row_h + 3
	e.prop_label(x, y, 'unscaled_time', e.is_overridden(n, -1, 'unscaled_time', ro))
	if e.ui.checkbox(Rect{x + label_w, y, 40, row_h}, n.unscaled_time, !ro) {
		toggled := !n.unscaled_time
		e.doc.set_node_prop(mut n, 'unscaled_time', serialize.Value(toggled), true) or {
			e.report(err)
		}
	}
	y += row_h + 3
	e.prop_label(x, y, 'persistent', e.is_overridden(n, -1, 'persistent', ro))
	if e.ui.checkbox(Rect{x + label_w, y, 40, row_h}, n.persistent, !ro) {
		toggled := !n.persistent
		e.doc.set_node_prop(mut n, 'persistent', serialize.Value(toggled), true) or {
			e.report(err)
		}
	}
	y += row_h + 3
	return y
}
