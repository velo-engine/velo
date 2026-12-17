module render3d

import math
import os
import velo.core
import velo.assets
import velo.render
import velo.model3d

// ---------- Terrain ----------

// Terrain3D — a heightmap ground of `size` x `size` meters centered on the node, painted with up to four tiled
// texture layers blended by a splat map:
//   layer 0  grass (everywhere else)
//   layer 1  dirt  (noise patches, and what `paint` draws: roads, camps)
//   layer 2  rock  (steep slopes)
//   layer 3  sand  (low ground, shores)
// Heights come from `heightmap` (a grayscale image, white = `height`) or, when it is not set, from fractal noise
// (`seed`, `frequency`, `octaves`) with an optional flat area around the center (`flat_radius`) for towns.
// Game code reads the ground with `height_at(x, z)` and `normal_at(x, z)` (world coordinates).
//
//   node Ground {
//     Transform3D { }
//     Terrain3D { size = 240  height = 14  seed = 7  flat_radius = 18  layer0 = @asset("...")  tile = 40 }
//   }
pub struct Terrain3D {
	core.Component
pub mut:
	size        f32 = 200 // meters per side
	resolution  int = 128 // quads per side
	height      f32 = 10  // highest point, meters
	seed        int = 1
	frequency   f32 = 0.012 // noise features per meter (smaller = wider hills)
	octaves     int = 4
	flat_radius f32 // around the node: no hills inside this radius
	flat_blend  f32 = 25 // meters over which the flat area rises into the hills
	flat_height f32      // height of the flat area (0..1 of `height`)
	// Grayscale image instead of the noise (its red channel; white = `height`).
	heightmap assets.AssetRef[assets.Texture]
	// Splat layers (tiled `tile` times across the terrain). A missing image uses the layer's color.
	layer0 assets.AssetRef[assets.Texture]
	layer1 assets.AssetRef[assets.Texture]
	layer2 assets.AssetRef[assets.Texture]
	layer3 assets.AssetRef[assets.Texture]
	color0 core.Color = core.rgba(96, 160, 72, 255)
	color1 core.Color = core.rgba(140, 105, 70, 255)
	color2 core.Color = core.rgba(128, 124, 120, 255)
	color3 core.Color = core.rgba(214, 196, 140, 255)
	tile   f32        = 30
	// Splat rules: sand below this fraction of `height`, rock where the slope (1 - normal.y) is above `rock_slope`,
	// dirt patches covering about `dirt_amount` (0..1) of the rest.
	sand_level  f32 = 0.12
	rock_slope  f32 = 0.22
	dirt_amount f32 = 0.25
	tint        core.Color = core.white
	// Real shadows from the sun's shadow map.
	cast_shadow    bool
	receive_shadow bool = true
	// state
	heights    []f32          @['hide'] // (resolution + 1)^2, row-major from -z to +z
	splat      []u8           @['hide'] // splat_size^2 RGBA weights of layers 0..3
	splat_size int = 256            @['hide']
	model      &model3d.Model = unsafe { nil } @['hide']
	version    int            @['hide'] // bumped by build / paint: the renderer re-uploads
	built      bool           @['hide']
}

pub fn (mut t Terrain3D) on_load() {
	t.build()
}

// build (re)computes the heights, the mesh and the splat map from the fields.
pub fn (mut t Terrain3D) build() {
	if t.resolution < 2 {
		t.resolution = 2
	}
	n := t.resolution + 1
	t.heights = []f32{len: n * n}
	mut hm := []f32{}
	mut hm_w, mut hm_h := 0, 0
	if t.heightmap.is_set() && t.node != unsafe { nil } && t.node.scene != unsafe { nil } {
		hm, hm_w, hm_h = load_gray(t.node.scene.assets, t.heightmap.id)
	}
	step := t.size / f32(t.resolution)
	half := t.size / 2
	for z in 0 .. n {
		for x in 0 .. n {
			lx := -half + f32(x) * step
			lz := -half + f32(z) * step
			mut h := f32(0)
			if hm.len > 0 {
				h = sample_gray(hm, hm_w, hm_h, f32(x) / f32(t.resolution), f32(z) / f32(t.resolution)) * t.height
			} else {
				h = t.noise_height(lx, lz)
			}
			t.heights[z * n + x] = h
		}
	}
	t.build_mesh()
	t.build_splat()
	t.version++
	t.built = true
}

