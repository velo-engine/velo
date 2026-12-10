import encoding.base64
import velo.model3d

// A one-triangle glTF built in code: embedded buffer (positions + indices), one node moved by an animation.
fn tri_gltf() string {
	mut buf := []u8{}
	for f in [f32(0), 0, 0, 1, 0, 0, 0, 1, 0] {
		bits := *unsafe { &u32(&f) }
		buf << u8(bits)
		buf << u8(bits >> 8)
		buf << u8(bits >> 16)
		buf << u8(bits >> 24)
	}
	for i in [u16(0), 1, 2, 0] {
		buf << u8(i)
		buf << u8(i >> 8)
	}
	// animation: times [0, 1], translation y [0,0,0] -> [0,2,0]
	for f in [f32(0), 1, 0, 0, 0, 0, 2, 0] {
		bits := *unsafe { &u32(&f) }
		buf << u8(bits)
		buf << u8(bits >> 8)
		buf << u8(bits >> 16)
		buf << u8(bits >> 24)
	}
	b64 := base64.encode(buf)
	return '{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
"nodes":[{"name":"tri","mesh":0,"translation":[0,1,0]}],
"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],
"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,0,0,1]}}],
"animations":[{"name":"rise","samplers":[{"input":2,"output":3}],"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}],
"buffers":[{"byteLength":${buf.len},"uri":"data:application/octet-stream;base64,${b64}"}],
"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":8},{"buffer":0,"byteOffset":44,"byteLength":8},{"buffer":0,"byteOffset":52,"byteLength":24}],
"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},
{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"},
{"bufferView":2,"componentType":5126,"count":2,"type":"SCALAR"},
{"bufferView":3,"componentType":5126,"count":2,"type":"VEC3"}]}'
}

fn test_gltf_triangle() {
	m := model3d.import_gltf(tri_gltf().bytes(), '')!
	assert m.meshes.len == 1
	me := m.meshes[0]
	assert me.vertex_count() == 3
	assert me.indices == [u32(0), 1, 2]
	assert me.normals.len == 9 && me.uvs.len == 6
	// the node's translation is baked into rest positions
	assert me.positions[1] == 1 && me.positions[4] == 1 && me.positions[7] == 2
	assert me.color.r == 255 && me.color.g == 0
	// counter-clockwise triangle in the xy plane faces +z
	assert me.normals[2] > 0.99
	// the animated node became a bone with a baked 1 s clip at 30 fps
	assert m.bones.len == 1 && m.bones[0].name == 'tri'
	assert m.clips.len == 1 && m.clips[0].name == 'rise'
	assert m.clips[0].frame_count() == 31
	assert m.clips[0].t[30][0].y == 2
	assert m.clips[0].t[0][0].y == 0
	assert m.max.y == 2
}

fn test_glb_container() {
	json := '{"asset":{"version":"2.0"},"nodes":[],"meshes":[]}'
	mut d := []u8{}
	put := fn (mut d []u8, v u32) {
		d << u8(v)
		d << u8(v >> 8)
		d << u8(v >> 16)
		d << u8(v >> 24)
	}
	mut j := json.bytes()
	for j.len % 4 != 0 {
		j << u8(` `)
	}
	put(mut d, 0x46546C67)
	put(mut d, 2)
	put(mut d, u32(12 + 8 + j.len))
	put(mut d, u32(j.len))
	put(mut d, 0x4E4F534A)
	d << j
	// valid container, but no meshes
	if _ := model3d.import_gltf(d, '') {
		assert false
	} else {
		assert err.msg().contains('no meshes')
	}
}

fn test_not_gltf() {
	if _ := model3d.import_gltf('hello'.bytes(), '') {
		assert false
	}
}
