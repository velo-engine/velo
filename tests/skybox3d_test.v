import math
import os
import time
import velo.assets
import velo.render3d
import velo.serialize

// The web runtime paints the same sky: webgl/tests/run.ts checks the same numbers.
fn test_noise() {
	assert math.abs(render3d.value_noise(1.25, -3.5, 3) - 0.218189) < 0.0001
	assert math.abs(render3d.value_noise(40.1, 7.75, 20) - 0.248643) < 0.0001
}

fn test_reflections_are_a_choice_of_the_sky() {
	dir := os.join_path(os.temp_dir(), 'velo_skybox_test_${time.now().unix_micro()}')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'main.scene'), 'node Main {
  node Plain { Skybox3D { clouds = 0.2 } }
  node Shiny { Skybox3D { reflections = 0.8 } }
}') or {
		panic(err)
	}
	mut db := assets.open(dir) or { panic(err) }
	mut reg := serialize.new_registry()
	render3d.register_builtins(mut reg)
	mut loader := serialize.new_loader(reg, db)
	scene := loader.load_scene('main.scene') or { panic(err) }
	for name, want in {
		'Plain': f32(0)
		'Shiny': f32(0.8)
	} {
		n := scene.root.find(name) or { panic('no ${name}') }
		sky := n.get_component[render3d.Skybox3D]() or { panic('no Skybox3D') }
		assert sky.reflections == want
	}
}
