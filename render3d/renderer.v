module render3d

import math
import os
import sokol.gfx
import velo.core
import velo.assets
import velo.model3d

// Renderer3D draws the 3D components of a scene (Camera3D, lights, MeshRenderer3D, SkinnedModel3D, Particles3D,
// Trail3D) into the current render pass. velo.app calls it between the 2D world and the 2D HUD (see install),
// so 2D sprites outside a Canvas are a backdrop and Canvas nodes (UI) draw on top.
@[heap]
pub struct Renderer3D {
mut:
	gpu   Gpu
	db    &assets.AssetDatabase = unsafe { nil }
	items []DrawItem
	solid []SolidKey // the draw order of the opaque items (see sort_solid)
	runs  []Run      // `solid` cut into what draws together (see instancing.v)
	instances []Instance
	lights Lights    // what gather found in the scene, besides the items
	// The items and lights were gathered by prepare for this scene: draw_view uses them instead of walking again.
	gathered &core.Scene = unsafe { nil }
	bb    map[string][]BVertex // billboard groups: '<image key>|<blend>' -> vertices
	order []string             // billboard groups in first-use order
	fs    []f32 // fragment shader uniforms of the next draw
	vs    []f32 // vertex shader uniforms, room for a skinned mesh
	vp    core.Mat4
	cam   &Camera3D = unsafe { nil }
	right core.Vec3
	up    core.Vec3
	time  f32
	// The sun's shadow map of this frame (see prepare): set when it was rendered, read by setup_fs.
	shadow_on     bool
	reflect_on bool // the sky atlas holds this scene's sky (see reflection.v)
	shadow_vp     core.Mat4 // world -> shadow map (u, v, depth 0..1)
	shadow_params [4]f32    // strength, depth bias, normal offset (meters), 1 / map size
	sky           &Skybox3D = unsafe { nil } // the first active Skybox3D of this frame
	post          &PostProcess3D = unsafe { nil } // the first active PostProcess3D of this frame
	shocks        []&Shockwave3D // the active ones of this frame
	plain_post    PostProcess3D = PostProcess3D{ tonemap: 'none' } // for shock waves without a PostProcess3D
	post_on       bool // the world is already drawn into the scene target (see post.v)
	bloom_on bool // and the glow in Gpu.bloom[0] belongs to it
pub mut:
	draw_calls int
	triangles  int
	// Shadow map pass of the same frame (counted apart from draw_calls / triangles).
	shadow_draw_calls int
	shadow_triangles  int
	shadow_casters    int
	// Meshes and skinned models outside the camera's view are skipped (see culling.v); `culled` counts them.
	culling bool = true
	culled  int
	// Opaque meshes that differ only in place and color are drawn together (see instancing.v). `instanced` counts the
	// meshes drawn that way in the main pass, each as one of many in a draw call.
	instancing bool = true
	instanced  int
	// Background drawn by the 3D pass: clear to the fog color instead of the app's background.
	clear_to_fog bool = true
	aspect       f32 = 1 // width / height of the view being drawn
	space ColorSpace // of the view being drawn
}

enum ItemKind {
	mesh
	skinned
	particles
	trail
	terrain
}

struct DrawItem {
	kind  ItemKind
	node  &core.Node
	world core.Mat4
	comp  voidptr
	blend Blend
	// Bounding sphere in world space (see item_sphere); sized = false when the size is not known.
	center core.Vec3
	radius f32
	sized  bool
mut:
	dist f32 // from the eye to the node
	// The point lights that shine on it: indices into Lights.points, in rising order (see pick_lights).
	lights [max_point_lights]int
	lit_by int
}

// SolidKey — where an opaque item comes in the draw order.
struct SolidKey {
	band  int // distance from the eye, in steps that double every two bands
	state u64 // items with the same pipeline, mesh and texture have the same value
	index int // in Renderer3D.items
}

// band_around: the band of things the eye is inside of (the ground, a room) or whose size is not known.
const band_around = 1000

fn compare_solid(a &SolidKey, b &SolidKey) int {
	if a.band != b.band {
		return if a.band < b.band { -1 } else { 1 }
	}
	if a.state != b.state {
		return if a.state < b.state { -1 } else { 1 }
	}
	return a.index - b.index
}

// sort_solid orders the opaque items: near ones first, so the depth test rejects what they hide before it is shaded;
// at about the same distance, items that share their GPU state follow each other. The ground comes last.
fn (mut r Renderer3D) sort_solid(eye core.Vec3) {
	r.solid.clear()
	for i, it in r.items {
		if it.blend != .opaque || it.kind !in [.mesh, .skinned, .terrain] {
			continue
		}
		mut band := band_around
		if it.sized {
			d := it.center.distance(eye) - it.radius
			if d > 0 {
				band = int(2 * math.log2(1 + d))
			}
		}
		r.solid << SolidKey{
			band:  band
			state: item_state(it)
			index: i
		}
	}
	r.solid.sort_with_compare(compare_solid)
}

fn item_state(it DrawItem) u64 {
	match it.kind {
		.mesh {
			c := unsafe { &MeshRenderer3D(it.comp) }
			cull := if c.double_sided { u64(1) } else { u64(0) }
			return (cull << 62) | (look_state(it) >> 2)
		}
		.skinned {
			c := unsafe { &SkinnedModel3D(it.comp) }
			return (u64(1) << 63) | (u64(voidptr(c.data)) >> 2)
		}
		else {
			return 0
		}
	}
}

pub fn new_renderer(db &assets.AssetDatabase) &Renderer3D {
	return &Renderer3D{
		db: unsafe { db }
	}
}

// ViewOptions — where and how draw_view renders: a viewport inside the framebuffer and, for tools such as the
// editor's scene view, a camera of its own and a ground grid.
pub struct ViewOptions {
pub:
	// Viewport in framebuffer pixels, origin top-left.
	x      int
	y      int
	width  int
	height int
	// Framebuffer size, restored as the viewport afterwards (0 = width/height).
	fb_width  int
	fb_height int
	// Render through this camera instead of the scene's first active Camera3D. Its view, projection and eye must
	// already be set (compute is not called).
	camera &Camera3D = unsafe { nil }
	// A ground grid on y = 0 with the x (red) and z (blue) axes, every `grid_step` world units.
	grid      bool
	grid_step f32 = 1
}

