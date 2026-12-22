module render3d

import math
import sokol.gfx
import velo.core
import velo.render
import velo.model3d

#include "@VMODROOT/render3d/render3d.h"

fn C.velo3d_depth(desc &gfx.PipelineDesc, compare int, write bool)
fn C.velo3d_shadow_target(desc &gfx.PipelineDesc)
fn C.velo3d_color_target(d &gfx.PipelineDesc, format int)
fn C.velo3d_scene_target(d &gfx.PipelineDesc, format int, samples int)

// Vertex — the mesh vertex layout (64 bytes).
struct Vertex {
	px f32
	py f32
	pz f32
	nx f32
	ny f32
	nz f32
	u  f32
	v  f32
	j0 f32
	j1 f32
	j2 f32
	j3 f32
	w0 f32
	w1 f32
	w2 f32
	w3 f32
}

// BVertex — billboard vertex (24 bytes).
struct BVertex {
	x f32
	y f32
	z f32
	u f32
	v f32
	c u32 // rgba8
}

pub enum Blend {
	opaque
	alpha
	additive
}

fn blend_from(s string) Blend {
	return match s {
		'alpha' { .alpha }
		'additive' { .additive }
		else { .opaque }
	}
}

// GpuMesh — a mesh uploaded to the GPU.
struct GpuMesh {
	vbuf    gfx.Buffer
	ibuf    gfx.Buffer
	count   int
	skinned bool
}

struct GpuTexture {
	img gfx.Image
	w   int
	h   int
}

const max_billboards = 16384

// Gpu — every GPU object of the 3D renderer: shaders, pipelines, uploaded meshes and textures.
@[heap]
struct Gpu {
mut:
	ok        bool
	failed    bool
	lang      Lang
	shd_mesh  gfx.Shader
	shd_skin  gfx.Shader
	shd_bb    gfx.Shader
	shd_sh    gfx.Shader // shadow map depth, static meshes
	shd_shsk  gfx.Shader // shadow map depth, skinned meshes
	shd_inst  gfx.Shader // many copies of a mesh (see instancing.v)
	shd_shin  gfx.Shader // shadow map depth, many copies
	pips      map[int]gfx.Pipeline // pipeline_key -> pipeline
	smp       gfx.Sampler          // linear, repeat
	smp_clamp gfx.Sampler
	smp_near  gfx.Sampler // nearest, clamp (the shadow map)
	shadow    ShadowMap
	// PostProcess3D (see post.v), made when a scene first uses one
	shd_post      gfx.Shader
	post_ok       bool
	post_failed   bool
	scene         SceneTarget
	shd_bloom     gfx.Shader // see bloom.v
	bloom_ok      bool
	bloom_failed  bool
	bloom         []BloomLevel // made for `scene`, from large to small
	in_scene_pass bool // drawing into `scene`: its pipelines have another color format than the window's
	// Skybox3D.reflections (see reflection.v)
	shd_sky_blur   gfx.Shader
	sky_map        SkyMap
	sky_map_ok     bool
	sky_map_failed bool
	// outlines (see outline.v): the shaders by kind of mesh, and the meshes drawn, by the vertex buffer they are for
	shd_outline    []gfx.Shader
	outline_failed bool
	hulls          map[u32]GpuMesh
	meshes    map[string]GpuMesh
	prims     map[string]GpuMesh // built-in shapes by name
	grids     map[int]GpuMesh    // the grid shape by its number of cells
	models    map[voidptr]&GpuModel
	textures  map[string]GpuTexture
	assets    map[string]GpuTexture // texture assets by id, w = 0: cannot be read
	pats      map[string]GpuTexture // patterns by name
	versions  map[string]int // versioned_texture: the version each key was made from
	white     gfx.Image
	bb_vbuf   gfx.Buffer
	bb_ibuf   gfx.Buffer
	bb_verts  []BVertex
	inst_buf  gfx.Buffer // Instance data, a stream buffer
	inst_size int        // its size in bytes, 0 = not made yet
}

// scene_pipeline: added to the key of a pipeline made for the offscreen scene target.
const scene_pipeline = 1000

