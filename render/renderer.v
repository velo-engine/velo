module render

import gg
import gg.render as ggr
import velo.core
import velo.assets
import math
import time

struct GpuImage {
	img     gg.Image
	version int
}

// DebugShape — a component with an outline to show in debug mode (F1) and in the editor, e.g. physics colliders.
// Any component with these two methods qualifies; render does not depend on the component's module.
pub interface DebugShape {
	debug_outline() []core.Vec2 // closed polygon, node space
	debug_color() core.Color
}

// Renderer draws the node tree in tree order (parent first, children after => children draw over the parent),
// reordered by Node.z_index / Node.y_sort, world first and Canvas (screen space) nodes last, and draws Sprite/Label with gg (a 2D drawing layer on top of sokol: Metal / D3D11 / OpenGL).
@[heap]
pub struct Renderer {
mut:
	ctx       &gg.Context
	world_ctx &ggr.Context = unsafe { nil } // the layers (see layers.c.v); ctx.r is the current one
	hud_ctx   &ggr.Context = unsafe { nil } // made on first use
	db        &assets.AssetDatabase
	gpu       map[string]GpuImage // texture ID -> GPU image
	atlas     Atlas               // small textures packed together (see atlas.v)
	light     LightGpu            // the light map of core.Lighting (see lighting.v)
	// Set by draw_scene for the frame: the scene whose lights apply_lighting draws before the first Canvas node.
	light_scene     &core.Scene = unsafe { nil }
	light_window    core.Affine2
	light_camera    core.Affine2         // world -> game screen for placing the lights (the scene's camera)
	shaders         map[string]GpuShader // shader asset ID -> pipeline
	draw_list       &DrawList = unsafe { nil } // draw_tree's, kept between frames so drawing does not allocate it
	batch           SpriteBatch // the open run of plain sprites (see batch.v)
	quad_scratch    &QuadScratch = &QuadScratch{} // draw_sprite_batch's quads, reused every frame
	cell_scratch    &CellScratch = &CellScratch{} // draw_tilemap's visible cells, reused every frame
	overflow_warned bool
	text_copies     TextCopies // draw_text_fx's copies of a line, reused every frame (see text_batch.c.v)
	// asset ID -> time.ticks() when it was unloaded: its GPU side is freed a little later (see release_unused)
	unloaded_at        map[string]i64
	last_release_check i64
pub mut:
	debug bool // F1: draw node bounds + center
	// Draw plain sprites from the prebuilt atlas pages when the game ships them (see atlas.v). Off: every texture is
	// its own GPU image.
	atlas_on bool = true
	// Put Canvas nodes on the HUD layer (velo.app draws a 3D world under it, see layers.c.v).
	hud_layer bool
	// Draw DebugShape outlines (colliders) even when `debug` is off (the editor turns it on).
	show_shapes bool
	draw_calls  int
	culled      int // sprites skipped this frame because they were outside the clip rect (see batch.v)
	// Screen area the tree is drawn into (the editor's scene view); ScrollView clipping stays inside it.
	// Zero size = the whole window.
	base_clip Rect
	clip      Rect @['hide']
}

pub fn new_renderer(ctx &gg.Context, db &assets.AssetDatabase) &Renderer {
	mut r := &Renderer{
		ctx: ctx
		db:  db
	}
	r.world_ctx = r.new_layer_context(world_max_vertices, world_max_commands)
	r.use_world_layer()
	r.atlas_load()
	return r
}

// draw_scene draws the scene; `window` maps screen units to window points (see core.ScreenFit.to_window).
pub fn (mut r Renderer) draw_scene(scene &core.Scene, window core.Affine2) {
	r.release_unused()
	r.light_scene = unsafe { nil }
	if _ := scene.lighting() {
		r.light_scene = scene
	}
	r.light_window = window
	r.light_camera = scene.view_matrix()
	r.draw_tree(scene.root, window, r.light_camera)
	ins := scene.safe_insets
	if r.debug && !ins.is_zero() {
		o := scene.view_origin
		sz := scene.view_size
		r.draw_quad_empty(window, Rect{o.x + ins.left, o.y + ins.top, sz.x - ins.left - ins.right, sz.y - ins.top - ins.bottom}, gg.Color{255, 80, 80, 200})
	}
}