// prepare renders what the 3D pass samples, before the frame's render pass begins (a pass cannot be nested):
// the sun's shadow map and, with a PostProcess3D in the scene, the world itself. velo.app calls it through
// App.world_prepass; without it (the editor's scene view) a frame has no real shadows and no post-processing.
pub fn (mut r Renderer3D) prepare(scene &core.Scene, width int, height int) {
	r.post_on = false
	r.shadow_on = false
	r.reflect_on = false
	r.gathered = unsafe { nil }
	if scene == unsafe { nil } || width <= 0 || height <= 0 {
		return
	}
	r.gather(scene)
	r.gathered = unsafe { scene }
	r.render_shadow_map(width, height)
	r.render_sky_map()
	r.render_scene_target(scene, width, height)
}

// gather walks the scene once and notes what there is to draw, the lights, the camera, the sky and the post-processing.
fn (mut r Renderer3D) gather(scene &core.Scene) {
	r.items.clear()
	r.cam = unsafe { nil }
	r.sky = unsafe { nil }
	r.post = unsafe { nil }
	r.shocks.clear()
	r.lights = Lights{
		points: r.lights.points
		sun:    DirectionalLight3D{
			intensity: 0
		}
	}
	r.lights.points.clear()
	r.collect(scene.root, core.Mat4.identity())
	if r.post == unsafe { nil } && r.shocks.len > 0 {
		r.post = &r.plain_post
	}
}

fn (mut r Renderer3D) render_shadow_map(width int, height int) {
	r.shadow_draw_calls = 0
	r.shadow_triangles = 0
	r.shadow_casters = 0
	sun := r.lights.sun
	if !r.lights.has_sun || !sun.shadows || sun.intensity <= 0 || r.cam == unsafe { nil } {
		return
	}
	if !r.gpu.init() {
		return
	}
	mut casters := []DrawItem{}
	for it in r.items {
		if it.blend == .opaque && r.casts_shadow(it) {
			casters << it
		}
	}
	if casters.len == 0 {
		return
	}
	size := if sun.shadow_resolution < 256 { 256 } else if sun.shadow_resolution > 4096 { 4096 } else { sun.shadow_resolution }
	if !r.gpu.ensure_shadow_map(size) {
		return
	}
	mut cam := r.cam
	aspect := f32(width) / f32(height)
	cam.compute(aspect)
	// a sphere around the part of the view frustum that gets shadows, so the map does not turn with the camera
	near := cam.near
	far := f32(math.max(near + 1, math.min(cam.far, sun.shadow_distance)))
	th := f32(math.tan(cam.fov * math.pi / 360))
	inv := cam.view.inverse()
	mut corners := []core.Vec3{cap: 8}
	for z in [near, far] {
		hh := z * th
		hw := hh * aspect
		for sy in [f32(-1), 1] {
			for sx in [f32(-1), 1] {
				corners << inv.transform_point(core.vec3(sx * hw, sy * hh, -z))
			}
		}
	}
	mut center := core.vec3(0, 0, 0)
	for c in corners {
		center = center + c
	}
	center = center.mul(1.0 / f32(corners.len))
	mut radius := f32(0)
	for c in corners {
		radius = f32(math.max(radius, c.distance(center)))
	}
	radius = f32(math.ceil(radius))
	dir := sun.direction.normalized()
	back := radius * 2
	view := core.Mat4.look_at(center - dir.mul(back), center, core.vec3(0, 1, 0))
	// snap the window to whole texels, so shadow edges do not crawl while the camera moves
	texel := 2 * radius / f32(size)
	cl := view.transform_point(center)
	cx := f32(math.round(cl.x / texel)) * texel
	cy := f32(math.round(cl.y / texel)) * texel
	zfar := back + radius * 1.2
	mut proj := core.Mat4.ortho(cx - radius, cx + radius, cy - radius, cy + radius, 0.1, zfar)
	metal := r.gpu.lang == .msl
	if metal {
		mut fix := core.Mat4.identity()
		fix.m[10] = 0.5
		fix.m[14] = 0.5
		proj = fix * proj
	}
	light_vp := proj * view
	// only the casters that can land in the map's window (the rest of the world is far from the camera)
	if r.culling {
		vf := frustum_of(cam.projection * cam.view)
		casters = casters.filter(in_shadow_window(it, view, cx, cy, radius)
			&& casts_into_view(it, &vf, dir))
	}
	r.shadow_casters = casters.len
	// world -> (u, v, depth): the texture's v runs the other way on Metal, and its depth is already 0..1
	mut bias := core.Mat4.identity()
	bias.m[0] = 0.5
	bias.m[5] = if metal { f32(-0.5) } else { f32(0.5) }
	bias.m[10] = if metal { f32(1) } else { f32(0.5) }
	bias.m[12] = 0.5
	bias.m[13] = 0.5
	bias.m[14] = if metal { f32(0) } else { f32(0.5) }
	r.shadow_vp = bias * light_vp
	strength := if sun.shadow_strength < 0 {
		f32(0)
	} else if sun.shadow_strength > 1 {
		f32(1)
	} else {
		sun.shadow_strength
	}
	bias_m := if sun.shadow_bias > 0 { sun.shadow_bias } else { f32(0) }
	r.shadow_params = [strength, bias_m / zfar, texel * 1.5, f32(1) / f32(size)]!
	// render the casters' depth
	mut pass := gfx.Pass{}
	pass.attachments = r.gpu.shadow.atts
	pass.action.colors[0] = gfx.ColorAttachmentAction{
		load_action: .clear
		clear_value: gfx.Color{1, 1, 1, 1}
	}
	pass.action.depth = gfx.DepthAttachmentAction{
		load_action: .clear
		clear_value: 1
	}
	pass.label = c'velo3d-shadow-pass'
	gfx.begin_pass(&pass)
	gfx.apply_viewport(0, 0, size, size, true)
	gfx.apply_scissor_rect(0, 0, size, size, true)
	r.sort_casters(casters)
	r.plan_runs(casters, true)
	base := r.gpu.upload_instances(r.instances)
	for run in r.runs {
		r.draw_shadow_item(casters[r.solid[run.first].index], light_vp, copies_of(run, base))
	}
	gfx.end_pass()
	r.shadow_on = true
}