fn pipeline_key(kind int, blend Blend, cull bool) int {
	return kind * 100 + int(blend) * 10 + if cull {
		1
	} else {
		0
	}
}

fn (mut g Gpu) init() bool {
	if g.ok || g.failed {
		return g.ok
	}
	lang := backend_lang() or {
		eprintln('[render3d] the ${gfx.query_backend()} graphics backend is not supported')
		g.failed = true
		return false
	}
	g.lang = lang
	mesh_images := [ShaderImage{'tex_smp', 0}, ShaderImage{'nrm_smp', 0}, ShaderImage{'mr_smp', 0},
		ShaderImage{'shadow_smp', 1}, ShaderImage{'sky_smp', 0}]
	g.shd_mesh = make_shader(lang, mesh_vs(lang, .plain, false), mesh_fs(lang, false), MeshKind.plain.attrs(),
		vs_static_slots, fs_slots, 'velo3d-mesh', mesh_images) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	g.shd_skin = make_shader(lang, mesh_vs(lang, .skinned, false), mesh_fs(lang, false), MeshKind.skinned.attrs(),
		vs_skinned_slots, fs_slots, 'velo3d-skinned', mesh_images) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	g.shd_bb = make_shader(lang, billboard_vs(lang), billboard_fs(lang),
		['position', 'uv', 'color'], 4, 1, 'velo3d-billboard', [ShaderImage{'tex_smp', 0}]) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	g.shd_sh = make_shader(lang, mesh_vs(lang, .plain, false), shadow_fs(lang), MeshKind.plain.attrs(), vs_static_slots,
		0, 'velo3d-shadow', []ShaderImage{}) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	g.shd_shsk = make_shader(lang, mesh_vs(lang, .skinned, false), shadow_fs(lang), MeshKind.skinned.attrs(),
		vs_skinned_slots, 0, 'velo3d-shadow-skinned', []ShaderImage{}) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	g.shd_inst = make_shader(lang, mesh_vs(lang, .instanced, false), mesh_fs(lang, true), MeshKind.instanced.attrs(),
		vs_inst_slots, fs_slots, 'velo3d-instanced', mesh_images) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	g.shd_shin = make_shader(lang, mesh_vs(lang, .instanced, false), shadow_fs(lang), MeshKind.instanced.attrs(),
		vs_inst_slots, 0, 'velo3d-shadow-instanced', []ShaderImage{}) or {
		eprintln('[render3d] ${err}')
		g.failed = true
		return false
	}
	// trilinear between the mipmap levels; the mesh sampler also filters anisotropically (sharp ground toward the
	// horizon), sokol clamps the 4 to what the device offers
	mut sd := gfx.SamplerDesc{
		min_filter:     .linear
		mag_filter:     .linear
		mipmap_filter:  .linear
		wrap_u:         .repeat
		wrap_v:         .repeat
		max_anisotropy: 4
	}
	g.smp = gfx.make_sampler(&sd)
	sd.wrap_u = .clamp_to_edge
	sd.wrap_v = .clamp_to_edge
	sd.max_anisotropy = 1
	g.smp_clamp = gfx.make_sampler(&sd)
	sd.min_filter = .nearest
	sd.mag_filter = .nearest
	sd.mipmap_filter = .nearest
	g.smp_near = gfx.make_sampler(&sd)
	g.white = make_rgba_image([u8(255), 255, 255, 255], 1, 1)
	// billboards: a stream vertex buffer + a static quad index buffer
	g.bb_vbuf = gfx.make_buffer(&gfx.BufferDesc{
		size:  uint(max_billboards * 4 * int(sizeof(BVertex)))
		usage: .stream
		label: c'velo3d-billboards'
	})
	mut idx := []u32{cap: max_billboards * 6}
	for q in 0 .. u32(max_billboards) {
		b := q * 4
		idx << b
		idx << b + 1
		idx << b + 2
		idx << b
		idx << b + 2
		idx << b + 3
	}
	g.bb_ibuf = gfx.make_buffer(&gfx.BufferDesc{
		type:  .indexbuffer
		data:  gfx.Range{
			ptr:  idx.data
			size: uint(idx.len * 4)
		}
		label: c'velo3d-billboard-indices'
	})
	g.ok = true
	return true
}

