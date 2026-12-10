import math
import velo.core
import velo.render3d

fn close(a core.Vec3, b core.Vec3) bool {
	return math.abs(a.x - b.x) < 0.01 && math.abs(a.y - b.y) < 0.01 && math.abs(a.z - b.z) < 0.01
}

fn test_euler_round_trip() {
	for e in [core.vec3(0, 0, 0), core.vec3(30, 0, 0), core.vec3(0, 45, 0), core.vec3(0, 0, -60),
		core.vec3(20, 130, -35), core.vec3(-70, -100, 10), core.vec3(10, 179, 5)] {
		t := render3d.Transform3D{
			rotation: e
		}
		back := render3d.euler_from_quat(t.quat())
		assert close(back, e), '${e} -> ${back}'
	}
}

fn test_euler_gimbal_keeps_orientation() {
	t := render3d.Transform3D{
		rotation: core.vec3(90, 40, 25)
	}
	back := render3d.Transform3D{
		rotation: render3d.euler_from_quat(t.quat())
	}
	a := t.local_matrix().transform_dir(core.vec3(0.3, 0.5, 0.8))
	b := back.local_matrix().transform_dir(core.vec3(0.3, 0.5, 0.8))
	assert a.distance(b) < 0.01
}
