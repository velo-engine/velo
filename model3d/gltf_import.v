module model3d

import os
import math
import encoding.base64
import x.json2
import velo.core

// glTF 2.0 -> Model, from `.glb` (binary container) and `.gltf` (JSON, with a `.bin` file or data URIs).
// Meshes (one MeshData per primitive), the skeleton (skin joints, animated nodes and their ancestors),
// skin weights (JOINTS_0 / WEIGHTS_0), every animation baked to a Clip at 30 fps, and the base color, normal and
// metallic-roughness textures with their factors.
// glTF is already in meters and y-up, so no unit or axis conversion is needed.
// Not read: Draco/meshopt compression, morph targets, cameras, lights, KHR_texture_transform, a second UV set.

const glb_magic = u32(0x46546C67) // 'glTF'
const glb_chunk_json = u32(0x4E4F534A)
const glb_chunk_bin = u32(0x004E4942)

struct GNode {
mut:
	name     string
	parent   int = -1
	children []int
	t        core.Vec3
	r        core.Quat = core.Quat.identity()
	s        core.Vec3 = core.Vec3{1, 1, 1}
	mesh     int       = -1
	skin     int       = -1
}

struct Gltf {
mut:
	root      map[string]json2.Any
	buffers   [][]u8
	accessors []json2.Any
	views     []json2.Any
	nodes     []GNode
	global    []core.Mat4 // node -> model space (filled by compute_globals)
	// skeleton
	bone_of  []int // node -> bone index, -1 = not a bone
	bone_src []int // bone -> node
	ibm_set  []bool
}

// ---------- JSON helpers ----------

fn jarr(m map[string]json2.Any, k string) []json2.Any {
	a := m[k] or { return []json2.Any{} }
	return a.as_array()
}

fn jobj(m map[string]json2.Any, k string) map[string]json2.Any {
	a := m[k] or { return map[string]json2.Any{} }
	return a.as_map()
}

fn jint(m map[string]json2.Any, k string, def int) int {
	a := m[k] or { return def }
	return a.int()
}

fn jf64(m map[string]json2.Any, k string, def f64) f64 {
	a := m[k] or { return def }
	return a.f64()
}

fn jstr(m map[string]json2.Any, k string) string {
	a := m[k] or { return '' }
	return a.str()
}

fn jbool(m map[string]json2.Any, k string) bool {
	a := m[k] or { return false }
	return a.bool()
}

fn jnums(m map[string]json2.Any, k string) []f64 {
	return jarr(m, k).map(it.f64())
}

// ---------- Byte helpers ----------

fn le_u16(b []u8, o int) u16 {
	return u16(b[o]) | (u16(b[o + 1]) << 8)
}

fn le_u32(b []u8, o int) u32 {
	return u32(b[o]) | (u32(b[o + 1]) << 8) | (u32(b[o + 2]) << 16) | (u32(b[o + 3]) << 24)
}

fn le_f32(b []u8, o int) f32 {
	return unsafe { *(&f32(&b[o])) }
}

fn comp_size(ct int) int {
	return match ct {
		5120, 5121 { 1 }
		5122, 5123 { 2 }
		5125, 5126 { 4 }
		else { 0 }
	}
}

fn type_ncomp(t string) int {
	return match t {
		'SCALAR' { 1 }
		'VEC2' { 2 }
		'VEC3' { 3 }
		'VEC4', 'MAT2' { 4 }
		'MAT3' { 9 }
		'MAT4' { 16 }
		else { 0 }
	}
}

// comp reads one component; `norm` maps integers to [0, 1] (unsigned) or [-1, 1] (signed).
fn comp(b []u8, o int, ct int, norm bool) f64 {
	mut v := f64(0)
	match ct {
		5120 {
			v = f64(i8(b[o]))
			if norm {
				v = math.max(v / 127.0, -1.0)
			}
		}
		5121 {
			v = f64(b[o])
			if norm {
				v /= 255.0
			}
		}
		5122 {
			v = f64(i16(le_u16(b, o)))
			if norm {
				v = math.max(v / 32767.0, -1.0)
			}
		}
		5123 {
			v = f64(le_u16(b, o))
			if norm {
				v /= 65535.0
			}
		}
		5125 {
			v = f64(le_u32(b, o))
		}
		else {
			v = f64(le_f32(b, o))
		}
	}

	return v
}

