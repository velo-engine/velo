import math
import os
import time
import velo.assets
import velo.render3d
import velo.serialize

fn near(a f32, b f32) bool {
	return math.abs(a - b) < 0.0005
}

fn test_srgb_curve() {
	assert render3d.to_linear(0) == 0
	assert near(render3d.to_linear(1), 1)
	assert near(render3d.to_linear(0.5), 0.2140)
	assert near(render3d.to_linear(0.02), 0.02 / 12.92)
	// both pieces of the curve meet
	assert near(render3d.to_linear(0.04045), render3d.to_linear(0.04046))
}

fn test_linear_light_is_a_choice_of_the_scene() {
	dir := os.join_path(os.temp_dir(), 'velo_colorspace_test_${time.now().unix_micro()}')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'main.scene'), 'node Main {
  node Old { Environment3D { ambient = 0.5 } }
  node New { Environment3D { linear_light = true } }
}') or {
		panic(err)
	}
	mut db := assets.open(dir) or { panic(err) }
	mut reg := serialize.new_registry()
	render3d.register_builtins(mut reg)
	mut loader := serialize.new_loader(reg, db)
	scene := loader.load_scene('main.scene') or { panic(err) }
	for name, want in {
		'Old': false
		'New': true
	} {
		n := scene.root.find(name) or { panic('no ${name}') }
		env := n.get_component[render3d.Environment3D]() or { panic('no Environment3D') }
		assert env.linear_light == want
	}
}