// draw_tree draws the node tree. `camera` maps the world to the screen (scene.view_matrix(); nodes under a
// Canvas skip it) and `view` maps the screen into the window (the scale mode in the game, pan/zoom in the editor).
pub fn (mut r Renderer) draw_tree(root &core.Node, view core.Affine2, camera core.Affine2) {
	r.draw_calls = 0
	r.culled = 0
	r.atlas_begin_frame() // also done by atlas_lookup, which cached sprites skip
	base := r.base_rect()
	r.clip = base
	mut lit := r.light_scene == unsafe { nil }
	// take the list: a nested draw_tree (e.g. from a component) then makes its own instead of overwriting it
	mut list := if r.draw_list != unsafe { nil } { r.draw_list } else { &DrawList{} }
	r.draw_list = unsafe { nil }
	collect_draw_items(mut list, root, view, camera, base)
	mut on_hud := false
	if r.hud_layer {
		r.use_world_layer()
	}
	for it in list.items {
		if !lit && it.canvas {
			lit = true // the world is done: light it before the HUD draws
			r.flush_sprites()
			r.apply_lighting(r.light_scene, r.light_window)
		}
		if r.hud_layer && !on_hud && it.canvas {
			// a 3D world draws between here and the HUD
			r.flush_sprites()
			on_hud = true
			r.use_hud_layer()
			r.set_scissor(r.clip)
		}
		if it.clip != r.clip {
			r.clip = it.clip
			r.set_scissor(r.clip)
		}
		r.draw_node(it.node, it.m)
	}
	r.flush_sprites()
	if !lit {
		r.apply_lighting(r.light_scene, r.light_window) // no Canvas: light everything
	}
	r.light_scene = unsafe { nil }
	r.clip = base
	r.set_scissor(base)
	r.draw_list = list
	r.check_overflow()
}

// draw_tree_lit: draw_tree with the scene's 2D lights (core.Lighting + Light2D) applied, the lights placed through
// `camera` like the nodes (the editor's scene view, which shows the world without the game camera).
pub fn (mut r Renderer) draw_tree_lit(scene &core.Scene, view core.Affine2, camera core.Affine2) {
	r.light_scene = unsafe { nil }
	if _ := scene.lighting() {
		r.light_scene = unsafe { scene }
	}
	r.light_window = view
	r.light_camera = camera
	r.draw_tree(scene.root, view, camera)
}

// draw_order: the visible nodes of the tree in the order they are drawn (last = on top), e.g. for picking.
pub fn draw_order(root &core.Node) []&core.Node {
	mut list := &DrawList{}
	collect_draw_items(mut list, root, core.Affine2.identity(), core.Affine2.identity(), Rect{})
	return list.items.map(it.node)
}

fn (r &Renderer) base_rect() Rect {
	if r.base_clip.w > 0 && r.base_clip.h > 0 {
		return r.base_clip
	}
	sz := r.ctx.window_size()
	return Rect{0, 0, sz.width, sz.height}
}

// DrawItem — one node to draw, with its node -> window matrix and the clip rect it is drawn in.
struct DrawItem {
	node   &core.Node
	m      core.Affine2
	clip   Rect
	canvas bool // under a Canvas: drawn after (over) the world
	z      int  // effective z_index (the sum of the node's and its ancestors')
	seq    int  // tree order (y_sort already applied), keeps equal z in order
}

// DrawList — the draw items, on the heap: V's -prod GC keepalive walks every element of a local array of
// pointer-holding structs around each call that takes its address, which made drawing quadratic in the node count.
@[heap]
struct DrawList {
mut:
	items []DrawItem
}

struct CollectState {
	view     core.Affine2
	view_cam core.Affine2
mut:
	list &DrawList
}

// collect_draw_items fills `list` (cleared first, its memory reused) with the visible nodes sorted by draw order:
// world before Canvas, then z_index, then tree order.
fn collect_draw_items(mut list DrawList, root &core.Node, view core.Affine2, camera core.Affine2, clip Rect) {
	list.items.clear()
	mut st := CollectState{
		view:     view
		view_cam: view.mul(camera)
		list:     list
	}
	collect_node(mut st, root, core.Affine2.identity(), false, 0, clip)
	// most scenes are already in draw order (no z_index, no Canvas in the middle): skip the sort then
	mut ordered := true
	for i in 1 .. list.items.len {
		if compare_draw_items(&list.items[i - 1], &list.items[i]) > 0 {
			ordered = false
			break
		}
	}
	if !ordered {
		list.items.sort_with_compare(compare_draw_items)
	}
}

