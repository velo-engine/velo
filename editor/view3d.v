module editor

import gg
import math
import sokol.sapp
import velo.core
import velo.render3d

// 3D scene view: shown instead of the 2D view when the scene has 3D content (or with the 2D / 3D switch).
//
//   Right mouse drag: orbit around the pivot      Middle drag (or Shift + right drag): pan
//   Wheel: zoom toward the pivot                  Right mouse held + W A S D Q E: fly
//   Alt + left drag: orbit                        F: frame the selection (nothing selected: the whole scene)
//   Click the X / Y / Z of the axis widget (top right) to look along that axis.
//
// The gizmos edit the node's Transform3D: Move (W) has three axis arrows, three plane squares and a center
// square that moves in the screen's plane; Rotate (E) three rings; Scale (R) three axis boxes and a center box
// for uniform scaling. Shift snaps (move 0.5, rotate 15°, scale 0.1), Esc cancels the drag, T switches the move
// and rotate axes between world (Global) and the node's own (Local).

enum ViewMode {
	d2
	d3
}

// OrbitCamera — the scene view's own camera: it circles `target` at `dist`.
struct OrbitCamera {
mut:
	target core.Vec3
	yaw    f32 = 35 // degrees around y; 0 = the eye on +z looking toward -z
	pitch  f32 = 25 // degrees above the ground
	dist   f32 = 14
	fov    f32 = 60
}

fn (c &OrbitCamera) eye() core.Vec3 {
	y := f64(c.yaw) * math.pi / 180
	p := f64(c.pitch) * math.pi / 180
	dir := core.vec3(f32(math.cos(p) * math.sin(y)), f32(math.sin(p)), f32(math.cos(p) * math.cos(y)))
	return c.target + dir.mul(c.dist)
}

enum Handle3 {
	none
	move_x
	move_y
	move_z
	move_xy
	move_xz
	move_yz
	move_free
	rot_x
	rot_y
	rot_z
	scale_x
	scale_y
	scale_z
	scale_all
}

fn (h Handle3) axis_index() int {
	return match h {
		.move_x, .rot_x, .scale_x { 0 }
		.move_y, .rot_y, .scale_y { 1 }
		.move_z, .rot_z, .scale_z { 2 }
		.move_yz { 0 } // plane handles: the axis they are perpendicular to
		.move_xz { 1 }
		.move_xy { 2 }
		else { -1 }
	}
}

// Gizmo3 — what a 3D gizmo drag started from (restored by Esc).
struct Gizmo3 {
mut:
	handle      Handle3
	start_pos   core.Vec3
	start_rot   core.Vec3
	start_scale core.Vec3
	start_world core.Vec3 // world position of the node
	parent_inv  core.Mat4 = core.Mat4.identity()
	axis        core.Vec3 // world direction of the dragged axis (or the plane's normal)
	start_s     f32       // the mouse ray's closest point along the axis / where it met the plane
	start_hit   core.Vec3
	center      core.Vec2 // gizmo center on screen
	last_angle  f32
	turn        f32
	ratio       f32 = 1
}

const c_axis_z = gg.Color{80, 130, 240, 255}
const g3_len = f32(84) // gizmo axis length, screen pixels
const g3_grab = f32(7)
const move_snap3 = f32(0.5)

fn axis_color(i int) gg.Color {
	return match i {
		0 { c_axis_x }
		1 { c_axis_y }
		else { c_axis_z }
	}
}

fn unit_axis(i int) core.Vec3 {
	return match i {
		0 { core.vec3(1, 0, 0) }
		1 { core.vec3(0, 1, 0) }
		else { core.vec3(0, 0, 1) }
	}
}

// ---------- Detecting 3D scenes ----------

// is_3d_node: the node has a component of velo.render3d.
fn is_3d_node(n &core.Node) bool {
	for c in n.components {
		if c is render3d.Transform3D || c is render3d.Camera3D || c is render3d.MeshRenderer3D
			|| c is render3d.SkinnedModel3D || c is render3d.DirectionalLight3D
			|| c is render3d.PointLight3D || c is render3d.Environment3D
			|| c is render3d.Particles3D || c is render3d.Trail3D || c is render3d.BoneAttach3D {
			return true
		}
	}
	return false
}

fn tree_has_3d(n &core.Node) bool {
	if is_3d_node(n) {
		return true
	}
	for ch in n.children {
		if tree_has_3d(ch) {
			return true
		}
	}
	return false
}

// pick_view_mode switches the scene view to 3D for a scene with 3D content, else to 2D.
fn (mut e Editor) pick_view_mode() {
	e.mode = if tree_has_3d(e.doc.scene.root) { ViewMode.d3 } else { ViewMode.d2 }
}

fn (mut e Editor) set_view_mode(m ViewMode) {
	if e.mode == m {
		return
	}
	e.cancel_transform_drag()
	e.mode = m
	e.set_tile_tool(.none)
	if m == .d3 && e.tool in [.anchor, .size] {
		e.tool = .move
	}
	e.set_status(if m == .d3 { '3D view' } else { '2D view' }, false)
}

// ---------- Camera ----------

// update_cam3 fills the scene view's Camera3D (used to draw and for the overlays) for the view rectangle.
fn (mut e Editor) update_cam3(r Rect) {
	eye := e.cam3.eye()
	mut c := e.cam3d
	c.eye = eye
	c.view = core.Mat4.look_at(eye, e.cam3.target, core.vec3(0, 1, 0))
	near := f32(math.max(0.01, e.cam3.dist * 0.002))
	far := f32(math.max(f32(1000), e.cam3.dist * 60))
	c.projection = core.Mat4.perspective(e.cam3.fov, if r.h > 0 { r.w / r.h } else { 1 }, near,
		far)
	e.vp3 = c.projection * c.view
	e.vp3_rect = r
	e.eye3 = eye
}