// noise_height: fractal noise height at a local point, with the flat center.
fn (t &Terrain3D) noise_height(lx f32, lz f32) f32 {
	mut amp := f32(1)
	mut freq := t.frequency
	mut sum := f32(0)
	mut norm := f32(0)
	for o in 0 .. math.max(1, t.octaves) {
		sum += amp * value_noise(lx * freq, lz * freq, t.seed + o * 101)
		norm += amp
		amp *= 0.5
		freq *= 2.03
	}
	mut h := (sum / norm) // 0..1
	h = h * h * (3 - 2 * h) // softer valleys, rounder hills
	if t.flat_radius > 0 {
		d := f32(math.sqrt(lx * lx + lz * lz))
		k := smooth01((d - t.flat_radius) / math.max(t.flat_blend, 0.01))
		h = t.flat_height + (h - t.flat_height) * k
	}
	return h * t.height
}

fn smooth01(x f32) f32 {
	v := if x < 0 { f32(0) } else if x > 1 { f32(1) } else { x }
	return v * v * (3 - 2 * v)
}

fn hash_noise(x int, z int, seed int) f32 {
	mut h := u32(x) * 374761393 + u32(z) * 668265263 + u32(seed) * 2246822519
	h = (h ^ (h >> 13)) * 1274126177
	h = h ^ (h >> 16)
	return f32(h & 0xffffff) / f32(0xffffff)
}

// value_noise: smooth 2D value noise, 0..1.
pub fn value_noise(x f32, z f32, seed int) f32 {
	xi := int(math.floor(x))
	zi := int(math.floor(z))
	fx := x - f32(xi)
	fz := z - f32(zi)
	ux := fx * fx * (3 - 2 * fx)
	uz := fz * fz * (3 - 2 * fz)
	a := hash_noise(xi, zi, seed)
	b := hash_noise(xi + 1, zi, seed)
	c := hash_noise(xi, zi + 1, seed)
	d := hash_noise(xi + 1, zi + 1, seed)
	return a + (b - a) * ux + (c - a) * uz + (a - b - c + d) * ux * uz
}

// origin: the node's world position (the terrain is centered on it; rotation and scale are not used).
fn (t &Terrain3D) origin() core.Vec3 {
	if t.node == unsafe { nil } {
		return core.Vec3{}
	}
	return world_matrix(t.node).translation_part()
}

fn (t &Terrain3D) grid_height(x int, z int) f32 {
	n := t.resolution + 1
	cx := if x < 0 { 0 } else if x > t.resolution { t.resolution } else { x }
	cz := if z < 0 { 0 } else if z > t.resolution { t.resolution } else { z }
	return t.heights[cz * n + cx]
}

// height_at: the ground height (world y) under a world point; outside the terrain, its nearest edge.
pub fn (t &Terrain3D) height_at(x f32, z f32) f32 {
	o := t.origin()
	if t.heights.len == 0 {
		return o.y
	}
	step := t.size / f32(t.resolution)
	gx := (x - o.x + t.size / 2) / step
	gz := (z - o.z + t.size / 2) / step
	x0 := int(math.floor(gx))
	z0 := int(math.floor(gz))
	fx := gx - f32(x0)
	fz := gz - f32(z0)
	// the same two triangles per quad as the mesh
	h00 := t.grid_height(x0, z0)
	h10 := t.grid_height(x0 + 1, z0)
	h01 := t.grid_height(x0, z0 + 1)
	h11 := t.grid_height(x0 + 1, z0 + 1)
	h := if fx + fz <= 1 {
		h00 + (h10 - h00) * fx + (h01 - h00) * fz
	} else {
		h11 + (h01 - h11) * (1 - fx) + (h10 - h11) * (1 - fz)
	}
	return o.y + h
}

