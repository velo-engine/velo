module main

import os
import velo.app
import velo.editor
import velo.serialize
import velo.core
import velo.render3d

// Velo 3D demo: an FBX hero (Mixamo "Fast Run") runs around a twilight arena collecting orbs, among slimes,
// drones, a stone golem, golden and shadow "echo" runners, torches, crystals and a portal.
//   v run examples/demo3d            run the game
//   v run examples/demo3d --editor   edit the arena in the editor's 3D view (Play tries it right away)
fn main() {
	assets_dir := os.join_path(os.dir(@FILE), 'assets')
	if '--editor' in os.args {
		mut ed := editor.new(
			title:       'Velo Editor — 3D demo'
			assets_dir:  assets_dir
			scene:       'scenes/main.scene'
			game_width:  1280
			game_height: 720
		) or {
			eprintln(err)
			exit(1)
		}
		register_components(mut ed.registry)
		ed.play_store.set_int('orbs', 0)
		ed.play_store.set_int('kills', 0)
		ed.run()
		return
	}
	mut game := app.new(
		title:      'Velo Engine — 3D demo'
		assets_dir: assets_dir
		scene:      'scenes/main.scene'
		width:      1280
		height:     720
		app_id:     'velo-demo3d'
		background: core.rgba(96, 104, 150, 255)
	) or {
		eprintln(err)
		exit(1)
	}
	set_renderer(render3d.install(mut game)) // 3D components + the 3D pass
	register_components(mut game.registry)
	game.store.set_int('orbs', 0)
	game.store.set_int('kills', 0)
	game.run()
}

// register_components: the game's components, for .scene files and the editor.
fn register_components(mut r serialize.Registry) {
	r.register[HeroController]()
	r.register[FollowCamera]()
	r.register[PathRunner]()
	r.register[SlimeHop]()
	r.register[DroneHover]()
	r.register[GolemWalk]()
	r.register[OrbPickup]()
	r.register[OrbSpawner]()
	r.register[Bob3D]()
	r.register[Spin3D]()
	r.register[Pulse3D]()
	r.register[StatsLabel]()
	r.register[Health]()
	r.register[HeroCombat]()
	r.register[Projectile]()
	r.register[GolemSlam]()
	r.register[DroneGun]()
	r.register[HealZone]()
}
