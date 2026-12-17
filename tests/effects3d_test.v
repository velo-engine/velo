import math
import os
import time
import velo.assets
import velo.core
import velo.model3d
import velo.render3d
import velo.serialize

// The web runtime has the same checks: webgl/tests/run.ts.
fn test_effects_load_from_a_scene() {
	dir := os.join_path(os.temp_dir(), 'velo_effects3d_test_${time.now().unix_micro()}')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'main.scene'), 'node Main {
  node Post { PostProcess3D { lift = [0, 10, 20]  gamma = 1.2  lut = @asset("0c000001")  vignette_center = [0.2, 0.4] } }
  node Plain { PostProcess3D { } }
  node Box { MeshRenderer3D { outline_width = 3  outline_color = [255, 0, 0] } }
  node Boom { Shockwave3D { radius = 9  autoplay = false } }
}') or {
		panic(err)
	}
	mut db := assets.open(dir) or { panic(err) }
	mut reg := serialize.new_registry()
	render3d.register_builtins(mut reg)
	mut loader := serialize.new_loader(reg, db)
	scene := loader.load_scene('main.scene') or { panic(err) }
	p := component[render3d.PostProcess3D](scene, 'Post')
	assert p.lift == core.rgba(0, 10, 20, 255)
	assert p.gamma == 1.2
	assert p.lut.id == '0c000001'
	assert p.vignette_center == core.vec2(0.2, 0.4)
	// the defaults change nothing
	d := component[render3d.PostProcess3D](scene, 'Plain')
	assert d.temperature == 0 && d.gamma == 1 && !d.lut.is_set()
	assert d.lift == core.rgba(0, 0, 0, 255) && d.gain == core.white
	assert d.vignette_softness == 1 && d.vignette_roundness == 0
	box := component[render3d.MeshRenderer3D](scene, 'Box')
	assert box.outline_width == 3 && box.outline_color == core.rgba(255, 0, 0, 255)
	assert render3d.MeshRenderer3D{}.outline_width == 0
	assert render3d.SkinnedModel3D{}.outline_width == 0
	boom := component[render3d.Shockwave3D](scene, 'Boom')
	assert boom.radius == 9 && boom.waves.len == 0
}

fn test_white_balance_keeps_the_brightness() {
	assert render3d.white_balance(0) == [f32(1), 1, 1]!
	for t in [f32(-1), 0.5, 1] {
		w := render3d.white_balance(t)
		assert math.abs(w[0] * 0.2126 + w[1] * 0.7152 + w[2] * 0.0722 - 1) < 0.0001
		assert (w[0] > w[2]) == (t > 0)
	}
}

fn test_vignette_is_complete_in_the_corners() {
	for roundness in [f32(0), 1] {
		s := render3d.vignette_scale(16.0 / 9.0, roundness)
		assert math.abs(math.sqrt(s[0] * s[0] + s[1] * s[1]) / 2 - 1) < 0.0001
	}
	// a circle: as far in pixels to every side
	c := render3d.vignette_scale(2, 1)
	assert math.abs(c[0] - 2 * c[1]) < 0.0001
}

fn test_look_up_tables() {
	px := render3d.neutral_lut(16)
	assert px.len == 256 * 16 * 4
	assert px[..4] == [u8(0), 0, 0, 255]
	assert px[15 * 4..15 * 4 + 3] == [u8(255), 0, 0]
	assert px[16 * 4..16 * 4 + 3] == [u8(0), 0, 17]
	assert px[256 * 4..256 * 4 + 3] == [u8(0), 17, 0]
	assert px[px.len - 4..] == [u8(255), 255, 255, 255]
	assert render3d.lut_squares(1024, 32) == 32
	assert render3d.lut_squares(512, 32) == 0
	assert render3d.lut_squares(1, 1) == 0
}

fn test_waves_run_and_end() {
	mut s := render3d.Shockwave3D{}
	for i in 0 .. 6 {
		s.play_at(core.vec3(i, 0, 0))
	}
	assert s.waves.len == 4
	assert s.waves[0].pos.x == 2
	s.update(0.3)
	assert s.waves.len == 4
	s.update(0.4)
	assert s.waves.len == 0
}

fn test_hull_closes_hard_edges() {
	mut cube := model3d.primitive('cube') or { panic('no cube') }
	// a triangle turned the wrong way comes out right
	cube.indices[0], cube.indices[1] = cube.indices[1], cube.indices[0]
	hull := cube.hull()
	assert hull.indices.len == cube.indices.len
	for i, p in hull.positions {
		assert math.abs(hull.normals[i] - (if p < 0 { f32(-1) } else { f32(1) }) / math.sqrtf(3)) < 0.0001
	}
}

fn component[T](scene &core.Scene, name string) &T {
	n := scene.root.find(name) or { panic('no ${name}') }
	return n.get_component[T]() or { panic('no component on ${name}') }
}