// normal_at: the ground's up direction under a world point.
pub fn (t &Terrain3D) normal_at(x f32, z f32) core.Vec3 {
	e := t.size / f32(t.resolution)
	hl := t.height_at(x - e, z)
	hr := t.height_at(x + e, z)
	hd := t.height_at(x, z - e)
	hu := t.height_at(x, z + e)
	return core.vec3(hl - hr, 2 * e, hd - hu).normalized()
}

fn (t &Terrain3D) grid_normal(x int, z int) core.Vec3 {
	e := t.size / f32(t.resolution)
	return core.vec3(t.grid_height(x - 1, z) - t.grid_height(x + 1, z), 2 * e, t.grid_height(x,
		z - 1) - t.grid_height(x, z + 1)).normalized()
}

fn (mut t Terrain3D) build_mesh() {
	n := t.resolution + 1
	step := t.size / f32(t.resolution)
	half := t.size / 2
	mut md := model3d.MeshData{
		name:      'terrain'
		positions: []f32{cap: n * n * 3}
		normals:   []f32{cap: n * n * 3}
		uvs:       []f32{cap: n * n * 2}
		indices:   []u32{cap: t.resolution * t.resolution * 6}
	}
	for z in 0 .. n {
		for x in 0 .. n {
			md.positions << -half + f32(x) * step
			md.positions << t.heights[z * n + x]
			md.positions << -half + f32(z) * step
			nn := t.grid_normal(x, z)
			md.normals << nn.x
			md.normals << nn.y
			md.normals << nn.z
			md.uvs << f32(x) / f32(t.resolution)
			md.uvs << f32(z) / f32(t.resolution)
		}
	}
	w := u32(n)
	for z in 0 .. u32(t.resolution) {
		for x in 0 .. u32(t.resolution) {
			i := z * w + x
			// counter-clockwise seen from above (+y)
			md.indices << i
			md.indices << i + w
			md.indices << i + 1
			md.indices << i + 1
			md.indices << i + w
			md.indices << i + w + 1
		}
	}
	mut m := &model3d.Model{
		name:   'terrain'
		meshes: [md]
	}
	m.compute_bounds()
	t.model = m
}

// build_splat paints the layer weights from height, slope and noise.
fn (mut t Terrain3D) build_splat() {
	s := t.splat_size
	t.splat = []u8{len: s * s * 4}
	half := t.size / 2
	for py in 0 .. s {
		for px in 0 .. s {
			u := (f32(px) + 0.5) / f32(s)
			v := (f32(py) + 0.5) / f32(s)
			lx := -half + u * t.size
			lz := -half + v * t.size
			gx := u * f32(t.resolution)
			gz := v * f32(t.resolution)
			h := t.local_height(gx, gz)
			nrm := t.grid_normal(int(gx + 0.5), int(gz + 0.5))
			slope := 1 - nrm.y
			hn := if t.height > 0 { h / t.height } else { f32(0) }
			mut w := [f32(1), 0, 0, 0]!
			// dirt patches
			dn := value_noise(lx * 0.05, lz * 0.05, t.seed + 7) * 0.7 + value_noise(lx * 0.2,
				lz * 0.2, t.seed + 9) * 0.3
			w[1] = smooth01((dn - (1 - t.dirt_amount)) / 0.12)
			// sand on low ground
			w[3] = smooth01((t.sand_level - hn) / 0.04)
			// rock on slopes
			w[2] = smooth01((slope - t.rock_slope) / 0.08)
			w[0] = 1
			// layers on top of each other: rock > sand > dirt > grass
			mut out := [f32(0), 0, 0, 0]!
			mut left := f32(1)
			for li in [2, 3, 1] {
				a := w[li] * left
				out[li] = a
				left -= a
			}
			out[0] = left
			o := (py * s + px) * 4
			for k in 0 .. 4 {
				t.splat[o + k] = u8(math.clamp(out[k] * 255, 0, 255))
			}
		}
	}
}

