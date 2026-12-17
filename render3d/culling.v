module render3d

import math
import velo.core

// Culling: meshes and skinned models outside the camera's view are not drawn, and only the ones inside the shadow
// map's window are drawn into it. Each item is tested with a bounding sphere in world space; items without a known
// size (terrain, particles, trails) are always kept.

// Frustum: six planes (a, b, c, d) with the inside where a*x + b*y + c*z + d >= 0.
struct Frustum {
mut:
	planes [6][4]f32
}

// frustum_of: the planes of a view-projection matrix (OpenGL depth -1..1, column-major).
fn frustum_of(vp core.Mat4) Frustum {
	m := vp.m
	r0 := [m[0], m[4], m[8], m[12]]!
	r1 := [m[1], m[5], m[9], m[13]]!
	r2 := [m[2], m[6], m[10], m[14]]!
	r3 := [m[3], m[7], m[11], m[15]]!
	mut f := Frustum{}
	for i in 0 .. 4 {
		f.planes[0][i] = r3[i] + r0[i] // left
		f.planes[1][i] = r3[i] - r0[i] // right
		f.planes[2][i] = r3[i] + r1[i] // bottom
		f.planes[3][i] = r3[i] - r1[i] // top
		f.planes[4][i] = r3[i] + r2[i] // near
		f.planes[5][i] = r3[i] - r2[i] // far
	}
	for p in 0 .. 6 {
		pl := f.planes[p]
		l := f32(math.sqrt(pl[0] * pl[0] + pl[1] * pl[1] + pl[2] * pl[2]))
		if l > 0 {
			for i in 0 .. 4 {
				f.planes[p][i] /= l
			}
		}
	}
	return f
}

fn (f &Frustum) sphere_visible(c core.Vec3, radius f32) bool {
	for p in 0 .. 6 {
		pl := f.planes[p]
		if pl[0] * c.x + pl[1] * c.y + pl[2] * c.z + pl[3] < -radius {
			return false
		}
	}
	return true
}

// max_scale: the largest axis scale of a world matrix.
fn max_scale(w core.Mat4) f32 {
	mut s := f32(0)
	for i in 0 .. 3 {
		l := w.axis(i).length()
		if l > s {
			s = l
		}
	}
	return s
}

// item_sphere: the item's bounding sphere in world space; ok = false for items that are never culled.
fn item_sphere(kind ItemKind, comp voidptr, world core.Mat4) (core.Vec3, f32, bool) {
	match kind {
		.mesh {
			m := unsafe { &MeshRenderer3D(comp) }
			if m.model_data != unsafe { nil } {
				d := m.model_data
				mid := (d.min + d.max).mul(0.5)
				half := (d.max - d.min).mul(0.5).length()
				return world.transform_point(mid), half * max_scale(world), true
			}
			if m.model.is_set() {
				return core.Vec3{}, 0, false // not loaded yet
			}
			// built-in shapes fit in a unit cube around the origin (a grid or plane may be wider: keep them)
			if m.mesh == 'grid' {
				return core.Vec3{}, 0, false
			}
			return world.translation_part(), 0.9 * max_scale(world), true
		}
		.skinned {
			s := unsafe { &SkinnedModel3D(comp) }
			if s.data == unsafe { nil } {
				return core.Vec3{}, 0, false
			}
			d := s.data
			mid := (d.min + d.max).mul(0.5)
			// the rest pose's bounds; animations reach further (arms, attacks), so pad them
			half := (d.max - d.min).mul(0.5).length() * 1.5
			return world.transform_point(mid), half * max_scale(world), true
		}
		else {
			return core.Vec3{}, 0, false
		}
	}
}

// cull_to_view drops the meshes, skinned models and point lights outside the camera's frustum (projection without the Metal
// depth fix). Returns how many items (not lights) were dropped.
fn (mut r Renderer3D) cull_to_view(view_proj core.Mat4) int {
	if !r.culling {
		return 0
	}
	f := frustum_of(view_proj)
	// a light whose range is out of sight lights nothing that is seen
	mut lit := 0
	for l in r.lights.points {
		if f.sphere_visible(l.pos, l.range) {
			r.lights.points[lit] = l
			lit++
		}
	}
	r.lights.points.trim(lit)
	before := r.items.len
	// compacted in place, not with filter(fn [f] ...): iOS devices can't run V closures
	mut n := 0
	for i in 0 .. before {
		it := r.items[i]
		if !it.sized || f.sphere_visible(it.center, it.radius) {
			r.items[n] = it
			n++
		}
	}
	r.items.trim(n)
	return before - r.items.len
}

// in_shadow_window: whether a caster can land in the shadow map: its sphere overlaps the map's square window
// (light view space, centered at cx, cy, half-size `half`). Items without a size always pass.
fn in_shadow_window(it DrawItem, light_view core.Mat4, cx f32, cy f32, half f32) bool {
	c, rad := it.center, it.radius
	if !it.sized {
		return true
	}
	l := light_view.transform_point(c)
	return math.abs(l.x - cx) <= half + rad && math.abs(l.y - cy) <= half + rad
}

// casts_into_view: whether a caster's shadow can be seen: the caster itself, or the ground its shadow falls on
// (the sphere slid along the light by about its own height), is inside the camera's frustum.
fn casts_into_view(it DrawItem, f &Frustum, light_dir core.Vec3) bool {
	c, rad := it.center, it.radius
	if !it.sized {
		return true
	}
	if f.sphere_visible(c, rad) {
		return true
	}
	dy := if math.abs(light_dir.y) < 0.2 { f32(0.2) } else { f32(math.abs(light_dir.y)) }
	reach := (c.y + rad) / dy
	for k in 1 .. 4 {
		p := c + light_dir.mul(reach * f32(k) / 3)
		if f.sphere_visible(p, rad) {
			return true
		}
	}
	return false
}