// pipeline: kind 0 = mesh, 1 = skinned mesh, 2 = billboard, 3 = shadow map (mesh), 4 = shadow map (skinned mesh),
// 5 = the post-processing of the whole picture, 6 = instanced mesh, 7 = shadow map (instanced mesh),
// 8 = a step of the bloom, 9 = the blur of the sky for reflections, 10 = outline (mesh), 11 = outline (skinned mesh),
// 12 = outline (instanced mesh).
fn (mut g Gpu) pipeline(kind int, blend Blend, cull bool) gfx.Pipeline {
	to_scene := g.in_scene_pass && kind in [0, 1, 2, 6, 10, 11, 12]
	// the bloom textures have the scene target's format
	key := pipeline_key(kind, blend, cull) + if to_scene || kind == 8 { scene_pipeline } else { 0 }
	if p := g.pips[key] {
		return p
	}
	mut pd := gfx.PipelineDesc{}
	unsafe { vmemset(&pd, 0, int(sizeof(pd))) }
	if kind in [2, 5, 8, 9] {
		pd.shader = match kind {
			2 { g.shd_bb }
			5 { g.shd_post }
			8 { g.shd_bloom }
			else { g.shd_sky_blur }
		}
		pd.layout.buffers[0].stride = int(sizeof(BVertex))
		pd.layout.attrs[0] = gfx.VertexAttrDesc{
			format: .float3
			offset: 0
		}
		pd.layout.attrs[1] = gfx.VertexAttrDesc{
			format: .float2
			offset: 12
		}
		pd.layout.attrs[2] = gfx.VertexAttrDesc{
			format: .ubyte4n
			offset: 20
		}
	} else {
		pd.shader = match kind {
			1 { g.shd_skin }
			3 { g.shd_sh }
			4 { g.shd_shsk }
			6 { g.shd_inst }
			7 { g.shd_shin }
			10, 11, 12 { g.shd_outline[kind - 10] }
			else { g.shd_mesh }
		}
		pd.layout.buffers[0].stride = int(sizeof(Vertex))
		pd.layout.attrs[0] = gfx.VertexAttrDesc{
			format: .float3
			offset: 0
		}
		pd.layout.attrs[1] = gfx.VertexAttrDesc{
			format: .float3
			offset: 12
		}
		pd.layout.attrs[2] = gfx.VertexAttrDesc{
			format: .float2
			offset: 24
		}
		if kind in [6, 7, 12] {
			pd.layout.buffers[1].stride = int(sizeof(Instance))
			pd.layout.buffers[1].step_func = .per_instance
			for i in 0 .. 4 {
				pd.layout.attrs[3 + i] = gfx.VertexAttrDesc{
					buffer_index: 1
					format:       .float4
					offset:       i * 16
				}
			}
		} else {
			pd.layout.attrs[3] = gfx.VertexAttrDesc{
				format: .float4
				offset: 32
			}
			pd.layout.attrs[4] = gfx.VertexAttrDesc{
				format: .float4
				offset: 48
			}
		}
	}
	pd.index_type = .uint32
	pd.cull_mode = if kind in [10, 11, 12] {
		// only the far side of the hull shows; a mirroring matrix turns the sides around
		if cull { gfx.CullMode.front } else { gfx.CullMode.back }
	} else if cull {
		gfx.CullMode.back
	} else {
		gfx.CullMode.none
	}
	pd.face_winding = .ccw
	// less-equal, depth writes only for opaque geometry
	C.velo3d_depth(&pd, int(gfx.CompareFunc.less_equal), blend == .opaque)
	match blend {
		.opaque {}
		.alpha {
			pd.colors[0].blend = gfx.BlendState{
				enabled:          true
				src_factor_rgb:   .src_alpha
				dst_factor_rgb:   .one_minus_src_alpha
				src_factor_alpha: .one
				dst_factor_alpha: .one_minus_src_alpha
			}
		}
		.additive {
			pd.colors[0].blend = gfx.BlendState{
				enabled:          true
				src_factor_rgb:   .src_alpha
				dst_factor_rgb:   .one
				src_factor_alpha: .zero
				dst_factor_alpha: .one
			}
		}
	}

	if kind in [3, 4, 7] {
		C.velo3d_shadow_target(&pd)
	} else if kind == 5 {
		// over everything; its colors are premultiplied
		C.velo3d_depth(&pd, int(gfx.CompareFunc.always), false)
		pd.colors[0].blend.src_factor_rgb = .one
	} else if kind in [8, 9] {
		C.velo3d_depth(&pd, int(gfx.CompareFunc.always), false)
		C.velo3d_color_target(&pd, int(if kind == 8 { g.scene.format } else { gfx.PixelFormat.rgba8 }))
	} else if to_scene {
		C.velo3d_scene_target(&pd, int(g.scene.format), g.scene.samples)
	}
	pd.label = c'velo3d-pipeline'
	p := gfx.make_pipeline(&pd)
	g.pips[key] = p
	return p
}