// w2s: a world point on screen (window points), none when it is behind the camera.
fn (e &Editor) w2s(p core.Vec3) ?core.Vec2 {
	ndc, w := e.vp3.project(p)
	if w <= 1e-4 {
		return none
	}
	r := e.vp3_rect
	return core.vec2(r.x + (ndc.x + 1) / 2 * r.w, r.y + (1 - ndc.y) / 2 * r.h)
}

// mouse_ray: the ray from the eye through a screen point (origin, unit direction).
fn (e &Editor) mouse_ray(m core.Vec2) (core.Vec3, core.Vec3) {
	r := e.vp3_rect
	x := (m.x - r.x) / r.w * 2 - 1
	y := 1 - (m.y - r.y) / r.h * 2
	inv := e.vp3.inverse()
	near, _ := inv.project(core.vec3(x, y, -1))
	far, _ := inv.project(core.vec3(x, y, 1))
	return near, (far - near).normalized()
}

// px_to_world: the world length of one screen pixel at point `p` (gizmos keep a constant size on screen).
fn (e &Editor) px_to_world(p core.Vec3) f32 {
	d := p.distance(e.eye3)
	h := if e.vp3_rect.h > 0 { e.vp3_rect.h } else { f32(600) }
	return d * 2 * f32(math.tan(f64(e.cam3.fov) * math.pi / 360)) / h
}

fn ray_plane(o core.Vec3, d core.Vec3, p core.Vec3, nrm core.Vec3) ?core.Vec3 {
	den := d.dot(nrm)
	if math.abs(den) < 1e-6 {
		return none
	}
	t := (p - o).dot(nrm) / den
	if t < 0 {
		return none
	}
	return o + d.mul(t)
}

// axis_param: where the mouse ray passes closest to the line p + s * a, as s.
fn axis_param(o core.Vec3, d core.Vec3, p core.Vec3, a core.Vec3) f32 {
	w := p - o
	aa := a.dot(a)
	ad := a.dot(d)
	dd := d.dot(d)
	den := aa * dd - ad * ad
	if math.abs(den) < 1e-8 {
		return 0
	}
	return (ad * d.dot(w) - dd * a.dot(w)) / den
}

fn (mut e Editor) frame_all3() {
	mut lo := core.vec3(1e30, 1e30, 1e30)
	mut hi := core.vec3(-1e30, -1e30, -1e30)
	e.bounds_tree3(e.doc.scene.root, mut lo, mut hi)
	if lo.x > hi.x {
		e.cam3.target = core.Vec3{}
		e.cam3.dist = 14
		return
	}
	e.cam3.target = (lo + hi).mul(0.5)
	e.cam3.dist = f32(math.max(f32(4), hi.distance(lo) * 0.9))
}

fn (e &Editor) bounds_tree3(n &core.Node, mut lo core.Vec3, mut hi core.Vec3) {
	if !n.active {
		return
	}
	if is_3d_node(n) && n.get_component[render3d.Camera3D]() == none
		&& n.get_component[render3d.DirectionalLight3D]() == none {
		m := render3d.world_matrix(n)
		mut pts := [m.translation_part()]
		if b0, b1 := node_bounds3(n) {
			pts = box_corners(b0, b1).map(m.transform_point(it))
		}
		for p in pts {
			lo = core.vec3(f32(math.min(lo.x, p.x)), f32(math.min(lo.y, p.y)), f32(math.min(lo.z,
				p.z)))
			hi = core.vec3(f32(math.max(hi.x, p.x)), f32(math.max(hi.y, p.y)), f32(math.max(hi.z,
				p.z)))
		}
	}
	for ch in n.children {
		e.bounds_tree3(ch, mut lo, mut hi)
	}
}

fn (mut e Editor) frame_selected3() {
	if !e.doc.has_selection() || voidptr(e.doc.selected) == voidptr(e.doc.scene.root) {
		e.frame_all3()
		return
	}
	n := e.doc.selected
	m := render3d.world_matrix(n)
	e.cam3.target = m.translation_part()
	mut size := f32(1)
	if b0, b1 := node_bounds3(n) {
		c := box_corners(b0, b1).map(m.transform_point(it))
		mut lo, mut hi := c[0], c[0]
		for p in c {
			lo = core.vec3(f32(math.min(lo.x, p.x)), f32(math.min(lo.y, p.y)), f32(math.min(lo.z,
				p.z)))
			hi = core.vec3(f32(math.max(hi.x, p.x)), f32(math.max(hi.y, p.y)), f32(math.max(hi.z,
				p.z)))
		}
		e.cam3.target = (lo + hi).mul(0.5)
		size = hi.distance(lo)
	}
	e.cam3.dist = f32(math.max(f32(2), size * 1.6))
}

// look_along puts the eye on the given side of the pivot (axis widget clicks).
fn (mut e Editor) look_along(axis int, negative bool) {
	match axis {
		0 {
			e.cam3.yaw = if negative { f32(-90) } else { f32(90) }
			e.cam3.pitch = 0
		}
		1 {
			e.cam3.yaw = 0
			e.cam3.pitch = if negative { f32(-89.9) } else { f32(89.9) }
		}
		else {
			e.cam3.yaw = if negative { f32(180) } else { f32(0) }
			e.cam3.pitch = 0
		}
	}
}

// ---------- Bounds and picking ----------

// node_bounds3: the node's local box (from its MeshRenderer3D / SkinnedModel3D), none for a node without one.
fn node_bounds3(n &core.Node) ?(core.Vec3, core.Vec3) {
	mut lo := core.vec3(1e30, 1e30, 1e30)
	mut hi := core.vec3(-1e30, -1e30, -1e30)
	mut found := false
	for c in n.components {
		mut b0 := core.Vec3{}
		mut b1 := core.Vec3{}
		mut ok := false
		if c is render3d.MeshRenderer3D {
			if c.model_data != unsafe { nil } {
				if c.model_data.max.x > c.model_data.min.x {
					b0, b1, ok = c.model_data.min, c.model_data.max, true
				}
			} else {
				b0, b1 = primitive_bounds(c.mesh)
				ok = true
			}
		} else if c is render3d.SkinnedModel3D {
			if c.data != unsafe { nil } && c.data.max.x > c.data.min.x {
				b0, b1, ok = c.data.min, c.data.max, true
			}
		}
		if ok {
			found = true
			lo = core.vec3(f32(math.min(lo.x, b0.x)), f32(math.min(lo.y, b0.y)), f32(math.min(lo.z,
				b0.z)))
			hi = core.vec3(f32(math.max(hi.x, b1.x)), f32(math.max(hi.y, b1.y)), f32(math.max(hi.z,
				b1.z)))
		}
	}
	if !found {
		return none
	}
	return lo, hi
}