fn (t &Terrain3D) local_height(gx f32, gz f32) f32 {
	x0 := int(gx)
	z0 := int(gz)
	fx := gx - f32(x0)
	fz := gz - f32(z0)
	a := t.grid_height(x0, z0)
	b := t.grid_height(x0 + 1, z0)
	c := t.grid_height(x0, z0 + 1)
	d := t.grid_height(x0 + 1, z0 + 1)
	return a + (b - a) * fx + (c - a) * fz + (a - b - c + d) * fx * fz
}

// paint sets layer `layer` (0..3) in a soft circle of `radius` meters around a world point (roads, camps,
// scorched ground). `strength` 0..1.
pub fn (mut t Terrain3D) paint(x f32, z f32, radius f32, layer int, strength f32) {
	if t.splat.len == 0 || layer < 0 || layer > 3 {
		return
	}
	o := t.origin()
	s := t.splat_size
	px := (x - o.x + t.size / 2) / t.size * f32(s)
	pz := (z - o.z + t.size / 2) / t.size * f32(s)
	pr := radius / t.size * f32(s)
	for py in int(pz - pr) - 1 .. int(pz + pr) + 2 {
		for qx in int(px - pr) - 1 .. int(px + pr) + 2 {
			if qx < 0 || py < 0 || qx >= s || py >= s {
				continue
			}
			d := f32(math.sqrt((f32(qx) - px) * (f32(qx) - px) + (f32(py) - pz) * (f32(py) - pz)))
			k := (1 - smooth01((d - pr * 0.6) / math.max(pr * 0.4, 0.5))) * strength
			if k <= 0 {
				continue
			}
			oi := (py * s + qx) * 4
			for c in 0 .. 4 {
				cur := f32(t.splat[oi + c]) / 255
				want := if c == layer { f32(1) } else { f32(0) }
				t.splat[oi + c] = u8(math.clamp((cur + (want - cur) * k) * 255, 0, 255))
			}
		}
	}
	t.version++
}

// paint_line paints a road between two world points.
pub fn (mut t Terrain3D) paint_line(x0 f32, z0 f32, x1 f32, z1 f32, width f32, layer int, strength f32) {
	d := f32(math.sqrt((x1 - x0) * (x1 - x0) + (z1 - z0) * (z1 - z0)))
	steps := int(d / math.max(width * 0.3, 0.2)) + 1
	for i in 0 .. steps + 1 {
		k := f32(i) / f32(steps)
		t.paint(x0 + (x1 - x0) * k, z0 + (z1 - z0) * k, width / 2, layer, strength)
	}
}

// ---------- images on the CPU ----------

fn asset_path(db &assets.AssetDatabase, id string) string {
	if db == unsafe { nil } {
		return ''
	}
	e := db.entry(db.resolve(id) or { id }) or { return '' }
	return db.abs_path(e)
}

// load_gray: the red channel of an image as 0..1 values.
fn load_gray(db &assets.AssetDatabase, id string) ([]f32, int, int) {
	px, w, h := load_rgba(db, id)
	if w == 0 {
		return []f32{}, 0, 0
	}
	mut out := []f32{len: w * h}
	for i in 0 .. w * h {
		out[i] = f32(px[i * 4]) / 255
	}
	return out, w, h
}