// ShadowMap — the sun's shadow map: an offscreen pass with an rgba8 target holding the packed depth.
struct ShadowMap {
mut:
	size  int
	img   gfx.Image
	depth gfx.Image
	atts  gfx.Attachments
}

// ensure_shadow_map creates the shadow render target (once per size).
fn (mut g Gpu) ensure_shadow_map(size int) bool {
	if g.shadow.size == size && g.shadow.size > 0 {
		return true
	}
	if g.shadow.size > 0 {
		gfx.destroy_attachments(g.shadow.atts)
		gfx.destroy_image(g.shadow.img)
		gfx.destroy_image(g.shadow.depth)
		g.shadow = ShadowMap{}
	}
	img := gfx.make_image(&gfx.ImageDesc{
		render_target: true
		width:         size
		height:        size
		pixel_format:  .rgba8
		sample_count:  1
		label:         c'velo3d-shadow-map'
	})
	depth := gfx.make_image(&gfx.ImageDesc{
		render_target: true
		width:         size
		height:        size
		pixel_format:  .depth
		sample_count:  1
		label:         c'velo3d-shadow-depth'
	})
	mut ad := gfx.AttachmentsDesc{}
	unsafe { vmemset(&ad, 0, int(sizeof(ad))) }
	ad.colors[0].image = img
	ad.depth_stencil.image = depth
	ad.label = c'velo3d-shadow-attachments'
	atts := gfx.make_attachments(&ad)
	if gfx.query_attachments_state(atts) != .valid {
		gfx.destroy_attachments(atts)
		gfx.destroy_image(img)
		gfx.destroy_image(depth)
		return false
	}
	g.shadow = ShadowMap{
		size:  size
		img:   img
		depth: depth
		atts:  atts
	}
	return true
}

fn make_rgba_image(px []u8, w int, h int) gfx.Image {
	return make_rgba_image_mips(px, w, h, max_mip_levels)
}

// max_mip_levels: sokol's limit on the levels of an image (SG_MAX_MIPMAPS).
const max_mip_levels = 16

// make_rgba_image_mips uploads the image with its mipmap chain (each level half the size of the one before, a 2x2
// box filter, down to 1x1 or `levels` levels in all; 1 = no mipmaps). Without mipmaps, a texture seen far away or
// at a grazing angle (the ground) skips most of its texels and sparkles while the camera moves.
fn make_rgba_image_mips(px []u8, w int, h int, levels int) gfx.Image {
	mut chain := [px]
	mut cw, mut ch := w, h
	for chain.len < math.min(levels, max_mip_levels) && (cw > 1 || ch > 1) {
		next, nw, nh := downsample_rgba(chain.last(), cw, ch)
		chain << next
		cw, ch = nw, nh
	}
	mut d := gfx.ImageDesc{
		width:        w
		height:       h
		num_mipmaps:  chain.len
		pixel_format: .rgba8
		label:        c'velo3d-texture'
	}
	for i, level in chain {
		d.data.subimage[0][i] = gfx.Range{
			ptr:  level.data
			size: uint(level.len)
		}
	}
	return gfx.make_image(&d)
}