// primitive_bounds: the box of a built-in mesh of MeshRenderer3D (see model3d.primitive).
fn primitive_bounds(mesh string) (core.Vec3, core.Vec3) {
	return match mesh {
		'plane', 'grid', 'disc' { core.vec3(-0.5, -0.01, -0.5), core.vec3(0.5, 0.01, 0.5) }
		'capsule' { core.vec3(-0.5, -1, -0.5), core.vec3(0.5, 1, 0.5) }
		'torus' { core.vec3(-0.65, -0.15, -0.65), core.vec3(0.65, 0.15, 0.65) }
		'ring' { core.vec3(-0.54, -0.04, -0.54), core.vec3(0.54, 0.04, 0.54) }
		else { core.vec3(-0.5, -0.5, -0.5), core.vec3(0.5, 0.5, 0.5) }
	}
}

fn box_corners(lo core.Vec3, hi core.Vec3) []core.Vec3 {
	return [core.vec3(lo.x, lo.y, lo.z), core.vec3(hi.x, lo.y, lo.z), core.vec3(hi.x, hi.y, lo.z),
		core.vec3(lo.x, hi.y, lo.z), core.vec3(lo.x, lo.y, hi.z), core.vec3(hi.x, lo.y, hi.z),
		core.vec3(hi.x, hi.y, hi.z), core.vec3(lo.x, hi.y, hi.z)]
}

// ray_box: the distance along the ray (local space, same parameter as world) to a box, none if it misses.
fn ray_box(o core.Vec3, d core.Vec3, lo core.Vec3, hi core.Vec3) ?f32 {
	mut t0 := f32(-1e30)
	mut t1 := f32(1e30)
	ors := [o.x, o.y, o.z]
	ds := [d.x, d.y, d.z]
	los := [lo.x, lo.y, lo.z]
	his := [hi.x, hi.y, hi.z]
	for i in 0 .. 3 {
		if math.abs(ds[i]) < 1e-9 {
			if ors[i] < los[i] || ors[i] > his[i] {
				return none
			}
			continue
		}
		mut a := (los[i] - ors[i]) / ds[i]
		mut b := (his[i] - ors[i]) / ds[i]
		if a > b {
			a, b = b, a
		}
		t0 = f32(math.max(t0, a))
		t1 = f32(math.min(t1, b))
		if t0 > t1 {
			return none
		}
	}
	if t1 < 0 {
		return none
	}
	return if t0 >= 0 { t0 } else { t1 }
}

struct Pick3 {
mut:
	t    f32        = 1e30
	node &core.Node = unsafe { nil }
}

// pick3: the nearest 3D node under the mouse: its box for meshes and models, its icon for the others.
fn (mut e Editor) pick3(m core.Vec2) ?&core.Node {
	o, d := e.mouse_ray(m)
	mut best := Pick3{}
	e.pick3_tree(e.doc.scene.root, m, o, d, mut best)
	if best.node == unsafe { nil } {
		return none
	}
	mut n := best.node
	for n.parent != unsafe { nil } && e.doc.is_prefab_owned(n) {
		n = n.parent
	}
	return n
}

fn (e &Editor) pick3_tree(n &core.Node, m core.Vec2, o core.Vec3, d core.Vec3, mut best Pick3) {
	if !n.active {
		return
	}
	if n.parent != unsafe { nil } && is_3d_node(n) {
		w := render3d.world_matrix(n)
		if b0, b1 := node_bounds3(n) {
			inv := w.inverse()
			lo := inv.transform_point(o)
			ld := inv.transform_dir(d)
			if t := ray_box(lo, ld, b0, b1) {
				if t < best.t {
					best.t = t
					best.node = unsafe { n }
				}
			}
		} else if p := e.w2s(w.translation_part()) {
			// icon-only node (light, camera, particles, empty): a small circle around its center
			if p.distance(m) <= 11 {
				t := w.translation_part().distance(e.eye3) - 0.01
				if t < best.t {
					best.t = t
					best.node = unsafe { n }
				}
			}
		}
	}
	for ch in n.children {
		e.pick3_tree(ch, m, o, d, mut best)
	}
}

// ground_point: where the mouse ray meets the ground (y = 0), or a point in front of the camera.
fn (e &Editor) ground_point(m core.Vec2) core.Vec3 {
	o, d := e.mouse_ray(m)
	if p := ray_plane(o, d, core.Vec3{}, core.vec3(0, 1, 0)) {
		if p.distance(o) < e.cam3.dist * 20 {
			return p
		}
	}
	return o + d.mul(e.cam3.dist)
}

// ---------- Drawing ----------

