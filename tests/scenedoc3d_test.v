import os
import time
import velo.core
import velo.assets
import velo.serialize
import velo.scenedoc
import velo.render3d

fn test_3d_scene_keeps_transform3d_values() {
	dir := os.join_path(os.temp_dir(), 'velo_doc3d_test_${time.now().unix_micro()}')
	os.mkdir_all(dir) or { panic(err) }
	os.write_file(os.join_path(dir, 'main.scene'), 'node Main {
  node Ground {
    Transform3D { position = [1, 2, 3]  scale = [240, 1, 240] }
    MeshRenderer3D { mesh = "grid" }
  }
}') or {
		panic(err)
	}
	os.write_file(os.join_path(dir, 'main.scene.meta'), 'id: main0001\nkind: scene\n') or {
		panic(err)
	}
	mut db := assets.open(dir) or { panic(err) }
	mut reg := serialize.new_registry()
	render3d.register_builtins(mut reg)
	mut loader := serialize.new_loader(reg, db)
	mut doc := scenedoc.open(mut loader, 'main.scene') or { panic(err) }
	g := doc.scene.root.find('Ground') or { panic('no Ground') }
	t := g.get_component[render3d.Transform3D]() or { panic('no Transform3D') }
	assert t.scale.x == 240, '${t.scale}'
	assert render3d.world_matrix(g).translation_part() == core.vec3(1, 2, 3)
}