fn collect_node(mut st CollectState, n &core.Node, parent_world core.Affine2, canvas bool, z int, clip Rect) {
	if !n.active || n.destroyed {
		return
	}
	w := parent_world.mul(n.local_matrix())
	mut in_canvas := canvas
	if !in_canvas {
		if _ := n.get_component[core.Canvas]() {
			in_canvas = true
		}
	}
	m := if in_canvas { st.view.mul(w) } else { st.view_cam.mul(w) }
	zz := z + n.z_index
	st.list.items << DrawItem{
		node:   n
		m:      m
		clip:   clip
		canvas: in_canvas
		z:      zz
		seq:    st.list.items.len
	}
	// ScrollView: children only show inside the viewport (screen-aligned bounds of the rect)
	mut child_clip := clip
	if sv := n.get_component[ScrollView]() {
		if sv.enabled && sv.clip {
			if vr := node_rect(n) {
				child_clip = clip.intersect(screen_bounds(m, vr))
			}
		}
	}
	if n.y_sort && n.children.len > 1 {
		for ch in y_sorted(n.children, w) {
			collect_node(mut st, ch, w, in_canvas, zz, child_clip)
		}
	} else {
		for ch in n.children {
			collect_node(mut st, ch, w, in_canvas, zz, child_clip)
		}
	}
}

struct YKey {
	y     f32
	index int
}

// y_sorted: the children ordered by their world y (ties keep the child order).
fn y_sorted(children []&core.Node, parent_world core.Affine2) []&core.Node {
	mut keys := []YKey{cap: children.len}
	for i, ch in children {
		keys << YKey{parent_world.apply(ch.position).y, i}
	}
	keys.sort_with_compare(fn (a &YKey, b &YKey) int {
		if a.y != b.y {
			return if a.y < b.y { -1 } else { 1 }
		}
		return a.index - b.index
	})
	return keys.map(children[it.index])
}

fn compare_draw_items(a &DrawItem, b &DrawItem) int {
	if a.canvas != b.canvas {
		return if a.canvas { 1 } else { -1 }
	}
	if a.z != b.z {
		return if a.z < b.z { -1 } else { 1 }
	}
	return a.seq - b.seq
}

fn (mut r Renderer) set_scissor(c Rect) {
	r.flush_sprites()
	r.ctx.scissor_rect(int(c.x), int(c.y), int(c.w), int(c.h))
}

// on_asset_event: the renderer deletes the GPU image of a texture removed from disk at once, and of one
// unloaded a few seconds later, unless it is loaded again by then (see release_unused).
pub fn (mut r Renderer) on_asset_event(ev assets.AssetEvent) {
	match ev.kind {
		.unloaded {
			// kept a while: see release_unused
			r.unloaded_at[ev.id] = time.ticks()
		}
		.removed {
			r.unloaded_at.delete(ev.id)
			r.forget_asset(ev.id)
		}
		else {}
	}
}

// How long the GPU copy of an unloaded asset (and its atlas page) is kept in case it is used again.
const unload_grace_ms = i64(5000)

// release_unused frees the GPU side of assets unloaded more than unload_grace_ms ago and not loaded again since.
//
// The asset database unloads a texture as soon as no sprite uses it. Freed at once, a short effect (an impact
// that lives a third of a second, a damage number) had its image decoded and uploaded again on every use, and
// when it was the last user of an atlas page, the whole page (16 MB of pixels for 2048x2048) was decoded again:
// a hitch in the middle of the action. Kept a few seconds, the next use finds it on the GPU.
fn (mut r Renderer) release_unused() {
	if r.unloaded_at.len == 0 {
		return
	}
	now := time.ticks()
	if now - r.last_release_check < 500 {
		return
	}
	r.last_release_check = now
	mut done := []string{}
	for id, at in r.unloaded_at {
		if e := r.db.entry(id) {
			if e.is_loaded() {
				done << id // used again: keep it
				continue
			}
		}
		if now - at >= unload_grace_ms {
			r.forget_asset(id)
			done << id
		}
	}
	for id in done {
		r.unloaded_at.delete(id)
	}
}

fn (mut r Renderer) forget_asset(id string) {
	r.release_gpu(id)
	r.atlas_forget(id)
	r.release_shader(id)
}