// draw_scene_view3 draws the 3D view: the 3D pass itself runs at the end of the frame (see end_frame_pass),
// between the world layer and the overlays drawn here.
fn (mut e Editor) draw_scene_view3(r Rect) {
	playing := e.play != unsafe { nil }
	e.ui.fill(r, gg.Color{30, 32, 38, 255})
	k := if e.ui.win_w > 0 { f32(sapp.width()) / e.ui.win_w } else { f32(1) }
	if playing {
		// the game's camera, inside the game frame (the HUD is drawn over it in the same frame)
		e.ui.set_clip(r)
		view := e.view_matrix()
		tl := view.apply(core.vec2(0, 0))
		br := view.apply(core.vec2(f32(e.cfg.game_width), f32(e.cfg.game_height)))
		game := Rect{tl.x, tl.y, br.x - tl.x, br.y - tl.y}.intersect(r)
		e.renderer.base_clip = render_rect(r)
		e.renderer.hud_layer = true
		e.renderer.draw_scene(e.play, view)
		e.renderer.hud_layer = false
		e.use_overlay_layer()
		e.ui.reset_clip()
		e.queue_3d(e.play, game, k, unsafe { nil }, false)
		if cam := first_camera3(e.play.root) {
			e.vp3 = cam.projection * cam.view
			e.vp3_rect = game
			e.eye3 = cam.eye
			if e.play_selected != unsafe { nil } && !e.play_selected.destroyed {
				e.ui.set_clip(r)
				e.draw_box3(e.play_selected, c_override)
				e.ui.reset_clip()
			}
		}
		e.ui.text(r.x + 10, r.y + 8, 'PLAYING', c_ok)
		return
	}
	e.use_overlay_layer()
	e.update_cam3(r)
	e.queue_3d(e.doc.scene, r, k, e.cam3d, e.show_grid)
	e.ui.set_clip(r)
	e.draw_icons3(e.doc.scene.root)
	if e.doc.has_selection() && voidptr(e.doc.selected) != voidptr(e.doc.scene.root) {
		e.draw_box3(e.doc.selected, c_override)
		if n := e.gizmo_target3() {
			e.draw_gizmo3(n)
		}
	}
	if e.drag == .asset && e.drag_active && e.ui.hover(r) {
		e.ui.outline(r.shrink(2), c_accent)
		g := e.ground_point(e.ui.mouse)
		if p := e.w2s(g) {
			e.ui.ctx.draw_circle_empty(p.x, p.y, 6, c_accent)
		}
	}
	e.draw_axis_widget(r)
	e.ui.reset_clip()
}

// queue_3d remembers what end_frame_pass draws in 3D this frame.
fn (mut e Editor) queue_3d(scene &core.Scene, r Rect, k f32, cam &render3d.Camera3D, grid bool) {
	if r.w < 1 || r.h < 1 {
		return
	}
	e.pass3 = Pass3{
		scene: unsafe { scene }
		opts:  render3d.ViewOptions{
			x:         int(r.x * k)
			y:         int(r.y * k)
			width:     int(r.w * k)
			height:    int(r.h * k)
			fb_width:  sapp.width()
			fb_height: sapp.height()
			camera:    unsafe { cam }
			grid:      grid
			grid_step: 1
		}
	}
}

fn first_camera3(n &core.Node) ?&render3d.Camera3D {
	if !n.active {
		return none
	}
	for c in n.get_components[render3d.Camera3D]() {
		if c.enabled {
			return unsafe { c } // components live on the heap (added as pointers)
		}
	}
	for ch in n.children {
		if c := first_camera3(ch) {
			return c
		}
	}
	return none
}

fn (e &Editor) line3(a core.Vec3, b core.Vec3, c gg.Color, thickness f32) {
	pa := e.w2s(a) or { return }
	pb := e.w2s(b) or { return }
	e.thick_line(pa, pb, c, thickness)
}

// draw_box3: the outline of the node's box (meshes, models) or a small cross at its center.
fn (e &Editor) draw_box3(n &core.Node, col gg.Color) {
	m := render3d.world_matrix(n)
	if b0, b1 := node_bounds3(n) {
		c := box_corners(b0, b1).map(m.transform_point(it))
		for i in 0 .. 4 {
			e.line3(c[i], c[(i + 1) % 4], col, 1)
			e.line3(c[i + 4], c[(i + 1) % 4 + 4], col, 1)
			e.line3(c[i], c[i + 4], col, 1)
		}
	}
	if p := e.w2s(m.translation_part()) {
		e.ui.ctx.draw_circle_filled(p.x, p.y, 3, col)
	}
}

// draw_icons3: symbols for the nodes that draw nothing by themselves (lights, cameras, emitters, empties).
fn (e &Editor) draw_icons3(n &core.Node) {
	if !n.active {
		return
	}
	if n.parent != unsafe { nil } && is_3d_node(n) {
		m := render3d.world_matrix(n)
		pos := m.translation_part()
		sel := e.doc.has_selection() && voidptr(e.doc.selected) == voidptr(n)
		if p := e.w2s(pos) {
			mut drew := false
			if l := n.get_component[render3d.DirectionalLight3D]() {
				col := gg.Color{255, 220, 110, 230}
				e.ui.ctx.draw_circle_empty(p.x, p.y, 7, col)
				for i in 0 .. 8 {
					a := f64(i) * math.pi / 4
					dir := core.vec2(f32(math.cos(a)), f32(math.sin(a)))
					e.thick_line(p + dir.mul(10), p + dir.mul(14), col, 1.5)
				}
				len := e.px_to_world(pos) * 60
				e.line3(pos, pos + l.direction.normalized().mul(len), col, if sel { 2 } else { 1 })
				drew = true
			}
			if l := n.get_component[render3d.PointLight3D]() {
				col := gg.Color{l.color.r, l.color.g, l.color.b, 230}
				e.ui.ctx.draw_circle_filled(p.x, p.y, 5, col)
				e.ui.ctx.draw_circle_empty(p.x, p.y, 8, gg.Color{255, 255, 255, 150})
				if sel {
					e.draw_sphere3(pos, l.range, gg.Color{col.r, col.g, col.b, 140})
				}
				drew = true
			}
			if c := n.get_component[render3d.Camera3D]() {
				e.draw_frustum3(n, c, if sel { c_override } else { gg.Color{190, 140, 255, 220} })
				drew = true
			}
			if ps := n.get_component[render3d.Particles3D]() {
				col := gg.Color{255, 160, 80, 220}
				e.ui.ctx.draw_triangle_filled(p.x, p.y - 7, p.x + 6, p.y, p.x, p.y + 7, col)
				e.ui.ctx.draw_triangle_filled(p.x, p.y - 7, p.x, p.y + 7, p.x - 6, p.y, col)
				if sel && ps.emit_shape in ['sphere', 'ring', 'disc'] {
					e.draw_sphere3(pos, ps.radius, gg.Color{255, 160, 80, 120})
				}
				drew = true
			}
			if _ := n.get_component[render3d.Environment3D]() {
				e.ui.ctx.draw_circle_empty(p.x, p.y, 7, gg.Color{150, 200, 255, 220})
				e.thick_line(p - core.vec2(7, 0), p + core.vec2(7, 0), gg.Color{150, 200, 255, 220},
					1)
				drew = true
			}
			if !drew && node_bounds3(n) == none {
				// an empty (a group or a pivot): its three axes, short
				len := e.px_to_world(pos) * 10
				for i in 0 .. 3 {
					e.line3(pos, pos + m.axis(i).normalized().mul(len), axis_color(i), 1)
				}
			}
		}
	}
	for ch in n.children {
		e.draw_icons3(ch)
	}
}