fn (r &Renderer3D) casts_shadow(it DrawItem) bool {
	match it.kind {
		.mesh {
			c := unsafe { &MeshRenderer3D(it.comp) }
			return c.cast_shadow
		}
		.skinned {
			c := unsafe { &SkinnedModel3D(it.comp) }
			return c.cast_shadow && c.data != unsafe { nil }
		}
		.terrain {
			c := unsafe { &Terrain3D(it.comp) }
			return c.cast_shadow
		}
		else {
			return false
		}
	}
}

fn (mut r Renderer3D) draw_shadow_item(it DrawItem, light_vp core.Mat4, copies Copies) {
	match it.kind {
		.mesh {
			c := unsafe { &MeshRenderer3D(it.comp) }
			if c.model_data != unsafe { nil } {
				for gm in r.gpu.model(c.model_data).meshes {
					r.draw_shadow_mesh(gm, it.world, light_vp, []core.Mat4{}, copies)
				}
			} else if gm := r.primitive_mesh(c) {
				r.draw_shadow_mesh(gm, it.world, light_vp, []core.Mat4{}, copies)
			}
		}
		.skinned {
			s := unsafe { &SkinnedModel3D(it.comp) }
			for gm in r.gpu.model(s.data).meshes {
				r.draw_shadow_mesh(gm, it.world, light_vp, if gm.skinned {
					s.skin
				} else {
					[]core.Mat4{}
				}, Copies{})
			}
		}
		.terrain {
			t := unsafe { &Terrain3D(it.comp) }
			gm := r.gpu.mesh_for('terrain:${voidptr(t.model)}', &t.model.meshes[0])
			r.draw_shadow_mesh(gm, terrain_world(it.world), light_vp, []core.Mat4{}, Copies{})
		}
		else {}
	}
}

fn (mut r Renderer3D) draw_shadow_mesh(gm GpuMesh, world core.Mat4, light_vp core.Mat4, skin []core.Mat4, copies Copies) {
	if gm.count == 0 {
		return
	}
	skinned := gm.skinned && skin.len > 0
	many := copies.count > 1
	gfx.apply_pipeline(r.gpu.pipeline(if many { 7 } else if skinned { 4 } else { 3 }, .opaque, false))
	mut b := gfx.Bindings{}
	b.vertex_buffers[0] = gm.vbuf
	b.index_buffer = gm.ibuf
	if many {
		b.vertex_buffers[1] = r.gpu.inst_buf
		b.vertex_buffer_offsets[1] = copies.offset
	}
	gfx.apply_bindings(&b)
	slots := r.fill_vs(light_vp, world, mesh_kind(many, skinned), skin)
	gfx.apply_uniforms(.vs, 0, &gfx.Range{
		ptr:  r.vs.data
		size: uint(slots * 16)
	})
	gfx.draw(0, gm.count, copies.count)
	r.shadow_draw_calls++
	r.shadow_triangles += gm.count / 3 * copies.count
}

// draw renders the scene's 3D world into the current pass, `width` x `height` pixels.
pub fn (mut r Renderer3D) draw(scene &core.Scene, width int, height int) {
	if r.post_on {
		r.draw_post(width, height)
		r.post_on = false
		return
	}
	r.draw_view(scene, ViewOptions{
		width:  width
		height: height
	})
}

// draw_view renders the scene's 3D world into a viewport of the current pass (see ViewOptions).
pub fn (mut r Renderer3D) draw_view(scene &core.Scene, opts ViewOptions) {
	r.draw_calls = 0
	r.triangles = 0
	width, height := opts.width, opts.height
	fb_w := if opts.fb_width > 0 { opts.fb_width } else { width }
	fb_h := if opts.fb_height > 0 { opts.fb_height } else { height }
	if scene == unsafe { nil } || width <= 0 || height <= 0 {
		return
	}
	if voidptr(r.gathered) != voidptr(scene) {
		r.gather(scene)
	}
	r.gathered = unsafe { nil } // used up: culling below drops items
	env, sun := r.lights.env, r.lights.sun
	if opts.camera != unsafe { nil } {
		r.cam = opts.camera
	}
	if r.cam == unsafe { nil } {
		return
	}
	if !r.gpu.init() {
		return
	}
	r.time = f32(scene.time)
	r.space = r.color_space(env.linear_light)
	mut cam := r.cam
	if opts.camera == unsafe { nil } {
		cam.compute(f32(width) / f32(height))
	}
	mut proj := cam.projection
	if r.gpu.lang == .msl {
		// Metal clips depth to 0..1, the projection is made for OpenGL's -1..1
		mut fix := core.Mat4.identity()
		fix.m[10] = 0.5
		fix.m[14] = 0.5
		proj = fix * proj
	}
	r.vp = proj * cam.view
	r.aspect = f32(width) / f32(height)
	r.culled = r.cull_to_view(cam.projection * cam.view)
	for mut it in r.items {
		it.dist = it.world.translation_part().distance(cam.eye)
		r.pick_lights(mut it)
	}
	r.sort_solid(cam.eye)
	r.plan_runs(r.items, false)
	base := r.gpu.upload_instances(r.instances)
	r.instanced = r.instances.len
	inv := cam.view.inverse()
	r.right = inv.axis(0).normalized()
	r.up = inv.axis(1).normalized()
	gfx.apply_viewport(opts.x, opts.y, width, height, true)
	gfx.apply_scissor_rect(opts.x, opts.y, width, height, true)
	r.setup_fs(env, sun, r.lights.has_sun)
	// opaque first, then the sky where nothing covers it, the blob shadows, and transparent things far to near
	for run in r.runs {
		r.draw_item(r.items[r.solid[run.first].index], copies_of(run, base))
	}
	if r.clear_to_fog {
		if r.sky != unsafe { nil } {
			r.draw_sky(sun.direction.normalized().neg())
		} else {
			r.draw_background(env)
		}
	}
	r.bb.clear()
	r.order.clear()
	for it in r.items {
		r.add_shadow(it)
	}
	if opts.grid {
		r.add_grid(if opts.grid_step > 0 { opts.grid_step } else { f32(1) })
	}
	r.flush_billboards()
	mut trans := r.items.filter(it.kind != .terrain
		&& (it.blend != .opaque || it.kind == .particles || it.kind == .trail))
	trans.sort(a.dist > b.dist)
	for it in trans {
		match it.kind {
			.mesh, .skinned {
				r.flush_billboards()
				r.draw_item(it, Copies{})
			}
			.particles {
				r.add_particles(it)
			}
			.trail {
				r.add_trail(it)
			}
			.terrain {}
		}
	}
	r.flush_billboards()
	r.shadow_on = false
	gfx.apply_viewport(0, 0, fb_w, fb_h, true)
	gfx.apply_scissor_rect(0, 0, fb_w, fb_h, true)
}