fn (mut r Renderer) release_gpu(id string) {
	if g := r.gpu[id] {
		r.ctx.remove_cached_image_by_idx(g.img.id)
		r.gpu.delete(id)
	}
}

// draw_node draws the components of one node (not its children) through `m` (node -> window).
fn (mut r Renderer) draw_node(n &core.Node, m core.Affine2) {
	for c in n.components {
		if !c.enabled {
			continue
		}
		if c !is Sprite {
			r.flush_sprites() // everything but plain sprites draws through gg
		}
		if c is Sprite {
			r.draw_sprite(c, m)
		} else if c is Label {
			r.draw_label(c, m)
		} else if c is Panel {
			r.draw_panel(c, m)
		} else if c is ProgressBar {
			r.draw_progress(c, m)
		} else if c is TileMap {
			r.draw_tilemap(c, m)
		} else if c is TextInput {
			r.draw_text_input(c, m)
		} else if c is MeshDrawable {
			for mesh in c.meshes() {
				r.draw_mesh(mesh, m)
			}
		}
		if (r.debug || r.show_shapes) && c is DebugShape {
			r.flush_sprites()
			r.draw_outline(m, c.debug_outline(), c.debug_color())
		}
	}
	if r.debug {
		r.flush_sprites()
		p := m.position()
		r.ctx.draw_circle_filled(p.x, p.y, 3, gg.Color{255, 0, 255, 255})
		if t := n.get_component[UITransform]() {
			r.draw_quad_empty(m, t.rect(), gg.Color{0, 200, 255, 160})
		}
	}
}