fn load_rgba(db &assets.AssetDatabase, id string) ([]u8, int, int) {
	path := asset_path(db, id)
	if path == '' {
		return []u8{}, 0, 0
	}
	bytes := os.read_bytes(path) or { return []u8{}, 0, 0 }
	img := render.decode_image_bytes(bytes, path) or {
		eprintln('[render3d] ${path}: ${err}')
		return []u8{}, 0, 0
	}
	n := img.width * img.height * 4
	px := unsafe { (&u8(img.data)).vbytes(n) }.clone()
	w, h := img.width, img.height
	render.free_decoded(img)
	return px, w, h
}

fn sample_gray(px []f32, w int, h int, u f32, v f32) f32 {
	x := u * f32(w - 1)
	y := v * f32(h - 1)
	x0 := int(x)
	y0 := int(y)
	x1 := if x0 + 1 < w { x0 + 1 } else { x0 }
	y1 := if y0 + 1 < h { y0 + 1 } else { y0 }
	fx := x - f32(x0)
	fy := y - f32(y0)
	a := px[y0 * w + x0]
	b := px[y0 * w + x1]
	c := px[y1 * w + x0]
	d := px[y1 * w + x1]
	return a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy
}

// The terrain's 4 layers live in a 2x2 atlas of terrain_cell px squares. Each square holds its layer tile in the
// middle, surrounded by a terrain_pad px gutter of the same tile wrapped around, so bilinear filtering and the
// smaller mipmap levels at a tile's edge read the tile's own other side instead of the neighboring layer.
const terrain_cell = 512
const terrain_pad = 32
const atlas_mip_levels = 6 // 512 -> 16 px squares; the gutter is 1 texel at the last level

// layer_atlas: the 2x2 layer atlas (2 * terrain_cell px square, see terrain_cell).
fn (t &Terrain3D) layer_atlas() []u8 {
	cell := terrain_cell
	inner := cell - 2 * terrain_pad
	size := cell * 2
	mut out := []u8{len: size * size * 4}
	mut db := &assets.AssetDatabase(unsafe { nil })
	if t.node != unsafe { nil } && t.node.scene != unsafe { nil } {
		db = t.node.scene.assets
	}
	refs := [t.layer0, t.layer1, t.layer2, t.layer3]
	cols := [t.color0, t.color1, t.color2, t.color3]
	for li in 0 .. 4 {
		ox := (li % 2) * cell
		oy := (li / 2) * cell
		mut px := []u8{}
		mut w, mut h := 0, 0
		if refs[li].is_set() {
			px, w, h = load_rgba(db, refs[li].id)
			if w > 1 && h > 1 && !tiles_seamlessly(px, w, h) {
				px = make_seamless(px, w, h)
			}
		}
		for y in 0 .. cell {
			// position in the tile (0..1, wrapped in the gutter)
			ty := wrap01((f32(y - terrain_pad) + 0.5) / f32(inner))
			for x in 0 .. cell {
				tx := wrap01((f32(x - terrain_pad) + 0.5) / f32(inner))
				o := ((oy + y) * size + ox + x) * 4
				if w > 0 {
					r, g, b := sample_rgb_wrap(px, w, h, tx, ty)
					out[o] = r
					out[o + 1] = g
					out[o + 2] = b
				} else {
					// the layer's color with a little grain (repeats with the tile)
					g := 0.85 + 0.3 * hash_noise(int(tx * f32(inner)), int(ty * f32(inner)), li)
					c := cols[li]
					out[o] = u8(math.clamp(f32(c.r) * g, 0, 255))
					out[o + 1] = u8(math.clamp(f32(c.g) * g, 0, 255))
					out[o + 2] = u8(math.clamp(f32(c.b) * g, 0, 255))
				}
				out[o + 3] = 255
			}
		}
	}
	return out
}