// downsample_rgba: the next mipmap level, each texel the average of (up to) 2x2 texels of `px`.
fn downsample_rgba(px []u8, w int, h int) ([]u8, int, int) {
	nw := math.max(1, w / 2)
	nh := math.max(1, h / 2)
	mut out := []u8{len: nw * nh * 4}
	for y in 0 .. nh {
		y0 := math.min(y * 2, h - 1)
		y1 := math.min(y * 2 + 1, h - 1)
		for x in 0 .. nw {
			x0 := math.min(x * 2, w - 1)
			x1 := math.min(x * 2 + 1, w - 1)
			a := (y0 * w + x0) * 4
			b := (y0 * w + x1) * 4
			c := (y1 * w + x0) * 4
			e := (y1 * w + x1) * 4
			o := (y * nw + x) * 4
			for k in 0 .. 4 {
				out[o + k] = u8((int(px[a + k]) + int(px[b + k]) + int(px[c + k]) + int(px[e + k]) + 2) / 4)
			}
		}
	}
	return out, nw, nh
}

// GpuModel — a model's meshes and their maps on the GPU. It keeps the model alive: `Gpu.models` finds it by address.
@[heap]
struct GpuModel {
	source &model3d.Model
mut:
	meshes []GpuMesh
	maps   []MeshMaps
}

// MeshMaps — the textures a model has for one of its meshes (white where it has none).
struct MeshMaps {
	tex     gfx.Image
	nrm     gfx.Image
	mr      gfx.Image
	has_tex bool
	has_nrm bool
	has_mr  bool
}

// model uploads a model's meshes and textures on first use.
fn (mut g Gpu) model(m &model3d.Model) &GpuModel {
	if gm := g.models[voidptr(m)] {
		return gm
	}
	mut gm := &GpuModel{
		source: unsafe { m }
	}
	for me in m.meshes {
		gm.meshes << upload_mesh(&me)
		tex, has_tex := g.model_texture(m, me.texture)
		nrm, has_nrm := g.model_texture(m, me.normal_texture)
		mr, has_mr := g.model_texture(m, me.mr_texture)
		gm.maps << MeshMaps{tex, nrm, mr, has_tex, has_nrm, has_mr}
	}
	g.models[voidptr(m)] = gm
	return gm
}

fn (mut g Gpu) model_texture(m &model3d.Model, i int) (gfx.Image, bool) {
	if i < 0 || i >= m.textures.len {
		return g.white, false
	}
	t := g.texture_from_bytes('model:${voidptr(m)}:tex${i}', m.textures[i].bytes) or {
		return g.white, false
	}
	return t.img, true
}

// mesh_for uploads `m` once under `key`.
fn (mut g Gpu) mesh_for(key string, m &model3d.MeshData) GpuMesh {
	if gm := g.meshes[key] {
		return gm
	}
	gm := upload_mesh(m)
	g.meshes[key] = gm
	return gm
}

fn upload_mesh(m &model3d.MeshData) GpuMesh {
	n := m.vertex_count()
	skinned := m.is_skinned()
	has_uv := m.uvs.len >= n * 2
	has_n := m.normals.len >= n * 3
	mut verts := []Vertex{cap: n}
	for i in 0 .. n {
		mut v := Vertex{
			px: m.positions[i * 3]
			py: m.positions[i * 3 + 1]
			pz: m.positions[i * 3 + 2]
			ny: 1
			w0: 1
		}
		if has_n {
			v = Vertex{
				...v
				nx: m.normals[i * 3]
				ny: m.normals[i * 3 + 1]
				nz: m.normals[i * 3 + 2]
			}
		}
		if has_uv {
			v = Vertex{
				...v
				u: m.uvs[i * 2]
				v: m.uvs[i * 2 + 1]
			}
		}
		if skinned {
			v = Vertex{
				...v
				j0: m.joints[i * 4]
				j1: m.joints[i * 4 + 1]
				j2: m.joints[i * 4 + 2]
				j3: m.joints[i * 4 + 3]
				w0: m.weights[i * 4]
				w1: m.weights[i * 4 + 1]
				w2: m.weights[i * 4 + 2]
				w3: m.weights[i * 4 + 3]
			}
		}
		verts << v
	}
	vbuf := gfx.make_buffer(&gfx.BufferDesc{
		data:  gfx.Range{
			ptr:  verts.data
			size: uint(verts.len * int(sizeof(Vertex)))
		}
		label: c'velo3d-vertices'
	})
	ibuf := gfx.make_buffer(&gfx.BufferDesc{
		type:  .indexbuffer
		data:  gfx.Range{
			ptr:  m.indices.data
			size: uint(m.indices.len * 4)
		}
		label: c'velo3d-indices'
	})
	return GpuMesh{
		vbuf:    vbuf
		ibuf:    ibuf
		count:   m.indices.len
		skinned: skinned
	}
}