// add_grid: lines on the ground around the point the camera looks at, thin quads about a pixel wide that fade
// with the distance; every 10th line is brighter, the x and z axes are red and blue.
fn (mut r Renderer3D) add_grid(step f32) {
	eye := r.cam.eye
	fwd := r.cam.view.inverse().axis(2).neg().normalized()
	// where the view direction meets the ground (or below the eye when looking up)
	mut center := core.vec3(eye.x, 0, eye.z)
	if fwd.y < -0.01 {
		t := -eye.y / fwd.y
		if t > 0 && t < 2000 {
			center = eye + fwd.mul(t)
		}
	}
	reach := f32(math.max(f32(math.abs(eye.y)) * 6, step * 30))
	lines := int(math.min(reach / step, 60))
	extent := f32(lines) * step
	cx := f32(math.round(center.x / step)) * step
	cz := f32(math.round(center.z / step)) * step
	key := r.group('shape:white', .alpha)
	y := f32(0.002)
	seg := extent / 12
	for i in -lines .. lines + 1 {
		for axis in 0 .. 2 {
			fixed := (if axis == 0 { cz } else { cx }) + f32(i) * step
			idx := int(math.round(fixed / step))
			is_axis := idx == 0
			major := idx % 10 == 0
			base := if is_axis { f32(0.9) } else if major { f32(0.32) } else { f32(0.14) }
			col := if is_axis && axis == 0 {
				core.rgba(220, 70, 70, 255) // the x axis (z = 0)
			} else if is_axis {
				core.rgba(70, 110, 230, 255) // the z axis (x = 0)
			} else {
				core.rgba(200, 200, 210, 255)
			}
			start := (if axis == 0 { cx } else { cz }) - extent
			for k in 0 .. 24 {
				a := start + f32(k) * seg
				b := a + seg
				mid := if axis == 0 {
					core.vec3((a + b) / 2, y, fixed)
				} else {
					core.vec3(fixed, y, (a + b) / 2)
				}
				d := mid.distance(eye)
				fade := 1 - mid.distance(core.vec3(cx, 0, cz)) / extent
				if fade <= 0 {
					continue
				}
				hw := f32(math.max(d * 0.0011, 0.0015)) * if is_axis { f32(1.6) } else { f32(1) }
				c := pack_color(core.rgba(col.r, col.g, col.b, u8(255 * base * fade)))
				if axis == 0 {
					r.push_quad(key, core.vec3(a, y, fixed + hw), core.vec3(b, y, fixed + hw),
						core.vec3(b, y, fixed - hw), core.vec3(a, y, fixed - hw), c)
				} else {
					r.push_quad(key, core.vec3(fixed - hw, y, a), core.vec3(fixed + hw, y, a),
						core.vec3(fixed + hw, y, b), core.vec3(fixed - hw, y, b), c)
				}
			}
		}
	}
}

// Lights — the lights and the environment gather found in the tree.
struct Lights {
mut:
	env     Environment3D
	sun     DirectionalLight3D
	has_sun bool
	points  []LightPoint
}

// collect notes the components of `n` and its children; `parent` is the world matrix of the node above.
fn (mut r Renderer3D) collect(n &core.Node, parent core.Mat4) {
	if !n.active {
		return
	}
	mut world := parent
	for c in n.components {
		if c is Transform3D {
			world = parent * c.local_matrix()
			break
		}
	}
	for c in n.components {
		if !c.enabled {
			continue
		}
		if c is MeshRenderer3D {
			r.add_item(.mesh, blend_from(c.blend), n, voidptr(c), world)
		} else if c is SkinnedModel3D {
			r.add_item(.skinned, .opaque, n, voidptr(c), world)
		} else if c is Particles3D {
			r.add_item(.particles, if c.additive { Blend.additive } else { Blend.alpha }, n,
				voidptr(c), world)
		} else if c is Trail3D {
			r.add_item(.trail, if c.additive { Blend.additive } else { Blend.alpha }, n, voidptr(c),
				world)
		} else if c is Terrain3D {
			if c.model != unsafe { nil } {
				r.add_item(.terrain, .opaque, n, voidptr(c), world)
			}
		} else if c is PointLight3D {
			if c.range > 0 && c.intensity > 0 {
				r.lights.points << c.light_point(world.translation_part())
			}
		} else if c is Environment3D {
			r.lights.env = *c
		} else if c is DirectionalLight3D {
			if !r.lights.has_sun {
				r.lights.sun = *c
				r.lights.has_sun = true
			}
		} else if c is Camera3D {
			if r.cam == unsafe { nil } {
				r.cam = unsafe { &Camera3D(voidptr(c)) }
			}
		} else if c is Skybox3D {
			if r.sky == unsafe { nil } {
				r.sky = unsafe { &Skybox3D(voidptr(c)) }
			}
		} else if c is PostProcess3D {
			if r.post == unsafe { nil } {
				r.post = unsafe { &PostProcess3D(voidptr(c)) }
			}
		} else if c is Shockwave3D {
			r.shocks << unsafe { &Shockwave3D(voidptr(c)) }
		}
	}
	for ch in n.children {
		r.collect(ch, world)
	}
}

fn (mut r Renderer3D) add_item(kind ItemKind, blend Blend, n &core.Node, comp voidptr, world core.Mat4) {
	center, radius, sized := item_sphere(kind, comp, world)
	r.items << DrawItem{
		kind:   kind
		node:   n
		world:  world
		comp:   comp
		blend:  blend
		center: center
		radius: radius
		sized:  sized
	}
}

fn read_file_bytes(path string) []u8 {
	return os.read_bytes(path) or { []u8{} }
}