// tiles_seamlessly: whether the image's opposite edges match about as well as neighboring rows / columns do
// (generated textures often do not, and the ground then shows a grid of lines, one per tile).
fn tiles_seamlessly(px []u8, w int, h int) bool {
	mut wrap, mut adj := 0, 0
	for x in 0 .. w {
		for k in 0 .. 3 {
			wrap += math.abs(int(px[x * 4 + k]) - int(px[((h - 1) * w + x) * 4 + k]))
			adj += math.abs(int(px[((h / 2) * w + x) * 4 + k]) - int(px[((h / 2 + 1) * w + x) * 4 + k]))
		}
	}
	for y in 0 .. h {
		for k in 0 .. 3 {
			wrap += math.abs(int(px[(y * w) * 4 + k]) - int(px[(y * w + w - 1) * 4 + k]))
			adj += math.abs(int(px[(y * w + w / 2) * 4 + k]) - int(px[(y * w + w / 2 + 1) * 4 + k]))
		}
	}
	return wrap <= adj * 3 / 2
}

// make_seamless: near each edge the image fades into a copy of itself shifted by half its size (whose own seam
// sits in the middle, where the fade has left it out), first across x then across y; the result tiles without
// lines and keeps the middle of the image as it was.
fn make_seamless(px []u8, w int, h int) []u8 {
	mut a := px.clone()
	for pass in 0 .. 2 {
		n := if pass == 0 { w } else { h }
		band := f32(n) * 0.25
		mut b := []u8{len: a.len}
		for y in 0 .. h {
			for x in 0 .. w {
				i := if pass == 0 { x } else { y }
				d := f32(math.min(i, n - 1 - i))
				k := 1 - smooth01(d / band)
				sx := if pass == 0 { (x + w / 2) % w } else { x }
				sy := if pass == 0 { y } else { (y + h / 2) % h }
				o := (y * w + x) * 4
				q := (sy * w + sx) * 4
				for c in 0 .. 4 {
					b[o + c] = u8(f32(a[o + c]) + (f32(a[q + c]) - f32(a[o + c])) * k + 0.5)
				}
			}
		}
		a = unsafe { b }
	}
	return a
}

fn wrap01(v f32) f32 {
	return v - f32(math.floor(v))
}

// sample_rgb_wrap: bilinear sample of an RGBA image at (u, v) in 0..1, wrapping around the edges.
fn sample_rgb_wrap(px []u8, w int, h int, u f32, v f32) (u8, u8, u8) {
	x := u * f32(w) - 0.5
	y := v * f32(h) - 0.5
	xf := f32(math.floor(x))
	yf := f32(math.floor(y))
	fx := x - xf
	fy := y - yf
	x0 := ((int(xf) % w) + w) % w
	y0 := ((int(yf) % h) + h) % h
	x1 := (x0 + 1) % w
	y1 := (y0 + 1) % h
	a := (y0 * w + x0) * 4
	b := (y0 * w + x1) * 4
	c := (y1 * w + x0) * 4
	d := (y1 * w + x1) * 4
	mut res := [3]u8{}
	for k in 0 .. 3 {
		top := f32(px[a + k]) + (f32(px[b + k]) - f32(px[a + k])) * fx
		bot := f32(px[c + k]) + (f32(px[d + k]) - f32(px[c + k])) * fx
		res[k] = u8(math.clamp(top + (bot - top) * fy + 0.5, 0, 255))
	}
	return res[0], res[1], res[2]
}

// ---------- Skybox ----------

// Skybox3D — the background of the 3D world: an equirectangular panorama image (`texture`, 2:1, the horizon in
// the middle) or, without one, a sky painted from colors: a `top` -> `horizon` -> `bottom` gradient, a sun disk
// (from the scene's sun direction) and soft clouds. Replaces the fog-color gradient. Set Environment3D.fog_color
// near the horizon color so distant ground melts into the sky.
//
//   node Sky { Skybox3D { texture = @asset("...")  rotation = 30 } }
//   node Sky { Skybox3D { top = [60, 120, 215]  horizon = [200, 225, 245]  clouds = 0.5 } }
pub struct Skybox3D {
	core.Component
pub mut:
	texture    assets.AssetRef[assets.Texture]
	top        core.Color = core.rgba(62, 124, 214, 255)
	horizon    core.Color = core.rgba(196, 222, 246, 255)
	bottom     core.Color = core.rgba(120, 132, 140, 255)
	sun_size   f32        = 0.035 // radians, 0 = no sun
	sun_color  core.Color = core.rgba(255, 246, 220, 255)
	clouds     f32        = 0.45 // 0..1 cover (procedural sky only)
	cloud_color core.Color = core.rgba(255, 255, 255, 255)
	seed       int        = 3
	rotation   f32 // degrees around y
	brightness f32        = 1
	tint       core.Color = core.white
	reflections f32 // how strongly PBR meshes mirror the sky, 1 = as bright as it is, 0 = off
	pixels     []u8 @['hide']
	sig        string @['hide'] // the fields the procedural pixels were made from
	version    int    @['hide']
}