// texture_from_bytes decodes an encoded image (PNG, JPEG, ...) once under `key`.
fn (mut g Gpu) texture_from_bytes(key string, bytes []u8) ?GpuTexture {
	if t := g.textures[key] {
		return if t.w > 0 { t } else { none }
	}
	if bytes.len == 0 {
		g.textures[key] = GpuTexture{}
		return none
	}
	// decoded outside the GC heap and freed right after the upload (see render.decode_image_bytes)
	img := render.decode_image_bytes(bytes, key) or {
		eprintln('[render3d] texture ${key}: ${err}')
		g.textures[key] = GpuTexture{}
		return none
	}
	px := unsafe { (&u8(img.data)).vbytes(img.width * img.height * 4) }
	t := GpuTexture{
		img: make_rgba_image(px, img.width, img.height)
		w:   img.width
		h:   img.height
	}
	render.free_decoded(img)
	g.textures[key] = t
	return t
}

// versioned_texture: a texture made from pixels that change now and then (terrain splat maps, painted skies):
// uploaded again, and the old image freed, when `version` changes. `make` (optional) builds the pixels lazily.
// `levels`: mipmap levels (see make_rgba_image_mips).
// current_texture: the texture made for `key` by versioned_texture, if it is still at `version`.
fn (g &Gpu) current_texture(key string, version int) ?gfx.Image {
	t := g.textures[key] or { return none }
	v := g.versions[key] or { return none }
	if t.w > 0 && v == version {
		return t.img
	}
	return none
}

fn (mut g Gpu) versioned_texture(key string, version int, levels int, px []u8, w int, h int) gfx.Image {
	if t := g.textures[key] {
		if g.versions[key] == version && t.w > 0 {
			return t.img
		}
		if t.w > 0 {
			gfx.destroy_image(t.img)
		}
	}
	if w <= 0 || h <= 0 || px.len < w * h * 4 {
		return g.white
	}
	t := GpuTexture{
		img: make_rgba_image_mips(px, w, h, levels)
		w:   w
		h:   h
	}
	g.textures[key] = t
	g.versions[key] = version
	return t.img
}

fn (mut g Gpu) texture_from_pixels(key string, px []u8, w int, h int) GpuTexture {
	if t := g.textures[key] {
		return t
	}
	t := GpuTexture{
		img: make_rgba_image(px, w, h)
		w:   w
		h:   h
	}
	g.textures[key] = t
	return t
}

// ---------- Procedural textures (patterns and particle shapes) ----------

pub const patterns = ['none', 'checker', 'grid', 'tiles', 'noise', 'stripes']
pub const particle_shapes = ['soft', 'spark', 'star', 'ring', 'smoke', 'square']

fn hash2(x int, y int) f32 {
	mut h := u32(x) * 374761393 + u32(y) * 668265263
	h = (h ^ (h >> 13)) * 1274126177
	return f32(h ^ (h >> 16)) / f32(4294967295)
}

