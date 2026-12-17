import os
import time
import velo.core
import velo.assets
import velo.serialize
import velo.render3d

fn test_post_process_loads_from_a_scene() {
	dir := os.join_path(os.temp_dir(), 'velo_post3d_test_${time.now().unix_micro()}')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'main.scene'), 'node Main {
  node Post { PostProcess3D { tonemap = "aces"  exposure = 1.5  bloom = 0.5  tint = [255, 240, 220] } }
  node Plain { PostProcess3D { } }
}') or {
		panic(err)
	}
	mut db := assets.open(dir) or { panic(err) }
	mut reg := serialize.new_registry()
	render3d.register_builtins(mut reg)
	mut loader := serialize.new_loader(reg, db)
	scene := loader.load_scene('main.scene') or { panic(err) }
	p := component(scene, 'Post')
	assert p.tonemap == 'aces'
	assert p.exposure == 1.5
	assert p.bloom == 0.5
	assert p.tint == core.rgba(255, 240, 220, 255)
	// the defaults leave everything but the brightest light alone
	d := component(scene, 'Plain')
	assert d.tonemap == 'soft'
	assert d.exposure == 1 && d.contrast == 1 && d.saturation == 1 && d.vignette == 0
	assert d.tint == core.white
	assert d.bloom == 0
}

fn test_bloom_covers_the_same_part_of_every_screen() {
	full_hd := render3d.bloom_sizes(1920, 1080)
	assert full_hd[0] == [960, 540]!
	assert full_hd.last() == [15, 8]!
	assert render3d.bloom_sizes(960, 540).len == full_hd.len - 1
	assert render3d.bloom_sizes(8, 8).len == 1
	assert render3d.bloom_sizes(16384, 16384).len == 7
	assert render3d.bloom_sizes(1, 1).len == 0
}

fn component(scene &core.Scene, name string) &render3d.PostProcess3D {
	n := scene.root.find(name) or { panic('no ${name}') }
	return n.get_component[render3d.PostProcess3D]() or { panic('no PostProcess3D on ${name}') }
}