// draw_sphere3: three circles (one per axis plane) around `c`.
fn (e &Editor) draw_sphere3(c core.Vec3, radius f32, col gg.Color) {
	for axis in 0 .. 3 {
		mut prev := core.Vec3{}
		for i in 0 .. 49 {
			a := f64(i) / 48 * 2 * math.pi
			ca, sa := f32(math.cos(a)) * radius, f32(math.sin(a)) * radius
			p := match axis {
				0 { c + core.vec3(0, ca, sa) }
				1 { c + core.vec3(ca, 0, sa) }
				else { c + core.vec3(ca, sa, 0) }
			}
			if i > 0 {
				e.line3(prev, p, col, 1)
			}
			prev = p
		}
	}
}

// draw_frustum3: what a Camera3D sees, cut short (a pyramid along its view direction).
fn (e &Editor) draw_frustum3(n &core.Node, c &render3d.Camera3D, col gg.Color) {
	m := render3d.world_matrix(n)
	eye := m.translation_part()
	mut fwd := m.axis(2).neg().normalized()
	mut up := m.axis(1).normalized()
	if c.target != '' {
		if t := e.doc.scene.root.find(c.target) {
			fwd = (render3d.world_matrix(t).translation_part() + core.vec3(0, 1, 0) - eye).normalized()
			up = core.vec3(0, 1, 0)
		}
	}
	right := fwd.cross(up).normalized()
	up = right.cross(fwd).normalized()
	depth := f32(1.6)
	h := depth * f32(math.tan(f64(c.fov) * math.pi / 360))
	w := h * f32(e.cfg.game_width) / f32(e.cfg.game_height)
	center := eye + fwd.mul(depth)
	corners := [center + right.mul(w) + up.mul(h), center - right.mul(w) + up.mul(h),
		center - right.mul(w) - up.mul(h), center + right.mul(w) - up.mul(h)]
	for i in 0 .. 4 {
		e.line3(eye, corners[i], col, 1)
		e.line3(corners[i], corners[(i + 1) % 4], col, 1)
	}
	// a small triangle on top shows which way is up
	e.line3(corners[0] + up.mul(0.1), center + up.mul(h * 1.5), col, 1)
	e.line3(corners[1] + up.mul(0.1), center + up.mul(h * 1.5), col, 1)
}

// draw_axis_widget: the world axes as seen from the camera, top right; click an end to look along it.
fn (mut e Editor) draw_axis_widget(r Rect) {
	c := core.vec2(r.x + r.w - 46, r.y + 46)
	e.ui.ctx.draw_circle_filled(c.x, c.y, 38, gg.Color{0, 0, 0, 70})
	v := e.cam3d.view
	mut ends := []AxisEnd{}
	for i in 0 .. 3 {
		d := v.transform_dir(unit_axis(i))
		for neg in [false, true] {
			s := if neg { f32(-1) } else { f32(1) }
			ends << AxisEnd{
				axis: i
				neg:  neg
				p:    c + core.vec2(d.x * s, -d.y * s).mul(28)
				z:    d.z * s
			}
		}
	}
	ends.sort(a.z < b.z) // far ends first
	mut clicked := -1
	for i, end in ends {
		col := axis_color(end.axis)
		if !end.neg {
			e.thick_line(c, end.p, col, 2)
		}
		hov := e.ui.hover(Rect{end.p.x - 8, end.p.y - 8, 16, 16})
		rad := if end.neg { f32(5) } else { f32(8) }
		fill := if end.neg { gg.Color{col.r, col.g, col.b, 110} } else { col }
		e.ui.ctx.draw_circle_filled(end.p.x, end.p.y, rad, if hov { c_gizmo_hot } else { fill })
		if !end.neg {
			e.ui.text_center(Rect{end.p.x - 8, end.p.y - 8, 16, 16}, ['X', 'Y', 'Z'][end.axis],
				gg.Color{20, 20, 24, 255})
		}
		if e.ui.click(Rect{end.p.x - 8, end.p.y - 8, 16, 16}) {
			clicked = i
		}
	}
	if clicked >= 0 {
		e.look_along(ends[clicked].axis, ends[clicked].neg)
	}
}

struct AxisEnd {
	axis int
	neg  bool
	p    core.Vec2
	z    f32
}

// ---------- Gizmo ----------

fn (e &Editor) gizmo_target3() ?&core.Node {
	if e.play != unsafe { nil } || !e.doc.has_selection()
		|| voidptr(e.doc.selected) == voidptr(e.doc.scene.root) {
		return none
	}
	if _ := e.doc.selected.get_component[render3d.Transform3D]() {
		return e.doc.selected
	}
	return none
}

// gizmo_axes3: the gizmo's world directions (the node's own in Local mode, always for scale).
fn (e &Editor) gizmo_axes3(n &core.Node) []core.Vec3 {
	if e.tool == .scale || e.tool_local {
		m := render3d.world_matrix(n)
		return [m.axis(0).normalized(), m.axis(1).normalized(), m.axis(2).normalized()]
	}
	return [unit_axis(0), unit_axis(1), unit_axis(2)]
}

