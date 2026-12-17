import velo.core
import velo.render3d

fn light(x f32, power f32, range f32) render3d.LightPoint {
	return render3d.LightPoint{
		pos:   core.vec3(x, 0, 0)
		range: range
		power: power
	}
}

// picked: the x positions of the chosen lights, in order.
fn picked(points []render3d.LightPoint, sized bool, eye core.Vec3) []f32 {
	best, n := render3d.strongest_lights(points, core.vec3(0, 0, 0), 0.5, sized, eye)
	return []f32{len: n, init: points[best[index]].pos.x}
}

fn test_lights_out_of_reach_do_not_take_a_place() {
	points := [light(100, 9, 5), light(101, 9, 5), light(102, 9, 5), light(103, 9, 5), light(1, 1, 5),
		light(3, 1, 5), light(2, 1, 5)]
	assert picked(points, true, core.vec3(0, 0, 20)) == [f32(1), 2, 3]
}

fn test_the_four_strongest_are_kept() {
	points := [light(4, 1, 10), light(1, 1, 10), light(5, 1, 10), light(2, 1, 10), light(3, 1, 10)]
	assert picked(points, true, core.vec3(0, 0, 20)) == [f32(1), 2, 3, 4]
	// a brighter light wins over a nearer one
	assert picked([light(1, 1, 10), light(3, 5, 10)], true, core.vec3(0, 0, 20)) == [
		f32(3),
		1,
	]
}

fn test_the_ground_takes_the_lights_near_the_eye() {
	points := [light(1, 1, 5), light(2, 1, 5), light(100, 1, 5), light(101, 1, 5), light(102, 1, 5),
		light(103, 1, 5)]
	assert picked(points, false, core.vec3(102, 0, 0)) == [f32(102), 101, 103, 100]
}

fn test_no_lights() {
	assert picked([], true, core.vec3(0, 0, 0)) == []
}