fn color4(c core.Color, k f32) [4]f32 {
	return [f32(c.r) / 255 * k, f32(c.g) / 255 * k, f32(c.b) / 255 * k, f32(c.a) / 255]!
}

fn (mut r Renderer3D) set_fs(slot int, v [4]f32) {
	r.fs[slot * 4] = v[0]
	r.fs[slot * 4 + 1] = v[1]
	r.fs[slot * 4 + 2] = v[2]
	r.fs[slot * 4 + 3] = v[3]
}

fn (mut r Renderer3D) setup_fs(env Environment3D, sun DirectionalLight3D, has_sun bool) {
	if r.fs.len != fs_slots * 4 {
		r.fs = []f32{len: fs_slots * 4}
	}
	for i in 0 .. r.fs.len {
		r.fs[i] = 0
	}
	d := sun.direction.normalized().neg()
	r.set_fs(fs_sun_dir, [d.x, d.y, d.z, f32(int(r.space))]!)
	r.set_fs(fs_sun_color, r.rgba(sun.color, if has_sun { sun.intensity } else { 0 }))
	r.set_fs(fs_sky, r.rgba(env.sky, env.ambient))
	r.set_fs(fs_ground, r.rgba(env.ground, env.ambient))
	eye := r.cam.eye
	r.set_fs(fs_camera, [eye.x, eye.y, eye.z, env.fog_density]!)
	fog := r.rgba(env.fog_color, 1)
	r.set_fs(fs_fog, [fog[0], fog[1], fog[2], 0]!)
	if r.reflect_on {
		m := r.rgba(r.sky.tint, (if r.sky.brightness > 0 { r.sky.brightness } else { f32(1) }) * r.sky.reflections)
		r.set_fs(fs_reflect, [m[0], m[1], m[2], r.sky.rotation / 360]!)
	}
	if r.shadow_on {
		r.set_fs(fs_shadow, r.shadow_params)
		for i in 0 .. 16 {
			r.fs[fs_shadow_vp * 4 + i] = r.shadow_vp.m[i]
		}
	}
}

// pick_lights notes the lights that matter most to an item (see strongest_lights). They are kept in rising order, so
// items lit by the same lights compare equal.
fn (r &Renderer3D) pick_lights(mut it DrawItem) {
	it.lit_by = 0
	if r.lights.points.len == 0 || it.kind !in [.mesh, .skinned, .terrain] {
		return
	}
	if it.kind == .mesh {
		c := unsafe { &MeshRenderer3D(it.comp) }
		if c.unlit {
			return
		}
	}
	picked, n := strongest_lights(r.lights.points, it.center, it.radius, it.sized, r.cam.eye)
	for i in 0 .. n {
		mut at := i
		for at > 0 && it.lights[at - 1] > picked[i] {
			it.lights[at] = it.lights[at - 1]
			at--
		}
		it.lights[at] = picked[i]
	}
	it.lit_by = n
}

// set_points fills the point light slots with an item's lights.
fn (mut r Renderer3D) set_points(it DrawItem) {
	for i in 0 .. max_point_lights {
		if i < it.lit_by {
			l := r.lights.points[it.lights[i]]
			r.set_fs(fs_points + i * 2, [l.pos.x, l.pos.y, l.pos.z, l.range]!)
			r.set_fs(fs_points + i * 2 + 1, r.rgba(l.color, l.strength))
		} else {
			r.set_fs(fs_points + i * 2, [f32(0), 0, 0, 0]!) // range 0: no light
		}
	}
}

// draw_background: a vertical gradient from the fog color (horizon) to a deeper sky color, behind everything.
fn (mut r Renderer3D) draw_background(env Environment3D) {
	fog := env.fog_color
	top := core.rgba(u8(f32(fog.r) * 0.62), u8(f32(fog.g) * 0.66), u8(f32(fog.b) * 0.82), 255)
	// a screen-filling quad on the far plane (so it only fills what nothing covers), in clip space through an
	// identity matrix
	mut verts := []BVertex{cap: 4}
	z := f32(1)
	verts << BVertex{-1, 1, z, 0, 0, pack_color(top)}
	verts << BVertex{-1, -1, z, 0, 1, pack_color(fog)}
	verts << BVertex{1, -1, z, 1, 1, pack_color(fog)}
	verts << BVertex{1, 1, z, 1, 0, pack_color(top)}
	r.draw_bb_vertices(verts, r.gpu.white, .opaque, core.Mat4.identity())
}

// ---------- Meshes ----------

// draw_item draws one item, or the whole run it is the first of.
fn (mut r Renderer3D) draw_item(it DrawItem, copies Copies) {
	r.set_points(it)
	match it.kind {
		.mesh {
			mut m := unsafe { &MeshRenderer3D(it.comp) }
			r.draw_mesh_renderer(mut m, it.world, copies)
		}
		.skinned {
			mut s := unsafe { &SkinnedModel3D(it.comp) }
			r.draw_skinned(mut s, it.world)
		}
		.terrain {
			mut t := unsafe { &Terrain3D(it.comp) }
			r.draw_terrain(mut t, it.world)
		}
		else {}
	}
}

fn (mut r Renderer3D) texture_image(ref assets.AssetRef[assets.Texture]) ?gfx.Image {
	if !ref.is_set() || r.db == unsafe { nil } {
		return none
	}
	key := ref.id
	if t := r.gpu.assets[key] {
		return if t.w > 0 { t.img } else { none }
	}
	path := r.db.abs_path(r.db.entry(r.db.resolve(ref.id) or { ref.id }) or {
		r.gpu.assets[key] = GpuTexture{}
		return none
	})
	t := r.gpu.texture_from_bytes('asset:${key}', read_file_bytes(path)) or { GpuTexture{} }
	r.gpu.assets[key] = t
	return if t.w > 0 { t.img } else { none }
}

// Maps — the textures of one draw besides the base color: normal map and metallic-roughness map (white = none).
struct Maps {
	nrm gfx.Image
	mr  gfx.Image
}

// set_material fills the material slot: PBR on/off, factors, and which maps are real.
fn (mut r Renderer3D) set_material(pbr bool, metallic f32, roughness f32, has_normal bool, has_mr bool, receive bool, normal_strength f32) {
	mut flags := 0
	if pbr {
		flags |= mat_pbr
	}
	if has_normal {
		flags |= mat_normal_map
	}
	if has_mr && pbr {
		flags |= mat_mr_map
	}
	if receive {
		flags |= mat_receive
	}
	if pbr && r.reflect_on {
		flags |= mat_reflect
	}
	r.set_fs(fs_material, [metallic, roughness, f32(flags), normal_strength]!)
}

