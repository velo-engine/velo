module model3d

import math
import velo.core

// hull: the mesh made ready to grow along its normals, for outlines. Vertices at the same place get the same normal,
// the mean of the faces around it, so nothing tears open at hard edges; every triangle faces the way its normals
// point, whatever its winding was.
pub fn (m &MeshData) hull() MeshData {
	n := m.vertex_count()
	mut lo := [f32(0), 0, 0]!
	mut hi := [f32(0), 0, 0]!
	for i in 0 .. n {
		for k in 0 .. 3 {
			v := m.positions[i * 3 + k]
			if i == 0 || v < lo[k] {
				lo[k] = v
			}
			if i == 0 || v > hi[k] {
				hi[k] = v
			}
		}
	}
	size := math.max(hi[0] - lo[0], math.max(hi[1] - lo[1], hi[2] - lo[2]))
	step := if size > 0 { f64(100000) / size } else { f64(1) }
	// vertices at the same place share a corner
	mut corners := map[u64]int{}
	mut corner := []int{len: n}
	for i in 0 .. n {
		mut key := u64(0)
		for k in 0 .. 3 {
			key = (key << 21) | u64(math.round(f64(m.positions[i * 3 + k] - lo[k]) * step))
		}
		if key !in corners {
			corners[key] = corners.len
		}
		corner[i] = corners[key]
	}
	mut sum := []core.Vec3{len: corners.len}
	has_n := m.normals.len >= n * 3
	mut indices := m.indices.clone()
	for t := 0; t + 2 < indices.len; t += 3 {
		ia, ib, ic := int(indices[t]), int(indices[t + 1]), int(indices[t + 2])
		a, b, c := m.position(ia), m.position(ib), m.position(ic)
		mut face := (b - a).cross(c - a).normalized()
		if has_n && face.dot(m.normal(ia) + m.normal(ib) + m.normal(ic)) < 0 {
			face = face.neg()
			indices[t + 1], indices[t + 2] = indices[t + 2], indices[t + 1]
		}
		// weighted by the angle, so a face counts the same however it is cut into triangles
		sum[corner[ia]] = sum[corner[ia]] + face.mul(corner_angle(a, b, c))
		sum[corner[ib]] = sum[corner[ib]] + face.mul(corner_angle(b, c, a))
		sum[corner[ic]] = sum[corner[ic]] + face.mul(corner_angle(c, a, b))
	}
	mut normals := []f32{cap: n * 3}
	for i in 0 .. n {
		mut v := sum[corner[i]]
		if v.length() < 0.001 {
			// faces back to back: a thin sheet
			v = if has_n { m.normal(i) } else { core.vec3(0, 1, 0) }
		}
		v = v.normalized()
		normals << v.x
		normals << v.y
		normals << v.z
	}
	return MeshData{
		...*m
		normals: normals
		indices: indices
	}
}

fn (m &MeshData) position(i int) core.Vec3 {
	return core.vec3(m.positions[i * 3], m.positions[i * 3 + 1], m.positions[i * 3 + 2])
}

fn (m &MeshData) normal(i int) core.Vec3 {
	return core.vec3(m.normals[i * 3], m.normals[i * 3 + 1], m.normals[i * 3 + 2])
}

// corner_angle: the angle of a triangle at `a`, in radians.
fn corner_angle(a core.Vec3, b core.Vec3, c core.Vec3) f32 {
	d := (b - a).normalized().dot((c - a).normalized())
	return f32(math.acos(if d > 1 {
		f32(1)
	} else if d < -1 {
		f32(-1)
	} else {
		d
	}))
}