// ring_points: a rotate ring around `axis` through `c`, in world space.
fn ring_points(c core.Vec3, axis core.Vec3, radius f32) []core.Vec3 {
	mut u := axis.cross(core.vec3(0, 1, 0))
	if u.length() < 0.1 {
		u = axis.cross(core.vec3(1, 0, 0))
	}
	u = u.normalized()
	v := axis.cross(u).normalized()
	mut pts := []core.Vec3{cap: 65}
	for i in 0 .. 65 {
		a := f64(i) / 64 * 2 * math.pi
		pts << c + u.mul(f32(math.cos(a)) * radius) + v.mul(f32(math.sin(a)) * radius)
	}
	return pts
}

fn seg_dist(p core.Vec2, a core.Vec2, b core.Vec2) f32 {
	ab := b - a
	l2 := dot(ab, ab)
	if l2 < 1e-6 {
		return p.distance(a)
	}
	t := clampf(dot(p - a, ab) / l2, 0, 1)
	return p.distance(a + ab.mul(t))
}

fn in_quad(p core.Vec2, q []core.Vec2) bool {
	mut sign := 0
	for i in 0 .. 4 {
		a := q[i]
		b := q[(i + 1) % 4]
		cr := (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
		s := if cr > 0 { 1 } else { -1 }
		if sign == 0 {
			sign = s
		} else if s != sign {
			return false
		}
	}
	return true
}

// plane_quad3: the square of a two-axis move handle, in world space.
fn plane_quad3(c core.Vec3, a core.Vec3, b core.Vec3, len f32) []core.Vec3 {
	lo := len * 0.22
	hi := len * 0.45
	return [c + a.mul(lo) + b.mul(lo), c + a.mul(hi) + b.mul(lo), c + a.mul(hi) + b.mul(hi),
		c + a.mul(lo) + b.mul(hi)]
}

// gizmo_hit3: the handle under the screen point `m`.
fn (e &Editor) gizmo_hit3(n &core.Node, m core.Vec2) Handle3 {
	c := render3d.world_matrix(n).translation_part()
	cs := e.w2s(c) or { return .none }
	ax := e.gizmo_axes3(n)
	len := e.px_to_world(c) * g3_len
	match e.tool {
		.move {
			if m.distance(cs) <= 8 {
				return .move_free
			}
			planes := [Handle3.move_yz, .move_xz, .move_xy]
			for i, h in planes {
				a := ax[(i + 1) % 3]
				b := ax[(i + 2) % 3]
				q := plane_quad3(c, a, b, len).map(e.w2s(it) or { cs })
				if in_quad(m, q) {
					return h
				}
			}
			mut best := Handle3.none
			mut best_d := g3_grab
			for i in 0 .. 3 {
				tip := e.w2s(c + ax[i].mul(len)) or { continue }
				d := seg_dist(m, cs, tip)
				if d < best_d {
					best_d = d
					best = [Handle3.move_x, .move_y, .move_z][i]
				}
			}
			return best
		}
		.rotate {
			mut best := Handle3.none
			mut best_d := g3_grab
			for i in 0 .. 3 {
				pts := ring_points(c, ax[i], len * 0.9)
				for j in 0 .. pts.len - 1 {
					// only the half of the ring facing the camera is grabbable
					if (pts[j] - c).dot(e.eye3 - c) < -0.05 * len {
						continue
					}
					a := e.w2s(pts[j]) or { continue }
					b := e.w2s(pts[j + 1]) or { continue }
					d := seg_dist(m, a, b)
					if d < best_d {
						best_d = d
						best = [Handle3.rot_x, .rot_y, .rot_z][i]
					}
				}
			}
			return best
		}
		.scale {
			if m.distance(cs) <= 9 {
				return .scale_all
			}
			mut best := Handle3.none
			mut best_d := g3_grab
			for i in 0 .. 3 {
				tip := e.w2s(c + ax[i].mul(len)) or { continue }
				d := seg_dist(m, cs, tip)
				if d < best_d {
					best_d = d
					best = [Handle3.scale_x, .scale_y, .scale_z][i]
				}
			}
			return best
		}
		else {}
	}
	return .none
}

fn (e &Editor) draw_gizmo3(n &core.Node) {
	c := render3d.world_matrix(n).translation_part()
	cs := e.w2s(c) or { return }
	hot := if e.drag == .gizmo3 {
		e.g3.handle
	} else if e.drag == .none && e.ui.hover(e.view_rect) {
		e.gizmo_hit3(n, e.ui.mouse)
	} else {
		Handle3.none
	}
	ax := e.gizmo_axes3(n)
	len := e.px_to_world(c) * g3_len
	pick := fn [hot] (h Handle3, base gg.Color) gg.Color {
		return if hot == h { c_gizmo_hot } else { base }
	}
	match e.tool {
		.move {
			planes := [Handle3.move_yz, .move_xz, .move_xy]
			for i, h in planes {
				a := ax[(i + 1) % 3]
				b := ax[(i + 2) % 3]
				q := plane_quad3(c, a, b, len).map(e.w2s(it) or { cs })
				base := axis_color(i)
				fill := if hot == h {
					gg.Color{255, 220, 90, 130}
				} else {
					gg.Color{base.r, base.g, base.b, 60}
				}
				e.ui.ctx.draw_convex_poly([q[0].x, q[0].y, q[1].x, q[1].y, q[2].x, q[2].y, q[3].x,
					q[3].y], fill)
				e.draw_polyline(q, true, pick(h, base), 1)
			}
			for i in 0 .. 3 {
				tip := e.w2s(c + ax[i].mul(len)) or { continue }
				col := pick([Handle3.move_x, .move_y, .move_z][i], axis_color(i))
				dir := tip - cs
				if dir.length() < 4 {
					continue
				}
				u := dir.normalized()
				side := core.vec2(-u.y, u.x)
				base := tip - u.mul(12)
				e.thick_line(cs, base, col, 2.5)
				l := base + side.mul(6)
				rr := base - side.mul(6)
				e.ui.ctx.draw_triangle_filled(tip.x, tip.y, l.x, l.y, rr.x, rr.y, col)
			}
			fc := pick(.move_free, gg.Color{235, 235, 240, 220})
			e.ui.ctx.draw_rect_empty(cs.x - 6, cs.y - 6, 12, 12, fc)
		}
		.rotate {
			e.ui.ctx.draw_circle_empty(cs.x, cs.y, f32(g3_len * 0.9) + 1, gg.Color{255, 255, 255, 40})
			for i in 0 .. 3 {
				h := [Handle3.rot_x, .rot_y, .rot_z][i]
				col := pick(h, axis_color(i))
				pts := ring_points(c, ax[i], len * 0.9)
				for j in 0 .. pts.len - 1 {
					front := (pts[j] - c).dot(e.eye3 - c) >= -0.05 * len
					a := e.w2s(pts[j]) or { continue }
					b := e.w2s(pts[j + 1]) or { continue }
					if front {
						e.thick_line(a, b, col, if hot == h { 3 } else { 2 })
					} else {
						e.ui.ctx.draw_line(a.x, a.y, b.x, b.y, gg.Color{col.r, col.g, col.b, 60})
					}
				}
			}
			if e.drag == .gizmo3 && e.drag_active {
				e.ui.ctx.draw_line(cs.x, cs.y, e.ui.mouse.x, e.ui.mouse.y, gg.Color{255, 255, 255, 120})
			}
		}
		.scale {
			for i in 0 .. 3 {
				h := [Handle3.scale_x, .scale_y, .scale_z][i]
				mut l := len
				if e.drag == .gizmo3 && e.drag_active && e.g3.handle in [h, .scale_all] {
					l *= e.g3.ratio
				}
				tip := e.w2s(c + ax[i].mul(l)) or { continue }
				col := pick(h, axis_color(i))
				e.thick_line(cs, tip, col, 2.5)
				e.ui.ctx.draw_rect_filled(tip.x - 5, tip.y - 5, 10, 10, col)
			}
			sc := pick(.scale_all, gg.Color{235, 235, 240, 255})
			e.ui.ctx.draw_rect_filled(cs.x - 6, cs.y - 6, 12, 12, sc)
		}
		else {}
	}
	if e.drag == .gizmo3 && e.drag_active {
		if t := n.get_component[render3d.Transform3D]() {
			label := match e.tool {
				.rotate { 'rotation ${fmt_v3(t.rotation)}' }
				.scale { 'scale ${fmt_v3(t.scale)}' }
				else { 'position ${fmt_v3(t.position)}' }
			}
			w := e.ui.text_width(label) + 12
			rr := Rect{e.ui.mouse.x + 16, e.ui.mouse.y + 14, w, 20}
			e.ui.fill(rr, gg.Color{0, 0, 0, 170})
			e.ui.text_in(rr, label, c_text, 6)
		}
	}
}

fn fmt_v3(v core.Vec3) string {
	return '${fmt_f(v.x)}, ${fmt_f(v.y)}, ${fmt_f(v.z)}'
}

fn (mut e Editor) begin_gizmo3(n &core.Node, h Handle3) {
	t := n.get_component[render3d.Transform3D]() or { return }
	e.drag = .gizmo3
	e.drag_node = unsafe { n }
	e.drag_start = e.ui.mouse
	e.drag_active = false
	w := render3d.world_matrix(n)
	c := w.translation_part()
	ax := e.gizmo_axes3(n)
	parent := if n.parent != unsafe { nil } {
		render3d.world_matrix(n.parent)
	} else {
		core.Mat4.identity()
	}
	mut g := Gizmo3{
		handle:      h
		start_pos:   t.position
		start_rot:   t.rotation
		start_scale: t.scale
		start_world: c
		parent_inv:  parent.inverse()
		center:      e.w2s(c) or { e.ui.mouse }
	}
	o, d := e.mouse_ray(e.ui.mouse)
	ai := h.axis_index()
	match h {
		.move_x, .move_y, .move_z {
			g.axis = ax[ai]
			g.start_s = axis_param(o, d, c, g.axis)
		}
		.move_xy, .move_xz, .move_yz, .move_free {
			g.axis = if h == .move_free {
				(c - e.eye3).normalized()
			} else {
				ax[ai]
			}
			g.start_hit = ray_plane(o, d, c, g.axis) or { c }
		}
		.rot_x, .rot_y, .rot_z {
			g.axis = ax[ai]
			dm := e.ui.mouse - g.center
			g.last_angle = f32(math.atan2(dm.y, dm.x))
		}
		.scale_x, .scale_y, .scale_z {
			g.axis = ax[ai]
		}
		else {}
	}
	e.g3 = g
}

fn (mut e Editor) apply_gizmo3() {
	mut n := e.drag_node
	mut t := n.get_component[render3d.Transform3D]() or { return }
	g := e.g3
	snap := e.ui.shift()
	m := e.ui.mouse
	o, d := e.mouse_ray(m)
	match g.handle {
		.move_x, .move_y, .move_z {
			mut s := axis_param(o, d, g.start_world, g.axis) - g.start_s
			if snap {
				s = snap_to(s, move_snap3)
			}
			t.position = g.parent_inv.transform_point(g.start_world + g.axis.mul(s))
		}
		.move_xy, .move_xz, .move_yz, .move_free {
			hit := ray_plane(o, d, g.start_world, g.axis) or { return }
			mut delta := hit - g.start_hit
			if snap {
				delta = core.vec3(snap_to(delta.x, move_snap3), snap_to(delta.y, move_snap3),
					snap_to(delta.z, move_snap3))
			}
			t.position = g.parent_inv.transform_point(g.start_world + delta)
		}
		.rot_x, .rot_y, .rot_z {
			dm := m - g.center
			if dm.length() < 2 {
				return
			}
			a := f32(math.atan2(dm.y, dm.x))
			mut step := a - g.last_angle
			if step > math.pi {
				step -= 2 * math.pi
			} else if step < -math.pi {
				step += 2 * math.pi
			}
			e.g3.turn += step
			e.g3.last_angle = a
			// screen angles grow clockwise; a turn around an axis pointing at the viewer is counter-clockwise
			facing := if g.axis.dot(e.eye3 - g.start_world) >= 0 { f32(-1) } else { f32(1) }
			mut deg := e.g3.turn * 180 / math.pi * facing
			if snap {
				deg = snap_to(deg, 15)
			}
			start_t := render3d.Transform3D{
				rotation: g.start_rot
			}
			start_q := start_t.quat()
			axis_local := g.parent_inv.transform_dir(g.axis).normalized()
			t.set_quat(core.Quat.axis_angle(axis_local, deg).mul(start_q))
		}
		.scale_x, .scale_y, .scale_z {
			tip := e.w2s(g.start_world + g.axis.mul(e.px_to_world(g.start_world) * g3_len)) or {
				return
			}
			u := tip - g.center
			l := u.length()
			if l < 4 {
				return
			}
			ratio := 1 + dot(m - e.drag_start, u.mul(1 / l)) / l
			e.g3.ratio = ratio
			mut s := g.start_scale
			match g.handle {
				.scale_x { s.x = scale_value(s.x * ratio, snap) }
				.scale_y { s.y = scale_value(s.y * ratio, snap) }
				else { s.z = scale_value(s.z * ratio, snap) }
			}
			t.scale = s
		}
		.scale_all {
			dm := m - e.drag_start
			ratio := f32(math.max(0.01, 1 + (dm.x - dm.y) / 120))
			e.g3.ratio = ratio
			s := g.start_scale
			t.scale = core.vec3(scale_value(s.x * ratio, snap), scale_value(s.y * ratio, snap),
				scale_value(s.z * ratio, snap))
		}
		.none {}
	}
}

fn (mut e Editor) cancel_gizmo3() {
	if e.drag_active && e.doc.contains(e.drag_node) {
		mut n := e.drag_node
		if mut t := n.get_component[render3d.Transform3D]() {
			t.position = e.g3.start_pos
			t.rotation = e.g3.start_rot
			t.scale = e.g3.start_scale
		}
		e.set_status('cancelled', false)
	}
}

// ---------- Input ----------

fn (mut e Editor) handle_scene_view_input3(r Rect) {
	if !e.ui.hover(r) {
		return
	}
	if e.ui.scroll != 0 {
		e.cam3.dist = clampf(e.cam3.dist * f32(math.pow(1.12, -e.ui.scroll)), 0.05, 20000)
	}
	if e.drag != .none {
		return
	}
	// orbit: right mouse or Alt + left; pan: middle mouse or Shift + right
	if e.ui.middle_down || (e.ui.right_down && e.ui.shift()) {
		e.drag = .pan3
		e.drag_start = e.ui.mouse
		return
	}
	if e.ui.right_down || (e.ui.pressed && e.ui.alt()) {
		e.drag = .orbit
		e.drag_start = e.ui.mouse
		e.ui.consumed = true
		return
	}
	if e.play != unsafe { nil } || !e.ui.click(r) {
		return
	}
	if n := e.gizmo_target3() {
		h := e.gizmo_hit3(n, e.ui.mouse)
		if h != .none {
			e.begin_gizmo3(n, h)
			return
		}
	}
	hit := e.pick3(e.ui.mouse) or {
		e.doc.selected = unsafe { nil }
		return
	}
	e.doc.select(hit)
}

// drag_camera3 orbits / pans the 3D view while the mouse button is held (from finish_drag).
fn (mut e Editor) drag_camera3() bool {
	d := e.ui.mouse - e.drag_start
	e.drag_start = e.ui.mouse
	if e.drag == .orbit {
		e.cam3.yaw -= d.x * 0.35
		e.cam3.pitch = clampf(e.cam3.pitch + d.y * 0.35, -89.9, 89.9)
		return e.ui.right_down || e.ui.mouse_down
	}
	// pan: move the pivot in the camera's plane so the point under the mouse follows it
	inv := e.cam3d.view.inverse()
	right := inv.axis(0).normalized()
	up := inv.axis(1).normalized()
	k := e.px_to_world(e.cam3.target)
	e.cam3.target = e.cam3.target - right.mul(d.x * k) + up.mul(d.y * k)
	return e.ui.middle_down || e.ui.right_down
}

// fly3 moves the camera with W A S D Q E while the right mouse button is held (called every frame).
fn (mut e Editor) fly3(dt f32) {
	if e.mode != .d3 || !e.ui.right_down || e.ui.focus != '' || !e.view_rect.has(e.ui.mouse) {
		return
	}
	inv := e.cam3d.view.inverse()
	right := inv.axis(0).normalized()
	fwd := inv.axis(2).neg().normalized()
	mut v := core.Vec3{}
	if e.keys_held[int(gg.KeyCode.w)] {
		v = v + fwd
	}
	if e.keys_held[int(gg.KeyCode.s)] {
		v = v - fwd
	}
	if e.keys_held[int(gg.KeyCode.d)] {
		v = v + right
	}
	if e.keys_held[int(gg.KeyCode.a)] {
		v = v - right
	}
	if e.keys_held[int(gg.KeyCode.e)] {
		v = v + core.vec3(0, 1, 0)
	}
	if e.keys_held[int(gg.KeyCode.q)] {
		v = v - core.vec3(0, 1, 0)
	}
	if v.length() < 1e-4 {
		return
	}
	speed := f32(math.max(f32(2), e.cam3.dist * 1.2)) * if e.ui.shift() { f32(3) } else { f32(1) }
	e.cam3.target = e.cam3.target + v.normalized().mul(speed * dt)
	e.flying = true
}