// primitive_mesh: the GPU mesh of a built-in shape (uploaded on first use).
fn (mut r Renderer3D) primitive_mesh(c &MeshRenderer3D) ?GpuMesh {
	if c.mesh == 'grid' {
		cells := if c.grid_cells > 0 { c.grid_cells } else { 1 }
		if gm := r.gpu.grids[cells] {
			return gm
		}
		md := model3d.grid(1, cells)
		gm := upload_mesh(&md)
		r.gpu.grids[cells] = gm
		return gm
	}
	if gm := r.gpu.prims[c.mesh] {
		return gm
	}
	md := model3d.primitive(c.mesh) or { return none }
	gm := upload_mesh(&md)
	r.gpu.prims[c.mesh] = gm
	return gm
}

fn (mut r Renderer3D) draw_mesh_renderer(mut c MeshRenderer3D, world core.Mat4, copies Copies) {
	blend := blend_from(c.blend)
	// copies bring their own color
	tint := r.rgba(if copies.count > 1 { core.white } else { c.color }, 1)
	fs_em := r.rgba(c.emissive, c.emissive_strength)
	r.set_fs(fs_emissive, [fs_em[0], fs_em[1], fs_em[2], r.level(c.rim)]!)
	r.set_fs(fs_uv, [c.uv_scale.x, c.uv_scale.y, c.uv_offset.x, c.uv_offset.y]!)
	r.fs[fs_fog * 4 + 3] = if c.unlit { f32(1) } else { f32(0) }
	user_tex := r.texture_image(c.texture) or { r.gpu.pattern(c.pattern) }
	outlined := c.outline_width > 0 && blend == .opaque
	outline := Outline{c.outline_width, c.outline_color, !c.unlit, !c.double_sided}
	user_nrm := r.texture_image(c.normal_map)
	user_mr := r.texture_image(c.metal_rough_map)
	if c.model_data != unsafe { nil } {
		m := c.model_data
		gmo := r.gpu.model(m)
		for i, me in m.meshes {
			gm, mm := gmo.meshes[i], gmo.maps[i]
			img := if mm.has_tex && !c.texture.is_set() { mm.tex } else { user_tex }
			nrm := user_nrm or { mm.nrm }
			mr := user_mr or { mm.mr }
			has_nrm := user_nrm != none || mm.has_nrm
			has_mr := user_mr != none || mm.has_mr
			r.set_material(c.pbr, me.metallic, me.roughness, has_nrm, has_mr, c.receive_shadow,
				c.normal_strength)
			mc := r.mesh_color(me)
			r.set_fs(fs_tint, [tint[0] * mc[0], tint[1] * mc[1], tint[2] * mc[2], tint[3]]!)
			r.draw_gpu_mesh(gm, img, Maps{nrm, mr}, world, blend, !c.double_sided, []core.Mat4{},
				copies)
			if outlined {
				r.draw_outline(r.gpu.hull_of(gm, &me), world, outline, []core.Mat4{}, copies)
			}
		}
	} else if gm := r.primitive_mesh(c) {
		r.set_fs(fs_tint, tint)
		nrm := user_nrm or { r.gpu.white }
		mr := user_mr or { r.gpu.white }
		r.set_material(c.pbr, c.metallic, c.roughness, user_nrm != none, user_mr != none,
			c.receive_shadow, c.normal_strength)
		flat := c.mesh in ['plane', 'grid', 'disc']
		r.draw_gpu_mesh(gm, user_tex, Maps{nrm, mr}, world, blend, !c.double_sided && !flat,
			[]core.Mat4{}, copies)
		if outlined && !flat {
			hull := r.gpu.hulls[gm.vbuf.id] or {
				md := model3d.primitive(c.mesh) or { return }
				r.gpu.hull_of(gm, &md)
			}
			r.draw_outline(hull, world, outline, []core.Mat4{}, copies)
		}
	}
	r.fs[fs_fog * 4 + 3] = 0
}

fn (mut r Renderer3D) draw_skinned(mut s SkinnedModel3D, world core.Mat4) {
	if s.data == unsafe { nil } {
		return
	}
	m := s.data
	gmo := r.gpu.model(m)
	tint := r.rgba(s.color, 1)
	em := r.rgba(s.emissive, 1)
	flash := r.level(s.flash)
	r.set_fs(fs_emissive, [em[0] + flash, em[1] + flash, em[2] + flash, r.level(s.rim)]!)
	r.set_fs(fs_uv, [f32(1), 1, 0, 0]!)
	for i, me in m.meshes {
		gm, mm := gmo.meshes[i], gmo.maps[i]
		r.set_material(s.pbr, me.metallic, me.roughness, mm.has_nrm, mm.has_mr, s.receive_shadow,
			s.normal_strength)
		mc := r.mesh_color(me)
		r.set_fs(fs_tint, [tint[0] * mc[0], tint[1] * mc[1], tint[2] * mc[2], tint[3]]!)
		r.draw_gpu_mesh(gm, mm.tex, Maps{mm.nrm, mm.mr}, world, .opaque, false, if gm.skinned {
			s.skin
		} else {
			[]core.Mat4{}
		}, Copies{})
		if s.outline_width > 0 {
			r.draw_outline(r.gpu.hull_of(gm, &me), world, Outline{s.outline_width, s.outline_color, true, false},
				if gm.skinned { s.skin } else { []core.Mat4{} }, Copies{})
		}
	}
}

// fill_vs writes the vertex shader's uniforms into `vs` (view-projection, model matrix and, when skinned, the bone
// matrices) and returns how many vec4 slots are used.
fn (mut r Renderer3D) fill_vs(vp core.Mat4, world core.Mat4, kind MeshKind, skin []core.Mat4) int {
	if r.vs.len == 0 {
		r.vs = []f32{len: (vs_skinned_slots + 1) * 4} // and the slot of an outline
	}
	mut vs := unsafe { r.vs }
	for i in 0 .. 16 {
		vs[i] = vp.m[i]
		vs[16 + i] = world.m[i]
	}
	if kind == .skinned {
		n := math.min(skin.len, max_bones)
		for bi in 0 .. n {
			m := skin[bi].m
			o := (vs_bones + bi * 3) * 4
			for row in 0 .. 3 {
				vs[o + row * 4] = m[row]
				vs[o + row * 4 + 1] = m[4 + row]
				vs[o + row * 4 + 2] = m[8 + row]
				vs[o + row * 4 + 3] = m[12 + row]
			}
		}
	}
	return kind.slots()
}

