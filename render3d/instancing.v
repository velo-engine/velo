module render3d

import math
import sokol.gfx
import velo.core

// Instancing: opaque meshes that look the same but for their place and color are drawn with one call per mesh. The
// renderer sorts the items so that equal ones follow each other, cuts the list into runs and writes one Instance per
// item of the longer runs into a stream buffer. Skinned models, terrains and transparent meshes draw one by one.

// Instance — what differs between the copies of a mesh that are drawn together (64 bytes).
struct Instance {
	rows [12]f32 // the first three rows of the model matrix
	tint [4]f32
}

fn instance_of(world core.Mat4, tint [4]f32) Instance {
	m := world.m
	return Instance{
		rows: [m[0], m[4], m[8], m[12], m[1], m[5], m[9], m[13], m[2], m[6], m[10], m[14]]!
		tint: tint
	}
}

// Run — neighbors in the draw order that draw together.
struct Run {
	first int // in Renderer3D.solid
	count int
	start int // the first of its instances in Renderer3D.instances (count > 1)
}

// Copies — how often to draw a mesh: once with its own matrix (count 1), or from the instance buffer.
struct Copies {
	count  int = 1
	offset int // bytes into Gpu.inst_buf
}

// plan_runs cuts the sorted items into runs of equal ones and fills `instances`. `shapes`: only the geometry has to
// be equal (the shadow map has no colors).
fn (mut r Renderer3D) plan_runs(items []DrawItem, shapes bool) {
	r.runs.clear()
	r.instances.clear()
	mut i := 0
	for i < r.solid.len {
		a := items[r.solid[i].index]
		mut n := 1
		if r.instancing && a.kind == .mesh {
			for i + n < r.solid.len {
				b := items[r.solid[i + n].index]
				if b.kind != .mesh || !same_shape(a, b) || (!shapes && !same_look(a, b)) {
					break
				}
				n++
			}
		}
		r.runs << Run{i, n, r.instances.len}
		if n > 1 {
			for k in i .. i + n {
				it := items[r.solid[k].index]
				c := unsafe { &MeshRenderer3D(it.comp) }
				r.instances << instance_of(it.world, r.rgba(c.color, 1))
			}
		}
		i += n
	}
}

// same_shape: both items draw the same geometry.
fn same_shape(a DrawItem, b DrawItem) bool {
	x := unsafe { &MeshRenderer3D(a.comp) }
	y := unsafe { &MeshRenderer3D(b.comp) }
	if voidptr(x.model_data) != voidptr(y.model_data) {
		return false
	}
	return x.model_data != unsafe { nil }
		|| (x.mesh == y.mesh && (x.mesh != 'grid' || x.grid_cells == y.grid_cells))
}

// same_look: everything the uniforms, the textures and the pipeline are made from is equal, so the two differ in
// their matrix and color only. A new field that changes how a mesh is shaded belongs here and in item_state.
fn same_look(a DrawItem, b DrawItem) bool {
	x := unsafe { &MeshRenderer3D(a.comp) }
	y := unsafe { &MeshRenderer3D(b.comp) }
	if x.pbr != y.pbr || x.unlit != y.unlit || x.double_sided != y.double_sided
		|| x.receive_shadow != y.receive_shadow || x.rim != y.rim || x.metallic != y.metallic
		|| x.roughness != y.roughness || x.normal_strength != y.normal_strength
		|| x.emissive != y.emissive || x.emissive_strength != y.emissive_strength || x.uv_scale != y.uv_scale || x.uv_offset != y.uv_offset {
		return false
	}
	if x.outline_width != y.outline_width || x.outline_color != y.outline_color
		|| (x.outline_width > 0 && is_mirrored(a.world) != is_mirrored(b.world)) {
		return false
	}
	if a.lit_by != b.lit_by {
		return false
	}
	for i in 0 .. a.lit_by {
		if a.lights[i] != b.lights[i] {
			return false
		}
	}
	return x.pattern == y.pattern && x.texture.id == y.texture.id
		&& x.normal_map.id == y.normal_map.id && x.metal_rough_map.id == y.metal_rough_map.id
}

fn mix(h u64, v u64) u64 {
	return (h ^ v) * u64(1099511628211)
}

fn mix_f(h u64, v f32) u64 {
	return mix(h, u64(math.f32_bits(v)))
}

// shape_state: equal for items with the same geometry.
fn shape_state(c &MeshRenderer3D) u64 {
	if c.model_data != unsafe { nil } {
		return mix(14695981039346656037, u64(voidptr(c.model_data)))
	}
	h := mix(14695981039346656037, u64(c.mesh.hash()))
	return if c.mesh == 'grid' { mix(h, u64(c.grid_cells)) } else { h }
}

// look_state: equal for items that same_look accepts.
fn look_state(it DrawItem) u64 {
	c := unsafe { &MeshRenderer3D(it.comp) }
	mut h := shape_state(c)
	h = mix(h, u64(c.texture.id.hash()))
	h = mix(h, u64(c.pattern.hash()))
	h = mix(h, u64(c.normal_map.id.hash()))
	h = mix(h, u64(c.metal_rough_map.id.hash()))
	h = mix(h, u64(pack_color(c.emissive)))
	if c.outline_width > 0 {
		h = mix_f(mix(h, u64(pack_color(c.outline_color))), c.outline_width)
		h = mix(h, u64(is_mirrored(it.world)))
	}
	for v in [c.rim, c.emissive_strength, c.metallic, c.roughness, c.normal_strength, c.uv_scale.x,
		c.uv_scale.y, c.uv_offset.x, c.uv_offset.y]! {
		h = mix_f(h, v)
	}
	h = mix(h, u64(int(c.pbr) | int(c.unlit) << 1 | int(c.receive_shadow) << 2))
	for i in 0 .. it.lit_by {
		h = mix(h, u64(it.lights[i] + 1))
	}
	return h
}

// sort_casters orders the shadow casters so that equal shapes follow each other.
fn (mut r Renderer3D) sort_casters(casters []DrawItem) {
	r.solid.clear()
	for i, it in casters {
		r.solid << SolidKey{
			band:  int(it.kind)
			state: if it.kind == .mesh {
				shape_state(unsafe { &MeshRenderer3D(it.comp) })
			} else {
				0
			}
			index: i
		}
	}
	r.solid.sort_with_compare(compare_solid)
}

// copies_of: where a run's instances are, `base` = what upload_instances returned.
fn copies_of(run Run, base int) Copies {
	return Copies{
		count:  run.count
		offset: base + run.start * int(sizeof(Instance))
	}
}

// upload_instances appends the instances to the stream buffer, which grows as needed, and returns their byte offset.
fn (mut g Gpu) upload_instances(list []Instance) int {
	if list.len == 0 {
		return 0
	}
	size := list.len * int(sizeof(Instance))
	if g.inst_size == 0 || gfx.query_buffer_will_overflow(g.inst_buf, uint(size)) {
		// draws already made this frame keep the old buffer until the GPU is done with it (sokol sees to that)
		if g.inst_size > 0 {
			gfx.destroy_buffer(g.inst_buf)
		}
		g.inst_size = math.max(math.max(g.inst_size * 2, size), 256 * int(sizeof(Instance)))
		g.inst_buf = gfx.make_buffer(&gfx.BufferDesc{
			size:  uint(g.inst_size)
			usage: .stream
			label: c'velo3d-instances'
		})
	}
	return gfx.append_buffer(g.inst_buf, &gfx.Range{
		ptr:  list.data
		size: uint(size)
	})
}