fn pct_decode(s string) string {
	if !s.contains('%') {
		return s
	}
	mut out := []u8{}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			hex := s[i + 1..i + 3]
			if v := hex.parse_int(16, 32) {
				out << u8(v)
				i += 3
				continue
			}
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

// load_uri: the bytes of a `data:` URI or of the file a relative URI names.
fn load_uri(uri string, dir string) ![]u8 {
	if uri.starts_with('data:') {
		comma := uri.index(',') or { return error('bad data URI') }
		return base64.decode(uri[comma + 1..])
	}
	p := pct_decode(uri)
	for cand in [os.join_path(dir, p), p] {
		if os.is_file(cand) {
			return os.read_bytes(cand)
		}
	}
	return error('cannot read ${uri}')
}

// ---------- Entry points ----------

// load_gltf reads a `.glb` or `.gltf` file; buffers and images the file names by path are read next to it.
pub fn load_gltf(path string) !&Model {
	data := os.read_bytes(path)!
	mut m := import_gltf(data, os.dir(path)) or { return error('${os.file_name(path)}: ${err}') }
	if m.name == '' {
		m.name = os.file_name(path).all_before_last('.')
	}
	return m
}

// load_model reads any supported model file by its extension: .fbx, .glb or .gltf.
pub fn load_model(path string) !&Model {
	return match path.all_after_last('.').to_lower() {
		'glb', 'gltf' { load_gltf(path) }
		else { load_fbx(path) }
	}
}

// import_gltf builds a Model from the bytes of a `.glb` file or of a `.gltf` JSON document;
// `dir` is where relative buffer and image URIs are looked up.
pub fn import_gltf(data []u8, dir string) !&Model {
	mut json_text := ''
	mut glb_bin := []u8{}
	if data.len >= 12 && le_u32(data, 0) == glb_magic {
		if le_u32(data, 4) != 2 {
			return error('only glTF 2.0 is supported')
		}
		total := int(math.min(f64(le_u32(data, 8)), f64(data.len)))
		mut o := 12
		for o + 8 <= total {
			clen := int(le_u32(data, o))
			ctype := le_u32(data, o + 4)
			o += 8
			if o + clen > data.len {
				return error('truncated GLB chunk')
			}
			if ctype == glb_chunk_json && json_text == '' {
				json_text = data[o..o + clen].bytestr()
			} else if ctype == glb_chunk_bin && glb_bin.len == 0 {
				glb_bin = data[o..o + clen].clone()
			}
			o += (clen + 3) & ~3
		}
		if json_text == '' {
			return error('GLB has no JSON chunk')
		}
	} else {
		json_text = data.bytestr()
	}
	any := json2.decode[json2.Any](json_text) or { return error('not a glTF file (${err})') }
	mut g := Gltf{
		root: any.as_map()
	}
	if jstr(jobj(g.root, 'asset'), 'version') == '' {
		return error('not a glTF file (no asset.version)')
	}
	for ext in jarr(g.root, 'extensionsRequired') {
		e := ext.str()
		if e in ['KHR_draco_mesh_compression', 'EXT_meshopt_compression'] {
			return error('${e} is not supported; export without mesh compression')
		}
	}
	g.accessors = jarr(g.root, 'accessors')
	g.views = jarr(g.root, 'bufferViews')
	for i, b in jarr(g.root, 'buffers') {
		bm := b.as_map()
		uri := jstr(bm, 'uri')
		if uri == '' {
			if i != 0 {
				return error('buffer ${i} has no data')
			}
			g.buffers << glb_bin
		} else {
			g.buffers << load_uri(uri, dir)!
		}
	}
	g.load_nodes()
	g.compute_globals()
	mut m := &Model{}
	g.build_skeleton(mut m)
	g.read_skins(mut m)!
	g.build_meshes(mut m, dir)!
	g.build_clips(mut m)!
	m.compute_bounds()
	return m
}

// ---------- Accessors ----------

// read_acc: `count * components` numbers of an accessor (integers converted when the accessor is `normalized`).
fn (g &Gltf) read_acc(i int) !([]f64, int) {
	if i < 0 || i >= g.accessors.len {
		return error('bad accessor ${i}')
	}
	a := g.accessors[i].as_map()
	count := jint(a, 'count', 0)
	nc := type_ncomp(jstr(a, 'type'))
	ct := jint(a, 'componentType', 0)
	cs := comp_size(ct)
	if nc == 0 || cs == 0 {
		return error('accessor ${i}: unsupported type')
	}
	norm := jbool(a, 'normalized')
	mut out := []f64{len: count * nc}
	bv := jint(a, 'bufferView', -1)
	if bv >= 0 {
		view, buf := g.view_data(bv)!
		base := jint(view, 'byteOffset', 0) + jint(a, 'byteOffset', 0)
		mut stride := jint(view, 'byteStride', 0)
		elem := nc * cs
		if stride == 0 {
			stride = elem
		}
		if count > 0 && base + (count - 1) * stride + elem > buf.len {
			return error('accessor ${i} reads past its buffer')
		}
		for e in 0 .. count {
			for c in 0 .. nc {
				out[e * nc + c] = comp(buf, base + e * stride + c * cs, ct, norm)
			}
		}
	}
	if sp := a['sparse'] {
		s := sp.as_map()
		n := jint(s, 'count', 0)
		ix := jobj(s, 'indices')
		vx := jobj(s, 'values')
		iview, ibuf := g.view_data(jint(ix, 'bufferView', -1))!
		vview, vbuf := g.view_data(jint(vx, 'bufferView', -1))!
		ict := jint(ix, 'componentType', 5125)
		ics := comp_size(ict)
		ibase := jint(iview, 'byteOffset', 0) + jint(ix, 'byteOffset', 0)
		vbase := jint(vview, 'byteOffset', 0) + jint(vx, 'byteOffset', 0)
		if ics == 0 || ibase + n * ics > ibuf.len || vbase + n * nc * cs > vbuf.len {
			return error('accessor ${i}: bad sparse data')
		}
		for k in 0 .. n {
			at := int(comp(ibuf, ibase + k * ics, ict, false))
			if at < 0 || at >= count {
				continue
			}
			for c in 0 .. nc {
				out[at * nc + c] = comp(vbuf, vbase + (k * nc + c) * cs, ct, norm)
			}
		}
	}
	return out, nc
}

fn (g &Gltf) view_data(bv int) !(map[string]json2.Any, []u8) {
	if bv < 0 || bv >= g.views.len {
		return error('bad bufferView ${bv}')
	}
	view := g.views[bv].as_map()
	bi := jint(view, 'buffer', 0)
	if bi < 0 || bi >= g.buffers.len {
		return error('bad buffer ${bi}')
	}
	return view, g.buffers[bi]
}

// ---------- Nodes ----------

fn (mut g Gltf) load_nodes() {
	arr := jarr(g.root, 'nodes')
	g.nodes = []GNode{len: arr.len}
	for i, n in arr {
		nm := n.as_map()
		mut gn := GNode{
			name: jstr(nm, 'name')
			mesh: jint(nm, 'mesh', -1)
			skin: jint(nm, 'skin', -1)
		}
		for c in jarr(nm, 'children') {
			ci := c.int()
			if ci >= 0 && ci < arr.len {
				gn.children << ci
			}
		}
		mat := jnums(nm, 'matrix')
		if mat.len == 16 {
			gn.t, gn.r, gn.s = core.Mat4.from_f64(mat).decompose()
		} else {
			t := jnums(nm, 'translation')
			r := jnums(nm, 'rotation')
			s := jnums(nm, 'scale')
			if t.len == 3 {
				gn.t = core.vec3(f32(t[0]), f32(t[1]), f32(t[2]))
			}
			if r.len == 4 {
				gn.r = core.Quat{f32(r[0]), f32(r[1]), f32(r[2]), f32(r[3])}.normalized()
			}
			if s.len == 3 {
				gn.s = core.vec3(f32(s[0]), f32(s[1]), f32(s[2]))
			}
		}
		g.nodes[i] = gn
	}
	for i in 0 .. g.nodes.len {
		for c in g.nodes[i].children {
			g.nodes[c].parent = i
		}
	}
}

fn (g &Gltf) local_matrix(i int) core.Mat4 {
	n := g.nodes[i]
	return core.Mat4.trs(n.t, n.r, n.s)
}

fn (mut g Gltf) compute_globals() {
	g.global = []core.Mat4{len: g.nodes.len, init: core.Mat4.identity()}
	mut done := []bool{len: g.nodes.len}
	for i in 0 .. g.nodes.len {
		g.compute_global(i, mut done, 0)
	}
}

fn (mut g Gltf) compute_global(i int, mut done []bool, depth int) {
	if done[i] || depth > g.nodes.len {
		return
	}
	done[i] = true // a cyclic file stops here instead of recursing forever
	p := g.nodes[i].parent
	local := g.local_matrix(i)
	if p >= 0 {
		g.compute_global(p, mut done, depth + 1)
		g.global[i] = g.global[p] * local
	} else {
		g.global[i] = local
	}
}

// scene_nodes: the nodes reachable from the default scene's roots, parents first.
fn (g &Gltf) scene_nodes() []int {
	scenes := jarr(g.root, 'scenes')
	mut roots := []int{}
	if scenes.len > 0 {
		si := jint(g.root, 'scene', 0)
		sc := scenes[if si >= 0 && si < scenes.len { si } else { 0 }].as_map()
		for r in jarr(sc, 'nodes') {
			if r.int() >= 0 && r.int() < g.nodes.len {
				roots << r.int()
			}
		}
	} else {
		for i, n in g.nodes {
			if n.parent < 0 {
				roots << i
			}
		}
	}
	mut out := []int{}
	mut seen := []bool{len: g.nodes.len}
	mut stack := roots.reverse()
	for stack.len > 0 {
		i := stack.pop()
		if seen[i] {
			continue
		}
		seen[i] = true
		out << i
		for c in g.nodes[i].children.reverse() {
			stack << c
		}
	}
	return out
}

// ---------- Skeleton ----------

fn (g &Gltf) node_name(i int) string {
	n := g.nodes[i].name
	return if n == '' { 'node${i}' } else { n }
}

// add_bone gives node `i` a bone, its ancestors first.
fn (mut g Gltf) add_bone(i int, mut m Model) {
	if g.bone_of[i] >= 0 {
		return
	}
	p := g.nodes[i].parent
	mut pb := -1
	if p >= 0 {
		g.add_bone(p, mut m)
		pb = g.bone_of[p]
	}
	if g.bone_of[i] >= 0 {
		return
	}
	n := g.nodes[i]
	g.bone_of[i] = m.bones.len
	g.bone_src << i
	m.bones << Bone{
		name:   g.node_name(i)
		parent: pb
		t:      n.t
		r:      n.r
		s:      n.s
	}
}

// build_skeleton: bones are the skin joints and the nodes animations move, plus their ancestors.
fn (mut g Gltf) build_skeleton(mut m Model) {
	g.bone_of = []int{len: g.nodes.len, init: -1}
	for sk in jarr(g.root, 'skins') {
		for j in jarr(sk.as_map(), 'joints') {
			if j.int() >= 0 && j.int() < g.nodes.len {
				g.add_bone(j.int(), mut m)
			}
		}
	}
	for an in jarr(g.root, 'animations') {
		for ch in jarr(an.as_map(), 'channels') {
			tg := jobj(ch.as_map(), 'target')
			ni := jint(tg, 'node', -1)
			if ni >= 0 && ni < g.nodes.len
				&& jstr(tg, 'path') in ['translation', 'rotation', 'scale'] {
				g.add_bone(ni, mut m)
			}
		}
	}
	g.ibm_set = []bool{len: m.bones.len}
}

// read_skins sets the inverse bind matrices of the joints.
fn (mut g Gltf) read_skins(mut m Model) ! {
	for sk in jarr(g.root, 'skins') {
		sm := sk.as_map()
		joints := jarr(sm, 'joints')
		ibm := jint(sm, 'inverseBindMatrices', -1)
		if ibm < 0 {
			continue
		}
		vals, nc := g.read_acc(ibm)!
		if nc != 16 {
			return error('inverseBindMatrices must be MAT4')
		}
		for k, j in joints {
			if j.int() < 0 || j.int() >= g.nodes.len || (k + 1) * 16 > vals.len {
				continue
			}
			b := g.bone_of[j.int()]
			if b >= 0 {
				m.bones[b].inverse_bind = core.Mat4.from_f64(vals[k * 16..(k + 1) * 16])
				g.ibm_set[b] = true
			}
		}
	}
}

// ---------- Meshes ----------

fn (g &Gltf) nearest_bone(i int) int {
	mut cur := i
	for cur >= 0 {
		if g.bone_of[cur] >= 0 {
			return g.bone_of[cur]
		}
		cur = g.nodes[cur].parent
	}
	return -1
}

struct GTextures {
mut:
	by_image map[int]int // glTF image -> Model.textures
}

// texture_slot: the Model.textures index of the glTF textureInfo `info` (-1 = none), reading the image once.
fn (g &Gltf) texture_slot(info map[string]json2.Any, dir string, mut m Model, mut tx GTextures) int {
	ti := jint(info, 'index', -1)
	textures := jarr(g.root, 'textures')
	if ti < 0 || ti >= textures.len {
		return -1
	}
	img := jint(textures[ti].as_map(), 'source', -1)
	if img < 0 {
		return -1
	}
	if idx := tx.by_image[img] {
		return idx
	}
	im := g.read_image(img, dir) or { return -1 }
	m.textures << im
	tx.by_image[img] = m.textures.len - 1
	return m.textures.len - 1
}

// apply_material: the base color, base color texture, normal map, metallic-roughness map and PBR factors of
// material `mi` (-1 = none) into `md`.
fn (g &Gltf) apply_material(mi int, dir string, mut m Model, mut tx GTextures, mut md MeshData) {
	mats := jarr(g.root, 'materials')
	if mi < 0 || mi >= mats.len {
		return
	}
	mat := mats[mi].as_map()
	pbr := jobj(mat, 'pbrMetallicRoughness')
	f := jnums(pbr, 'baseColorFactor')
	if f.len >= 3 {
		a := if f.len >= 4 { f[3] } else { 1.0 }
		md.color = core.rgba(u8(math.clamp(f[0], 0, 1) * 255), u8(math.clamp(f[1], 0, 1) * 255),
			u8(math.clamp(f[2], 0, 1) * 255), u8(math.clamp(a, 0, 1) * 255))
		md.linear_color = true
	}
	md.texture = g.texture_slot(jobj(pbr, 'baseColorTexture'), dir, mut m, mut tx)
	md.normal_texture = g.texture_slot(jobj(mat, 'normalTexture'), dir, mut m, mut tx)
	md.mr_texture = g.texture_slot(jobj(pbr, 'metallicRoughnessTexture'), dir, mut m, mut tx)
	// the glTF defaults are fully metallic and fully rough
	md.metallic = f32(jf64(pbr, 'metallicFactor', 1))
	md.roughness = f32(jf64(pbr, 'roughnessFactor', 1))
}

fn (g &Gltf) read_image(i int, dir string) ?Image {
	images := jarr(g.root, 'images')
	if i < 0 || i >= images.len {
		return none
	}
	im := images[i].as_map()
	uri := jstr(im, 'uri')
	if uri != '' {
		bytes := load_uri(uri, dir) or { return none }
		return Image{
			name:  jstr(im, 'name')
			bytes: bytes
			file:  if uri.starts_with('data:') { '' } else { os.join_path(dir, pct_decode(uri)) }
		}
	}
	bv := jint(im, 'bufferView', -1)
	view, buf := g.view_data(bv) or { return none }
	off := jint(view, 'byteOffset', 0)
	n := jint(view, 'byteLength', 0)
	if off < 0 || n <= 0 || off + n > buf.len {
		return none
	}
	return Image{
		name:  jstr(im, 'name')
		bytes: buf[off..off + n].clone()
	}
}

fn (mut g Gltf) build_meshes(mut m Model, dir string) ! {
	meshes := jarr(g.root, 'meshes')
	skins := jarr(g.root, 'skins')
	mut tx := GTextures{}
	for ni in g.scene_nodes() {
		node := g.nodes[ni]
		if node.mesh < 0 || node.mesh >= meshes.len {
			continue
		}
		mesh := meshes[node.mesh].as_map()
		// skin joint list: JOINTS_0 values index it
		mut joint_bone := []int{}
		skinned := node.skin >= 0 && node.skin < skins.len
		if skinned {
			for j in jarr(skins[node.skin].as_map(), 'joints') {
				joint_bone << if j.int() >= 0 && j.int() < g.nodes.len {
					g.bone_of[j.int()]
				} else {
					-1
				}
			}
		}
		// a rigid mesh follows the nearest bone above it (or its own)
		rigid_bone := if skinned { -1 } else { g.nearest_bone(ni) }
		xf := if skinned { core.Mat4.identity() } else { g.global[ni] }
		nxf := xf.inverse().transposed()
		for pi, prim_any in jarr(mesh, 'primitives') {
			prim := prim_any.as_map()
			if 'KHR_draco_mesh_compression' in jobj(prim, 'extensions') {
				return error('Draco compressed meshes are not supported; export without mesh compression')
			}
			mode := jint(prim, 'mode', 4)
			if mode !in [4, 5, 6] {
				continue // points and lines
			}
			attrs := jobj(prim, 'attributes')
			pos_i := jint(attrs, 'POSITION', -1)
			if pos_i < 0 {
				continue
			}
			pos, _ := g.read_acc(pos_i)!
			nv := pos.len / 3
			mut md := MeshData{
				name: if node.name != '' { node.name } else { jstr(mesh, 'name') }
			}
			if md.name == '' {
				md.name = 'mesh${node.mesh}_${pi}'
			}
			g.apply_material(jint(prim, 'material', -1), dir, mut m, mut tx, mut md)
			// positions (and normals) into model space
			for v in 0 .. nv {
				p := xf.transform_point(core.vec3(f32(pos[v * 3]), f32(pos[v * 3 + 1]), f32(pos[
					v * 3 + 2])))
				md.positions << p.x
				md.positions << p.y
				md.positions << p.z
			}
			// indices (triangle strips and fans become lists)
			mut raw := []u32{}
			ii := jint(prim, 'indices', -1)
			if ii >= 0 {
				iv, _ := g.read_acc(ii)!
				raw = iv.map(u32(it))
			} else {
				raw = []u32{len: nv, init: u32(index)}
			}
			for ix in raw {
				if int(ix) >= nv {
					return error('mesh ${md.name}: index out of range')
				}
			}
			match mode {
				4 {
					md.indices = raw[..raw.len - raw.len % 3].clone()
				}
				5 {
					for k in 0 .. raw.len - 2 {
						if k % 2 == 0 {
							md.indices << [raw[k], raw[k + 1], raw[k + 2]]
						} else {
							md.indices << [raw[k + 1], raw[k], raw[k + 2]]
						}
					}
				}
				else {
					for k in 1 .. raw.len - 1 {
						md.indices << [raw[0], raw[k], raw[k + 1]]
					}
				}
			}

			if md.indices.len == 0 {
				continue
			}
			// normals: given, or smoothed from the faces
			ni_acc := jint(attrs, 'NORMAL', -1)
			if ni_acc >= 0 {
				nrm, _ := g.read_acc(ni_acc)!
				for v in 0 .. nv {
					n := nxf.transform_dir(core.vec3(f32(nrm[v * 3]), f32(nrm[v * 3 + 1]), f32(nrm[
						v * 3 + 2]))).normalized()
					md.normals << n.x
					md.normals << n.y
					md.normals << n.z
				}
			} else {
				md.normals = smooth_normals(md.positions, md.indices)
			}
			// UVs (glTF's v = 0 is already the top of the image)
			uv_i := jint(attrs, 'TEXCOORD_0', -1)
			if uv_i >= 0 {
				uv, _ := g.read_acc(uv_i)!
				for v in 0 .. nv {
					md.uvs << f32(uv[v * 2])
					md.uvs << f32(uv[v * 2 + 1])
				}
			} else {
				md.uvs = []f32{len: nv * 2}
			}
			// skin weights
			ji := jint(attrs, 'JOINTS_0', -1)
			wi := jint(attrs, 'WEIGHTS_0', -1)
			if skinned && ji >= 0 && wi >= 0 {
				jn, _ := g.read_acc(ji)!
				wt, _ := g.read_acc(wi)!
				for v in 0 .. nv {
					mut sum := f32(0)
					mut ws := [f32(0), 0, 0, 0]
					mut bs := [0, 0, 0, 0]
					for j in 0 .. 4 {
						ji2 := int(jn[v * 4 + j])
						b := if ji2 >= 0 && ji2 < joint_bone.len { joint_bone[ji2] } else { -1 }
						if b >= 0 {
							bs[j] = b
							ws[j] = f32(wt[v * 4 + j])
							sum += ws[j]
						}
					}
					if sum <= 0 {
						ws = [f32(1), 0, 0, 0]
						sum = 1
					}
					for j in 0 .. 4 {
						md.joints << f32(bs[j])
						md.weights << ws[j] / sum
					}
				}
			} else if rigid_bone >= 0 {
				if !g.ibm_set[rigid_bone] {
					m.bones[rigid_bone].inverse_bind = g.global[g.bone_src[rigid_bone]].inverse()
					g.ibm_set[rigid_bone] = true
				}
				for _ in 0 .. nv {
					md.joints << f32(rigid_bone)
					md.joints << 0
					md.joints << 0
					md.joints << 0
					md.weights << 1
					md.weights << 0
					md.weights << 0
					md.weights << 0
				}
			}
			m.meshes << md
		}
	}
	if m.meshes.len == 0 {
		return error('no meshes')
	}
}

// smooth_normals: per-vertex normals averaged from the faces that share the vertex.
fn smooth_normals(pos []f32, idx []u32) []f32 {
	mut n := []f32{len: pos.len}
	for t := 0; t + 2 < idx.len; t += 3 {
		a, b, c := int(idx[t]) * 3, int(idx[t + 1]) * 3, int(idx[t + 2]) * 3
		pa := core.vec3(pos[a], pos[a + 1], pos[a + 2])
		pb := core.vec3(pos[b], pos[b + 1], pos[b + 2])
		pc := core.vec3(pos[c], pos[c + 1], pos[c + 2])
		fnrm := (pb - pa).cross(pc - pa) // area weighted
		for o in [a, b, c] {
			n[o] += fnrm.x
			n[o + 1] += fnrm.y
			n[o + 2] += fnrm.z
		}
	}
	for v := 0; v + 2 < n.len; v += 3 {
		d := core.vec3(n[v], n[v + 1], n[v + 2]).normalized()
		if d.length() < 0.5 {
			n[v], n[v + 1], n[v + 2] = 0, 1, 0
		} else {
			n[v], n[v + 1], n[v + 2] = d.x, d.y, d.z
		}
	}
	return n
}

// ---------- Animation ----------

// GChan — one animated property (translation, rotation or scale) of one bone.
struct GChan {
	times  []f64
	vals   []f64
	interp int // 0 linear, 1 step, 2 cubic spline
	nc     int // 3 or 4
}

// span finds the keys around `t`: indices lo and hi and the blend factor between them.
fn (c &GChan) span(t f64) (int, int, f64) {
	n := c.times.len
	if t <= c.times[0] {
		return 0, 0, 0.0
	}
	if t >= c.times[n - 1] {
		return n - 1, n - 1, 0.0
	}
	mut lo, mut hi := 0, n - 1
	for hi - lo > 1 {
		mid := (lo + hi) / 2
		if c.times[mid] <= t {
			lo = mid
		} else {
			hi = mid
		}
	}
	d := c.times[hi] - c.times[lo]
	return lo, hi, if d > 0 {
		(t - c.times[lo]) / d
	} else {
		0.0
	}
}

// value reads component `k` of key `i` (cubic splines store in-tangent, value, out-tangent per key).
fn (c &GChan) value(i int, k int) f64 {
	return if c.interp == 2 { c.vals[(i * 3 + 1) * c.nc + k] } else { c.vals[i * c.nc + k] }
}

// sample returns the channel's `nc` values at `t`, hermite/linear/step interpolated per component.
fn (c &GChan) sample(t f64) []f64 {
	lo, hi, k := c.span(t)
	mut out := []f64{len: c.nc}
	for j in 0 .. c.nc {
		if lo == hi || c.interp == 1 {
			out[j] = c.value(lo, j)
		} else if c.interp == 2 {
			dt := c.times[hi] - c.times[lo]
			v0 := c.value(lo, j)
			v1 := c.value(hi, j)
			b0 := c.vals[(lo * 3 + 2) * c.nc + j] * dt
			a1 := c.vals[(hi * 3) * c.nc + j] * dt
			k2 := k * k
			k3 := k2 * k
			out[j] = (2 * k3 - 3 * k2 + 1) * v0 + (k3 - 2 * k2 + k) * b0 + (-2 * k3 + 3 * k2) * v1 +
				(k3 - k2) * a1
		} else {
			out[j] = c.value(lo, j) + (c.value(hi, j) - c.value(lo, j)) * k
		}
	}
	return out
}

// sample_quat: rotations blend along the shorter arc (spline results are renormalized).
fn (c &GChan) sample_quat(t f64) core.Quat {
	lo, hi, k := c.span(t)
	// no closures here: V builds them as code at run time, which iOS devices kill the app for
	if lo == hi || c.interp == 1 {
		return c.key_quat(lo)
	}
	if c.interp == 2 {
		v := c.sample(t)
		return core.Quat{f32(v[0]), f32(v[1]), f32(v[2]), f32(v[3])}.normalized()
	}
	return c.key_quat(lo).slerp(c.key_quat(hi), f32(k))
}

fn (c &GChan) key_quat(i int) core.Quat {
	return core.Quat{f32(c.value(i, 0)), f32(c.value(i, 1)), f32(c.value(i, 2)), f32(c.value(i, 3))}.normalized()
}

fn (mut g Gltf) build_clips(mut m Model) ! {
	for ai, an in jarr(g.root, 'animations') {
		am := an.as_map()
		samplers := jarr(am, 'samplers')
		mut chans := map[string]GChan{} // '<bone>|T' / R / S
		mut tmax := 0.0
		for ch in jarr(am, 'channels') {
			cm := ch.as_map()
			tg := jobj(cm, 'target')
			ni := jint(tg, 'node', -1)
			what := match jstr(tg, 'path') {
				'translation' { 'T' }
				'rotation' { 'R' }
				'scale' { 'S' }
				else { '' }
			}

			si := jint(cm, 'sampler', -1)
			if ni < 0 || ni >= g.nodes.len || what == '' || si < 0 || si >= samplers.len {
				continue
			}
			bone := g.bone_of[ni]
			if bone < 0 {
				continue
			}
			sm := samplers[si].as_map()
			times, _ := g.read_acc(jint(sm, 'input', -1))!
			vals, nc := g.read_acc(jint(sm, 'output', -1))!
			interp := match jstr(sm, 'interpolation') {
				'STEP' { 1 }
				'CUBICSPLINE' { 2 }
				else { 0 }
			}

			want := if what == 'R' { 4 } else { 3 }
			keys := if interp == 2 { 3 } else { 1 }
			if times.len == 0 || nc != want || vals.len < times.len * keys * want {
				continue
			}
			if times[times.len - 1] > tmax {
				tmax = times[times.len - 1]
			}
			chans['${bone}|${what}'] = GChan{
				times:  times
				vals:   vals
				interp: interp
				nc:     want
			}
		}
		if chans.len == 0 {
			continue
		}
		frames := int(math.round(tmax * bake_fps)) + 1
		mut clip := Clip{
			name:     if jstr(am, 'name') != '' { jstr(am, 'name') } else { 'clip${ai}' }
			duration: f32(tmax)
			fps:      bake_fps
		}
		for f in 0 .. frames {
			t := f64(f) / bake_fps
			mut ft := []core.Vec3{len: m.bones.len}
			mut fr := []core.Quat{len: m.bones.len}
			mut fs := []core.Vec3{len: m.bones.len}
			for b in 0 .. m.bones.len {
				bone := m.bones[b]
				ft[b], fr[b], fs[b] = bone.t, bone.r, bone.s
				if ch := chans['${b}|T'] {
					v := ch.sample(t)
					ft[b] = core.vec3(f32(v[0]), f32(v[1]), f32(v[2]))
				}
				if ch := chans['${b}|R'] {
					fr[b] = ch.sample_quat(t)
				}
				if ch := chans['${b}|S'] {
					v := ch.sample(t)
					fs[b] = core.vec3(f32(v[0]), f32(v[1]), f32(v[2]))
				}
			}
			clip.t << ft
			clip.r << fr
			clip.s << fs
		}
		m.clips << clip
	}
	m.clips.sort(a.name < b.name)
}