fn (mut r Renderer3D) draw_gpu_mesh(gm GpuMesh, img gfx.Image, maps Maps, world core.Mat4, blend Blend, cull bool, skin []core.Mat4, copies Copies) {
	if gm.count == 0 {
		return
	}
	skinned := gm.skinned && skin.len > 0
	many := copies.count > 1
	gfx.apply_pipeline(r.gpu.pipeline(if many { 6 } else if skinned { 1 } else { 0 }, blend, cull))
	mut b := gfx.Bindings{}
	b.vertex_buffers[0] = gm.vbuf
	if many {
		b.vertex_buffers[1] = r.gpu.inst_buf
		b.vertex_buffer_offsets[1] = copies.offset
	}
	b.index_buffer = gm.ibuf
	b.fs.images[0] = img
	b.fs.images[1] = maps.nrm
	b.fs.images[2] = maps.mr
	b.fs.images[3] = if r.shadow_on { r.gpu.shadow.img } else { r.gpu.white }
	b.fs.images[4] = if r.reflect_on { r.gpu.sky_map.img } else { r.gpu.white }
	b.fs.samplers[0] = r.gpu.smp
	b.fs.samplers[1] = r.gpu.smp_near
	gfx.apply_bindings(&b)
	slots := r.fill_vs(r.vp, world, mesh_kind(many, skinned), skin)
	gfx.apply_uniforms(.vs, 0, &gfx.Range{
		ptr:  r.vs.data
		size: uint(slots * 16)
	})
	gfx.apply_uniforms(.fs, 0, &gfx.Range{
		ptr:  r.fs.data
		size: uint(r.fs.len * 4)
	})
	gfx.draw(0, gm.count, copies.count)
	r.draw_calls++
	r.triangles += gm.count / 3 * copies.count
}

// ---------- Billboards (particles, trails, shadows) ----------

fn (mut r Renderer3D) group(image_key string, blend Blend) string {
	key := '${image_key}|${int(blend)}'
	if key !in r.bb {
		r.bb[key] = []BVertex{}
		r.order << key
	}
	return key
}

fn (mut r Renderer3D) push_quad(key string, a core.Vec3, b core.Vec3, c core.Vec3, d core.Vec3, col u32) {
	r.bb[key] << BVertex{a.x, a.y, a.z, 0, 1, col}
	r.bb[key] << BVertex{b.x, b.y, b.z, 1, 1, col}
	r.bb[key] << BVertex{c.x, c.y, c.z, 1, 0, col}
	r.bb[key] << BVertex{d.x, d.y, d.z, 0, 0, col}
}

fn (mut r Renderer3D) add_shadow(it DrawItem) {
	if r.shadow_on {
		return // the sun's shadow map replaces the blob shadows
	}
	mut size := f32(0)
	match it.kind {
		.mesh {
			c := unsafe { &MeshRenderer3D(it.comp) }
			if c.shadow {
				size = c.shadow_size
			}
		}
		.skinned {
			c := unsafe { &SkinnedModel3D(it.comp) }
			if c.shadow {
				size = c.shadow_size
			}
		}
		else {}
	}

	if size <= 0 {
		return
	}
	p := it.world.translation_part()
	// fades and grows with the height above the ground
	h := f32(math.max(f32(0), p.y))
	k := f32(math.max(f32(0), 1 - h / 4))
	if k <= 0 {
		return
	}
	s := size * (1 + h * 0.15)
	y := f32(0.015)
	key := r.group('shape:soft', .alpha)
	col := pack_color(core.rgba(0, 0, 0, u8(150 * k)))
	r.push_quad(key, core.vec3(p.x - s, y, p.z + s), core.vec3(p.x + s, y, p.z + s), core.vec3(
		p.x + s, y, p.z - s), core.vec3(p.x - s, y, p.z - s), col)
}

fn lerp_color(a core.Color, b core.Color, t f32) core.Color {
	return a.lerp(b, if t < 0 {
		f32(0)
	} else if t > 1 {
		f32(1)
	} else {
		t
	})
}

fn (mut r Renderer3D) add_particles(it DrawItem) {
	p := unsafe { &Particles3D(it.comp) }
	if p.particles.len == 0 {
		return
	}
	blend := if p.additive { Blend.additive } else { Blend.alpha }
	key := r.group('shape:${p.shape}', blend)
	for q in p.particles {
		t := q.age / q.life
		size := (p.size_start + (p.size_end - p.size_start) * t) * q.size * 0.5
		if size <= 0 {
			continue
		}
		c0 := lerp_color(p.color_start, p.color_alt, q.shade)
		col := pack_color(lerp_color(c0, p.color_end, t))
		pos := if p.local { it.world.transform_point(q.pos) } else { q.pos }
		a := q.rot * math.pi / 180
		ca, sa := f32(math.cos(a)) * size, f32(math.sin(a)) * size
		rx := r.right.mul(ca) + r.up.mul(sa)
		ry := r.up.mul(ca) - r.right.mul(sa)
		r.push_quad(key, pos - rx - ry, pos + rx - ry, pos + rx + ry, pos - rx + ry, col)
	}
}

fn (mut r Renderer3D) add_trail(it DrawItem) {
	t := unsafe { &Trail3D(it.comp) }
	n := t.points.len
	if n < 2 {
		return
	}
	blend := if t.additive { Blend.additive } else { Blend.alpha }
	key := r.group('shape:white', blend)
	eye := r.cam.eye
	mut sides := []core.Vec3{len: n}
	for i in 0 .. n {
		a := t.points[if i > 0 { i - 1 } else { 0 }].pos
		b := t.points[if i + 1 < n { i + 1 } else { n - 1 }].pos
		dir := (b - a).normalized()
		to_eye := (eye - t.points[i].pos).normalized()
		k := 1 - t.points[i].age / t.duration
		sides[i] = dir.cross(to_eye).normalized().mul(t.width * 0.5 * k)
	}
	for i in 0 .. n - 1 {
		p0, p1 := t.points[i].pos, t.points[i + 1].pos
		k := t.points[i].age / t.duration
		col := pack_color(lerp_color(t.color, t.color_end, k))
		r.push_quad(key, p0 - sides[i], p0 + sides[i], p1 + sides[i + 1], p1 - sides[i + 1], col)
	}
}