// screen_bounds: the axis-aligned bounds of the node-space rect `rc` after the transform `m`.
fn screen_bounds(m core.Affine2, rc Rect) Rect {
	pts := quad_points(m, rc)
	mut x0, mut y0 := pts[0].x, pts[0].y
	mut x1, mut y1 := x0, y0
	for p in pts {
		x0 = if p.x < x0 { p.x } else { x0 }
		y0 = if p.y < y0 { p.y } else { y0 }
		x1 = if p.x > x1 { p.x } else { x1 }
		y1 = if p.y > y1 { p.y } else { y1 }
	}
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

fn quad_points(m core.Affine2, rc Rect) []core.Vec2 {
	return [m.apply(core.vec2(rc.x, rc.y)), m.apply(core.vec2(rc.x + rc.w, rc.y)),
		m.apply(core.vec2(rc.x + rc.w, rc.y + rc.h)), m.apply(core.vec2(rc.x, rc.y + rc.h))]
}

fn to_gg(c core.Color) gg.Color {
	return gg.Color{c.r, c.g, c.b, c.a}
}

// fill_quad fills a node-space rect; rounded corners only when the transform has no rotation/flip.
fn (mut r Renderer) fill_quad(m core.Affine2, rc Rect, radius f32, c core.Color) {
	if c.a == 0 || rc.w <= 0 || rc.h <= 0 {
		return
	}
	if radius > 0 && m.b == 0 && m.c == 0 && m.a > 0 && m.d > 0 {
		b := screen_bounds(m, rc)
		rad := radius * m.a
		r.ctx.draw_rounded_rect_filled(b.x, b.y, b.w, b.h, if rad * 2 > b.w || rad * 2 > b.h {
			if b.w < b.h { b.w / 2 } else { b.h / 2 }
		} else {
			rad
		}, to_gg(c))
	} else {
		pts := quad_points(m, rc)
		r.ctx.draw_convex_poly([pts[0].x, pts[0].y, pts[1].x, pts[1].y, pts[2].x, pts[2].y, pts[3].x,
			pts[3].y], to_gg(c))
	}
	r.draw_calls++
}

fn (mut r Renderer) draw_quad_empty(m core.Affine2, rc Rect, c gg.Color) {
	pts := quad_points(m, rc)
	r.ctx.draw_poly_empty([pts[0].x, pts[0].y, pts[1].x, pts[1].y, pts[2].x, pts[2].y, pts[3].x,
		pts[3].y], c)
}

fn (mut r Renderer) draw_outline(m core.Affine2, pts []core.Vec2, c core.Color) {
	if pts.len < 2 {
		return
	}
	mut prev := m.apply(pts[pts.len - 1])
	for p in pts {
		q := m.apply(p)
		r.ctx.draw_line(prev.x, prev.y, q.x, q.y, to_gg(c))
		prev = q
	}
}

fn (mut r Renderer) draw_panel(p &Panel, m core.Affine2) {
	t := p.node.get_component[UITransform]() or { return }
	rc := t.rect()
	r.fill_quad(m, rc, p.radius, p.color)
	if p.border_width <= 0 || p.border_color.a == 0 {
		return
	}
	col := to_gg(p.border_color)
	rounded := p.radius > 0 && m.b == 0 && m.c == 0 && m.a > 0 && m.d > 0
	for i in 0 .. p.border_width {
		inset := f32(i) + 0.5
		ri := Rect{rc.x + inset, rc.y + inset, rc.w - inset * 2, rc.h - inset * 2}
		if ri.w <= 0 || ri.h <= 0 {
			break
		}
		if rounded {
			b := screen_bounds(m, ri)
			r.ctx.draw_rounded_rect_empty(b.x, b.y, b.w, b.h, p.radius * m.a - inset, col)
		} else {
			r.draw_quad_empty(m, ri, col)
		}
	}
}

fn (mut r Renderer) draw_progress(p &ProgressBar, m core.Affine2) {
	t := p.node.get_component[UITransform]() or { return }
	rc := t.rect()
	if p.direction == 'radial' {
		r.fill_radial(m, p, rc, 1, p.back_color)
		r.fill_radial(m, p, rc, p.progress, p.fill_color)
		return
	}
	r.fill_quad(m, rc, p.radius, p.back_color)
	r.fill_quad(m, p.fill_rect(rc), p.radius, p.fill_color)
}

fn (mut r Renderer) fill_radial(m core.Affine2, p &ProgressBar, rc Rect, k f32, c core.Color) {
	if c.a == 0 {
		return
	}
	quads := p.radial_quads(rc, k)
	for q in quads {
		a := m.apply(q[0])
		b := m.apply(q[1])
		cc := m.apply(q[2])
		d := m.apply(q[3])
		// a pie's piece is a triangle: its two inner corners are the same point
		if q[2] == q[3] {
			r.ctx.draw_convex_poly([a.x, a.y, b.x, b.y, cc.x, cc.y], to_gg(c))
		} else {
			r.ctx.draw_convex_poly([a.x, a.y, b.x, b.y, cc.x, cc.y, d.x, d.y], to_gg(c))
		}
	}
	if quads.len > 0 {
		r.draw_calls++
	}
}

fn (mut r Renderer) draw_sprite(s &Sprite, m core.Affine2) {
	if s.tex == unsafe { nil } {
		return
	}
	if s.shader_data != unsafe { nil } {
		if pip := r.pipeline_for(s.shader_data) {
			r.flush_sprites()
			r.draw_sprite_shaded(s, m, pip)
			return
		}
	}
	mut img_id := 0
	mut ox := 0
	mut oy := 0
	if id, x, y := r.atlas_cached(s) {
		img_id, ox, oy = id, x, y
	} else if id, x, y := r.atlas_lookup(s.tex) {
		img_id, ox, oy = id, x, y
		mut ms := unsafe { s }
		ms.atlas_cache =
			AtlasCache{voidptr(r), r.atlas.gen, voidptr(s.tex), s.tex.version, id, x, y}
	} else {
		img := r.image_for(s.tex) or { return }
		img_id = img.id
	}
	if s.is_sliced_mode() {
		r.batch_sliced(s, m, img_id, ox, oy)
	} else {
		fx, fy, fw, fh := s.tex.frame_rect(s.frame)
		r.batch_sprite(s, m, img_id, fx + ox, fy + oy, fw, fh)
	}
	if r.debug {
		r.flush_sprites()
		x, y, w, h := s.local_rect()
		r.draw_quad_empty(m, Rect{x, y, w, h}, gg.Color{0, 255, 0, 160})
	}
}

// GgMeasure measures text with gg (see TextMeasurer).
struct GgMeasure {
	ctx    &gg.Context
	family string
}

fn (g GgMeasure) width(s string, size f32) f32 {
	g.ctx.set_text_cfg(size: int(size + 0.5), family: g.family)
	return g.ctx.text_width_f(s)
}

// label_layout lays out a label's text (wrapped / shrunk), recomputing only when something it depends on changed.
fn (r &Renderer) label_layout(l &Label) TextBlock {
	mut box := Rect{}
	if t := l.node.get_component[UITransform]() {
		box = t.rect()
	}
	family := font_family(l.font_data)
	key := '${l.text}|${l.size}|${l.wrap}|${l.shrink}|${l.line_spacing}|${box.w}|${box.h}|${family}'
	if key == l.layout_key {
		return l.layout
	}
	block := layout_text(l.text, l.size, l.line_spacing, l.wrap, l.shrink, if l.wrap || l.shrink {
		box.w
	} else {
		0
	}, if l.shrink { box.h } else { 0 }, 6, GgMeasure{r.ctx, family})
	mut ml := unsafe { l }
	ml.layout_key = key
	ml.layout = block
	return block
}

// rich_layout lays out a rich label (wrapped / shrunk), recomputing only when something it depends on changed.
fn (r &Renderer) rich_layout(l &Label) RichBlock {
	mut box := Rect{}
	if t := l.node.get_component[UITransform]() {
		box = t.rect()
	}
	family := font_family(l.font_data)
	key := '${l.text}|${l.size}|${l.wrap}|${l.shrink}|${l.line_spacing}|${box.w}|${box.h}|${family}'
	if key == l.rich_key {
		return l.rich_block
	}
	block := layout_rich_fit(parse_rich(l.text), l.size, l.line_spacing, l.wrap, l.shrink, box.w,
		box.h, 6, GgMeasure{r.ctx, family})
	mut ml := unsafe { l }
	ml.rich_key = key
	ml.rich_block = block
	return block
}

// draw_rich_label draws a label with BBCode: every piece in its own color / size, underlines and strikes as lines.
fn (mut r Renderer) draw_rich_label(l &Label, m core.Affine2) {
	block := r.rich_layout(l)
	sc := m.scale()
	k := if sc.y < 0 { -sc.y } else { sc.y }
	anchor := l.text_point()
	top := match l.valign {
		'middle' { anchor.y - block.height / 2 }
		'bottom' { anchor.y - block.height }
		else { anchor.y }
	}

	family := font_family(l.font_data)
	measure := GgMeasure{r.ctx, family}
	mut y := top
	for li, line in block.lines {
		x0 := match l.align {
			'center' { anchor.x - line.width / 2 }
			'right' { anchor.x - line.width }
			else { anchor.x }
		}

		for pc in line.pieces {
			text := pc.text.trim_right(' ')
			if text == '' {
				continue
			}
			mut col := if pc.style.has_color { pc.style.color } else { l.color }
			col = core.Color{col.r, col.g, col.b, u8(u32(col.a) * l.color.a / 255)}
			py := y + (line.size - pc.size) // bottoms of the pieces line up
			p := m.apply(core.vec2(x0 + pc.x, py))
			cfg := gg.TextCfg{
				size:           int(pc.size * k + 0.5)
				color:          to_gg(col)
				align:          .left
				vertical_align: .top
				family:         family
			}
			r.draw_text_fx(l, p, text, cfg, k)
			if pc.style.bold { // heavier: the same text again a pixel to the right
				r.ctx.draw_text(int(p.x) + 1, int(p.y), text, cfg)
			}
			w := measure.width(text, pc.size)
			if pc.style.underline || pc.style.strike {
				thick := math.max(pc.size * k / 14, f32(1))
				a := m.apply(core.vec2(x0 + pc.x, py))
				b := m.apply(core.vec2(x0 + pc.x + w, py))
				if pc.style.underline {
					r.ctx.draw_rect_filled(a.x, a.y + pc.size * k * 0.98, b.x - a.x, thick,
						to_gg(col))
				}
				if pc.style.strike {
					r.ctx.draw_rect_filled(a.x, a.y + pc.size * k * 0.55, b.x - a.x, thick,
						to_gg(col))
				}
			}
		}
		y += block.line_height[li]
	}
}

fn (mut r Renderer) draw_label(l &Label, m core.Affine2) {
	if l.text == '' {
		return
	}
	if l.rich {
		r.draw_rich_label(l, m)
		return
	}
	sc := m.scale()
	k := if sc.y < 0 { -sc.y } else { sc.y }
	align := match l.align {
		'center' { gg.HorizontalAlign.center }
		'right' { gg.HorizontalAlign.right }
		else { gg.HorizontalAlign.left }
	}

	family := font_family(l.font_data)
	anchor := l.text_point()
	if !l.wrap && !l.shrink && !l.text.contains('\n') {
		// one line: gg aligns it vertically itself
		valign := match l.valign {
			'middle' { gg.VerticalAlign.middle }
			'bottom' { gg.VerticalAlign.bottom }
			else { gg.VerticalAlign.top }
		}

		p := m.apply(anchor)
		r.draw_text_fx(l, p, l.text, gg.TextCfg{
			size:           int(f32(l.size) * k)
			color:          to_gg(l.color)
			align:          align
			vertical_align: valign
			family:         family
		}, k)
		return
	}
	block := r.label_layout(l)
	top := match l.valign {
		'middle' { anchor.y - block.height() / 2 }
		'bottom' { anchor.y - block.height() }
		else { anchor.y }
	}

	cfg := gg.TextCfg{
		size:           int(block.size * k)
		color:          to_gg(l.color)
		align:          align
		vertical_align: .top
		family:         family
	}
	for i, line in block.lines {
		if line == '' {
			continue
		}
		r.draw_text_fx(l, m.apply(core.vec2(anchor.x, top + i * block.line_height)), line, cfg, k)
	}
}

// draw_text_f draws text at a fractional position: gg.draw_text snaps to whole logical pixels (2 device
// pixels on a retina screen), which makes offset copies (outline, shadow) look stair-stepped.
fn (r &Renderer) draw_text_f(x f32, y f32, text string, cfg gg.TextCfg) {
	$if macos {
		if r.ctx.native_rendering {
			r.ctx.draw_text(int(x + 0.5), int(y + 0.5), text, cfg)
			return
		}
	}
	if !r.ctx.font_inited {
		return
	}
	r.ctx.set_text_cfg(cfg)
	scale := if r.ctx.ft.scale == 0 { f32(1) } else { r.ctx.ft.scale }
	r.ctx.ft.fons.draw_text(x * scale, y * scale, text)
}

// draw_text_fx draws one line with the label's outline and shadow under it (`k` = node scale, for offsets).
// Every copy (shadow, outline ring, text) goes into r.text_copies and they are drawn together in one batch.
fn (mut r Renderer) draw_text_fx(l &Label, p core.Vec2, text string, cfg gg.TextCfg, k f32) {
	mut t := &r.text_copies
	t.n = 0
	if l.shadow_color.a > 0 && l.color.a > 0 {
		// Soft shadow: a core copy plus four slightly spread, fainter ones, so the edge feathers instead of
		// looking like a hard duplicate. Follows the label's own alpha so fades take the shadow along.
		o := l.shadow_offset.mul(k)
		sa := f32(l.shadow_color.a) * f32(l.color.a) / 255
		spread := math.max(k * 0.9, f32(0.75))
		for i in 0 .. 5 {
			mut dx := f32(0)
			mut dy := f32(0)
			mut a := sa * 0.55
			if i > 0 {
				dx = shadow_dirs[i - 1].x * spread
				dy = shadow_dirs[i - 1].y * spread
				a = sa * 0.22
			}
			sc := gg.Color{l.shadow_color.r, l.shadow_color.g, l.shadow_color.b, u8(a + 0.5)}
			t.add(o.x + dx, o.y + dy, sc)
		}
	}
	if l.outline_color.a > 0 && l.outline_width > 0 && l.color.a > 0 {
		oa := u8(f32(l.outline_color.a) * f32(l.color.a) / 255.0 + 0.5)
		if oa > 0 {
			w := l.outline_width * k
			oc := gg.Color{l.outline_color.r, l.outline_color.g, l.outline_color.b, oa}
			scale := if r.ctx.ft.scale <= 0 { f32(1) } else { r.ctx.ft.scale }
			plan := outline_plan(w * scale, f32(cfg.size) * scale)
			for ring in 1 .. plan.rings + 1 {
				n := plan.samples[ring - 1]
				rad := w * f32(ring) / f32(plan.rings)
				ang_offset := f32(ring) * 0.35
				for i in 0 .. n {
					ang := f32(2 * math.pi) * f32(i) / f32(n) + ang_offset
					t.add(math.cosf(ang) * rad, math.sinf(ang) * rad, oc)
				}
			}
		}
	}
	t.add(0, 0, cfg.color)
	r.draw_text_copies(p, text, cfg, t)
}

// draw_text_input draws the field's text (or placeholder) and caret, clipped to its box and scrolled so the
// caret stays visible.
fn (mut r Renderer) draw_text_input(t &TextInput, m core.Affine2) {
	tr := t.node.get_component[UITransform]() or { return }
	rc := tr.rect()
	sc := m.scale()
	k := if sc.y < 0 { -sc.y } else { sc.y }
	family := font_family(t.font_data)
	meas := GgMeasure{r.ctx, family}
	shown := t.shown()
	runes := shown.runes()
	ci := if t.caret < 0 {
		0
	} else if t.caret > runes.len {
		runes.len
	} else {
		t.caret
	}
	caret_x := meas.width(runes[..ci].string(), t.size)
	text_w := meas.width(shown, t.size)
	mut mt := unsafe { t }
	scroll := mt.update_scroll(caret_x, text_w, rc.w - 2 * t.padding)

	old := r.clip
	r.clip = old.intersect(screen_bounds(m, rc))
	r.set_scissor(r.clip)
	mid := rc.y + rc.h / 2
	x0 := rc.x + t.padding - scroll
	p := m.apply(core.vec2(x0, mid))
	empty := shown == ''
	if !empty || t.placeholder != '' {
		r.ctx.draw_text(int(p.x), int(p.y), if empty { t.placeholder } else { shown },
			size:           int(f32(t.size) * k)
			color:          to_gg(if empty { t.placeholder_color } else { t.color })
			vertical_align: .middle
			family:         family
		)
		r.draw_calls++
	}
	if t.caret_visible() {
		cx := if empty { rc.x + t.padding } else { x0 + caret_x }
		half := f32(t.size) * 0.55
		r.fill_quad(m, Rect{cx, mid - half, 1.5, half * 2}, 0, t.caret_color)
	}
	r.clip = old
	r.set_scissor(old)
}

// outline_plan: how many offset copies of the text each ring of an outline draws (one entry per ring, innermost
// first), for an outline `w_dev` device pixels wide around text `font_dev` device pixels tall.
//
// The outline is the text drawn again at points on circles around it, so the copies must sit close enough that
// they overlap into a solid band. They are glyphs, not 1 px dots: neighbouring copies only need to be closer than
// a glyph stroke (about 12 % of the font size even in a light weight). Spacing them 1 device pixel apart, as
// this did before, drew a thick outline up to 256 times per label every frame, which alone took 30+ ms per
// frame on a low-end phone. Rings and samples stay capped so the cost is bounded whatever the width.
// A fixed-size result: this runs for every outlined label every frame, so it must not allocate.
pub struct OutlinePlan {
pub mut:
	rings   int
	samples [max_outline_rings]int
}

pub fn outline_plan(w_dev f32, font_dev f32) OutlinePlan {
	mut plan := OutlinePlan{}
	if w_dev <= 0 {
		return plan
	}
	// half a stroke between copies keeps the band solid and the outer edge smooth (its scallops stay well under
	// a pixel deep); never under 1 px, the old (exact) spacing, for tiny text
	stroke := font_dev * 0.12
	spacing := if stroke * 0.5 > 1 { stroke * 0.5 } else { f32(1) }
	mut rings := int(math.ceil(f64(w_dev / spacing)))
	rings = if rings < 1 {
		1
	} else if rings > max_outline_rings {
		max_outline_rings
	} else {
		rings
	}
	plan.rings = rings
	for ring in 1 .. rings + 1 {
		rad := w_dev * f32(ring) / f32(rings)
		mut n := int(math.ceil(f64(2.0 * math.pi * rad / spacing)))
		n = if n < 8 {
			8
		} else if n > max_outline_samples {
			max_outline_samples
		} else {
			n
		}
		plan.samples[ring - 1] = n
	}
	return plan
}

const max_outline_rings = 3
const max_outline_samples = 16

const shadow_dirs = [core.vec2(-1, 0), core.vec2(1, 0), core.vec2(0, -1), core.vec2(0, 1)]

// image_for uploads the texture to the GPU on first use, and re-uploads it when the file changes (hot reload).
fn (mut r Renderer) image_for(t &assets.Texture) ?gg.Image {
	if g := r.gpu[t.id] {
		if g.version == t.version {
			return g.img
		}
		r.release_gpu(t.id)
	}
	// decoded by velo (not gg.create_image, which keeps the pixels in its cache, in the GC heap, for good) and
	// freed as soon as the GPU has them
	decoded := decode_image(t.path) or {
		eprintln('[render] cannot create image ${t.path}: ${err}')
		return none
	}
	r.adopt_image(t, decoded)
	g := r.gpu[t.id] or { return none }
	return g.img
}