// pattern_pixels: a 64x64 tileable grayscale-ish pattern (multiplied with the material color).
fn pattern_pixels(name string) ([]u8, int) {
	s := 64
	mut px := []u8{len: s * s * 4}
	for y in 0 .. s {
		for x in 0 .. s {
			mut v := f32(1)
			match name {
				'checker' {
					v = if (x / 32 + y / 32) % 2 == 0 { f32(1) } else { f32(0.72) }
				}
				'grid' {
					v = if x % 32 < 2 || y % 32 < 2 { f32(0.55) } else { f32(1) }
				}
				'tiles' {
					row := y / 16
					xx := x + if row % 2 == 1 { 16 } else { 0 }
					v = if y % 16 < 2 || xx % 32 < 2 {
						f32(0.6)
					} else {
						0.9 + 0.1 * hash2(xx / 32, row)
					}
				}
				'noise' {
					// value noise, two octaves, tileable
					mut acc := f32(0)
					for o in [8, 16] {
						cell := s / o
						cx, cy := x / cell, y / cell
						fx, fy := f32(x % cell) / f32(cell), f32(y % cell) / f32(cell)
						a := hash2(cx % o, cy % o)
						b := hash2((cx + 1) % o, cy % o)
						c := hash2(cx % o, (cy + 1) % o)
						d := hash2((cx + 1) % o, (cy + 1) % o)
						sx, sy := fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
						acc += (a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy) * if o == 8 {
							f32(0.65)
						} else {
							f32(0.35)
						}
					}
					v = 0.75 + 0.25 * acc
				}
				'stripes' {
					v = if (x + y) % 32 < 16 { f32(1) } else { f32(0.75) }
				}
				else {}
			}

			c := u8(math.min(v * 255, 255))
			i := (y * s + x) * 4
			px[i], px[i + 1], px[i + 2], px[i + 3] = c, c, c, 255
		}
	}
	return px, s
}

// shape_pixels: a 64x64 white particle sprite with alpha.
fn shape_pixels(name string) ([]u8, int) {
	s := 64
	mut px := []u8{len: s * s * 4}
	for y in 0 .. s {
		for x in 0 .. s {
			dx := (f32(x) + 0.5) / f32(s) * 2 - 1
			dy := (f32(y) + 0.5) / f32(s) * 2 - 1
			r := f32(math.sqrt(dx * dx + dy * dy))
			mut a := f32(0)
			match name {
				'spark' {
					// a bright core with a soft halo
					a = f32(math.max(f32(0), 1 - r)) * f32(math.max(f32(0), 1 - r))
					a = math.min(f32(1), a * 1.5 + f32(math.max(f32(0), 1 - r * 4)))
				}
				'star' {
					arms := f32(math.max(f32(0), 1 - math.abs(dx) * 8)) * f32(math.max(f32(0), 1 -
						math.abs(dy))) + f32(math.max(f32(0), 1 -
						math.abs(dy) * 8)) * f32(math.max(f32(0), 1 - math.abs(dx)))
					a = math.min(f32(1), arms + f32(math.max(f32(0), 1 - r * 3)))
				}
				'ring' {
					a = f32(math.max(f32(0), 1 - math.abs(r - 0.75) * 8))
				}
				'smoke' {
					n := hash2(x / 8, y / 8) * 0.35 + 0.65
					a = f32(math.max(f32(0), 1 - r)) * n
					a = a * a
				}
				'square' {
					a = if math.abs(dx) < 0.9 && math.abs(dy) < 0.9 { f32(1) } else { f32(0) }
				}
				else {
					// soft round blob
					a = f32(math.max(f32(0), 1 - r))
					a = a * a * (3 - 2 * a)
				}
			}

			i := (y * s + x) * 4
			px[i], px[i + 1], px[i + 2], px[i + 3] = 255, 255, 255, u8(math.min(a * 255, 255))
		}
	}
	return px, s
}

fn (mut g Gpu) pattern(name string) gfx.Image {
	if name == '' || name == 'none' {
		return g.white
	}
	if t := g.pats[name] {
		return t.img
	}
	px, s := pattern_pixels(name)
	t := g.texture_from_pixels('pattern:${name}', px, s, s)
	g.pats[name] = t
	return t.img
}

fn (mut g Gpu) shape(name string) gfx.Image {
	key := 'shape:${name}'
	if t := g.textures[key] {
		return t.img
	}
	px, s := shape_pixels(name)
	return g.texture_from_pixels(key, px, s, s).img
}

// pack_color: rgba8 in memory order for .ubyte4n.
fn pack_color(c core.Color) u32 {
	return u32(c.r) | (u32(c.g) << 8) | (u32(c.b) << 16) | (u32(c.a) << 24)
}