fn (mut r Renderer3D) image_for_key(key string) gfx.Image {
	name := key.all_after('shape:')
	if name == 'white' {
		return r.gpu.white
	}
	return r.gpu.shape(name)
}

fn (mut r Renderer3D) flush_billboards() {
	for key in r.order {
		verts := r.bb[key] or { continue }
		if verts.len == 0 {
			continue
		}
		blend := unsafe { Blend(key.all_after_last('|').int()) }
		img := r.image_for_key(key.all_before_last('|'))
		r.draw_bb_vertices(verts, img, blend, r.vp)
		r.bb[key] = []BVertex{}
	}
	r.order.clear()
	r.bb.clear()
}

fn (mut r Renderer3D) draw_bb_vertices(verts []BVertex, img gfx.Image, blend Blend, mvp core.Mat4) {
	quads := math.min(verts.len / 4, max_billboards)
	if quads == 0 {
		return
	}
	if gfx.query_buffer_overflow(r.gpu.bb_vbuf) {
		return
	}
	off := gfx.append_buffer(r.gpu.bb_vbuf, &gfx.Range{
		ptr:  verts.data
		size: uint(quads * 4 * int(sizeof(BVertex)))
	})
	if gfx.query_buffer_overflow(r.gpu.bb_vbuf) {
		return
	}
	gfx.apply_pipeline(r.gpu.pipeline(2, blend, false))
	mut b := gfx.Bindings{}
	b.vertex_buffers[0] = r.gpu.bb_vbuf
	b.vertex_buffer_offsets[0] = off
	b.index_buffer = r.gpu.bb_ibuf
	b.fs.images[0] = img
	b.fs.samplers[0] = r.gpu.smp_clamp
	gfx.apply_bindings(&b)
	gfx.apply_uniforms(.vs, 0, &gfx.Range{
		ptr:  &mvp.m[0]
		size: 64
	})
	fs := [f32(int(r.space)), 0, 0, 0]!
	gfx.apply_uniforms(.fs, 0, &gfx.Range{
		ptr:  unsafe { &fs[0] }
		size: 16
	})
	gfx.draw(0, quads * 6, 1)
	r.draw_calls++
	r.triangles += quads * 2
}

// ---------- Terrain and sky ----------

// terrain_world: a terrain sits at its node's position (its rotation and scale are not used, so height_at agrees).
fn terrain_world(world core.Mat4) core.Mat4 {
	return core.Mat4.translation(world.translation_part())
}

fn (mut r Renderer3D) draw_terrain(mut t Terrain3D, world core.Mat4) {
	if t.model == unsafe { nil } || t.model.meshes.len == 0 {
		return
	}
	key := 'terrain:${voidptr(t)}'
	gm := r.gpu.mesh_for('terrain:${voidptr(t.model)}', &t.model.meshes[0])
	splat := r.gpu.versioned_texture('${key}:splat', t.version, max_mip_levels, t.splat, t.splat_size,
		t.splat_size)
	// the layer atlas stops at the level where the gutter around each layer is one texel (more would blend
	// neighboring layers together)
	// the atlas is only built when its layers changed (no `make` closure: iOS cannot run V closures)
	layers_key := '${key}:layers'
	sig := t.layers_sig()
	atlas := r.gpu.current_texture(layers_key, sig) or {
		r.gpu.versioned_texture(layers_key, sig, atlas_mip_levels, t.layer_atlas(), 2 * terrain_cell,
			2 * terrain_cell)
	}
	tint := r.rgba(t.tint, 1)
	r.set_fs(fs_tint, tint)
	r.set_fs(fs_emissive, [f32(0), 0, 0, 0]!)
	r.set_fs(fs_uv, [f32(1), 1, 0, 0]!)
	r.fs[fs_fog * 4 + 3] = 0
	mut flags := mat_splat
	if t.receive_shadow {
		flags |= mat_receive
	}
	r.set_fs(fs_material, [t.tile, 1, f32(flags), 0]!)
	r.draw_gpu_mesh(gm, splat, Maps{atlas, r.gpu.white}, terrain_world(world), .opaque, true,
		[]core.Mat4{}, Copies{})
}

// layers_sig: a number that changes when the terrain's layer images or colors change.
fn (t &Terrain3D) layers_sig() int {
	s := '${t.layer0.id}|${t.layer1.id}|${t.layer2.id}|${t.layer3.id}|${t.color0}${t.color1}${t.color2}${t.color3}'
	return int(s.hash())
}

// draw_sky: the Skybox3D as a big sphere around the eye, unlit and unfogged, behind everything.
fn (mut r Renderer3D) draw_sky(toward_sun core.Vec3) {
	sky := r.sky
	img := r.sky_image(toward_sun)
	key := 'prim:skysphere'
	mut md := model3d.MeshData{}
	if key !in r.gpu.meshes {
		md = model3d.sphere(1, 48, 24)
	}
	gm := r.gpu.mesh_for(key, &md)
	radius := r.cam.far * 0.9
	world := core.Mat4.trs(r.cam.eye, core.Quat.yaw(sky.rotation), core.vec3(radius, radius, radius))
	k := if sky.brightness > 0 { sky.brightness } else { f32(1) }
	r.set_fs(fs_tint, r.rgba(sky.tint, k))
	r.set_fs(fs_emissive, [f32(0), 0, 0, 0]!)
	r.set_fs(fs_uv, [f32(1), 1, 0, 0]!)
	r.set_fs(fs_material, [f32(0), 1, 0, 0]!)
	r.fs[fs_fog * 4 + 3] = 1 // unlit: no light, no fog
	r.draw_gpu_mesh(gm, img, Maps{r.gpu.white, r.gpu.white}, world, .opaque, false, []core.Mat4{}, Copies{})
	r.fs[fs_fog * 4 + 3] = 0
}