// procedural_pixels: the painted sky as a 512x256 equirectangular image, for the sun direction `sun` (toward the sun).
fn (mut s Skybox3D) procedural_pixels(sun core.Vec3) ([]u8, int, int) {
	w, h := 512, 256
	sig := '${s.top}${s.horizon}${s.bottom}${s.sun_size}${s.sun_color}${s.clouds}${s.cloud_color}${s.seed}${sun}'
	if sig == s.sig && s.pixels.len == w * h * 4 {
		return s.pixels, w, h
	}
	s.sig = sig
	s.version++
	mut px := []u8{len: w * h * 4}
	sd := sun.normalized()
	for y in 0 .. h {
		v := (f32(y) + 0.5) / f32(h)
		phi := v * math.pi
		for x in 0 .. w {
			u := (f32(x) + 0.5) / f32(w)
			th := u * 2 * math.pi
			d := core.vec3(f32(math.sin(phi) * math.sin(th)), f32(math.cos(phi)), f32(math.sin(phi) * math.cos(th)))
			mut c := core.Vec3{}
			if d.y >= 0 {
				k := f32(math.pow(d.y, 0.55))
				c = color_v(s.horizon).lerp(color_v(s.top), k)
			} else {
				k := f32(math.pow(-d.y, 0.4))
				c = color_v(s.horizon).lerp(color_v(s.bottom), k)
			}
			// clouds: noise on a plane above the eye, thinning toward the horizon
			if s.clouds > 0 && d.y > 0.02 {
				cx := d.x / d.y * 2.2
				cz := d.z / d.y * 2.2
				mut nsum := f32(0)
				mut amp := f32(0.5)
				mut f := f32(1)
				for o in 0 .. 5 {
					nsum += amp * value_noise(cx * f, cz * f, s.seed + o * 17)
					amp *= 0.5
					f *= 2.1
				}
				cover := smooth01((nsum - (1 - s.clouds) * 0.85) / 0.18) * smooth01((d.y - 0.02) / 0.25)
				shade := 0.86 + 0.14 * smooth01(nsum * 1.4 - 0.2)
				c = c.lerp(color_v(s.cloud_color).mul(shade), cover * 0.9)
			}
			// sun disk and glow
			if s.sun_size > 0 {
				cosang := d.dot(sd)
				ang := f32(math.acos(math.clamp(cosang, -1.0, 1.0)))
				glow := f32(math.exp(-ang / (s.sun_size * 4))) * 0.45
				disk := smooth01((s.sun_size - ang) / (s.sun_size * 0.25))
				c = c + color_v(s.sun_color).mul(glow)
				c = c.lerp(color_v(s.sun_color), disk)
			}
			o := (y * w + x) * 4
			px[o] = u8(math.clamp(c.x * 255, 0, 255))
			px[o + 1] = u8(math.clamp(c.y * 255, 0, 255))
			px[o + 2] = u8(math.clamp(c.z * 255, 0, 255))
			px[o + 3] = 255
		}
	}
	s.pixels = px
	return px, w, h
}

fn color_v(c core.Color) core.Vec3 {
	return core.vec3(f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255)
}
