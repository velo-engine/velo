// velo.render3d for the WebGL runtime (render3d/*.v): the 3D components (Transform3D, Camera3D, lights,
// MeshRenderer3D, SkinnedModel3D, BoneAttach3D, Particles3D, Trail3D) and the renderer that draws them with WebGL,
// between the 2D world and the HUD (Canvas nodes), like on desktop. Same shaders as the GLSL ES 3.0 desktop path
// (rewritten to GLSL ES 1.0 when the browser only has WebGL 1).

import * as V from './v.ts'
import * as core from './core.ts'
import * as assets from './assets.ts'
import * as serialize from './serialize.ts'
import * as model3d from './model3d.ts'
import { Vec2, Vec3, Quat, Mat4, Color, vec2, vec3, rgba } from './core.ts'
import type { FieldSpec } from './core.ts'
import type { App } from './app.ts'
import type { Gfx } from './gfx.ts'

// ---------- Transform3D ----------

// Transform3D — where a node is in the 3D world. Nested nodes combine their parents' Transform3D (a node without one
// passes its parent's through). Characters and models face +z when rotation.y = 0.
export class Transform3D extends core.Component {
	static __vname = 'render3d.Transform3D'
	static __fields: FieldSpec[] = [
		{ name: 'position', type: 'Vec3' },
		{ name: 'rotation', type: 'Vec3' },
		{ name: 'scale', type: 'Vec3' },
	]
	position = new Vec3()
	// Euler angles in degrees, applied z (roll), then x (pitch), then y (yaw), like Unity.
	rotation = new Vec3()
	scale = new Vec3(1, 1, 1)

	quat(): Quat {
		return Quat.yaw(this.rotation.y).mul(Quat.axis_angle(vec3(1, 0, 0), this.rotation.x)).mul(Quat.axis_angle(vec3(0, 0, 1), this.rotation.z))
	}
	local_matrix(): Mat4 {
		return Mat4.trs(this.position, this.quat(), this.scale)
	}
	world_matrix(): Mat4 {
		return world_matrix(this.node)
	}
	world_position(): Vec3 {
		return world_matrix(this.node).translation_part()
	}
	// forward: the direction the node faces (+z of its rotation), in world space.
	forward(): Vec3 {
		return world_matrix(this.node).axis(2).normalized()
	}
	// face turns the node around y toward a world direction (ignoring its height).
	face(dir: Vec3) {
		if (dir.x * dir.x + dir.z * dir.z < 1e-8) return
		this.rotation.y = (Math.atan2(dir.x, dir.z) * 180) / Math.PI
	}
	// turn_toward eases the yaw toward a direction by at most `deg` degrees.
	turn_toward(dir: Vec3, deg: number) {
		if (dir.x * dir.x + dir.z * dir.z < 1e-8) return
		const want = (Math.atan2(dir.x, dir.z) * 180) / Math.PI
		let d = want - this.rotation.y
		while (d > 180) d -= 360
		while (d < -180) d += 360
		this.rotation.y += d > deg ? deg : d < -deg ? -deg : d
	}
}

// world_matrix: the node's transform in the world (identity for a node with no Transform3D on its path).
export function world_matrix(n: core.Node): Mat4 {
	const m = Mat4.identity()
	const tmp = new Float32Array(16)
	let cur: core.Node | null = n
	while (cur !== null) {
		for (const c of cur.components) {
			if (c instanceof Transform3D) {
				core.mat4_mul_into(tmp, c.local_matrix().m, m.m)
				m.m.set(tmp)
				break
			}
		}
		cur = cur.parent
	}
	return m
}

// transform3d: the node's Transform3D, added if missing.
export function transform3d(n: core.Node): Transform3D {
	const t = n.get_component<Transform3D>(Transform3D)
	if (t !== null) return t
	return n.add_component(Transform3D, new Transform3D())
}

// ---------- Camera ----------

// Camera3D — the eye of the 3D world: the first active one in the tree is used. It looks along -z of its node;
// `target` (a node path from the scene root) makes it look at that node instead.
export class Camera3D extends core.Component {
	static __vname = 'render3d.Camera3D'
	static __fields: FieldSpec[] = [
		{ name: 'fov', type: 'f32' },
		{ name: 'near', type: 'f32' },
		{ name: 'far', type: 'f32' },
		{ name: 'target', type: 'string' },
	]
	fov = 60 // vertical, degrees
	near = 0.1
	far = 400
	target = ''
	// filled by the renderer every frame
	view = Mat4.identity()
	projection = Mat4.identity()
	eye = new Vec3()

	compute(aspect: number) {
		const m = world_matrix(this.node)
		this.eye = m.translation_part()
		let looked = false
		if (this.target !== '' && this.node.scene) {
			const n = this.node.scene.find(this.target)
			if (n !== null) {
				this.view = Mat4.look_at(this.eye, world_matrix(n).translation_part().op_add(vec3(0, 1, 0)), vec3(0, 1, 0))
				looked = true
			}
		}
		if (!looked) this.view = m.inverse()
		this.projection = Mat4.perspective(this.fov, aspect, this.near, this.far)
	}
	// world_to_screen: a world point in 0..1 screen coordinates (x right, y down) and whether it is in front.
	world_to_screen(p: Vec3): [Vec2, boolean] {
		const [ndc, w] = this.projection.op_mul(this.view).project(p)
		return [vec2((ndc.x + 1) / 2, (1 - ndc.y) / 2), w > 0]
	}
	// screen_ray: the ray from the eye through a 0..1 screen point (origin, direction).
	screen_ray(s: Vec2): [Vec3, Vec3] {
		const inv = this.projection.op_mul(this.view).inverse()
		const x = s.x * 2 - 1
		const y = 1 - s.y * 2
		const [near] = inv.project(vec3(x, y, -1))
		const [far] = inv.project(vec3(x, y, 1))
		return [near, far.op_sub(near).normalized()]
	}
}

// ---------- Lights and environment ----------

// DirectionalLight3D — the sun: parallel light from `direction` (the way the light travels).
export class DirectionalLight3D extends core.Component {
	static __vname = 'render3d.DirectionalLight3D'
	static __fields: FieldSpec[] = [
		{ name: 'direction', type: 'Vec3' },
		{ name: 'color', type: 'Color' },
		{ name: 'intensity', type: 'f32' },
		{ name: 'shadows', type: 'bool' },
		{ name: 'shadow_distance', type: 'f32' },
		{ name: 'shadow_strength', type: 'f32' },
		{ name: 'shadow_bias', type: 'f32' },
		{ name: 'shadow_resolution', type: 'int' },
	]
	direction = new Vec3(-0.4, -1, -0.3)
	color = rgba(255, 244, 228, 255)
	intensity = 1
	// With `shadows` on, the first sun renders a shadow map every frame around the camera: opaque meshes with
	// `cast_shadow` throw shadows onto meshes with `receive_shadow` (and replace the round blob shadows).
	shadows = false
	shadow_distance = 40 // how far from the camera shadows reach (meters); shorter gives sharper shadows
	shadow_strength = 0.7 // 0..1: how dark the shadows are
	shadow_bias = 0.05 // offset (meters) against self-shadowing speckle
	shadow_resolution = 2048 // shadow map size in pixels (a power of two)
}

// PointLight3D — light from the node's position, fading to nothing at `range`. The renderer uses the first 4.
export class PointLight3D extends core.Component {
	static __vname = 'render3d.PointLight3D'
	static __fields: FieldSpec[] = [
		{ name: 'color', type: 'Color' },
		{ name: 'intensity', type: 'f32' },
		{ name: 'range', type: 'f32' },
		{ name: 'flicker', type: 'f32' },
	]
	color = rgba(255, 170, 80, 255)
	intensity = 1.5
	range = 6
	flicker = 0 // 0..1: random flicker of the intensity (fire)
}

// Environment3D — ambient light (sky above, ground below) and distance fog.
export class Environment3D extends core.Component {
	static __vname = 'render3d.Environment3D'
	static __fields: FieldSpec[] = [
		{ name: 'sky', type: 'Color' },
		{ name: 'ground', type: 'Color' },
		{ name: 'ambient', type: 'f32' },
		{ name: 'fog_color', type: 'Color' },
		{ name: 'fog_density', type: 'f32' },
		{ name: 'linear_light', type: 'bool' },
	]
	sky = rgba(150, 170, 210, 255)
	ground = rgba(80, 70, 60, 255)
	ambient = 0.45
	fog_color = rgba(150, 170, 200, 255)
	fog_density = 0.015
	linear_light = false // calculate with amounts of light instead of screen colors
}

// ---------- Skybox (render3d/terrain.v) ----------

// Skybox3D — the background of the 3D world: an equirectangular panorama image (`texture`, 2:1) or a sky painted from
// colors, with a sun disk and soft clouds. `reflections` mirrors it in PBR meshes.
export class Skybox3D extends core.Component {
	static __vname = 'render3d.Skybox3D'
	static __fields: FieldSpec[] = [
		{ name: 'texture', type: 'asset:texture' },
		{ name: 'top', type: 'Color' },
		{ name: 'horizon', type: 'Color' },
		{ name: 'bottom', type: 'Color' },
		{ name: 'sun_size', type: 'f32' },
		{ name: 'sun_color', type: 'Color' },
		{ name: 'clouds', type: 'f32' },
		{ name: 'cloud_color', type: 'Color' },
		{ name: 'seed', type: 'int' },
		{ name: 'rotation', type: 'f32' },
		{ name: 'brightness', type: 'f32' },
		{ name: 'tint', type: 'Color' },
		{ name: 'reflections', type: 'f32' },
	]
	texture = new assets.AssetRef('', assets.Texture)
	top = rgba(62, 124, 214, 255)
	horizon = rgba(196, 222, 246, 255)
	bottom = rgba(120, 132, 140, 255)
	sun_size = 0.035 // radians, 0 = no sun
	sun_color = rgba(255, 246, 220, 255)
	clouds = 0.45 // 0..1 cover (painted sky only)
	cloud_color = rgba(255, 255, 255, 255)
	seed = 3
	rotation = 0 // degrees around y
	brightness = 1
	tint = core.white.clone()
	reflections = 0 // how strongly PBR meshes mirror the sky, 1 = as bright as it is, 0 = off

	// painted_signature: what the painted sky depends on.
	painted_signature(sun: Vec3): string {
		const c = [this.top, this.horizon, this.bottom, this.sun_color, this.cloud_color].map(pack_color)
		return [...c, this.sun_size, this.clouds, this.seed, sun.x, sun.y, sun.z].join()
	}

	// procedural_pixels: the painted sky as a 512x256 equirectangular image, for the direction toward the sun.
	procedural_pixels(sun: Vec3): Uint8Array {
		const w = 512
		const h = 256
		const px = new Uint8Array(w * h * 4)
		const sd = sun.normalized()
		const rgb = (c: Color) => [c.r / 255, c.g / 255, c.b / 255]
		const [top, horizon, bottom, sun_color, cloud_color] = [this.top, this.horizon, this.bottom, this.sun_color, this.cloud_color].map(rgb)
		const c = [0, 0, 0]
		for (let y = 0; y < h; y++) {
			const phi = ((y + 0.5) / h) * Math.PI
			const dy = Math.cos(phi)
			const far = dy >= 0 ? top : bottom
			const k = Math.pow(Math.abs(dy), dy >= 0 ? 0.55 : 0.4)
			for (let x = 0; x < w; x++) {
				const th = ((x + 0.5) / w) * 2 * Math.PI
				const dx = Math.sin(phi) * Math.sin(th)
				const dz = Math.sin(phi) * Math.cos(th)
				for (let i = 0; i < 3; i++) c[i] = horizon[i] + (far[i] - horizon[i]) * k
				// clouds: noise on a plane above the eye, thinning toward the horizon
				if (this.clouds > 0 && dy > 0.02) {
					const cx = (dx / dy) * 2.2
					const cz = (dz / dy) * 2.2
					let sum = 0
					let amp = 0.5
					let f = 1
					for (let o = 0; o < 5; o++) {
						sum += amp * value_noise(cx * f, cz * f, this.seed + o * 17)
						amp *= 0.5
						f *= 2.1
					}
					const cover = smooth01((sum - (1 - this.clouds) * 0.85) / 0.18) * smooth01((dy - 0.02) / 0.25) * 0.9
					const shade = 0.86 + 0.14 * smooth01(sum * 1.4 - 0.2)
					for (let i = 0; i < 3; i++) c[i] += (cloud_color[i] * shade - c[i]) * cover
				}
				// sun disk and glow
				if (this.sun_size > 0) {
					const ang = Math.acos(Math.min(1, Math.max(-1, dx * sd.x + dy * sd.y + dz * sd.z)))
					const glow = Math.exp(-ang / (this.sun_size * 4)) * 0.45
					const disk = smooth01((this.sun_size - ang) / (this.sun_size * 0.25))
					for (let i = 0; i < 3; i++) {
						c[i] += sun_color[i] * glow
						c[i] += (sun_color[i] - c[i]) * disk
					}
				}
				const o = (y * w + x) * 4
				for (let i = 0; i < 3; i++) px[o + i] = Math.trunc(Math.min(255, Math.max(0, c[i] * 255)))
				px[o + 3] = 255
			}
		}
		return px
	}
}

function smooth01(x: number): number {
	const v = Math.min(1, Math.max(0, x))
	return v * v * (3 - 2 * v)
}

function hash_noise(x: number, z: number, seed: number): number {
	let h = (Math.imul(x, 374761393) + Math.imul(z, 668265263) + Math.imul(seed, 2246822519)) >>> 0
	h = Math.imul(h ^ (h >>> 13), 1274126177) >>> 0
	h = (h ^ (h >>> 16)) >>> 0
	return (h & 0xffffff) / 0xffffff
}

// value_noise: smooth 2D value noise, 0..1.
export function value_noise(x: number, z: number, seed: number): number {
	const xi = Math.floor(x)
	const zi = Math.floor(z)
	const fx = x - xi
	const fz = z - zi
	const ux = fx * fx * (3 - 2 * fx)
	const uz = fz * fz * (3 - 2 * fz)
	const a = hash_noise(xi, zi, seed)
	const b = hash_noise(xi + 1, zi, seed)
	const c = hash_noise(xi, zi + 1, seed)
	const d = hash_noise(xi + 1, zi + 1, seed)
	return a + (b - a) * ux + (c - a) * uz + (a - b - c + d) * ux * uz
}

// ---------- Mesh renderer ----------

// MeshRenderer3D — draws a built-in shape or a model (rigid, rest pose) at the node's Transform3D.
export class MeshRenderer3D extends core.Component {
	static __vname = 'render3d.MeshRenderer3D'
	static __fields: FieldSpec[] = [
		{ name: 'mesh', type: 'string', choices: ['cube', 'sphere', 'cylinder', 'cone', 'capsule', 'plane', 'torus', 'ring', 'disc', 'grid'] },
		{ name: 'model', type: 'asset:model' },
		{ name: 'texture', type: 'asset:texture' },
		{ name: 'pattern', type: 'string', choices: ['none', 'checker', 'grid', 'tiles', 'noise', 'stripes'] },
		{ name: 'color', type: 'Color' },
		{ name: 'emissive', type: 'Color' },
		{ name: 'emissive_strength', type: 'f32' },
		{ name: 'rim', type: 'f32' },
		{ name: 'blend', type: 'string', choices: ['opaque', 'alpha', 'additive'] },
		{ name: 'unlit', type: 'bool' },
		{ name: 'double_sided', type: 'bool' },
		{ name: 'uv_scale', type: 'Vec2' },
		{ name: 'uv_scroll', type: 'Vec2' },
		{ name: 'grid_cells', type: 'int' },
		{ name: 'shadow', type: 'bool' },
		{ name: 'shadow_size', type: 'f32' },
		{ name: 'cast_shadow', type: 'bool' },
		{ name: 'receive_shadow', type: 'bool' },
		{ name: 'pbr', type: 'bool' },
		{ name: 'metallic', type: 'f32' },
		{ name: 'roughness', type: 'f32' },
		{ name: 'normal_map', type: 'asset:texture' },
		{ name: 'metal_rough_map', type: 'asset:texture' },
		{ name: 'normal_strength', type: 'f32' },
		{ name: 'outline_width', type: 'f32' },
		{ name: 'outline_color', type: 'Color' },
	]
	mesh = 'cube'
	model = new assets.AssetRef('', assets.Model) // draws the model's meshes instead of `mesh`
	texture = new assets.AssetRef('', assets.Texture)
	pattern = 'none' // a built-in texture
	color = core.white.clone()
	emissive = rgba(0, 0, 0, 255)
	emissive_strength = 1 // above 1 it is brighter than white, for PostProcess3D.bloom
	rim = 0
	blend = 'opaque'
	unlit = false
	double_sided = false
	uv_scale = vec2(1, 1)
	uv_scroll = new Vec2() // uv offset per second
	grid_cells = 16
	shadow = false // a soft round shadow on the ground (y = 0) under the node
	shadow_size = 1
	// real shadows from the sun's shadow map (see DirectionalLight3D.shadows)
	cast_shadow = true
	receive_shadow = true
	// physically based shading (Cook-Torrance GGX) instead of the cel-shaded look; `metallic` and `roughness`
	// (0..1) are for built-in shapes, a model uses its own material values
	pbr = false
	metallic = 0
	roughness = 0.5
	// tangent-space normal map (OpenGL / glTF convention, green up) and a glTF metallic-roughness map
	// (green = roughness, blue = metallic) for built-in shapes; a model brings its own maps
	normal_map = new assets.AssetRef('', assets.Texture)
	metal_rough_map = new assets.AssetRef('', assets.Texture)
	normal_strength = 1
	// a line around the shape, so many pixels wide on a screen 1080 pixels high (scaled with the height), 0 = none
	outline_width = 0
	outline_color = rgba(0, 0, 0, 255)
	model_data: model3d.Model | null = null
	model_owned = false // set_model: built in code, not in the model cache
	model_ver = 0
	uv_offset = new Vec2()

	on_load() {
		this.reload_model()
	}
	on_destroy() {
		if (this.model_data !== null && !this.model_owned) {
			release_model(this.model.id)
		}
		this.model_data = null
	}
	// set_model draws a model built in code instead of `mesh` or a model asset (uploaded to the GPU once).
	set_model(model: model3d.Model) {
		if (this.model_data !== null && !this.model_owned) release_model(this.model.id)
		this.model = new assets.AssetRef('', assets.Model)
		this.model_data = model
		this.model_owned = true
	}
	reload_model() {
		if (!this.model.is_set() || !this.node || !this.node.scene) return
		this.model_data = acquire_model(this.node.scene.assets, this.model.id)
	}
	update(dt: number) {
		let ox = this.uv_offset.x + this.uv_scroll.x * dt
		let oy = this.uv_offset.y + this.uv_scroll.y * dt
		this.uv_offset = vec2(ox - Math.trunc(ox), oy - Math.trunc(oy))
		if (this.model.is_set() && this.model_data === null) this.reload_model()
	}
}

// ---------- Skinned model + animator ----------

// SkinnedModel3D — draws an animated model and plays its clips, cross-fading when the clip changes. Its pose is
// updated in `update`, so game code can read bone positions.
export class SkinnedModel3D extends core.Component {
	static __vname = 'render3d.SkinnedModel3D'
	static __fields: FieldSpec[] = [
		{ name: 'model', type: 'asset:model' },
		{ name: 'clip', type: 'string' },
		{ name: 'speed', type: 'f32' },
		{ name: 'playing', type: 'bool' },
		{ name: 'looping', type: 'bool' },
		{ name: 'in_place', type: 'bool' },
		{ name: 'fade', type: 'f32' },
		{ name: 'color', type: 'Color' },
		{ name: 'emissive', type: 'Color' },
		{ name: 'rim', type: 'f32' },
		{ name: 'shadow', type: 'bool' },
		{ name: 'shadow_size', type: 'f32' },
		{ name: 'cast_shadow', type: 'bool' },
		{ name: 'receive_shadow', type: 'bool' },
		{ name: 'pbr', type: 'bool' },
		{ name: 'normal_strength', type: 'f32' },
		{ name: 'outline_width', type: 'f32' },
		{ name: 'outline_color', type: 'Color' },
	]
	model = new assets.AssetRef('', assets.Model)
	clip = '' // '' = the model's first clip
	speed = 1
	playing = true
	looping = true
	// keep the root bone over the node (drop the clip's forward/sideways motion) so game code moves the character
	in_place = true
	fade = 0.2 // seconds to blend into a new clip
	color = core.white.clone()
	emissive = rgba(0, 0, 0, 255)
	rim = 0
	shadow = true
	shadow_size = 0.9
	// real shadows from the sun's shadow map (see DirectionalLight3D.shadows)
	cast_shadow = true
	receive_shadow = true
	// physically based shading with the model's own metallic/roughness values and maps; normal maps work with or
	// without it
	pbr = false
	normal_strength = 1
	// a line around the shape, so many pixels wide on a screen 1080 pixels high (scaled with the height), 0 = none
	outline_width = 0
	outline_color = rgba(0, 0, 0, 255)
	// state
	time = 0
	data: model3d.Model | null = null
	pose = new model3d.Pose()
	globals: Mat4[] = []
	skin: Mat4[] = []
	prev_clip = -1
	prev_time = 0
	fade_left = 0
	cur_clip = -1
	prev_pose = new model3d.Pose()
	flash = 0 // 0..1 white flash (hits), fades out by itself
	flash_rate = 4

	on_load() {
		this.load()
	}
	on_destroy() {
		if (this.data !== null) {
			release_model(this.model.id)
			this.data = null
		}
	}
	load() {
		if (this.data !== null || !this.model.is_set() || !this.node || !this.node.scene) return
		this.data = acquire_model(this.node.scene.assets, this.model.id)
		if (this.data !== null) {
			this.pose = this.data.rest_pose()
			this.cur_clip = this.data.clip_index(this.clip)
			this.evaluate()
		}
	}
	// play switches to clip `name` (blending over `fade` seconds); playing the current clip again does nothing.
	play(name: string) {
		if (this.data === null) {
			this.clip = name
			return
		}
		const ci = this.data.clip_index(name)
		if (ci < 0 || ci === this.cur_clip) return
		this.prev_clip = this.cur_clip
		this.prev_time = this.time
		this.fade_left = this.fade
		this.cur_clip = ci
		this.clip = name
		this.time = 0
		this.playing = true
	}
	clips(): string[] {
		return this.data === null ? [] : this.data.clips.map((c) => c.name)
	}
	hit_flash() {
		this.flash = 1
	}
	update(dt: number) {
		this.load()
		if (this.data === null) return
		if (this.playing) {
			this.time += dt * this.speed
			this.prev_time += dt * this.speed
		}
		if (this.fade_left > 0) this.fade_left -= dt
		if (this.flash > 0) this.flash = Math.max(0, this.flash - dt * this.flash_rate)
		this.evaluate()
	}
	evaluate() {
		const m = this.data!
		if (this.cur_clip < 0) this.cur_clip = m.clip_index(this.clip)
		m.sample(this.cur_clip, this.time, this.looping, this.pose)
		if (this.fade_left > 0 && this.prev_clip >= 0 && this.fade > 0) {
			m.sample(this.prev_clip, this.prev_time, true, this.prev_pose)
			const w = this.fade_left / this.fade // weight of the old clip
			const blended = this.prev_pose.clone()
			blended.blend(this.pose, 1 - w)
			this.pose = blended
		}
		if (this.in_place) {
			for (let i = 0; i < m.bones.length; i++) {
				const b = m.bones[i]
				if (b.parent < 0 && i < this.pose.t.length) {
					const t = this.pose.t[i].clone()
					t.x = b.t.x
					t.z = b.t.z
					this.pose.t[i] = t
				}
			}
		}
		m.globals(this.pose, this.globals)
		m.skin_matrices(this.globals, this.skin)
	}
	// bone_world: where bone `name` is in the world (null if there is no such bone).
	bone_world(name: string): Mat4 | null {
		if (this.data === null) return null
		const i = this.data.bone_index(name)
		if (i < 0 || i >= this.globals.length) return null
		return world_matrix(this.node).op_mul(this.globals[i])
	}
}

// BoneAttach3D — keeps its node at a bone of a SkinnedModel3D on a parent node (weapons, hand effects).
export class BoneAttach3D extends core.Component {
	static __vname = 'render3d.BoneAttach3D'
	static __fields: FieldSpec[] = [
		{ name: 'bone', type: 'string' },
		{ name: 'offset', type: 'Vec3' },
	]
	bone = '' // e.g. "RightHand" (the "mixamorig:" prefix is optional)
	offset = new Vec3()

	update(_dt: number) {
		const parent = this.node.parent
		if (parent === null) return
		const sk = parent.get_component<SkinnedModel3D>(SkinnedModel3D)
		if (sk === null) return
		const m = sk.bone_world(this.bone)
		if (m === null) return
		const local = world_matrix(parent).inverse().op_mul(m)
		transform3d(this.node).position = local.transform_point(this.offset)
	}
}

// ---------- Particles ----------

class Particle3D {
	pos = new Vec3()
	vel = new Vec3()
	age = 0
	life = 1
	size = 1 // size multiplier (random per particle)
	rot = 0 // degrees
	spin = 0
	shade = 0 // 0..1, picks a color between color_start and color_alt
}

const particle_fields: FieldSpec[] = [
	{ name: 'preset', type: 'string', choices: ['none', 'fire', 'smoke', 'sparkle', 'magic', 'dust', 'explosion', 'fireflies', 'portal', 'snow', 'rain', 'heal', 'embers'] },
	{ name: 'emitting', type: 'bool' },
	{ name: 'rate', type: 'f32' },
	{ name: 'burst', type: 'int' },
	{ name: 'lifetime', type: 'f32' },
	{ name: 'lifetime_spread', type: 'f32' },
	{ name: 'speed', type: 'f32' },
	{ name: 'speed_spread', type: 'f32' },
	{ name: 'direction', type: 'Vec3' },
	{ name: 'spread', type: 'f32' },
	{ name: 'gravity', type: 'Vec3' },
	{ name: 'drag', type: 'f32' },
	{ name: 'size_start', type: 'f32' },
	{ name: 'size_end', type: 'f32' },
	{ name: 'size_spread', type: 'f32' },
	{ name: 'color_start', type: 'Color' },
	{ name: 'color_alt', type: 'Color' },
	{ name: 'color_end', type: 'Color' },
	{ name: 'shape', type: 'string', choices: ['soft', 'spark', 'star', 'ring', 'smoke', 'square'] },
	{ name: 'emit_shape', type: 'string', choices: ['point', 'sphere', 'ring', 'box', 'disc'] },
	{ name: 'radius', type: 'f32' },
	{ name: 'box', type: 'Vec3' },
	{ name: 'additive', type: 'bool' },
	{ name: 'spin', type: 'f32' },
	{ name: 'max_particles', type: 'int' },
	{ name: 'local', type: 'bool' },
	{ name: 'offset', type: 'Vec3' },
]

const rnd = () => Math.random()
const rnd_sym = () => Math.random() * 2 - 1

function random_unit(): Vec3 {
	for (;;) {
		const v = vec3(rnd_sym(), rnd_sym(), rnd_sym())
		const l = v.length()
		if (l > 0.001 && l <= 1) return v.mul(1 / l)
	}
}

// Particles3D — camera-facing sprites emitted from the node (fire, smoke, sparks, magic, dust, weather).
// `preset` fills in the look; any field set in the scene (or code) to something other than its default wins.
export class Particles3D extends core.Component {
	static __vname = 'render3d.Particles3D'
	static __fields: FieldSpec[] = particle_fields
	preset = 'none'
	emitting = true
	rate = 20 // particles per second
	burst = 0 // emitted at once when the component starts (and by `emit`)
	lifetime = 1
	lifetime_spread = 0.3
	speed = 1
	speed_spread = 0.3
	direction = new Vec3(0, 1, 0)
	spread = 25 // degrees around `direction` (180 = every way)
	gravity = new Vec3()
	drag = 0
	size_start = 0.3
	size_end = 0
	size_spread = 0.3
	color_start = core.white.clone()
	color_alt = core.white.clone()
	color_end = rgba(255, 255, 255, 0)
	shape = 'soft'
	emit_shape = 'point'
	radius = 0.5
	box = new Vec3(1, 1, 1)
	additive = true
	spin = 0
	max_particles = 400
	local = false // move with the node instead of staying where they were emitted
	offset = new Vec3() // emit from `offset` relative to the node
	particles: Particle3D[] = []
	acc = 0
	applied = false
	origin = Mat4.identity()

	on_load() {
		this.apply_preset()
	}
	start() {
		this.origin = world_matrix(this.node)
		if (this.burst > 0) this.emit(this.burst)
	}
	// emit spawns `n` particles now (explosions, pickups, hits).
	emit(n: number) {
		this.origin = world_matrix(this.node)
		for (let i = 0; i < n; i++) {
			if (this.particles.length >= this.max_particles) break
			this.particles.push(this.new_particle())
		}
	}
	new_particle(): Particle3D {
		let lp: Vec3
		switch (this.emit_shape) {
			case 'sphere':
				lp = random_unit().mul(this.radius * Math.cbrt(rnd()))
				break
			case 'ring': {
				const a = rnd() * 2 * Math.PI
				lp = vec3(Math.sin(a) * this.radius, 0, Math.cos(a) * this.radius)
				break
			}
			case 'disc': {
				const a = rnd() * 2 * Math.PI
				const r = this.radius * Math.sqrt(rnd())
				lp = vec3(Math.sin(a) * r, 0, Math.cos(a) * r)
				break
			}
			case 'box':
				lp = vec3((rnd_sym() * this.box.x) / 2, (rnd_sym() * this.box.y) / 2, (rnd_sym() * this.box.z) / 2)
				break
			default:
				lp = new Vec3()
		}
		lp = lp.op_add(this.offset)
		const d = this.direction.normalized()
		let dir = d
		if (this.spread > 0) {
			const cos_max = Math.cos((Math.min(this.spread, 180) * Math.PI) / 180)
			const z = cos_max + (1 - cos_max) * rnd()
			const a = rnd() * 2 * Math.PI
			const sr = Math.sqrt(Math.max(0, 1 - z * z))
			const up = Math.abs(d.y) < 0.99 ? vec3(0, 1, 0) : vec3(1, 0, 0)
			const t = d.cross(up).normalized()
			const b = d.cross(t)
			dir = t.mul(sr * Math.cos(a)).op_add(b.mul(sr * Math.sin(a))).op_add(d.mul(z))
		}
		const sp = this.speed * (1 + this.speed_spread * rnd_sym())
		const q = new Particle3D()
		q.pos = lp
		q.vel = dir.mul(sp)
		if (!this.local) {
			q.pos = this.origin.transform_point(lp)
			q.vel = this.origin.transform_dir(q.vel)
		}
		q.life = this.lifetime * (1 - this.lifetime_spread * rnd())
		q.size = 1 + this.size_spread * rnd_sym()
		q.rot = rnd() * 360
		q.spin = this.spin * rnd_sym()
		q.shade = rnd()
		return q
	}
	update(dt: number) {
		this.origin = world_matrix(this.node)
		if (this.emitting && this.rate > 0) {
			this.acc += this.rate * dt
			while (this.acc >= 1) {
				this.acc -= 1
				if (this.particles.length < this.max_particles) this.particles.push(this.new_particle())
			}
		}
		const damp = Math.max(0, 1 - this.drag * dt)
		const gx = this.gravity.x * dt, gy = this.gravity.y * dt, gz = this.gravity.z * dt
		let j = 0
		const ps = this.particles
		for (let i = 0; i < ps.length; i++) {
			const q = ps[i]
			q.age += dt
			if (q.age >= q.life) continue
			const v = q.vel
			v.x = (v.x + gx) * damp
			v.y = (v.y + gy) * damp
			v.z = (v.z + gz) * damp
			q.pos.x += v.x * dt
			q.pos.y += v.y * dt
			q.pos.z += v.z * dt
			q.rot += q.spin * dt
			ps[j++] = q
		}
		ps.length = j
	}
	count(): number {
		return this.particles.length
	}
	// apply_preset copies the preset's look into every field still at its default value.
	apply_preset() {
		if (this.applied || this.preset === '' || this.preset === 'none') return
		this.applied = true
		const pre = preset_particles(this.preset)
		if (pre === null) return
		const def = new Particles3D()
		const self = this as any
		for (const f of particle_fields) {
			if (f.name === 'preset') continue
			const cur = self[f.name]
			const d = (def as any)[f.name]
			const same = typeof cur === 'object' ? cur.op_eq(d) : cur === d
			if (same) {
				const p = (pre as any)[f.name]
				self[f.name] = typeof p === 'object' ? p.clone() : p
			}
		}
	}
}

// preset_particles: the look of a named preset (fields at their defaults stay untouched by apply_preset).
export function preset_particles(name: string): Particles3D | null {
	const p = (fields: Partial<Particles3D>) => V.make(Particles3D, fields)
	switch (name) {
		case 'fire':
			return p({ rate: 60, lifetime: 0.9, speed: 1.2, spread: 12, emit_shape: 'disc', radius: 0.18, size_start: 0.55, size_end: 0.05, color_start: rgba(255, 210, 90, 255), color_alt: rgba(255, 120, 30, 255), color_end: rgba(200, 30, 10, 0), gravity: vec3(0, 0.8, 0), spin: 90 })
		case 'smoke':
			return p({ rate: 12, lifetime: 2.5, speed: 0.8, spread: 15, size_start: 0.4, size_end: 1.6, shape: 'smoke', additive: false, color_start: rgba(90, 90, 95, 150), color_alt: rgba(60, 60, 65, 150), color_end: rgba(140, 140, 150, 0), drag: 0.5, spin: 40 })
		case 'sparkle':
			return p({ rate: 25, lifetime: 0.8, speed: 0.6, spread: 180, emit_shape: 'sphere', radius: 0.4, size_start: 0.25, size_end: 0, shape: 'star', color_start: rgba(255, 250, 200, 255), color_alt: rgba(255, 220, 90, 255), color_end: rgba(255, 200, 60, 0), spin: 180 })
		case 'magic':
			return p({ rate: 50, lifetime: 1.4, speed: 0.5, spread: 30, emit_shape: 'ring', radius: 0.7, size_start: 0.22, size_end: 0, shape: 'spark', color_start: rgba(120, 200, 255, 255), color_alt: rgba(200, 120, 255, 255), color_end: rgba(80, 60, 255, 0), gravity: vec3(0, 0.6, 0) })
		case 'dust':
			return p({ rate: 0, lifetime: 0.7, speed: 0.8, spread: 70, size_start: 0.25, size_end: 0.7, shape: 'smoke', additive: false, color_start: rgba(190, 170, 140, 150), color_alt: rgba(160, 140, 110, 150), color_end: rgba(200, 185, 160, 0), drag: 3, gravity: vec3(0, -0.5, 0) })
		case 'explosion':
			return p({ rate: 0, burst: 80, emitting: false, lifetime: 0.9, speed: 6, speed_spread: 0.6, spread: 180, size_start: 0.6, size_end: 0.05, shape: 'spark', color_start: rgba(255, 230, 140, 255), color_alt: rgba(255, 110, 30, 255), color_end: rgba(120, 20, 0, 0), drag: 2.5, gravity: vec3(0, -4, 0), max_particles: 200 })
		case 'fireflies':
			return p({ rate: 6, lifetime: 5, speed: 0.3, spread: 180, emit_shape: 'box', box: vec3(16, 2, 16), offset: vec3(0, 1.2, 0), size_start: 0.12, size_end: 0.12, shape: 'spark', color_start: rgba(210, 255, 120, 255), color_alt: rgba(255, 240, 120, 255), color_end: rgba(160, 255, 80, 0) })
		case 'portal':
			return p({ rate: 70, lifetime: 1.2, speed: 0.2, spread: 180, emit_shape: 'ring', radius: 1.1, size_start: 0.2, size_end: 0, shape: 'spark', color_start: rgba(255, 120, 230, 255), color_alt: rgba(140, 90, 255, 255), color_end: rgba(60, 40, 200, 0), gravity: vec3(0, 1.2, 0), local: true })
		case 'snow':
			return p({ rate: 40, lifetime: 6, speed: 0.4, spread: 20, direction: vec3(0, -1, 0), emit_shape: 'box', box: vec3(30, 0.5, 30), offset: vec3(0, 10, 0), size_start: 0.08, size_end: 0.08, additive: false, color_start: rgba(255, 255, 255, 230), color_alt: rgba(230, 240, 255, 230), color_end: rgba(255, 255, 255, 0), gravity: vec3(0, -0.6, 0), max_particles: 600 })
		case 'rain':
			return p({ rate: 300, lifetime: 0.8, speed: 14, spread: 2, direction: vec3(0.1, -1, 0), emit_shape: 'box', box: vec3(30, 0.5, 30), offset: vec3(0, 10, 0), size_start: 0.05, size_end: 0.05, shape: 'square', additive: false, color_start: rgba(170, 190, 230, 170), color_alt: rgba(150, 170, 210, 170), color_end: rgba(170, 190, 230, 0), max_particles: 1200 })
		case 'heal':
			return p({ rate: 30, lifetime: 1.2, speed: 1, spread: 10, emit_shape: 'disc', radius: 0.6, size_start: 0.25, size_end: 0, shape: 'star', color_start: rgba(150, 255, 160, 255), color_alt: rgba(230, 255, 140, 255), color_end: rgba(60, 255, 120, 0) })
		case 'embers':
			return p({ rate: 14, lifetime: 2, speed: 1.4, spread: 25, emit_shape: 'disc', radius: 0.25, size_start: 0.08, size_end: 0, shape: 'spark', color_start: rgba(255, 200, 80, 255), color_alt: rgba(255, 120, 40, 255), color_end: rgba(255, 60, 0, 0), gravity: vec3(0, 0.3, 0), drag: 0.4 })
	}
	return null
}

// ---------- Trail ----------

interface TrailPoint {
	pos: Vec3
	age: number
}

// Trail3D — a glowing ribbon left behind the node as it moves (dashes, swords, magic missiles).
export class Trail3D extends core.Component {
	static __vname = 'render3d.Trail3D'
	static __fields: FieldSpec[] = [
		{ name: 'duration', type: 'f32' },
		{ name: 'width', type: 'f32' },
		{ name: 'color', type: 'Color' },
		{ name: 'color_end', type: 'Color' },
		{ name: 'offset', type: 'Vec3' },
		{ name: 'min_distance', type: 'f32' },
		{ name: 'additive', type: 'bool' },
		{ name: 'emitting', type: 'bool' },
	]
	duration = 0.4 // seconds a point stays
	width = 0.35
	color = rgba(120, 200, 255, 220)
	color_end = rgba(120, 80, 255, 0)
	offset = new Vec3() // emit point relative to the node
	min_distance = 0.05
	additive = true
	emitting = true
	points: TrailPoint[] = []

	update(dt: number) {
		let j = 0
		for (let i = 0; i < this.points.length; i++) {
			const q = this.points[i]
			q.age += dt
			if (q.age < this.duration) this.points[j++] = q
		}
		this.points.length = j
		if (!this.emitting) return
		const p = world_matrix(this.node).transform_point(this.offset)
		if (this.points.length === 0 || this.points[this.points.length - 1].pos.distance(p) >= this.min_distance) this.points.push({ pos: p, age: 0 })
	}
}

// ---------- Model cache (render3d/cache.v) ----------

interface CachedModel {
	model: model3d.Model | null
	refs: number
	path: string
}

const model_cache = new Map<string, CachedModel>()

// acquire_model returns the model asset parsed at preload (null if it cannot be read; the error is printed once).
function acquire_model(db: assets.AssetDatabase, id: string): model3d.Model | null {
	const key = db.resolve(id) ?? id
	const cm = model_cache.get(key)
	if (cm) {
		cm.refs++
		return cm.model
	}
	let m: model3d.Model | null = null
	let path = ''
	try {
		const a = db.load<assets.Model>(assets.Model, key)
		path = a.path
		m = model3d.load_model(a.path)
		console.log(`[render3d] loaded ${a.path.slice(a.path.lastIndexOf('/') + 1)}: ${m.triangle_count()} triangles, ${m.bones.length} bones, ${m.clips.length} clips`)
	} catch (e) {
		console.error(`[render3d] model ${id}: ${V.as_error(e).message}`)
	}
	model_cache.set(key, { model: m, refs: 1, path })
	return m
}

function release_model(id: string) {
	if (id === '') return // endsWith('') would match (and release) whichever model comes first
	for (const [key, cm] of model_cache) {
		if (key === id || cm.path.endsWith(id)) {
			cm.refs--
			return
		}
	}
}

// preload_model: kept for API compatibility (models are parsed before the game starts in the browser).
export function preload_model(db: assets.AssetDatabase, key: string): boolean {
	return acquire_model(db, key) !== null
}

// Before the game starts: parse every model asset (FBX or glTF by extension; zlib needs the browser's asynchronous
// inflate, a .gltf may name a .bin buffer) and decode its textures, embedded ones or image assets next to the model.
assets.preload_hooks.push(async (db: assets.AssetDatabase) => {
	for (const e of db.all()) {
		if (e.kind !== 'model') continue
		const bytes = db.data.bytes.get(e.id)
		if (!bytes) continue
		const path = db.abs_path(e)
		const dir = e.path.includes('/') ? e.path.slice(0, e.path.lastIndexOf('/') + 1) : ''
		// files a .gltf names by a path relative to it (buffers): other assets, downloaded now unless already
		const loader = async (uri: string): Promise<Uint8Array | null> => {
			const ab = await asset_bytes(db, join_rel(dir, uri))
			return ab === null ? null : new Uint8Array(ab)
		}
		await model3d.parse_model_asset(path, bytes, loader)
		let m: model3d.Model
		try {
			m = model3d.load_model(path)
		} catch {
			continue
		}
		for (const img of m.textures) {
			if (img.bitmap !== null || img.file === '') continue
			const file = img.file.replace(/\\/g, '/')
			const name = file.split('/').pop()!
			const id = db.id_of(join_rel(dir, file)) ?? db.id_of(dir + name) ?? db.id_of(img.file)
			if (id === null) continue
			let bmp = db.data.images.get(id) as ImageBitmap | undefined
			if (!bmp) {
				// a texture packed into an atlas has no bitmap of its own: decode its file
				const ab = await asset_bytes(db, id)
				if (ab !== null) {
					try {
						bmp = await createImageBitmap(new Blob([ab]), { premultiplyAlpha: 'none', colorSpaceConversion: 'none' })
					} catch (err) {
						console.error(`[render3d] ${e.path}: texture ${img.file}: ${err}`)
					}
				}
			}
			if (bmp) img.bitmap = bmp
		}
	}
})

// join_rel: `rel` (a path relative to the folder `dir`, which ends in '/' or is '') as an asset path, '.' and '..'
// resolved.
function join_rel(dir: string, rel: string): string {
	const out: string[] = []
	for (const part of (dir + rel).replace(/\\/g, '/').split('/')) {
		if (part === '' || part === '.') continue
		if (part === '..') out.pop()
		else out.push(part)
	}
	return out.join('/')
}

// asset_bytes: the bytes of the asset with this ID or path, from the preload or downloaded now (null: no such asset,
// or the download failed).
async function asset_bytes(db: assets.AssetDatabase, key: string): Promise<ArrayBuffer | null> {
	const id = db.resolve(key)
	if (id === null) return null
	const have = db.data.bytes.get(id)
	if (have) return have
	const e = db.entry(id)!
	try {
		const r = await fetch(`${db.root}/${e.path.split('/').map(encodeURIComponent).join('/')}?v=${e.hash}`)
		if (!r.ok) throw new Error(`HTTP ${r.status}`)
		const ab = await r.arrayBuffer()
		db.data.bytes.set(id, ab)
		return ab
	} catch (err) {
		console.error(`[render3d] cannot download ${e.path}: ${err}`)
		return null
	}
}

// ---------- Shaders (render3d/shaders.v) ----------

export const max_bones = 64
export const max_point_lights = 4

const vs_bones = 8 // 3 vec4 slots per bone (rows of a 3x4 matrix)
const vs_static_slots = 8
const vs_inst_slots = 4 // only the view-projection
const vs_skinned_slots = 8 + 3 * max_bones

const fs_sun_dir = 0
const fs_sun_color = 1
const fs_sky = 2
const fs_ground = 3
const fs_tint = 4
const fs_emissive = 5
const fs_camera = 6
const fs_fog = 7
const fs_uv = 8
const fs_points = 9 // 2 slots per light: xyz position + range, rgb color * intensity
const fs_material = 9 + 2 * max_point_lights // x metallic, y roughness, z flags (see mat_*), w normal map strength
const fs_shadow = fs_material + 1 // x strength (0 = no shadows), y depth bias, z normal offset (world), w 1 / map size
const fs_shadow_vp = fs_shadow + 1 // 4 slots: world -> shadow map u, v, depth (0..1)
const fs_reflect = fs_shadow_vp + 4 // rgb what the reflected sky is multiplied by, w its turn around y (0..1)
const fs_slots = fs_reflect + 1

// fs_material flags
const mat_pbr = 1
const mat_normal_map = 2
const mat_mr_map = 4
const mat_receive = 8
const mat_reflect = 32 // mirrors the sky (see sky_blur_fs)

const glsl_header = '#version 300 es\nprecision highp float;\nprecision highp int;\n'

// ColorSpace (render3d/colorspace.v) — what numbers the shaders calculate light with and write. Colors and textures
// are always given as the screen shows them.
const space_display = 0 // with the numbers of the colors themselves
const space_encode = 1 // with amounts of light, turned into screen colors at the end of each shader
const space_linear = 2 // with amounts of light, kept as they are: into a half-float picture that the post shader encodes

// color_funcs: the sRGB curve, between the colors of textures and screens and amounts of light.
const color_funcs = `
vec3 to_linear(vec3 c) {
	return mix(c / 12.92, pow((max(c, vec3(0.0)) + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

vec3 to_display(vec3 c) {
	vec3 x = clamp(c, vec3(0.0), vec3(60000.0)); // an infinite highlight would come out as NaN
	return mix(x * 12.92, 1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), x));
}
`

// to_linear: the amount of light (0..1) of a color channel (0..1), by the sRGB curve.
export function to_linear(v: number): number {
	return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)
}

const linear_table = Float32Array.from({ length: 256 }, (_, i) => to_linear(i / 255))

// light3: a color times `k` for the shaders, as amounts of light when `linear`.
function light3(c: Color, k: number, linear: boolean): [number, number, number] {
	if (linear) return [linear_table[c.r] * k, linear_table[c.g] * k, linear_table[c.b] * k]
	return [(c.r / 255) * k, (c.g / 255) * k, (c.b / 255) * k]
}

// MeshKind — where the mesh vertex shader finds the model matrix: in the uniforms (plain, skinned), or in the
// instance buffer together with the tint (instanced: many copies in one call, render3d/instancing.v).
type MeshKind = 'plain' | 'skinned' | 'instanced'

const mesh_attrs = ['position', 'normal', 'uv', 'joints', 'weights']
const inst_attrs = ['position', 'normal', 'uv', 'i_row0', 'i_row1', 'i_row2', 'i_tint']

// mesh_vs: `outline` moves the surface outward on the screen (see outline_fs), by what the last uniform slot says.
function mesh_vs(kind: MeshKind, outline = false): string {
	const skinned = kind === 'skinned'
	const inst = kind === 'instanced'
	const slots = (inst ? vs_inst_slots : skinned ? vs_skinned_slots : vs_static_slots) + (outline ? 1 : 0)
	const extra_in = inst
		? `layout(location = 3) in vec4 i_row0;
layout(location = 4) in vec4 i_row1;
layout(location = 5) in vec4 i_row2;
layout(location = 6) in vec4 i_tint;
out vec4 v_tint;`
		: `layout(location = 3) in vec4 joints;
layout(location = 4) in vec4 weights;`
	const model = inst
		? `	mat4 model = mat4(vec4(i_row0.x, i_row1.x, i_row2.x, 0.0), vec4(i_row0.y, i_row1.y, i_row2.y, 0.0),
		vec4(i_row0.z, i_row1.z, i_row2.z, 0.0), vec4(i_row0.w, i_row1.w, i_row2.w, 1.0));
	v_tint = i_tint;`
		: '	mat4 model = mat4(vs_params[4], vs_params[5], vs_params[6], vs_params[7]);'
	const skin = skinned
		? `
	vec4 r0 = vec4(0.0), r1 = vec4(0.0), r2 = vec4(0.0);
	for (int i = 0; i < 4; i++) {
		int b = int(joints[i]) * 3 + ${vs_bones};
		float w = weights[i];
		r0 += vs_params[b] * w; r1 += vs_params[b + 1] * w; r2 += vs_params[b + 2] * w;
	}
	vec4 p4 = vec4(position, 1.0);
	vec4 n4 = vec4(normal, 0.0);
	vec3 pos = vec3(dot(r0, p4), dot(r1, p4), dot(r2, p4));
	vec3 nrm = vec3(dot(r0, n4), dot(r1, n4), dot(r2, n4));
`
		: `
	vec3 pos = position;
	vec3 nrm = normal;
`
	return (
		glsl_header +
		`uniform vec4 vs_params[${slots}];
layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec2 uv;
${extra_in}
out vec3 v_world;
out vec3 v_normal;
out vec2 v_uv;
void main() {
${skin}
	mat4 vp = mat4(vs_params[0], vs_params[1], vs_params[2], vs_params[3]);
${model}
	vec4 w = model * vec4(pos, 1.0);
	v_world = w.xyz;
	// normals follow the cofactor matrix (the inverse transpose up to a scale): right when the axes scale differently
	vec3 c0 = cross(model[1].xyz, model[2].xyz), c1 = cross(model[2].xyz, model[0].xyz), c2 = cross(model[0].xyz, model[1].xyz);
	float mirror = dot(model[0].xyz, c0) < 0.0 ? -1.0 : 1.0;
	vec3 wn = (c0 * nrm.x + c1 * nrm.y + c2 * nrm.z) * mirror;
	v_normal = wn / max(length(wn), 1e-20);
	v_uv = uv;
	gl_Position = vp * w;
${outline ? outline_move(slots - 1) : ''}
}
`
	)
}

// the shading functions. Material flags are tested with float math (GLSL ES 1.0 has no integer bit operations).
// Reflections of the sky (render3d/reflection.v): the sky is blurred once into an atlas for five roughness values. The
// upper half holds the sharp sky, then come four strips for roughness 0.25, 0.5, 0.75 and 1.
const sky_atlas_size = 512
const sky_small_w = 128
const sky_small_h = 64

// sky_map_funcs: directions <-> places in an equirectangular image, as model3d.sphere has them.
const sky_map_funcs = `
vec3 sky_dir(vec2 e) {
	float phi = e.y * 3.14159265;
	float th = e.x * 6.2831853;
	return vec3(sin(phi) * sin(th), cos(phi), sin(phi) * cos(th));
}

vec2 sky_uv(vec3 d) {
	// straight up and down have no angle: any will do, but not 0/0
	float th = atan(d.x, abs(d.z) < 0.00001 ? 0.00001 : d.z);
	return vec2(fract(th / 6.2831853), acos(clamp(d.y, -1.0, 1.0)) / 3.14159265);
}

// sky_place: where the atlas holds the sky of a level (0 = sharp .. 4 = roughness 1). Half a texel stays free at the
// edges of a strip, or its neighbor would shine through.
vec2 sky_place(vec2 e, float level) {
	float size = level < 0.5 ? 0.5 : 0.125;
	float start = level < 0.5 ? 0.0 : 0.375 + level * 0.125;
	float pad = 0.5 / ${sky_atlas_size}.0;
	return vec2(e.x, start + clamp(e.y * size, pad, size - pad));
}
`

const sky_blur_fs =
	glsl_header +
	`uniform vec4 fs_params[1];
uniform sampler2D tex_smp;
uniform sampler2D small_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
${color_funcs}
${sky_map_funcs}
void main() {
	vec2 UV = v_uv;
	float level = fs_params[0].x > 0.5 || UV.y < 0.5 ? 0.0 : floor((UV.y - 0.5) * 8.0) + 1.0;
	vec3 sum = vec3(0.0);
	if (fs_params[0].x > 0.5) {
		for (int i = 0; i < 16; i++) {
			float ix = floor(mod(float(i), 4.0));
			float iy = floor(float(i) / 4.0);
			vec2 at = UV + (vec2(ix, iy) - 1.5) * 0.25 / vec2(${sky_small_w}.0, ${sky_small_h}.0);
			sum += to_linear(texture(tex_smp, at).rgb) / 16.0;
		}
	} else if (level < 0.5) {
		sum = to_linear(texture(tex_smp, vec2(UV.x, UV.y * 2.0)).rgb);
	} else {
		vec3 n = sky_dir(vec2(UV.x, fract((UV.y - 0.5) * 8.0)));
		vec3 side = normalize(cross(abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0), n));
		vec3 up = cross(n, side);
		float a = level * 0.25;
		a = a * a;
		float total = 0.0;
		// the directions a surface of this roughness mirrors (GGX), on a spiral
		for (int i = 0; i < 64; i++) {
			float x = (float(i) + 0.5) / 64.0;
			float turn = float(i) * 2.39996323;
			float ct = sqrt((1.0 - x) / (1.0 + (a * a - 1.0) * x));
			float st = sqrt(max(1.0 - ct * ct, 0.0));
			vec3 h = side * (st * cos(turn)) + up * (st * sin(turn)) + n * ct;
			float share = 2.0 * ct * ct - 1.0;
			if (share > 0.0) {
				sum += to_linear(texture(small_smp, sky_uv(h * (2.0 * ct) - n)).rgb) * share;
				total += share;
			}
		}
		sum /= total;
	}
	vec4 res = vec4(to_display(sum), 1.0);
	frag_color = res;
}
`

const light_funcs = color_funcs + sky_map_funcs + `
bool has_flag(float flags, float bit) {
	return mod(floor((flags + 0.5) / bit), 2.0) > 0.5;
}
vec3 pbr_brdf(vec3 n, vec3 v, vec3 l, vec3 albedo, float metal, float rough, vec3 f0, vec3 radiance) {
	float ndl = max(dot(n, l), 0.0);
	float ndv = max(dot(n, v), 0.0001);
	vec3 h = normalize(l + v);
	float ndh = max(dot(n, h), 0.0);
	float vdh = max(dot(v, h), 0.0);
	float a = rough * rough;
	float a2 = a * a;
	float dd = ndh * ndh * (a2 - 1.0) + 1.0;
	float d = a2 / (3.14159265 * dd * dd);
	float k = (rough + 1.0) * (rough + 1.0) / 8.0;
	float g = (ndl / (ndl * (1.0 - k) + k)) * (ndv / (ndv * (1.0 - k) + k));
	vec3 f = f0 + (vec3(1.0) - f0) * pow(1.0 - vdh, 5.0);
	vec3 spec = d * g * f / (4.0 * ndl * ndv + 0.0001);
	vec3 kd = (vec3(1.0) - f) * (1.0 - metal);
	return (kd * albedo / 3.14159265 + spec) * radiance * ndl;
}
`

// the lighting, as in render3d/shaders.v (P = fs params array, T = sampled texel, W = world position, N = normal,
// UV = texture coordinates; TEX_N / TEX_MR / TEX_SH sample the normal, metallic-roughness and shadow images)
const light_body = `
	float space = P[${fs_sun_dir}].w;
	if (space > 0.5) {
		T = vec4(to_linear(T.rgb), T.a);
	}
	vec4 base = T * P[${fs_tint}] * INST_TINT;
	vec3 col;
	if (P[${fs_fog}].w > 0.5) {
		col = base.rgb + P[${fs_emissive}].rgb;
	} else {
		vec3 ng = normalize(N);
		vec3 n = ng;
		vec3 v = normalize(P[${fs_camera}].xyz - W);
		vec3 l = normalize(P[${fs_sun_dir}].xyz);
		float flags = P[${fs_material}].z;
		if (has_flag(flags, ${mat_normal_map}.0)) {
			// tangent frame from screen-space derivatives; v grows downward in the image, so the bitangent is flipped
			vec3 tn = TEX_N(UV).xyz * 2.0 - 1.0;
			tn.xy *= P[${fs_material}].w;
			vec3 dp1 = dFdx(W);
			vec3 dp2 = dFdy(W);
			vec2 du1 = dFdx(UV);
			vec2 du2 = dFdy(UV);
			vec3 dp2p = cross(dp2, ng);
			vec3 dp1p = cross(ng, dp1);
			vec3 tt = dp2p * du1.x + dp1p * du2.x;
			vec3 bb = dp2p * du1.y + dp1p * du2.y;
			float inv = inversesqrt(max(max(dot(tt, tt), dot(bb, bb)), 0.000000000001));
			n = normalize(tt * (inv * tn.x) - bb * (inv * tn.y) + ng * tn.z);
		}
		// the sun shadow map: 3x3 percentage-closer filtering, depth packed into rgba8
		float sh = 1.0;
		if (P[${fs_shadow}].x > 0.0 && has_flag(flags, ${mat_receive}.0)) {
			float ndl_g = clamp(dot(ng, l), 0.0, 1.0);
			vec3 wp = W + ng * (P[${fs_shadow}].z * (1.0 - ndl_g));
			vec4 sc = mat4(P[${fs_shadow_vp}], P[${fs_shadow_vp + 1}], P[${fs_shadow_vp + 2}], P[${fs_shadow_vp + 3}]) * vec4(wp, 1.0);
			float zref = sc.z - P[${fs_shadow}].y;
			if (sc.x > 0.0 && sc.x < 1.0 && sc.y > 0.0 && sc.y < 1.0 && zref < 1.0) {
				float lit = 0.0;
				for (int ix = -1; ix <= 1; ix++) {
					for (int iy = -1; iy <= 1; iy++) {
						vec2 o = vec2(float(ix), float(iy)) * P[${fs_shadow}].w;
						float dep = dot(TEX_SH(sc.xy + o), vec4(1.0, 1.0 / 255.0, 1.0 / 65025.0, 1.0 / 16581375.0));
						lit += (zref <= dep) ? 1.0 : 0.0;
					}
				}
				sh = lit / 9.0;
			}
			sh = 1.0 - P[${fs_shadow}].x * (1.0 - sh);
		}
		float facing = 1.0 - max(dot(n, v), 0.0);
		float rim = smoothstep(0.48, 0.78, facing) * P[${fs_emissive}].w;
		vec3 amb = mix(P[${fs_ground}].rgb, P[${fs_sky}].rgb, n.y * 0.5 + 0.5);
		if (has_flag(flags, ${mat_pbr}.0)) {
			// physically based: Cook-Torrance GGX, metallic/roughness, hemisphere ambient with a rough reflection
			float metal = P[${fs_material}].x;
			float rough = P[${fs_material}].y;
			if (has_flag(flags, ${mat_mr_map}.0)) {
				vec4 mr = TEX_MR(UV);
				rough *= mr.g;
				metal *= mr.b;
			}
			metal = clamp(metal, 0.0, 1.0);
			rough = clamp(rough, 0.045, 1.0);
			vec3 albedo = base.rgb;
			vec3 f0 = mix(vec3(0.04), albedo, metal);
			vec3 lo = pbr_brdf(n, v, l, albedo, metal, rough, f0, P[${fs_sun_color}].rgb * (3.14159265 * sh));
			for (int i = 0; i < ${max_point_lights}; i++) {
				vec4 lp = P[${fs_points} + i * 2];
				if (lp.w > 0.0) {
					vec3 d = lp.xyz - W;
					float dist = length(d);
					float att = clamp(1.0 - dist / lp.w, 0.0, 1.0);
					lo += pbr_brdf(n, v, d / max(dist, 0.0001), albedo, metal, rough, f0, P[${fs_points} + i * 2 + 1].rgb * (3.14159265 * att * att));
				}
			}
			float ndv = max(dot(n, v), 0.0001);
			vec3 fr = f0 + (max(vec3(1.0 - rough), f0) - f0) * pow(1.0 - ndv, 5.0);
			vec3 ambient = amb * 0.72 * albedo * (1.0 - metal) * (vec3(1.0) - fr);
			if (has_flag(flags, ${mat_reflect}.0)) {
				vec2 su = sky_uv(reflect(-v, n));
				su.x = fract(su.x - P[${fs_reflect}].w);
				float sl = rough * 4.0;
				vec2 s0 = sky_place(su, floor(sl));
				vec2 s1 = sky_place(su, min(floor(sl) + 1.0, 4.0));
				vec3 sky = mix(texture(sky_smp, s0).rgb, texture(sky_smp, s1).rgb, fract(sl));
				if (space > 0.5) {
					sky = to_linear(sky);
				}
				// how much of it a surface of this roughness gives back at this angle (fit by Karis)
				vec4 k = rough * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
				float kk = min(k.x * k.x, exp2(-9.28 * ndv)) * k.x + k.y;
				ambient += sky * P[${fs_reflect}].rgb * (f0 * (-1.04 * kk + k.z) + vec3(1.04 * kk + k.w));
			} else {
				vec3 env = mix(P[${fs_ground}].rgb, P[${fs_sky}].rgb, reflect(-v, n).y * 0.5 + 0.5);
				ambient += env * 0.72 * fr * (1.0 - rough * 0.65);
			}
			col = lo + ambient + P[${fs_emissive}].rgb + vec3(rim);
		} else {
			// toon/cel lighting: wrapped diffuse is quantized into a few clean value bands
			float ndl = dot(n, l);
			float diff = clamp((ndl + 0.35) / 1.35, 0.0, 1.0);
			if (diff > 0.72) {
				diff = 1.0;
			} else if (diff > 0.42) {
				diff = 0.72;
			} else {
				diff = 0.46;
			}
			if (space > 0.5) diff = to_linear(vec3(diff)).x; // the bands are shades as the eye sees them
			vec3 light = amb * 0.72 + P[${fs_sun_color}].rgb * (diff * sh);
			for (int i = 0; i < ${max_point_lights}; i++) {
				vec4 lp = P[${fs_points} + i * 2];
				if (lp.w > 0.0) {
					vec3 d = lp.xyz - W;
					float dist = length(d);
					float att = clamp(1.0 - dist / lp.w, 0.0, 1.0);
					float point_diff = att * att * max(dot(n, d / max(dist, 0.0001)), 0.0);
					if (point_diff > 0.45) {
						point_diff = 0.72;
					} else if (point_diff > 0.12) {
						point_diff = 0.46;
					} else {
						point_diff = 0.0;
					}
					if (space > 0.5) point_diff = to_linear(vec3(point_diff)).x;
					light += P[${fs_points} + i * 2 + 1].rgb * point_diff;
				}
			}
			col = base.rgb * light + P[${fs_emissive}].rgb + vec3(rim);
		}
		float dist = length(P[${fs_camera}].xyz - W);
		float fog = 1.0 - exp(-P[${fs_camera}].w * dist);
		col = mix(col, P[${fs_fog}].rgb, clamp(fog, 0.0, 1.0));
	}
	if (space > 0.5 && space < 1.5) col = to_display(col);
`

function mesh_fs(inst: boolean): string {
	const body = light_body
		.replace('INST_TINT', inst ? 'v_tint' : 'vec4(1.0)')
		.replace(/P\[/g, 'fs_params[')
		.replace(/TEX_N\(/g, 'texture(nrm_smp, ')
		.replace(/TEX_MR\(/g, 'texture(mr_smp, ')
		.replace(/TEX_SH\(/g, 'texture(shadow_smp, ')
	return (
		glsl_header +
		`uniform vec4 fs_params[${fs_slots}];
uniform sampler2D tex_smp;
uniform sampler2D nrm_smp;
uniform sampler2D mr_smp;
uniform sampler2D shadow_smp;
uniform sampler2D sky_smp;
in vec3 v_world;
in vec3 v_normal;
in vec2 v_uv;
${inst ? 'in vec4 v_tint;' : ''}
layout(location = 0) out vec4 frag_color;
${light_funcs}
void main() {
	vec3 W = v_world;
	vec3 N = v_normal;
	vec2 UV = v_uv * fs_params[${fs_uv}].xy + fs_params[${fs_uv}].zw;
	vec4 T = texture(tex_smp, UV);
${body}
	frag_color = vec4(col, base.a);
}
`
	)
}

// shadow_fs: the depth of the fragment packed into the four 8-bit channels (read back by the mesh shader).
const shadow_fs =
	glsl_header +
	`layout(location = 0) out vec4 frag_color;
void main() {
	vec4 e = fract(gl_FragCoord.z * vec4(1.0, 255.0, 65025.0, 16581375.0));
	e -= e.yzww * vec4(1.0 / 255.0, 1.0 / 255.0, 1.0 / 255.0, 0.0);
	frag_color = e;
}
`

const billboard_vs =
	glsl_header +
	`uniform vec4 vs_params[4];
layout(location = 0) in vec3 position;
layout(location = 1) in vec2 uv;
layout(location = 2) in vec4 color;
out vec2 v_uv;
out vec4 v_color;
void main() {
	gl_Position = mat4(vs_params[0], vs_params[1], vs_params[2], vs_params[3]) * vec4(position, 1.0);
	v_uv = uv;
	v_color = color;
}
`

const billboard_fs =
	glsl_header +
	`uniform vec4 fs_params[1];
uniform sampler2D tex_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
${color_funcs}
void main() {
	vec4 c = texture(tex_smp, v_uv) * v_color;
	if (fs_params[0].x > 1.5) c = vec4(to_linear(c.rgb), c.a);
	frag_color = c;
}
`

// Outlines (render3d/outline.v): the mesh is drawn a second time, made a little larger on the screen, in one color and
// only its far side. What sticks out around the mesh is the line.
const outline_color = 0 // rgb, w = the color space
const outline_fog = 1 // rgb, w = density
const outline_eye = 2 // xyz
const outline_slots = 3

// outline_move: along the normal as the screen shows it, by as many pixels everywhere (the uniform `slot` holds the
// line's width in clip space at w = 1), then back by about the line's width, so thin and open parts (hair, cloth) do
// not show it through their surface.
const outline_move = (slot: number) => `
	vec4 nc = vp * vec4(v_normal, 0.0);
	vec2 dir = (nc.xy * gl_Position.w - gl_Position.xy * nc.w) / vs_params[${slot}].xy;
	gl_Position.xy += dir / max(length(dir), 1e-20) * vs_params[${slot}].xy * gl_Position.w;
	gl_Position.z = gl_Position.w - (gl_Position.w - gl_Position.z) / (1.0 + vs_params[${slot}].y);
`

const outline_fs =
	glsl_header +
	`uniform vec4 fs_params[${outline_slots}];
in vec3 v_world;
layout(location = 0) out vec4 frag_color;
${color_funcs}
void main() {
	vec3 W = v_world;
	vec3 col = fs_params[${outline_color}].rgb;
	float fog = 1.0 - exp(-fs_params[${outline_fog}].w * length(fs_params[${outline_eye}].xyz - W));
	col = mix(col, fs_params[${outline_fog}].rgb, clamp(fog, 0.0, 1.0));
	if (fs_params[${outline_color}].w > 0.5 && fs_params[${outline_color}].w < 1.5) {
		col = to_display(col);
	}
	frag_color = vec4(col, 1.0);
}
`

// The last shader of PostProcess3D (render3d/post.v): shock waves, the glow and the grading of the scene's picture.
const post_grade = 0 // x exposure, y contrast, z saturation, w tone mapping (0 none, 1 soft, 2 aces)
const post_tint = 1 // rgb, w = vignette strength
const post_vignette = 2 // rgb, w = vignette radius
const post_space = 3 // x: what C is (see ColorSpace), y: how much of the bloom to add, z: squares in the LUT, w: its strength
const post_lift = 4 // rgb, w = 1 / gamma
const post_gain = 5 // rgb, w = where the vignette is complete
const post_center = 6 // xy the middle of the vignette, zw from there to 0..1 in the corners
const post_waves = 7 // x how many shock waves, y width / height of the screen
const post_wave = 8 // 2 slots each: xy center, z radius, w half the width of the ring; rgb color, w how far it pushes
const max_waves = 4 // the most shock waves the screen shows at once. Of more, the youngest are drawn.
const post_slots = post_wave + 2 * max_waves

// Bloom (render3d/bloom.v): the bright part of the picture goes down a chain of textures, each half as large as the
// one before, and back up, where every level is mixed with the blurred, larger glow of the level below.
const bloom_step = 0 // xy one texel of the source, z what to do (see bloom_*), w the share of the level below
const bloom_cut = 1 // xy the brightness where the glow begins and where it is complete
const bloom_slots = 2

const bloom_bright = 0 // take the bright part, half the size
const bloom_down = 1 // half the size
const bloom_up = 2 // twice the size

const max_bloom_levels = 7

const bloom_fs =
	glsl_header +
	`uniform vec4 fs_params[${bloom_slots}];
uniform sampler2D tex_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
void main() {
	vec2 UV = v_uv;
	vec2 px = fs_params[${bloom_step}].xy;
	vec4 res;
	if (fs_params[${bloom_step}].z > 1.5) {
		// a 3x3 tent: no blocks from the small texture
		vec3 s = texture(tex_smp, UV).rgb * 4.0;
		s += (texture(tex_smp, UV + vec2(px.x, 0.0)).rgb + texture(tex_smp, UV - vec2(px.x, 0.0)).rgb) * 2.0;
		s += (texture(tex_smp, UV + vec2(0.0, px.y)).rgb + texture(tex_smp, UV - vec2(0.0, px.y)).rgb) * 2.0;
		s += texture(tex_smp, UV + px).rgb + texture(tex_smp, UV - px).rgb;
		s += texture(tex_smp, UV + vec2(px.x, -px.y)).rgb + texture(tex_smp, UV + vec2(-px.x, px.y)).rgb;
		res = vec4(s / 16.0, fs_params[${bloom_step}].w);
	} else {
		vec3 a = texture(tex_smp, UV).rgb;
		vec3 b = texture(tex_smp, UV + px).rgb;
		vec3 c = texture(tex_smp, UV - px).rgb;
		vec3 d = texture(tex_smp, UV + vec2(px.x, -px.y)).rgb;
		vec3 e = texture(tex_smp, UV + vec2(-px.x, px.y)).rgb;
		if (fs_params[${bloom_step}].z > 0.5) {
			res = vec4((a * 4.0 + b + c + d + e) / 8.0, 1.0);
		} else {
			// half floats may hold infinite highlights; a single very bright pixel counts less, or it would flicker
			a = clamp(a, 0.0, 1000.0);
			b = clamp(b, 0.0, 1000.0);
			c = clamp(c, 0.0, 1000.0);
			d = clamp(d, 0.0, 1000.0);
			e = clamp(e, 0.0, 1000.0);
			float wa = 4.0 / (1.0 + max(a.r, max(a.g, a.b)));
			float wb = 1.0 / (1.0 + max(b.r, max(b.g, b.b)));
			float wc = 1.0 / (1.0 + max(c.r, max(c.g, c.b)));
			float wd = 1.0 / (1.0 + max(d.r, max(d.g, d.b)));
			float we = 1.0 / (1.0 + max(e.r, max(e.g, e.b)));
			vec3 s = (a * wa + b * wb + c * wc + d * wd + e * we) / (wa + wb + wc + wd + we);
			float top = max(s.r, max(s.g, s.b));
			// a thing over the threshold glows with all of its light, not only with what it has above
			res = vec4(s * smoothstep(fs_params[${bloom_cut}].x, fs_params[${bloom_cut}].y, top), 1.0);
		}
	}
	frag_color = res;
}
`

// bloom_sizes: the sizes of the chain for a picture. The smallest level is about 10 pixels high whatever the
// resolution, so the glow covers the same part of the screen everywhere.
export function bloom_sizes(w: number, h: number): [number, number][] {
	const sizes: [number, number][] = []
	let lw = w >> 1
	let lh = h >> 1
	while (sizes.length < max_bloom_levels && lw > 0 && lh > 0 && (sizes.length === 0 || lh >= 8)) {
		sizes.push([lw, lh])
		lw >>= 1
		lh >>= 1
	}
	return sizes
}

const post_fs =
	glsl_header +
	`uniform vec4 fs_params[${post_slots}];
uniform sampler2D tex_smp;
uniform sampler2D bloom_smp;
uniform sampler2D lut_smp;
in vec2 v_uv;
in vec4 v_color;
layout(location = 0) out vec4 frag_color;
${color_funcs}
void main() {
	vec2 UV = v_uv;
	// shock waves push the picture away from their rings. Lengths are parts of the screen height
	vec2 at = UV;
	vec4 ring = vec4(0.0);
	if (fs_params[${post_waves}].x > 0.5) {
		for (int i = 0; i < ${max_waves}; i++) {
			vec4 wv = fs_params[${post_wave} + i * 2];
			vec4 wc = fs_params[${post_wave} + i * 2 + 1];
			if (wv.w > 0.0) {
				vec2 off = (UV - wv.xy) * vec2(fs_params[${post_waves}].y, 1.0);
				float d = max(length(off), 0.00001);
				float x = (d - wv.z) / wv.w;
				float bump = max(1.0 - x * x, 0.0);
				bump *= bump * min(d / wv.w, 1.0);
				at -= off / d * (bump * wc.w) / vec2(fs_params[${post_waves}].y, 1.0);
				ring.rgb += wc.rgb * bump;
			}
		}
		ring.a = min(max(ring.r, max(ring.g, ring.b)), 1.0);
	}
	vec4 C = texture(tex_smp, at);
	float space = fs_params[${post_space}].x;
	bool light = space > 0.5;
	vec3 col = max(C.rgb, vec3(0.0));
	if (fs_params[${post_space}].y > 0.0) {
		col += texture(bloom_smp, at).rgb * fs_params[${post_space}].y;
	}
	if (light && space < 1.5) {
		// no half floats here: the picture and its glow came encoded
		col = to_linear(col);
	}
	col = col * fs_params[${post_grade}].x * fs_params[${post_tint}].rgb;
	float cover = 1.0;
	if (light && C.a > 0.001) {
		// the curves need the color itself, not the part of it that covers the pixel
		cover = min(C.a, 1.0);
		col /= cover;
	}
	if (fs_params[${post_grade}].w > 1.5) {
		// the ACES curve (Narkowicz) works on amounts of light
		vec3 x = col;
		if (!light) {
			x = pow(col, vec3(2.2));
		}
		x = clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
		if (light) {
			col = to_display(x);
		} else {
			col = pow(x, vec3(1.0 / 2.2));
		}
	} else {
		if (light) {
			col = to_display(col);
		}
		if (fs_params[${post_grade}].w > 0.5) {
			// straight up to 0.8, then bending toward 1
			vec3 over = max(col - vec3(0.8), vec3(0.0));
			col = min(col, vec3(0.8)) + 0.2 * (vec3(1.0) - exp(-over * 5.0));
		}
	}
	col *= cover;
	col = clamp(col, 0.0, 1.0);
	float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
	col = clamp(mix(vec3(luma), col, fs_params[${post_grade}].z), 0.0, 1.0);
	// a power curve around the middle gray: black stays black, so an empty pixel stays empty
	col = min(0.5 * pow(col * 2.0, vec3(fs_params[${post_grade}].y)), vec3(1.0));
	// the color grading works on the color itself too; it can turn black into something else, so it stops where
	// nothing was drawn
	float part = clamp(C.a, 0.0, 1.0);
	if (part > 0.001) {
		vec3 g = min(col / part, vec3(1.0));
		g = g * fs_params[${post_gain}].rgb + fs_params[${post_lift}].rgb * (vec3(1.0) - g);
		if (fs_params[${post_lift}].w != 1.0) {
			g = pow(g, vec3(fs_params[${post_lift}].w));
		}
		float n = fs_params[${post_space}].z;
		if (n > 1.5) {
			// blue picks two neighboring squares of the strip, red and green the place in them
			float b = g.b * (n - 1.0);
			float b0 = min(floor(b), n - 2.0);
			vec2 place = vec2((g.r * (n - 1.0) + 0.5) / (n * n), (g.g * (n - 1.0) + 0.5) / n);
			vec3 l0 = texture(lut_smp, place + vec2(b0 / n, 0.0)).rgb;
			vec3 l1 = texture(lut_smp, place + vec2((b0 + 1.0) / n, 0.0)).rgb;
			g = mix(g, mix(l0, l1, b - b0), fs_params[${post_space}].w);
		}
		col = g * part;
	}
	col = min(col + ring.rgb, vec3(1.0));
	float corner = length((UV - fs_params[${post_center}].xy) * fs_params[${post_center}].zw);
	float vig = smoothstep(fs_params[${post_vignette}].w, fs_params[${post_gain}].w, corner) * fs_params[${post_tint}].w;
	col = mix(col, fs_params[${post_vignette}].rgb, vig);
	float alpha = mix(max(C.a, ring.a), 1.0, vig);
	frag_color = vec4(col, alpha);
}
`

// to_glsl100 rewrites the GLSL ES 3.0 shaders above for WebGL 1. `derivatives`: OES_standard_derivatives is on
// (dFdx/dFdy for normal maps); without it normal maps are ignored.
function to_glsl100(src: string, vertex: boolean, derivatives: boolean): string {
	let s = src.replace('#version 300 es\n', '')
	if (!vertex && s.includes('dFdx(')) {
		if (derivatives) s = '#extension GL_OES_standard_derivatives : enable\n' + s
		else s = s.replace(/dF(dx|dy)\(/g, '(0.0 * ')
	}
	s = s.replace(/layout\(location = \d+\) in /g, 'attribute ')
	if (vertex) {
		s = s.replace(/^out /gm, 'varying ')
	} else {
		s = s.replace(/^in /gm, 'varying ')
		s = s.replace(/layout\(location = 0\) out vec4 frag_color;\n/, '')
		s = s.replace(/frag_color/g, 'gl_FragColor')
		s = s.replace(/texture\(/g, 'texture2D(')
	}
	return s
}

// PostProcess3D — grades the picture of the 3D world (see render3d/post.v).
export class PostProcess3D extends core.Component {
	static __vname = 'render3d.PostProcess3D'
	static __fields: FieldSpec[] = [
		{ name: 'exposure', type: 'f32' },
		{ name: 'tonemap', type: 'string' },
		{ name: 'contrast', type: 'f32' },
		{ name: 'saturation', type: 'f32' },
		{ name: 'tint', type: 'Color' },
		{ name: 'temperature', type: 'f32' },
		{ name: 'lift', type: 'Color' },
		{ name: 'gamma', type: 'f32' },
		{ name: 'gain', type: 'Color' },
		{ name: 'lut', type: 'asset:texture' },
		{ name: 'lut_strength', type: 'f32' },
		{ name: 'vignette', type: 'f32' },
		{ name: 'vignette_radius', type: 'f32' },
		{ name: 'vignette_softness', type: 'f32' },
		{ name: 'vignette_roundness', type: 'f32' },
		{ name: 'vignette_center', type: 'Vec2' },
		{ name: 'vignette_color', type: 'Color' },
		{ name: 'bloom', type: 'f32' },
		{ name: 'bloom_threshold', type: 'f32' },
		{ name: 'bloom_spread', type: 'f32' },
	]
	exposure = 1
	tonemap = 'soft'
	contrast = 1
	saturation = 1
	tint = rgba(255, 255, 255, 255)
	temperature = 0 // -1..1: colder (blue) to warmer (orange)
	// grading of the dark, the middle and the bright parts, after the tone mapping
	lift = rgba(0, 0, 0, 255) // light added to black, fading toward white
	gamma = 1 // above 1 brightens the middle tones, below 1 darkens them
	gain = rgba(255, 255, 255, 255) // multiplies, so white becomes this color
	// a look-up table: a strip of N squares of N x N pixels (256x16, 1024x32), as image editors can grade it
	lut = new assets.AssetRef('', assets.Texture)
	lut_strength = 1 // 0..1: how much of it
	vignette = 0
	vignette_radius = 0.45
	vignette_softness = 1 // 0 = a hard edge at vignette_radius, 1 = it fades all the way to the corners
	vignette_roundness = 0 // 0 = as wide as the screen, 1 = a circle
	vignette_center = vec2(0.5, 0.5) // on the screen: 0, 0 = top left, 1, 1 = bottom right
	vignette_color = rgba(0, 0, 0, 255)
	// bright things glow into their surroundings
	bloom = 0 // how strong the glow is, 0 = off
	bloom_threshold = 0.9 // what glows: 1 = the white of the screen, light can be brighter than that
	bloom_spread = 0.7 // 0..1: from a tight glow to a wide one

	// bloom_range: where the glow begins and where it is complete, in the numbers the picture is made of.
	bloom_range(space: number, half_floats: boolean): [number, number] {
		let t = Math.max(0, this.bloom_threshold)
		if (!half_floats) t = Math.min(t, 0.85) // rgba8 ends at white: a higher threshold would leave nothing
		if (space === space_linear) t = to_linear(t)
		return [t * 0.8, Math.max(t * 1.2, 0.001)]
	}

	// post_uniforms: the shader's numbers, kept inside the ranges it can handle. `lut`: squares in the look-up table.
	post_uniforms(space: number, bloom: boolean, lut: number, aspect: number, waves: ScreenWave[]): Float32Array {
		const mode = this.tonemap === 'aces' ? 2 : this.tonemap === 'none' ? 0 : 1
		const t = light3(this.tint, 1, space !== space_display)
		const warm = white_balance(this.temperature)
		const v = this.vignette_color
		const radius = between(this.vignette_radius, 0, 0.99)
		const scale = vignette_scale(aspect, between(this.vignette_roundness, 0, 1))
		const u = new Float32Array(post_slots * 4)
		u.set([
			Math.max(0, this.exposure), Math.max(0.01, this.contrast), Math.max(0, this.saturation), mode,
			t[0] * warm[0], t[1] * warm[1], t[2] * warm[2], between(this.vignette, 0, 1),
			v.r / 255, v.g / 255, v.b / 255, radius,
			space, bloom ? Math.max(0, this.bloom) : 0, lut, between(this.lut_strength, 0, 1),
			this.lift.r / 255, this.lift.g / 255, this.lift.b / 255, 1 / Math.max(this.gamma, 0.01),
			this.gain.r / 255, this.gain.g / 255, this.gain.b / 255, radius + (1 - radius) * between(this.vignette_softness, 0.01, 1),
			this.vignette_center.x, 1 - this.vignette_center.y, scale[0], scale[1],
			waves.length, aspect, 0, 0,
		])
		waves.forEach((w, i) => u.set([w.x, 1 - w.y, w.radius, w.width, w.color[0], w.color[1], w.color[2], w.push], (post_wave + i * 2) * 4))
		return u
	}
}

function between(x: number, lo: number, hi: number): number {
	return Math.min(hi, Math.max(lo, x))
}

// vignette_scale: from a place relative to the middle of the screen to its distance, 1 in the corners. roundness 0
// gives an ellipse as wide as the screen, 1 a circle.
export function vignette_scale(aspect: number, roundness: number): [number, number] {
	const a = aspect > 0 ? aspect : 1
	const wide = Math.SQRT2
	const high = 2 / Math.sqrt(a * a + 1)
	return [wide + (high * a - wide) * roundness, wide + (high - wide) * roundness]
}

// white_balance: what warmer (above 0) or colder light multiplies the colors by. Gray keeps its brightness.
export function white_balance(temperature: number): [number, number, number] {
	const t = between(temperature, -1, 1)
	const [r, g, b] = [1 + t * 0.3, 1 + t * 0.03, 1 - t * 0.3]
	const luma = r * 0.2126 + g * 0.7152 + b * 0.0722
	return [r / luma, g / luma, b / luma]
}

// lut_squares: how many squares a look-up strip of this size has, 0 = it is not one.
export function lut_squares(w: number, h: number): number {
	return h >= 2 && w === h * h ? h : 0
}

// neutral_lut: the pixels (rgba8, size * size wide, size high) of a look-up table that changes nothing.
export function neutral_lut(size: number): Uint8Array {
	if (size < 2) return new Uint8Array(0)
	const px = new Uint8Array(size * size * size * 4)
	let o = 0
	for (let y = 0; y < size; y++) {
		for (let x = 0; x < size * size; x++) {
			for (const v of [x % size, y, Math.trunc(x / size)]) px[o++] = Math.trunc((v * 255 * 2 + size - 1) / (2 * (size - 1)))
			px[o++] = 255
		}
	}
	return px
}

// ---------- Shock waves (render3d/shockwave.v) ----------

// Wave — one running shock wave.
export class Wave {
	static __vname = 'render3d.Wave'
	pos = new Vec3()
	age = 0 // seconds
}

// Shockwave3D — a ring that grows from the node and bends the picture behind it. One component can serve every
// explosion (see play_at). It needs no PostProcess3D.
export class Shockwave3D extends core.Component {
	static __vname = 'render3d.Shockwave3D'
	static __fields: FieldSpec[] = [
		{ name: 'radius', type: 'f32' },
		{ name: 'thickness', type: 'f32' },
		{ name: 'duration', type: 'f32' },
		{ name: 'strength', type: 'f32' },
		{ name: 'color', type: 'Color' },
		{ name: 'autoplay', type: 'bool' },
		{ name: 'looping', type: 'bool' },
	]
	radius = 6 // meters, at the end
	thickness = 1.5 // meters, of the ring
	duration = 0.6 // seconds
	strength = 0.4 // 0..1: how far the picture is bent
	color = rgba(255, 255, 255, 30) // a shine on the ring, as strong as its alpha
	autoplay = true // one wave when the component starts
	looping = false // the next wave follows when the last one is gone
	waves: Wave[] = [] // the running ones, oldest first

	start() {
		if (this.autoplay) this.play()
	}
	// play starts a wave at the node.
	play() {
		this.play_at(world_matrix(this.node).translation_part())
	}
	// play_at starts a wave at a world position. The ones before it go on.
	play_at(pos: Vec3) {
		if (this.waves.length >= max_waves) this.waves.shift()
		const w = new Wave()
		w.pos = vec3(pos.x, pos.y, pos.z)
		this.waves.push(w)
	}
	update(dt: number) {
		if (this.waves.length === 0) return
		for (const w of this.waves) w.age += dt
		this.waves = this.waves.filter((w) => w.age < this.duration)
		if (this.waves.length === 0 && this.looping) this.play()
	}

	// on_screen: null when the wave is behind the camera, over, or outside the picture.
	on_screen(w: Wave, cam: Camera3D, aspect: number): ScreenWave | null {
		if (this.duration <= 0 || w.age >= this.duration || this.thickness <= 0) return null
		const depth = -cam.view.transform_point(w.pos).z
		if (depth <= cam.near) return null
		const [p] = cam.world_to_screen(w.pos)
		// the height of a meter at that distance, as a part of the screen
		const meter = (cam.projection.m[5] * 0.5) / depth
		const left = 1 - w.age / this.duration
		// fast at first, then slowing down, while it fades
		const radius = this.radius * (1 - left * left) * meter
		const width = between(this.thickness * 0.5 * meter, 0.0001, 0.25)
		const dx = Math.max(0, Math.abs(p.x - 0.5) - 0.5) * aspect
		const dy = Math.max(0, Math.abs(p.y - 0.5) - 0.5)
		if (dx * dx + dy * dy > (radius + width) * (radius + width)) return null
		const k = (this.color.a / 255 / 255) * left
		return {
			x: p.x, y: p.y, radius, width,
			push: between(this.strength, 0, 1) * 0.6 * width * left,
			color: [this.color.r * k, this.color.g * k, this.color.b * k],
			age: w.age,
		}
	}
}

// ScreenWave — a wave as the post shader draws it. Lengths are parts of the screen height.
interface ScreenWave {
	x: number // 0..1 from the left
	y: number // 0..1 from the top
	radius: number
	width: number // half the width of the ring
	push: number
	color: [number, number, number]
	age: number
}

// ---------- GPU objects (render3d/gpu.v) ----------

type Blend = 'opaque' | 'alpha' | 'additive'

function blend_from(s: string): Blend {
	return s === 'alpha' || s === 'additive' ? s : 'opaque'
}

interface Program {
	prog: WebGLProgram
	vs_params: WebGLUniformLocation | null
	fs_params: WebGLUniformLocation | null
}

// Instancing — what it takes to draw many copies of a mesh in one call.
interface Instancing {
	prog: Program
	shadow_prog: Program
	buf: WebGLBuffer // INST_FLOATS per copy
	divisor: (index: number, n: number) => void
	draw: (count: number, index_type: number, copies: number) => void
}

interface GpuMesh {
	vbuf: WebGLBuffer
	ibuf: WebGLBuffer
	count: number
	index_type: number
	skinned: boolean
}

interface ShadowMap {
	size: number
	fb: WebGLFramebuffer
	tex: WebGLTexture
	depth: WebGLRenderbuffer
}

// SceneTarget — the offscreen picture of the 3D world (anti-aliasing, PostProcess3D).
interface SceneTarget {
	w: number
	h: number
	hdr: boolean // half floats were asked for
	float: boolean // and the browser has them
	samples: number // as asked for
	fb: WebGLFramebuffer // drawn into
	tex: WebGLTexture // the finished picture
	depth: WebGLRenderbuffer
	// multisampled: `fb` draws into `color`, resolve_scene_target copies it to `tex` through `resolve_fb`
	color: WebGLRenderbuffer | null
	resolve_fb: WebGLFramebuffer | null
	bloom: BloomLevel[] // from large to small, made when a PostProcess3D first wants it
}

// SkyMap — the atlas of the blurred sky, and the sky image it was made from.
interface SkyMap {
	prog: Program
	atlas: BloomLevel
	small: BloomLevel
	source: WebGLTexture | null
}

// BloomLevel — a texture and what it takes to draw into it.
interface BloomLevel {
	w: number
	h: number
	fb: WebGLFramebuffer
	tex: WebGLTexture
}

const max_billboards = 16384

// screen_quad: billboard vertices that fill the target.
const screen_quad = [-1, 1, 0, 0, 1, 0xffffffff, -1, -1, 0, 0, 0, 0xffffffff, 1, -1, 0, 1, 0, 0xffffffff, 1, 1, 0, 1, 1, 0xffffffff]
const INST_FLOATS = 16 // three rows of the model matrix, the tint
const BB_FLOATS = 6 // x y z u v rgba8 per vertex (24 bytes)

class Gpu {
	gl: WebGLRenderingContext
	webgl2: boolean
	ok = false
	failed = false
	mesh_prog: Program | null = null
	skin_prog: Program | null = null
	bb_prog: Program | null = null
	sh_prog: Program | null = null // shadow map depth, static meshes
	shsk_prog: Program | null = null // shadow map depth, skinned meshes
	inst: Instancing | null = null // null: the browser cannot
	outline: { plain: Program; skinned: Program; instanced: Program | null } | null = null // see outline_fs
	outline_failed = false
	derivatives = false
	shadow: ShadowMap | null = null
	post_prog: Program | null = null // PostProcess3D, made when a scene first uses one
	bloom_prog: Program | null = null
	bloom_failed = false
	sky_map: SkyMap | null = null
	sky_map_failed = false
	painted_sky: { sig: string; tex: WebGLTexture } | null = null
	post_failed = false
	target_failed = false
	scene: SceneTarget | null = null
	meshes = new Map<string, GpuMesh>()
	textures = new Map<string, WebGLTexture | null>() // null: cannot be made (not retried)
	white: WebGLTexture | null = null
	bb_vbuf: WebGLBuffer | null = null
	bb_ibuf: WebGLBuffer | null = null
	uint32_ok = false
	aniso: EXT_texture_filter_anisotropic | null = null

	constructor(gl: WebGLRenderingContext) {
		this.gl = gl
		this.webgl2 = typeof WebGL2RenderingContext !== 'undefined' && gl instanceof WebGL2RenderingContext
	}

	init(): boolean {
		if (this.ok || this.failed) return this.ok
		const gl = this.gl
		this.uint32_ok = this.webgl2 || gl.getExtension('OES_element_index_uint') !== null
		this.aniso = gl.getExtension('EXT_texture_filter_anisotropic')
		this.derivatives = this.webgl2 || gl.getExtension('OES_standard_derivatives') !== null
		try {
			this.mesh_prog = this.program(mesh_vs('plain'), mesh_fs(false), mesh_attrs, 'mesh')
			this.skin_prog = this.program(mesh_vs('skinned'), mesh_fs(false), mesh_attrs, 'skinned')
			this.bb_prog = this.program(billboard_vs, billboard_fs, ['position', 'uv', 'color'], 'billboard')
			this.sh_prog = this.program(mesh_vs('plain'), shadow_fs, mesh_attrs, 'shadow')
			this.shsk_prog = this.program(mesh_vs('skinned'), shadow_fs, mesh_attrs, 'shadow-skinned')
		} catch (e) {
			console.error(`[render3d] ${V.as_error(e).message}`)
			this.failed = true
			return false
		}
		this.init_instancing()
		this.white = this.make_texture(new Uint8Array([255, 255, 255, 255]), 1, 1, false)
		this.bb_vbuf = gl.createBuffer()
		const idx = new Uint16Array(max_billboards * 6)
		for (let q = 0; q < max_billboards; q++) {
			const b = q * 4
			idx.set([b, b + 1, b + 2, b, b + 2, b + 3], q * 6)
		}
		this.bb_ibuf = gl.createBuffer()
		gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.bb_ibuf)
		gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, idx, gl.STATIC_DRAW)
		this.ok = true
		return true
	}

	// init_instancing: part of WebGL 2, an extension of WebGL 1. Without it every mesh is drawn on its own.
	init_instancing() {
		const gl = this.gl
		let divisor: (index: number, n: number) => void
		let draw: Instancing['draw']
		if (this.webgl2) {
			const gl2 = gl as unknown as WebGL2RenderingContext
			divisor = (i, n) => gl2.vertexAttribDivisor(i, n)
			draw = (count, type, copies) => gl2.drawElementsInstanced(gl2.TRIANGLES, count, type, 0, copies)
		} else {
			const ext = gl.getExtension('ANGLE_instanced_arrays')
			if (ext === null) return
			divisor = (i, n) => ext.vertexAttribDivisorANGLE(i, n)
			draw = (count, type, copies) => ext.drawElementsInstancedANGLE(gl.TRIANGLES, count, type, 0, copies)
		}
		try {
			const prog = this.program(mesh_vs('instanced'), mesh_fs(true), inst_attrs, 'instanced')
			const shadow_prog = this.program(mesh_vs('instanced'), shadow_fs, inst_attrs, 'shadow-instanced')
			this.inst = { prog, shadow_prog, buf: gl.createBuffer()!, divisor, draw }
		} catch (e) {
			console.error(`[render3d] no instancing: ${V.as_error(e).message}`)
		}
	}

	program(vs: string, fs: string, attrs: string[], label: string): Program {
		const gl = this.gl
		const compile = (type: number, src: string) => {
			const sh = gl.createShader(type)!
			gl.shaderSource(sh, this.webgl2 ? src : to_glsl100(src, type === gl.VERTEX_SHADER, this.derivatives))
			gl.compileShader(sh)
			if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) throw new Error(`${label} shader does not compile: ${gl.getShaderInfoLog(sh)}`)
			return sh
		}
		const prog = gl.createProgram()!
		gl.attachShader(prog, compile(gl.VERTEX_SHADER, vs))
		gl.attachShader(prog, compile(gl.FRAGMENT_SHADER, fs))
		attrs.forEach((a, i) => gl.bindAttribLocation(prog, i, a))
		gl.linkProgram(prog)
		if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error(`${label} shader does not link: ${gl.getProgramInfoLog(prog)}`)
		gl.useProgram(prog)
		// texture units: 0 base color, 1 normal map, 2 metallic-roughness map, 3 shadow map
		gl.uniform1i(gl.getUniformLocation(prog, 'tex_smp'), 0)
		gl.uniform1i(gl.getUniformLocation(prog, 'nrm_smp'), 1)
		gl.uniform1i(gl.getUniformLocation(prog, 'mr_smp'), 2)
		gl.uniform1i(gl.getUniformLocation(prog, 'shadow_smp'), 3)
		gl.uniform1i(gl.getUniformLocation(prog, 'sky_smp'), 4)
		gl.uniform1i(gl.getUniformLocation(prog, 'small_smp'), 1)
		gl.uniform1i(gl.getUniformLocation(prog, 'lut_smp'), 2)
		gl.uniform1i(gl.getUniformLocation(prog, 'bloom_smp'), 1) // the post shader has no normal map
		return { prog, vs_params: gl.getUniformLocation(prog, 'vs_params'), fs_params: gl.getUniformLocation(prog, 'fs_params') }
	}

	make_texture(src: Uint8Array | TexImageSource, w: number, h: number, repeat: boolean): WebGLTexture {
		const gl = this.gl
		const tex = gl.createTexture()!
		gl.bindTexture(gl.TEXTURE_2D, tex)
		gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false)
		if (src instanceof Uint8Array) gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, src)
		else gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, src)
		const pot = (w & (w - 1)) === 0 && (h & (h - 1)) === 0
		const wrap = repeat && (this.webgl2 || pot) ? gl.REPEAT : gl.CLAMP_TO_EDGE
		// mipmaps keep far and slanted textures from sparkling (WebGL 1 has them for power-of-two sizes only)
		const mips = this.webgl2 || pot
		if (mips) gl.generateMipmap(gl.TEXTURE_2D)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, mips ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR)
		if (mips && repeat && this.aniso !== null) {
			const most = gl.getParameter(this.aniso.MAX_TEXTURE_MAX_ANISOTROPY_EXT) as number
			gl.texParameterf(gl.TEXTURE_2D, this.aniso.TEXTURE_MAX_ANISOTROPY_EXT, Math.min(4, most))
		}
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, wrap)
		return tex
	}

	// ensure_shadow_map creates the sun's shadow render target (once per size): an rgba8 texture holding the packed
	// depth, with a depth buffer. null when the browser cannot render into it.
	ensure_shadow_map(size: number): ShadowMap | null {
		if (this.shadow !== null && this.shadow.size === size) return this.shadow
		const gl = this.gl
		if (this.shadow !== null) {
			gl.deleteFramebuffer(this.shadow.fb)
			gl.deleteTexture(this.shadow.tex)
			gl.deleteRenderbuffer(this.shadow.depth)
			this.shadow = null
		}
		const tex = gl.createTexture()!
		gl.bindTexture(gl.TEXTURE_2D, tex)
		gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, size, size, 0, gl.RGBA, gl.UNSIGNED_BYTE, null)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
		const depth = gl.createRenderbuffer()!
		gl.bindRenderbuffer(gl.RENDERBUFFER, depth)
		gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT16, size, size)
		gl.bindRenderbuffer(gl.RENDERBUFFER, null)
		const prev = gl.getParameter(gl.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null
		const fb = gl.createFramebuffer()!
		gl.bindFramebuffer(gl.FRAMEBUFFER, fb)
		gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0)
		gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth)
		const ok = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE
		gl.bindFramebuffer(gl.FRAMEBUFFER, prev)
		if (!ok) {
			gl.deleteFramebuffer(fb)
			gl.deleteTexture(tex)
			gl.deleteRenderbuffer(depth)
			return null
		}
		this.shadow = { size, fb, tex, depth }
		return this.shadow
	}

	// ensure_outline makes the outline shaders. null when the browser cannot: no outlines then.
	ensure_outline() {
		if (this.outline !== null || this.outline_failed) return this.outline
		try {
			const make = (kind: MeshKind) => this.program(mesh_vs(kind, true), outline_fs, kind === 'instanced' ? inst_attrs : mesh_attrs, 'outline')
			this.outline = { plain: make('plain'), skinned: make('skinned'), instanced: this.inst !== null ? make('instanced') : null }
		} catch (e) {
			console.error(`[render3d] ${V.as_error(e).message}`)
			this.outline_failed = true
		}
		return this.outline
	}

	// hull_for: the mesh that is drawn for the outline of the mesh `key`, made from it on first use.
	hull_for(key: string, mesh: () => model3d.MeshData | null): GpuMesh | null {
		const cached = this.meshes.get(`hull:${key}`)
		if (cached) return cached
		const m = mesh()
		return m === null ? null : this.mesh_for(`hull:${key}`, m.hull())
	}

	// lut_texture: a look-up table (no mipmaps: they would mix its squares). null when it is not one.
	lut_texture(id: string, img: (TexImageSource & { width: number; height: number }) | null | undefined): WebGLTexture | null {
		const key = `lut:${id}`
		const t = this.textures.get(key)
		if (t !== undefined) return t
		let tex: WebGLTexture | null = null
		if (img && lut_squares(img.width, img.height) > 0) {
			tex = this.make_texture(img, img.width, img.height, false)
			this.gl.texParameteri(this.gl.TEXTURE_2D, this.gl.TEXTURE_MIN_FILTER, this.gl.LINEAR)
		} else if (img) {
			console.error(`[render3d] PostProcess3D.lut ${id}: ${img.width}x${img.height} is not a strip of N squares of N x N pixels (256x16, 1024x32)`)
		}
		this.textures.set(key, tex)
		return tex
	}

	// ensure_post makes the post shader. false when the browser cannot: the world is then shown ungraded.
	ensure_post(): boolean {
		if (this.post_failed) return false
		try {
			if (this.post_prog === null) this.post_prog = this.program(billboard_vs, post_fs, ['position', 'uv', 'color'], 'post')
		} catch (e) {
			console.error(`[render3d] ${V.as_error(e).message}`)
			this.post_failed = true
			return false
		}
		return true
	}

	// ensure_scene_target makes the offscreen picture (again when the size or the wishes change). null when the browser
	// cannot: the world is then drawn straight to the canvas. `hdr`: half floats keep light above white for the tone
	// mapping, rgba8 is cut off at white. `samples` > 1 anti-aliases (WebGL 2).
	ensure_scene_target(w: number, h: number, hdr: boolean, samples: number): SceneTarget | null {
		if (this.target_failed) return null
		const t = this.scene
		if (t !== null && t.w === w && t.h === h && t.hdr === hdr && t.samples === samples) return t
		this.free_scene_target()
		const gl = this.gl
		const half = hdr && this.webgl2 && (gl.getExtension('EXT_color_buffer_float') !== null || gl.getExtension('EXT_color_buffer_half_float') !== null)
		const tries: [boolean, number][] = [[half, samples], [half, 1], [false, samples], [false, 1]]
		for (const [float, n] of tries) {
			const made = this.make_scene_target(w, h, float, n)
			if (made === null) continue
			made.hdr = hdr
			made.samples = samples
			this.scene = made
			return made
		}
		console.error('[render3d] no offscreen target, drawing straight to the canvas')
		this.target_failed = true
		return null
	}

	// target_texture: an empty texture to draw into.
	target_texture(w: number, h: number, float: boolean): WebGLTexture {
		const gl = this.gl
		const gl2 = gl as unknown as WebGL2RenderingContext
		const tex = gl.createTexture()!
		gl.bindTexture(gl.TEXTURE_2D, tex)
		if (float) gl2.texImage2D(gl2.TEXTURE_2D, 0, float ? gl2.RGBA16F : gl2.RGBA8, w, h, 0, gl2.RGBA, gl2.HALF_FLOAT, null)
		else if (this.webgl2) gl2.texImage2D(gl2.TEXTURE_2D, 0, float ? gl2.RGBA16F : gl2.RGBA8, w, h, 0, gl2.RGBA, gl2.UNSIGNED_BYTE, null)
		else gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
		return tex
	}

	// color_target: a texture with its framebuffer, which stays bound.
	color_target(w: number, h: number, float: boolean): BloomLevel {
		const gl = this.gl
		const l: BloomLevel = { w, h, tex: this.target_texture(w, h, float), fb: gl.createFramebuffer()! }
		gl.bindFramebuffer(gl.FRAMEBUFFER, l.fb)
		gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, l.tex, 0)
		return l
	}

	// ensure_sky_map makes the shader and the textures for Skybox3D.reflections. null when the browser cannot: no
	// reflections then. It changes the bound framebuffer.
	ensure_sky_map(): SkyMap | null {
		if (this.sky_map !== null || this.sky_map_failed) return this.sky_map
		const gl = this.gl
		try {
			const prog = this.program(billboard_vs, sky_blur_fs, ['position', 'uv', 'color'], 'sky blur')
			const make = (w: number, h: number) => {
				const l = this.color_target(w, h, false)
				gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT) // the sky goes around
				if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) throw new Error('no texture for Skybox3D.reflections')
				return l
			}
			this.sky_map = { prog, atlas: make(sky_atlas_size, sky_atlas_size), small: make(sky_small_w, sky_small_h), source: null }
		} catch (e) {
			console.error(`[render3d] ${V.as_error(e).message}`)
			this.sky_map_failed = true
		}
		return this.sky_map
	}

	// ensure_bloom makes the bloom shader and the chain of textures of a scene target. false when the browser cannot:
	// no glow then. It changes the bound framebuffer.
	ensure_bloom(t: SceneTarget): boolean {
		if (this.bloom_failed) return false
		if (t.bloom.length > 0) return true
		const gl = this.gl
		try {
			if (this.bloom_prog === null) this.bloom_prog = this.program(billboard_vs, bloom_fs, ['position', 'uv', 'color'], 'bloom')
			for (const [w, h] of bloom_sizes(t.w, t.h)) {
				const l = this.color_target(w, h, t.float)
				t.bloom.push(l)
				if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) throw new Error('no textures for PostProcess3D.bloom')
			}
		} catch (e) {
			console.error(`[render3d] ${V.as_error(e).message}`)
			this.free_bloom(t)
			this.bloom_failed = true
		}
		return t.bloom.length > 0
	}

	free_bloom(t: SceneTarget) {
		for (const l of t.bloom) {
			this.gl.deleteFramebuffer(l.fb)
			this.gl.deleteTexture(l.tex)
		}
		t.bloom = []
	}

	make_scene_target(w: number, h: number, float: boolean, samples: number): SceneTarget | null {
		const gl = this.gl
		const gl2 = gl as unknown as WebGL2RenderingContext
		const format = float ? gl2.RGBA16F : gl2.RGBA8
		if (samples > 1) {
			const offered = this.webgl2 ? (gl2.getInternalformatParameter(gl2.RENDERBUFFER, format, gl2.SAMPLES) as Int32Array | null) : null
			samples = Math.min(samples, offered !== null && offered.length > 0 ? offered[0] : 1)
			if (samples <= 1) return null // the caller tries again without
		}
		const tex = this.target_texture(w, h, float)
		const prev = gl.getParameter(gl.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null
		const depth_format = this.webgl2 ? gl2.DEPTH_COMPONENT24 : gl.DEPTH_COMPONENT16
		const depth = gl.createRenderbuffer()!
		gl.bindRenderbuffer(gl.RENDERBUFFER, depth)
		if (samples > 1) gl2.renderbufferStorageMultisample(gl2.RENDERBUFFER, samples, depth_format, w, h)
		else gl.renderbufferStorage(gl.RENDERBUFFER, depth_format, w, h)
		const t: SceneTarget = { w, h, hdr: float, float, samples, fb: gl.createFramebuffer()!, tex, depth, color: null, resolve_fb: null, bloom: [] }
		gl.bindFramebuffer(gl.FRAMEBUFFER, t.fb)
		gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth)
		let ok = true
		if (samples > 1) {
			t.color = gl.createRenderbuffer()!
			gl.bindRenderbuffer(gl.RENDERBUFFER, t.color)
			gl2.renderbufferStorageMultisample(gl2.RENDERBUFFER, samples, format, w, h)
			gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, t.color)
			ok = gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE
			t.resolve_fb = gl.createFramebuffer()!
			gl.bindFramebuffer(gl.FRAMEBUFFER, t.resolve_fb)
		}
		gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0)
		ok = ok && gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE
		gl.bindRenderbuffer(gl.RENDERBUFFER, null)
		gl.bindFramebuffer(gl.FRAMEBUFFER, prev)
		gl.bindTexture(gl.TEXTURE_2D, null)
		if (!ok) {
			this.delete_scene_target(t)
			return null
		}
		return t
	}

	// resolve_scene_target averages the samples into the target's texture.
	resolve_scene_target(t: SceneTarget) {
		if (t.resolve_fb === null) return
		const gl2 = this.gl as unknown as WebGL2RenderingContext
		gl2.bindFramebuffer(gl2.READ_FRAMEBUFFER, t.fb)
		gl2.bindFramebuffer(gl2.DRAW_FRAMEBUFFER, t.resolve_fb)
		gl2.blitFramebuffer(0, 0, t.w, t.h, 0, 0, t.w, t.h, gl2.COLOR_BUFFER_BIT, gl2.NEAREST)
		// the samples and the depth are not needed any more: phones then skip writing them to memory
		gl2.invalidateFramebuffer(gl2.READ_FRAMEBUFFER, [gl2.COLOR_ATTACHMENT0, gl2.DEPTH_ATTACHMENT])
	}

	delete_scene_target(t: SceneTarget) {
		this.free_bloom(t)
		this.gl.deleteFramebuffer(t.fb)
		this.gl.deleteTexture(t.tex)
		this.gl.deleteRenderbuffer(t.depth)
		if (t.color !== null) this.gl.deleteRenderbuffer(t.color)
		if (t.resolve_fb !== null) this.gl.deleteFramebuffer(t.resolve_fb)
	}

	// free_scene_target gives the memory back (the size changed, or nothing needs the offscreen picture any more).
	free_scene_target() {
		if (this.scene !== null) this.delete_scene_target(this.scene)
		this.scene = null
	}

	// texture_from_image uploads a decoded image once under `key`.
	texture_from_image(key: string, img: (TexImageSource & { width: number; height: number }) | null | undefined): WebGLTexture | null {
		const t = this.textures.get(key)
		if (t !== undefined) return t
		const tex = img ? this.make_texture(img, img.width, img.height, true) : null
		this.textures.set(key, tex)
		return tex
	}

	pattern(name: string): WebGLTexture {
		if (name === '' || name === 'none') return this.white!
		const key = `pattern:${name}`
		let t = this.textures.get(key)
		if (!t) {
			const [px, s] = pattern_pixels(name)
			t = this.make_texture(px, s, s, true)
			this.textures.set(key, t)
		}
		return t
	}

	shape(name: string): WebGLTexture {
		if (name === 'white') return this.white!
		const key = `shape:${name}`
		let t = this.textures.get(key)
		if (!t) {
			const [px, s] = shape_pixels(name)
			t = this.make_texture(px, s, s, false)
			this.textures.set(key, t)
		}
		return t
	}

	// mesh_for uploads `m` once under `key`.
	mesh_for(key: string, m: model3d.MeshData): GpuMesh | null {
		const cached = this.meshes.get(key)
		if (cached) return cached
		const gl = this.gl
		const n = m.vertex_count()
		const skinned = m.is_skinned()
		const has_uv = m.uvs.length >= n * 2
		const has_n = m.normals.length >= n * 3
		const v = new Float32Array(n * 16)
		for (let i = 0; i < n; i++) {
			const o = i * 16
			v[o] = m.positions[i * 3]
			v[o + 1] = m.positions[i * 3 + 1]
			v[o + 2] = m.positions[i * 3 + 2]
			if (has_n) {
				v[o + 3] = m.normals[i * 3]
				v[o + 4] = m.normals[i * 3 + 1]
				v[o + 5] = m.normals[i * 3 + 2]
			} else {
				v[o + 4] = 1
			}
			if (has_uv) {
				v[o + 6] = m.uvs[i * 2]
				v[o + 7] = m.uvs[i * 2 + 1]
			}
			if (skinned) {
				for (let k = 0; k < 4; k++) {
					v[o + 8 + k] = m.joints[i * 4 + k]
					v[o + 12 + k] = m.weights[i * 4 + k]
				}
			} else {
				v[o + 12] = 1
			}
		}
		const small = n <= 65536
		if (!small && !this.uint32_ok) {
			console.error(`[render3d] mesh ${m.name}: ${n} vertices need 32-bit indices, which this browser lacks`)
			return null
		}
		const vbuf = gl.createBuffer()!
		gl.bindBuffer(gl.ARRAY_BUFFER, vbuf)
		gl.bufferData(gl.ARRAY_BUFFER, v, gl.STATIC_DRAW)
		const ibuf = gl.createBuffer()!
		gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibuf)
		gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, small ? new Uint16Array(m.indices) : new Uint32Array(m.indices), gl.STATIC_DRAW)
		const gm: GpuMesh = { vbuf, ibuf, count: m.indices.length, index_type: small ? gl.UNSIGNED_SHORT : gl.UNSIGNED_INT, skinned }
		this.meshes.set(key, gm)
		return gm
	}
}

// ---------- Procedural textures (patterns and particle shapes) ----------

export const patterns = ['none', 'checker', 'grid', 'tiles', 'noise', 'stripes']
export const particle_shapes = ['soft', 'spark', 'star', 'ring', 'smoke', 'square']

function hash2(x: number, y: number): number {
	let h = (Math.imul(x >>> 0, 374761393) + Math.imul(y >>> 0, 668265263)) >>> 0
	h = Math.imul((h ^ (h >>> 13)) >>> 0, 1274126177) >>> 0
	return ((h ^ (h >>> 16)) >>> 0) / 4294967295
}

// pattern_pixels: a 64x64 tileable grayscale-ish pattern (multiplied with the material color).
function pattern_pixels(name: string): [Uint8Array, number] {
	const s = 64
	const px = new Uint8Array(s * s * 4)
	for (let y = 0; y < s; y++) {
		for (let x = 0; x < s; x++) {
			let v = 1
			switch (name) {
				case 'checker':
					v = (Math.trunc(x / 32) + Math.trunc(y / 32)) % 2 === 0 ? 1 : 0.72
					break
				case 'grid':
					v = x % 32 < 2 || y % 32 < 2 ? 0.55 : 1
					break
				case 'tiles': {
					const row = Math.trunc(y / 16)
					const xx = x + (row % 2 === 1 ? 16 : 0)
					v = y % 16 < 2 || xx % 32 < 2 ? 0.6 : 0.9 + 0.1 * hash2(Math.trunc(xx / 32), row)
					break
				}
				case 'noise': {
					let acc = 0
					for (const o of [8, 16]) {
						const cell = s / o
						const cx = Math.trunc(x / cell)
						const cy = Math.trunc(y / cell)
						const fx = (x % cell) / cell
						const fy = (y % cell) / cell
						const a = hash2(cx % o, cy % o)
						const b = hash2((cx + 1) % o, cy % o)
						const c = hash2(cx % o, (cy + 1) % o)
						const d = hash2((cx + 1) % o, (cy + 1) % o)
						const sx = fx * fx * (3 - 2 * fx)
						const sy = fy * fy * (3 - 2 * fy)
						acc += (a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy) * (o === 8 ? 0.65 : 0.35)
					}
					v = 0.75 + 0.25 * acc
					break
				}
				case 'stripes':
					v = (x + y) % 32 < 16 ? 1 : 0.75
					break
			}
			const c = Math.trunc(Math.min(v * 255, 255))
			const i = (y * s + x) * 4
			px[i] = px[i + 1] = px[i + 2] = c
			px[i + 3] = 255
		}
	}
	return [px, s]
}

// shape_pixels: a 64x64 white particle sprite with alpha.
function shape_pixels(name: string): [Uint8Array, number] {
	const s = 64
	const px = new Uint8Array(s * s * 4)
	for (let y = 0; y < s; y++) {
		for (let x = 0; x < s; x++) {
			const dx = ((x + 0.5) / s) * 2 - 1
			const dy = ((y + 0.5) / s) * 2 - 1
			const r = Math.sqrt(dx * dx + dy * dy)
			let a = 0
			switch (name) {
				case 'spark':
					a = Math.max(0, 1 - r) * Math.max(0, 1 - r)
					a = Math.min(1, a * 1.5 + Math.max(0, 1 - r * 4))
					break
				case 'star': {
					const arms = Math.max(0, 1 - Math.abs(dx) * 8) * Math.max(0, 1 - Math.abs(dy)) + Math.max(0, 1 - Math.abs(dy) * 8) * Math.max(0, 1 - Math.abs(dx))
					a = Math.min(1, arms + Math.max(0, 1 - r * 3))
					break
				}
				case 'ring':
					a = Math.max(0, 1 - Math.abs(r - 0.75) * 8)
					break
				case 'smoke': {
					const n = hash2(Math.trunc(x / 8), Math.trunc(y / 8)) * 0.35 + 0.65
					a = Math.max(0, 1 - r) * n
					a = a * a
					break
				}
				case 'square':
					a = Math.abs(dx) < 0.9 && Math.abs(dy) < 0.9 ? 1 : 0
					break
				default:
					a = Math.max(0, 1 - r)
					a = a * a * (3 - 2 * a)
			}
			const i = (y * s + x) * 4
			px[i] = px[i + 1] = px[i + 2] = 255
			px[i + 3] = Math.trunc(Math.min(a * 255, 255))
		}
	}
	return [px, s]
}

function pack_color(c: Color): number {
	return ((c.r & 255) | ((c.g & 255) << 8) | ((c.b & 255) << 16) | ((c.a & 255) << 24)) >>> 0
}

function lerp_color(a: Color, b: Color, t: number): Color {
	return a.lerp(b, t < 0 ? 0 : t > 1 ? 1 : t)
}

// ---------- Renderer (render3d/renderer.v) ----------

type ItemKind = 'mesh' | 'skinned' | 'particles' | 'trail'

interface DrawItem {
	kind: ItemKind
	node: core.Node
	world: Mat4
	comp: core.Component
	blend: Blend
	dist: number // from the eye to the node
	// Bounding sphere in world space; sized = false when the size is not known.
	center: Vec3
	radius: number
	sized: boolean
	// the draw order of opaque items (see sort_solid)
	band: number
	state: number // equal for items that draw together (see look_state)
	lights: LightPoint[] // the point lights that shine on it
}

class Lights {
	env = new Environment3D()
	sun = V.make(DirectionalLight3D, { intensity: 0 })
	has_sun = false
	points: LightPoint[] = []
}

function toward_sun(fr: Lights): Vec3 {
	return fr.sun.direction.normalized().neg()
}

// ---------- Culling (render3d/culling.v) ----------

// frustum_of: the planes (a, b, c, d) of a view-projection matrix, inside where a*x + b*y + c*z + d >= 0.
export function frustum_of(vp: Mat4): number[][] {
	const m = vp.m
	const row = (i: number) => [m[i], m[4 + i], m[8 + i], m[12 + i]]
	const w = row(3)
	const planes: number[][] = []
	for (let i = 0; i < 3; i++) {
		const r = row(i)
		planes.push(w.map((x, k) => x + r[k]), w.map((x, k) => x - r[k]))
	}
	return planes.map((p) => {
		const l = Math.hypot(p[0], p[1], p[2])
		return l > 0 ? p.map((x) => x / l) : p
	})
}

export function sphere_visible(planes: number[][], c: Vec3, radius: number): boolean {
	for (const p of planes) if (p[0] * c.x + p[1] * c.y + p[2] * c.z + p[3] < -radius) return false
	return true
}

function max_scale(w: Mat4): number {
	return Math.max(w.axis(0).length(), w.axis(1).length(), w.axis(2).length())
}

// item_sphere sets the item's bounding sphere; items without a known size are never culled.
function item_sphere(it: DrawItem) {
	let model: model3d.Model | null = null
	let pad = 1
	if (it.kind === 'mesh') {
		const c = it.comp as MeshRenderer3D
		if (c.model_data === null) {
			// built-in shapes fit in a unit cube around the origin (a grid may be wider); a set model is still loading
			if (c.model.is_set() || c.mesh === 'grid') return
			it.center = it.world.translation_part()
			it.radius = 0.9 * max_scale(it.world)
			it.sized = true
			return
		}
		model = c.model_data
	} else if (it.kind === 'skinned') {
		model = (it.comp as SkinnedModel3D).data
		pad = 1.5 // the rest pose's bounds; animations reach further (arms, attacks)
	}
	if (model === null) return
	it.center = it.world.transform_point(model.min.op_add(model.max).mul(0.5))
	it.radius = model.max.op_sub(model.min).mul(0.5).length() * pad * max_scale(it.world)
	it.sized = true
}

// casts_into_view: whether a caster, or the ground its shadow falls on (the sphere slid along the light by about its
// own height), is inside the camera's frustum.
function casts_into_view(it: DrawItem, planes: number[][], light_dir: Vec3): boolean {
	if (!it.sized || sphere_visible(planes, it.center, it.radius)) return true
	const reach = (it.center.y + it.radius) / Math.max(0.2, Math.abs(light_dir.y))
	for (let k = 1; k < 4; k++) {
		if (sphere_visible(planes, it.center.op_add(light_dir.mul((reach * k) / 3)), it.radius)) return true
	}
	return false
}

// ---------- Point lights (render3d/lights.v) ----------

// LightPoint — a PointLight3D as the renderer uses it this frame.
export interface LightPoint {
	index: number // in the scene
	pos: Vec3
	range: number
	color: Color
	strength: number // the intensity with this frame's flicker
	power: number // brightness without the flicker, so flickering lights do not change places in the ranking
}

function light_point(index: number, c: PointLight3D, pos: Vec3): LightPoint {
	const f = c.flicker > 0 ? 1 - c.flicker * Math.random() * 0.5 : 1
	const power = (Math.max(c.color.r, c.color.g, c.color.b) / 255) * c.intensity
	return { index, pos, range: c.range, color: c.color, strength: c.intensity * f, power }
}

// strongest_lights picks the (at most max_point_lights) lights that matter most to an item, brightest first. Lights
// that do not reach its sphere are left out. Things around the eye, or of unknown size (the ground), get the lights
// that matter most near the eye.
export function strongest_lights(points: LightPoint[], center: Vec3, radius: number, sized: boolean, eye: Vec3): LightPoint[] {
	const best: LightPoint[] = []
	const scores: number[] = []
	const around = !sized || center.distance(eye) <= radius
	for (const l of points) {
		const gap = sized ? Math.max(0, center.distance(l.pos) - radius) : 0
		if (sized && gap >= l.range) continue
		const d = around ? eye.distance(l.pos) / l.range : 0
		const k = 1 - gap / l.range
		const score = around ? l.power / (1 + d * d) : l.power * k * k
		let at = best.length
		while (at > 0 && scores[at - 1] < score) at--
		if (at >= max_point_lights) continue
		best.splice(at, 0, l)
		scores.splice(at, 0, score)
		if (best.length > max_point_lights) {
			best.pop()
			scores.pop()
		}
	}
	return best
}

// band_around: the band of things the eye is inside of (the ground, a room) or whose size is not known.
const band_around = 1000

// sort_solid: the opaque items in draw order. Near ones first, so the depth test rejects what they hide before it is
// shaded; at about the same distance, items that share their GPU state follow each other. The ground comes last.
function sort_solid(items: DrawItem[], eye: Vec3): DrawItem[] {
	const solid = items.filter((it) => it.blend === 'opaque' && (it.kind === 'mesh' || it.kind === 'skinned'))
	for (const it of solid) {
		const d = it.sized ? it.center.distance(eye) - it.radius : 0
		it.band = d > 0 ? Math.trunc(2 * Math.log2(1 + d)) : band_around
		if (it.kind === 'mesh') {
			const c = it.comp as MeshRenderer3D
			it.state = look_state(it, c)
		} else {
			const m = (it.comp as SkinnedModel3D).data
			it.state = m !== null ? mix(1, id_of(m)) : 1
		}
	}
	// (the sort is stable: equal items keep the order of the tree)
	return solid.sort((a, b) => a.band - b.band || a.state - b.state)
}

// ---------- Instancing (render3d/instancing.v) ----------

// Run — neighbors in the draw order that draw together: items[first .. first + count], their instance data from
// `start` on (count > 1).
interface Run {
	first: number
	count: number
	start: number
}

// id_of: a number for each distinct string or model, to compare and hash them by.
const string_ids = new Map<string, number>()
function id_of(x: string | model3d.Model): number {
	if (typeof x !== 'string') return model_id(x)
	let id = string_ids.get(x)
	if (id === undefined) {
		id = string_ids.size + 1
		string_ids.set(x, id)
	}
	return id
}

function mix(h: number, v: number): number {
	return Math.imul(h ^ v, 16777619) >>> 0
}

function shape_state(c: MeshRenderer3D): number {
	if (c.model_data !== null) return mix(2166136261, -id_of(c.model_data))
	const h = mix(2166136261, id_of(c.mesh))
	return c.mesh === 'grid' ? mix(h, c.grid_cells) : h
}

// is_mirrored: the matrix turns the sides of the triangles around (a negative scale).
function is_mirrored(world: Mat4): boolean {
	const m = world.m
	return vec3(m[0], m[1], m[2]).dot(vec3(m[4], m[5], m[6]).cross(vec3(m[8], m[9], m[10]))) < 0
}

// look_state: equal for items that same_look accepts (fractions are rounded, same_look has the last word).
function look_state(it: DrawItem, c: MeshRenderer3D): number {
	let h = shape_state(c)
	h = mix(h, id_of(c.texture.id))
	h = mix(h, id_of(c.pattern))
	h = mix(h, id_of(c.normal_map.id))
	h = mix(h, id_of(c.metal_rough_map.id))
	h = mix(h, pack_color(c.emissive))
	h = mix(h, c.rim * 4096)
	h = mix(h, c.emissive_strength * 4096)
	h = mix(h, c.metallic * 4096)
	h = mix(h, c.roughness * 4096)
	h = mix(h, c.normal_strength * 4096)
	h = mix(h, c.uv_scale.x * 4096)
	h = mix(h, c.uv_scale.y * 4096)
	h = mix(h, c.uv_offset.x * 4096)
	h = mix(h, c.uv_offset.y * 4096)
	h = mix(h, (c.pbr ? 1 : 0) | (c.unlit ? 2 : 0) | (c.receive_shadow ? 4 : 0) | (c.double_sided ? 8 : 0))
	if (c.outline_width > 0) h = mix(mix(mix(h, c.outline_width * 4096), pack_color(c.outline_color)), is_mirrored(it.world) ? 1 : 0)
	for (const l of it.lights) h = mix(h, l.index + 1)
	return h
}

// same_shape: both meshes draw the same geometry.
function same_shape(a: MeshRenderer3D, b: MeshRenderer3D): boolean {
	if (a.model_data !== b.model_data) return false
	return a.model_data !== null || (a.mesh === b.mesh && (a.mesh !== 'grid' || a.grid_cells === b.grid_cells))
}

// same_look: everything the uniforms, the textures and the GL state are made from is equal, so the two differ in
// their matrix and color only. A new field that changes how a mesh is shaded belongs here and in look_state.
function same_look(p: DrawItem, q: DrawItem): boolean {
	const a = p.comp as MeshRenderer3D
	const b = q.comp as MeshRenderer3D
	if (p.lights.length !== q.lights.length) return false
	for (let i = 0; i < p.lights.length; i++) if (p.lights[i] !== q.lights[i]) return false
	if (a.outline_width !== b.outline_width || pack_color(a.outline_color) !== pack_color(b.outline_color)) return false
	if (a.outline_width > 0 && is_mirrored(p.world) !== is_mirrored(q.world)) return false
	return (
		a.pbr === b.pbr && a.unlit === b.unlit && a.double_sided === b.double_sided && a.receive_shadow === b.receive_shadow &&
		a.rim === b.rim && a.metallic === b.metallic && a.roughness === b.roughness && a.normal_strength === b.normal_strength &&
		pack_color(a.emissive) === pack_color(b.emissive) && a.emissive_strength === b.emissive_strength &&
		a.uv_scale.x === b.uv_scale.x && a.uv_scale.y === b.uv_scale.y && a.uv_offset.x === b.uv_offset.x && a.uv_offset.y === b.uv_offset.y &&
		a.pattern === b.pattern && a.texture.id === b.texture.id && a.normal_map.id === b.normal_map.id && a.metal_rough_map.id === b.metal_rough_map.id
	)
}

// plan_runs cuts sorted items into runs of equal ones. `shapes`: only the geometry has to be equal (the shadow map
// has no colors).
export function plan_runs(items: DrawItem[], shapes: boolean): Run[] {
	const runs: Run[] = []
	let start = 0
	for (let i = 0; i < items.length; ) {
		const a = items[i]
		let n = 1
		if (a.kind === 'mesh') {
			while (i + n < items.length) {
				const b = items[i + n]
				if (b.kind !== 'mesh' || !same_shape(a.comp as MeshRenderer3D, b.comp as MeshRenderer3D) || (!shapes && !same_look(a, b))) break
				n++
			}
		}
		runs.push({ first: i, count: n, start })
		if (n > 1) start += n
		i += n
	}
	return runs
}

// Renderer3D draws the 3D components of a scene into the canvas. velo.app calls it between the 2D world and the
// 2D HUD (see install), so 2D sprites outside a Canvas are a backdrop and Canvas nodes (UI) draw on top.
export class Renderer3D {
	static __vname = 'render3d.Renderer3D'
	gpu: Gpu | null = null
	db: assets.AssetDatabase
	items: DrawItem[] = []
	bb = new Map<string, number[]>() // billboard groups: '<image key>|<blend>' -> vertex floats (x y z u v color)
	order: string[] = []
	fs = new Float32Array(fs_slots * 4)
	vs = new Float32Array((vs_skinned_slots + 1) * 4) // and the slot of an outline
	bb_data = new ArrayBuffer(max_billboards * 4 * BB_FLOATS * 4)
	bb_f32 = new Float32Array(this.bb_data)
	bb_u32 = new Uint32Array(this.bb_data)
	vp = Mat4.identity()
	cam: Camera3D | null = null
	post: PostProcess3D | null = null // the first active PostProcess3D of this frame
	shocks: Shockwave3D[] = [] // the active ones of this frame
	plain_post = V.make(PostProcess3D, { tonemap: 'none' }) // for shock waves without a PostProcess3D
	aspect = 1 // width / height of the picture
	sky: Skybox3D | null = null
	reflect_on = false // the sky atlas holds this scene's sky
	right = new Vec3()
	up = new Vec3()
	time = 0
	draw_calls = 0
	triangles = 0
	// Meshes and skinned models outside the camera's view are skipped; `culled` counts them.
	culling = true
	culled = 0
	// Samples per pixel of the 3D world (App's `msaa`; 1 = no anti-aliasing). WebGL 2 only.
	msaa = 4
	lights: LightPoint[] = []
	space = space_display // of the view being drawn (see ColorSpace)
	// Opaque meshes that differ only in place and color are drawn together. `instanced` counts the meshes drawn that
	// way in the main pass, each as one of many in a draw call.
	instancing = true
	instanced = 0
	inst_data = new Float32Array(256 * INST_FLOATS)
	// background drawn by the 3D pass: clear to the fog color instead of the app's background
	clear_to_fog = true
	// the sun's shadow map of this frame (see render_shadow_map): set when it was rendered, read by setup_fs
	shadow_on = false
	shadow_vp = Mat4.identity() // world -> shadow map (u, v, depth 0..1)
	shadow_params = [0, 0, 0, 0] // strength, depth bias, normal offset (meters), 1 / map size

	constructor(db: assets.AssetDatabase) {
		this.db = db
	}

	// draw renders the scene's 3D world into the canvas (`width` x `height` pixels).
	draw(gfx: Gfx, scene: core.Scene, width: number, height: number) {
		this.draw_calls = 0
		this.triangles = 0
		if (!scene || width <= 0 || height <= 0) return
		this.items.length = 0
		this.cam = null
		this.post = null
		this.shocks.length = 0
		this.sky = null
		const fr = new Lights()
		this.collect(scene.root, Mat4.identity(), fr)
		if (this.post === null && this.shocks.length > 0) this.post = this.plain_post
		this.aspect = width / height
		const cam = this.cam as Camera3D | null
		if (cam === null) return
		if (this.gpu === null) this.gpu = new Gpu(gfx.gl)
		const gpu = this.gpu
		if (!gpu.init()) return
		const gl = gfx.gl
		this.time = scene.time
		cam.compute(width / height)
		this.vp = cam.projection.op_mul(cam.view)
		const inv = cam.view.inverse()
		this.right = inv.axis(0).normalized()
		this.up = inv.axis(1).normalized()
		// GL state for the 3D pass (restored for the 2D batcher by gfx.restore_state)
		this.shadow_on = false
		try {
			this.render_shadow_map(fr, cam, width, height)
		} catch (e) {
			console.error(`[render3d] shadow map: ${V.as_error(e).message}`)
		}
		this.render_sky_map(fr)
		// the shadow casters are drawn: now drop what the camera does not see
		this.culled = 0
		this.lights = fr.points
		if (this.culling) {
			const planes = frustum_of(this.vp)
			const before = this.items.length
			this.items = this.items.filter((it) => !it.sized || sphere_visible(planes, it.center, it.radius))
			this.culled = before - this.items.length
			this.lights = fr.points.filter((l) => sphere_visible(planes, l.pos, l.range))
		}
		for (const it of this.items) {
			it.dist = it.world.translation_part().distance(cam.eye)
			this.pick_lights(it)
		}
		// The world goes into a texture first, put on the canvas at the end: to anti-alias it (the canvas itself has no
		// MSAA, see Gfx) and to grade it when there is a PostProcess3D. On dense screens 2 samples are enough.
		const post = this.post !== null && gpu.ensure_post() ? (this.post as PostProcess3D) : null
		const samples = gpu.webgl2 ? Math.max(1, Math.min(this.msaa, globalThis.devicePixelRatio >= 2 ? 2 : 16)) : 1
		if (post === null && samples === 1) gpu.free_scene_target()
		const target = post !== null || samples > 1 ? gpu.ensure_scene_target(width, height, post !== null, samples) : null
		// 8 bits are too few for dark amounts of light, so only half floats take them
		this.space = !fr.env.linear_light ? space_display : post !== null && target !== null && target.float ? space_linear : space_encode
		const canvas_fb = gl.getParameter(gl.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null
		if (target !== null) {
			const prev_clear = gl.getParameter(gl.COLOR_CLEAR_VALUE) as Float32Array
			gl.bindFramebuffer(gl.FRAMEBUFFER, target.fb)
			gl.disable(gl.SCISSOR_TEST)
			gl.colorMask(true, true, true, true)
			// empty pixels stay transparent: without clear_to_fog the 2D world behind shows through them
			gl.clearColor(0, 0, 0, 0)
			gl.clear(gl.COLOR_BUFFER_BIT)
			gl.clearColor(prev_clear[0], prev_clear[1], prev_clear[2], prev_clear[3])
		}
		gl.viewport(0, 0, width, height)
		gl.disable(gl.SCISSOR_TEST)
		gl.enable(gl.DEPTH_TEST)
		gl.depthFunc(gl.LEQUAL)
		gl.depthMask(true)
		gl.clear(gl.DEPTH_BUFFER_BIT)
		gl.frontFace(gl.CCW)
		gl.cullFace(gl.BACK)
		gl.activeTexture(gl.TEXTURE0)
		try {
			this.setup_fs(fr.env, fr.sun, fr.has_sun)
			// opaque first, then the background where nothing covers it, the blob shadows, and transparent things far to near
			const solid = sort_solid(this.items, cam.eye)
			const runs = this.runs_of(solid, false)
			this.instanced = runs.reduce((n, r) => n + (r.count > 1 ? r.count : 0), 0)
			for (const run of runs) this.draw_item(solid[run.first], run)
			if (this.clear_to_fog) {
				if (this.sky !== null) this.draw_sky(this.sky, toward_sun(fr))
				else this.draw_background(fr.env)
			}
			this.bb.clear()
			this.order.length = 0
			for (const it of this.items) this.add_shadow(it)
			this.flush_billboards()
			const trans = this.items.filter((it) => it.blend !== 'opaque' || it.kind === 'particles' || it.kind === 'trail')
			trans.sort((a, b) => b.dist - a.dist)
			for (const it of trans) {
				switch (it.kind) {
					case 'mesh':
					case 'skinned':
						this.flush_billboards()
						this.draw_item(it)
						break
					case 'particles':
						this.add_particles(it)
						break
					case 'trail':
						this.add_trail(it)
						break
				}
			}
			this.flush_billboards()
			if (target !== null) {
				gpu.resolve_scene_target(target)
				const glow = post !== null && this.render_bloom(post, target)
				gl.bindFramebuffer(gl.FRAMEBUFFER, canvas_fb)
				gl.viewport(0, 0, width, height)
				this.draw_post(post, target, glow)
			}
		} finally {
			gl.bindFramebuffer(gl.FRAMEBUFFER, canvas_fb)
			this.shadow_on = false
			gl.disable(gl.DEPTH_TEST)
			gl.depthMask(true)
			gl.disable(gl.CULL_FACE)
			gfx.restore_state()
		}
	}

	// render_bloom blurs the bright part of the scene target into target.bloom[0] (render3d/bloom.v). It changes the
	// bound framebuffer and the viewport.
	render_bloom(post: PostProcess3D, target: SceneTarget): boolean {
		const gpu = this.gpu!
		if (post.bloom <= 0) {
			gpu.free_bloom(target)
			return false
		}
		if (!gpu.ensure_bloom(target)) return false
		const gl = gpu.gl
		gl.disable(gl.DEPTH_TEST)
		const [from_light, to_light] = post.bloom_range(this.space, target.float)
		const prog = gpu.bloom_prog!
		const pass = (to: BloomLevel, src: { w: number; h: number; tex: WebGLTexture }, what: number, share: number) => {
			gl.bindFramebuffer(gl.FRAMEBUFFER, to.fb)
			gl.viewport(0, 0, to.w, to.h)
			gl.useProgram(prog.prog)
			gl.uniform4fv(prog.fs_params, [1 / src.w, 1 / src.h, what, share, from_light, to_light, 0, 0])
			this.draw_bb_vertices(screen_quad, src.tex, what === bloom_up ? 'alpha' : 'opaque', Mat4.identity(), prog)
		}
		const levels = target.bloom
		levels.forEach((l, i) => pass(l, i === 0 ? target : levels[i - 1], i === 0 ? bloom_bright : bloom_down, 0))
		const spread = Math.min(0.95, Math.max(0, post.bloom_spread))
		for (let i = levels.length - 2; i >= 0; i--) pass(levels[i], levels[i + 1], bloom_up, spread)
		return true
	}

	lut_of(ref: assets.AssetRef): { tex: WebGLTexture; squares: number } | null {
		const id = this.db.resolve(ref.id) ?? ref.id
		const img = this.db.data.images.get(id)
		const tex = this.gpu!.lut_texture(id, img)
		return tex === null ? null : { tex, squares: img!.height }
	}

	// screen_waves: the shock waves the camera sees.
	screen_waves(): ScreenWave[] {
		const out: ScreenWave[] = []
		for (const s of this.shocks) {
			for (const w of s.waves) {
				const v = s.on_screen(w, this.cam!, this.aspect)
				if (v !== null) out.push(v)
			}
		}
		if (out.length > max_waves) out.sort((a, b) => a.age - b.age).length = max_waves
		return out
	}

	// draw_post puts the picture on the canvas, graded when there is a PostProcess3D.
	draw_post(post: PostProcess3D | null, target: SceneTarget, glow: boolean) {
		const gpu = this.gpu!
		const gl = gpu.gl
		gl.disable(gl.DEPTH_TEST)
		gl.depthMask(false)
		const prog = post !== null ? gpu.post_prog! : gpu.bb_prog!
		if (post !== null) {
			gl.useProgram(prog.prog)
			const lut = post.lut.is_set() && post.lut_strength > 0 ? this.lut_of(post.lut) : null
			gl.uniform4fv(prog.fs_params, post.post_uniforms(this.space, glow, lut !== null ? lut.squares : 0, this.aspect, this.screen_waves()))
			gl.activeTexture(gl.TEXTURE2)
			gl.bindTexture(gl.TEXTURE_2D, lut !== null ? lut.tex : gpu.white)
			gl.activeTexture(gl.TEXTURE1)
			gl.bindTexture(gl.TEXTURE_2D, glow ? target.bloom[0].tex : gpu.white)
			gl.activeTexture(gl.TEXTURE0)
		}
		this.draw_bb_vertices(screen_quad, target.tex, this.clear_to_fog ? 'opaque' : 'premultiplied', Mat4.identity(), prog)
		// they must not stay bound: they are the targets of the next frame
		gl.bindTexture(gl.TEXTURE_2D, gpu.white)
		if (glow) {
			gl.activeTexture(gl.TEXTURE1)
			gl.bindTexture(gl.TEXTURE_2D, gpu.white)
			gl.activeTexture(gl.TEXTURE0)
		}
	}

	// render_shadow_map renders the depth of the shadow casters as the sun sees them into the shadow map, before the
	// main pass (render3d/renderer.v prepare). It leaves the canvas framebuffer bound.
	render_shadow_map(fr: Lights, cam: Camera3D, width: number, height: number) {
		const sun = fr.sun
		if (!fr.has_sun || !sun.shadows || sun.intensity <= 0) return
		let casters = this.items.filter((it) => it.blend === 'opaque' && this.casts_shadow(it))
		if (casters.length === 0) return
		const gpu = this.gpu!
		const gl = gpu.gl
		const size = Math.min(4096, Math.max(256, sun.shadow_resolution), gl.getParameter(gl.MAX_TEXTURE_SIZE) as number, gl.getParameter(gl.MAX_RENDERBUFFER_SIZE) as number)
		const sm = gpu.ensure_shadow_map(size)
		if (sm === null) return
		// a sphere around the part of the view frustum that gets shadows, so the map does not turn with the camera
		const aspect = width / height
		const near = cam.near
		const far = Math.max(near + 1, Math.min(cam.far, sun.shadow_distance))
		const th = Math.tan((cam.fov * Math.PI) / 360)
		const inv = cam.view.inverse()
		const corners: Vec3[] = []
		for (const z of [near, far]) {
			const hh = z * th
			const hw = hh * aspect
			for (const sy of [-1, 1]) for (const sx of [-1, 1]) corners.push(inv.transform_point(vec3(sx * hw, sy * hh, -z)))
		}
		let center = vec3(0, 0, 0)
		for (const c of corners) center = center.op_add(c)
		center = center.mul(1 / corners.length)
		let radius = 0
		for (const c of corners) radius = Math.max(radius, c.distance(center))
		radius = Math.ceil(radius)
		const dir = sun.direction.normalized()
		const back = radius * 2
		const view = Mat4.look_at(center.op_sub(dir.mul(back)), center, vec3(0, 1, 0))
		// snap the window to whole texels, so shadow edges do not crawl while the camera moves
		const texel = (2 * radius) / size
		const cl = view.transform_point(center)
		const cx = Math.round(cl.x / texel) * texel
		const cy = Math.round(cl.y / texel) * texel
		const zfar = back + radius * 1.2
		const proj = Mat4.ortho(cx - radius, cx + radius, cy - radius, cy + radius, 0.1, zfar)
		const light_vp = proj.op_mul(view)
		// only the casters that can land in the map's window and whose shadow can be seen
		if (this.culling) {
			const planes = frustum_of(this.vp)
			casters = casters.filter((it) => {
				if (!it.sized) return true
				const l = view.transform_point(it.center)
				return Math.abs(l.x - cx) <= radius + it.radius && Math.abs(l.y - cy) <= radius + it.radius && casts_into_view(it, planes, dir)
			})
		}
		// world -> (u, v, depth 0..1)
		const bias = Mat4.identity()
		bias.m[0] = 0.5
		bias.m[5] = 0.5
		bias.m[10] = 0.5
		bias.m[12] = 0.5
		bias.m[13] = 0.5
		bias.m[14] = 0.5
		this.shadow_vp = bias.op_mul(light_vp)
		const strength = Math.min(1, Math.max(0, sun.shadow_strength))
		const bias_m = Math.max(0, sun.shadow_bias)
		this.shadow_params = [strength, bias_m / zfar, texel * 1.5, 1 / size]
		// render the casters' depth
		const prev_fb = gl.getParameter(gl.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null
		const prev_clear = gl.getParameter(gl.COLOR_CLEAR_VALUE) as Float32Array
		gl.activeTexture(gl.TEXTURE3)
		gl.bindTexture(gl.TEXTURE_2D, gpu.white) // the shadow map must not be bound while it is the target
		gl.activeTexture(gl.TEXTURE0)
		gl.bindFramebuffer(gl.FRAMEBUFFER, sm.fb)
		gl.viewport(0, 0, size, size)
		gl.disable(gl.SCISSOR_TEST)
		gl.disable(gl.BLEND)
		gl.disable(gl.CULL_FACE)
		gl.enable(gl.DEPTH_TEST)
		gl.depthFunc(gl.LEQUAL)
		gl.depthMask(true)
		gl.colorMask(true, true, true, true)
		gl.clearColor(1, 1, 1, 1)
		gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT)
		try {
			// equal shapes after each other
			for (const it of casters) it.state = it.kind === 'mesh' ? shape_state(it.comp as MeshRenderer3D) : -1
			casters.sort((a, b) => a.state - b.state)
			for (const run of this.runs_of(casters, true)) this.draw_shadow_item(casters[run.first], light_vp, run)
		} finally {
			gl.bindFramebuffer(gl.FRAMEBUFFER, prev_fb)
			gl.clearColor(prev_clear[0], prev_clear[1], prev_clear[2], prev_clear[3])
		}
		this.shadow_on = true
	}

	casts_shadow(it: DrawItem): boolean {
		if (it.kind === 'mesh') return (it.comp as MeshRenderer3D).cast_shadow
		if (it.kind === 'skinned') {
			const c = it.comp as SkinnedModel3D
			return c.cast_shadow && c.data !== null
		}
		return false
	}

	draw_shadow_item(it: DrawItem, light_vp: Mat4, run: Run) {
		const gpu = this.gpu!
		if (it.kind === 'mesh') {
			const c = it.comp as MeshRenderer3D
			if (c.model_data !== null) {
				const m = c.model_data
				const key = model_key(m)
				for (let i = 0; i < m.meshes.length; i++) {
					const gm = gpu.mesh_for(`${key}:${i}`, m.meshes[i])
					if (gm !== null) this.draw_shadow_mesh(gm, it.world, light_vp, null, run)
				}
			} else {
				const gm = this.primitive_mesh(c)
				if (gm !== null) this.draw_shadow_mesh(gm, it.world, light_vp, null, run)
			}
		} else if (it.kind === 'skinned') {
			const s = it.comp as SkinnedModel3D
			const m = s.data!
			const key = model_key(m)
			for (let i = 0; i < m.meshes.length; i++) {
				const gm = gpu.mesh_for(`${key}:${i}`, m.meshes[i])
				if (gm !== null) this.draw_shadow_mesh(gm, it.world, light_vp, gm.skinned ? s.skin : null, null)
			}
		}
	}

	draw_shadow_mesh(gm: GpuMesh, world: Mat4, light_vp: Mat4, skin: Mat4[] | null, run: Run | null) {
		if (gm.count === 0) return
		const gpu = this.gpu!
		const gl = gpu.gl
		if (run !== null && run.count > 1) {
			this.draw_copies(gm, gpu.inst!.shadow_prog, light_vp, run)
			return
		}
		const skinned = gm.skinned && skin !== null && skin.length > 0
		const p = skinned ? gpu.shsk_prog! : gpu.sh_prog!
		gl.useProgram(p.prog)
		this.bind_mesh(gl, gm)
		const slots = this.fill_vs(light_vp, world, skin, skinned)
		gl.uniform4fv(p.vs_params, this.vs.subarray(0, slots * 4))
		gl.drawElements(gl.TRIANGLES, gm.count, gm.index_type, 0)
		this.draw_calls++
	}

	// runs_of plans the runs of sorted items and uploads their instance data.
	runs_of(items: DrawItem[], shapes: boolean): Run[] {
		const gpu = this.gpu!
		if (!this.instancing || gpu.inst === null) return items.map((_, first) => ({ first, count: 1, start: 0 }))
		const runs = plan_runs(items, shapes)
		let n = 0
		for (const r of runs) if (r.count > 1) n += r.count
		if (n === 0) return runs
		if (this.inst_data.length < n * INST_FLOATS) this.inst_data = new Float32Array(n * 2 * INST_FLOATS)
		const d = this.inst_data
		let o = 0
		for (const r of runs) {
			if (r.count === 1) continue
			for (let i = r.first; i < r.first + r.count; i++) {
				const m = items[i].world.m
				for (let row = 0; row < 3; row++) for (let c = 0; c < 4; c++) d[o++] = m[c * 4 + row]
				const color = (items[i].comp as MeshRenderer3D).color
				const tint = this.rgb(color, 1)
				d[o++] = tint[0]
				d[o++] = tint[1]
				d[o++] = tint[2]
				d[o++] = color.a / 255
			}
		}
		const gl = gpu.gl
		gl.bindBuffer(gl.ARRAY_BUFFER, gpu.inst.buf)
		gl.bufferData(gl.ARRAY_BUFFER, d.subarray(0, o), gl.STREAM_DRAW)
		return runs
	}

	// draw_copies draws a mesh once for each item of a run. The caller has set the fragment uniforms and the textures.
	// `extra`: one more uniform slot after the matrix (outlines).
	draw_copies(gm: GpuMesh, p: Program, vp: Mat4, run: Run, extra: number[] = []) {
		const gpu = this.gpu!
		const gl = gpu.gl
		const inst = gpu.inst!
		gl.useProgram(p.prog)
		this.bind_mesh(gl, gm)
		gl.bindBuffer(gl.ARRAY_BUFFER, inst.buf)
		for (let i = 0; i < 4; i++) {
			gl.enableVertexAttribArray(3 + i)
			gl.vertexAttribPointer(3 + i, 4, gl.FLOAT, false, INST_FLOATS * 4, (run.start * INST_FLOATS + i * 4) * 4)
			inst.divisor(3 + i, 1)
		}
		gl.uniform4fv(p.vs_params, extra.length > 0 ? [...vp.m, ...extra] : vp.m)
		inst.draw(gm.count, gm.index_type, run.count)
		// the other meshes and the 2D batcher step these attributes per vertex, and do not use the last two
		for (let i = 0; i < 4; i++) inst.divisor(3 + i, 0)
		gl.disableVertexAttribArray(5)
		gl.disableVertexAttribArray(6)
		this.draw_calls++
	}

	// collect notes the components of `n` and its children; `parent` is the world matrix of the node above.
	collect(n: core.Node, parent: Mat4, fr: Lights) {
		if (!n.active || n.destroyed) return
		let world = parent
		for (const c of n.components) {
			if (c instanceof Transform3D) {
				world = parent.op_mul(c.local_matrix())
				break
			}
		}
		for (const c of n.components) {
			if (!c.enabled) continue
			if (c instanceof Environment3D) {
				fr.env = c
			} else if (c instanceof DirectionalLight3D) {
				if (!fr.has_sun) {
					fr.sun = c
					fr.has_sun = true
				}
			} else if (c instanceof PointLight3D) {
				if (c.range > 0 && c.intensity > 0) fr.points.push(light_point(fr.points.length, c, world.translation_part()))
			} else if (c instanceof Camera3D) {
				if (this.cam === null) this.cam = c
			} else if (c instanceof PostProcess3D) {
				if (this.post === null) this.post = c
			} else if (c instanceof Shockwave3D) {
				this.shocks.push(c)
			} else if (c instanceof Skybox3D) {
				if (this.sky === null) this.sky = c
			} else if (c instanceof MeshRenderer3D) {
				this.add_item('mesh', blend_from(c.blend), n, c, world)
			} else if (c instanceof SkinnedModel3D) {
				this.add_item('skinned', 'opaque', n, c, world)
			} else if (c instanceof Particles3D) {
				this.add_item('particles', c.additive ? 'additive' : 'alpha', n, c, world)
			} else if (c instanceof Trail3D) {
				this.add_item('trail', c.additive ? 'additive' : 'alpha', n, c, world)
			}
		}
		for (const ch of n.children) this.collect(ch, world, fr)
	}

	add_item(kind: ItemKind, blend: Blend, node: core.Node, comp: core.Component, world: Mat4) {
		const it: DrawItem = { kind, node, world, comp, blend, dist: 0, center: new Vec3(), radius: 0, sized: false, band: 0, state: 0, lights: [] }
		item_sphere(it)
		this.items.push(it)
	}

	set_fs(slot: number, a: number, b: number, c: number, d: number) {
		const o = slot * 4
		this.fs[o] = a
		this.fs[o + 1] = b
		this.fs[o + 2] = c
		this.fs[o + 3] = d
	}

	set_fs_color(slot: number, c: Color, k: number) {
		const v = this.rgb(c, k)
		this.set_fs(slot, v[0], v[1], v[2], c.a / 255)
	}

	// rgb: a color times `k` in the space the world is drawn in.
	rgb(c: Color, k: number): [number, number, number] {
		return light3(c, k, this.space !== space_display)
	}

	// level: a shade of gray (0..1 and up) in the space the world is drawn in.
	level(v: number): number {
		return this.space === space_display ? v : to_linear(v)
	}

	// set_tint: the base color of a model's mesh. glTF files give theirs as an amount of light already.
	set_tint(tint: Color, me: model3d.MeshData) {
		const t = this.rgb(tint, 1)
		const m = light3(me.color, 1, this.space !== space_display && !me.linear_color)
		this.set_fs(fs_tint, t[0] * m[0], t[1] * m[1], t[2] * m[2], tint.a / 255)
	}

	setup_fs(env: Environment3D, sun: DirectionalLight3D, has_sun: boolean) {
		this.fs.fill(0)
		const d = sun.direction.normalized().neg()
		this.set_fs(fs_sun_dir, d.x, d.y, d.z, this.space)
		this.set_fs_color(fs_sun_color, sun.color, has_sun ? sun.intensity : 0)
		this.set_fs_color(fs_sky, env.sky, env.ambient)
		this.set_fs_color(fs_ground, env.ground, env.ambient)
		const eye = this.cam!.eye
		this.set_fs(fs_camera, eye.x, eye.y, eye.z, env.fog_density)
		this.set_fs_color(fs_fog, env.fog_color, 1)
		this.fs[fs_fog * 4 + 3] = 0
		const gl = this.gpu!.gl
		gl.activeTexture(gl.TEXTURE4)
		gl.bindTexture(gl.TEXTURE_2D, this.reflect_on ? this.gpu!.sky_map!.atlas.tex : this.gpu!.white)
		gl.activeTexture(gl.TEXTURE0)
		if (this.reflect_on) {
			const sky = this.sky!
			const m = this.rgb(sky.tint, (sky.brightness > 0 ? sky.brightness : 1) * sky.reflections)
			this.set_fs(fs_reflect, m[0], m[1], m[2], sky.rotation / 360)
		}
		if (this.shadow_on) {
			const sp = this.shadow_params
			this.set_fs(fs_shadow, sp[0], sp[1], sp[2], sp[3])
			this.fs.set(this.shadow_vp.m, fs_shadow_vp * 4)
		}
	}

	// pick_lights notes the lights that matter most to an item, in the order of the scene, so items lit by the same
	// lights compare equal.
	pick_lights(it: DrawItem) {
		if (this.lights.length === 0 || (it.kind !== 'mesh' && it.kind !== 'skinned')) return
		if (it.kind === 'mesh' && (it.comp as MeshRenderer3D).unlit) return
		it.lights = strongest_lights(this.lights, it.center, it.radius, it.sized, this.cam!.eye).sort((a, b) => a.index - b.index)
	}

	// set_points fills the point light slots with an item's lights.
	set_points(it: DrawItem) {
		for (let i = 0; i < max_point_lights; i++) {
			const l = it.lights[i]
			if (l !== undefined) {
				this.set_fs(fs_points + i * 2, l.pos.x, l.pos.y, l.pos.z, l.range)
				this.set_fs_color(fs_points + i * 2 + 1, l.color, l.strength)
			} else {
				this.set_fs(fs_points + i * 2, 0, 0, 0, 0) // range 0: no light
			}
		}
	}

	// draw_background: a vertical gradient from the fog color (horizon) to a deeper sky color, behind everything.
	draw_background(env: Environment3D) {
		const fog = env.fog_color
		const top = rgba(Math.trunc(fog.r * 0.62), Math.trunc(fog.g * 0.66), Math.trunc(fog.b * 0.82), 255)
		const z = 1 // the far plane: it only fills what nothing covers
		const ct = pack_color(top)
		const cf = pack_color(rgba(fog.r, fog.g, fog.b, 255))
		const verts = [-1, 1, z, 0, 0, ct, -1, -1, z, 0, 1, cf, 1, -1, z, 1, 1, cf, 1, 1, z, 1, 0, ct]
		this.draw_bb_vertices(verts, this.gpu!.white!, 'opaque', Mat4.identity())
	}

	// sky_image: the picture of the Skybox3D, its texture or the painted sky.
	sky_image(sky: Skybox3D, sun: Vec3): WebGLTexture {
		const img = this.texture_image(sky.texture)
		if (img !== null) return img
		const gpu = this.gpu!
		const gl = gpu.gl
		const sig = sky.painted_signature(sun)
		if (gpu.painted_sky !== null) {
			if (gpu.painted_sky.sig === sig) return gpu.painted_sky.tex
			gl.deleteTexture(gpu.painted_sky.tex)
		}
		const tex = gpu.make_texture(sky.procedural_pixels(sun), 512, 256, true)
		gl.bindTexture(gl.TEXTURE_2D, tex)
		gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gpu.painted_sky = { sig, tex }
		return tex
	}

	// draw_sky: the Skybox3D as a big sphere around the eye, unlit and unfogged, behind everything.
	draw_sky(sky: Skybox3D, sun: Vec3) {
		const gpu = this.gpu!
		const cam = this.cam!
		const key = 'prim:skysphere'
		const gm = gpu.meshes.get(key) ?? gpu.mesh_for(key, model3d.sphere(1, 48, 24))
		if (!gm) return
		const radius = cam.far * 0.9
		const world = Mat4.trs(cam.eye, Quat.yaw(sky.rotation), new Vec3(radius, radius, radius))
		this.set_fs_color(fs_tint, sky.tint, sky.brightness > 0 ? sky.brightness : 1)
		this.set_fs(fs_emissive, 0, 0, 0, 0)
		this.set_fs(fs_uv, 1, 1, 0, 0)
		this.set_fs(fs_material, 0, 1, 0, 0)
		this.fs[fs_fog * 4 + 3] = 1 // unlit: no light, no fog
		this.draw_gpu_mesh(gm, this.sky_image(sky, sun), null, null, world, 'opaque', false, null)
		this.fs[fs_fog * 4 + 3] = 0
	}

	// render_sky_map blurs the sky for the reflections, when it is not the one in the atlas already.
	render_sky_map(fr: Lights) {
		this.reflect_on = false
		const sky = this.sky
		if (sky === null || sky.reflections <= 0) return
		const gpu = this.gpu!
		const gl = gpu.gl
		const prev = gl.getParameter(gl.FRAMEBUFFER_BINDING) as WebGLFramebuffer | null
		const map = gpu.ensure_sky_map()
		if (map !== null) {
			const img = this.sky_image(sky, toward_sun(fr))
			if (map.source !== img) {
				gl.disable(gl.SCISSOR_TEST)
				gl.disable(gl.DEPTH_TEST)
				gl.colorMask(true, true, true, true)
				const pass = (to: BloomLevel, small: WebGLTexture, make_small: number) => {
					gl.bindFramebuffer(gl.FRAMEBUFFER, to.fb)
					gl.viewport(0, 0, to.w, to.h)
					gl.useProgram(map.prog.prog)
					gl.uniform4f(map.prog.fs_params, make_small, 0, 0, 0)
					gl.activeTexture(gl.TEXTURE1)
					gl.bindTexture(gl.TEXTURE_2D, small)
					gl.activeTexture(gl.TEXTURE0)
					this.draw_bb_vertices(screen_quad, img, 'opaque', Mat4.identity(), map.prog)
				}
				pass(map.small, gpu.white!, 1)
				pass(map.atlas, map.small.tex, 0)
				map.source = img
			}
			this.reflect_on = true
		}
		gl.bindFramebuffer(gl.FRAMEBUFFER, prev)
	}

	// ---------- Meshes ----------

	// draw_item draws one item, or the whole run it is the first of.
	draw_item(it: DrawItem, run: Run | null = null) {
		this.set_points(it)
		if (it.kind === 'mesh') this.draw_mesh_renderer(it.comp as MeshRenderer3D, it.world, run)
		else if (it.kind === 'skinned') this.draw_skinned(it.comp as SkinnedModel3D, it.world)
	}

	texture_image(ref: assets.AssetRef): WebGLTexture | null {
		if (!ref.is_set()) return null
		const id = this.db.resolve(ref.id) ?? ref.id
		const key = `asset:${id}`
		const gpu = this.gpu!
		if (gpu.textures.has(key)) return gpu.textures.get(key)!
		const img = this.db.data.images.get(id)
		return gpu.texture_from_image(key, img)
	}

	model_texture(m: model3d.Model, key: string, i: number): WebGLTexture | null {
		if (i < 0 || i >= m.textures.length) return null
		return this.gpu!.texture_from_image(`${key}:tex${i}`, m.textures[i].bitmap)
	}

	// set_material fills the material slot: PBR on/off, factors, and which maps are real.
	set_material(pbr: boolean, metallic: number, roughness: number, has_normal: boolean, has_mr: boolean, receive: boolean, normal_strength: number) {
		let flags = 0
		if (pbr) flags |= mat_pbr
		if (has_normal) flags |= mat_normal_map
		if (has_mr && pbr) flags |= mat_mr_map
		if (receive) flags |= mat_receive
		if (pbr && this.reflect_on) flags |= mat_reflect
		this.set_fs(fs_material, metallic, roughness, flags, normal_strength)
	}

	// primitive_mesh: the GPU mesh of a built-in shape (uploaded on first use).
	primitive_mesh(c: MeshRenderer3D): GpuMesh | null {
		const gpu = this.gpu!
		if (c.mesh === 'grid') {
			const cells = c.grid_cells > 0 ? c.grid_cells : 1
			const key = `prim:grid:${cells}`
			return gpu.meshes.get(key) ?? gpu.mesh_for(key, model3d.grid(1, cells))
		}
		const key = `prim:${c.mesh}`
		const cached = gpu.meshes.get(key)
		if (cached) return cached
		const md = model3d.primitive(c.mesh)
		return md === null ? null : gpu.mesh_for(key, md)
	}

	draw_mesh_renderer(c: MeshRenderer3D, world: Mat4, run: Run | null) {
		const gpu = this.gpu!
		const blend = blend_from(c.blend)
		const em = this.rgb(c.emissive, c.emissive_strength)
		this.set_fs(fs_emissive, em[0], em[1], em[2], this.level(c.rim))
		this.set_fs(fs_uv, c.uv_scale.x, c.uv_scale.y, c.uv_offset.x, c.uv_offset.y)
		this.fs[fs_fog * 4 + 3] = c.unlit ? 1 : 0
		const user_tex = this.texture_image(c.texture) ?? gpu.pattern(c.pattern)
		const user_nrm = this.texture_image(c.normal_map)
		const user_mr = this.texture_image(c.metal_rough_map)
		const outlined = c.outline_width > 0 && blend === 'opaque'
		const tint = run !== null && run.count > 1 ? core.white : c.color // copies bring their own color
		if (c.model_data !== null) {
			const m = c.model_data
			const key = model_key(m)
			for (let i = 0; i < m.meshes.length; i++) {
				const me = m.meshes[i]
				const gm = gpu.mesh_for(`${key}:${i}`, me)
				if (gm === null) continue
				const img = c.texture.is_set() ? user_tex : this.model_texture(m, key, me.texture) ?? user_tex
				const model_nrm = this.model_texture(m, key, me.normal_texture)
				const model_mr = this.model_texture(m, key, me.mr_texture)
				const nrm = user_nrm ?? model_nrm
				const mr = user_mr ?? model_mr
				this.set_material(c.pbr, me.metallic, me.roughness, nrm !== null, mr !== null, c.receive_shadow, c.normal_strength)
				this.set_tint(tint, me)
				this.draw_gpu_mesh(gm, img, nrm, mr, world, blend, !c.double_sided, null, run)
				if (outlined) this.draw_outline(gpu.hull_for(`${key}:${i}`, () => me), c, world, !c.unlit, !c.double_sided, null, run)
			}
		} else {
			const gm = this.primitive_mesh(c)
			if (gm === null) return
			this.set_fs_color(fs_tint, tint, 1)
			this.set_material(c.pbr, c.metallic, c.roughness, user_nrm !== null, user_mr !== null, c.receive_shadow, c.normal_strength)
			const flat = c.mesh === 'plane' || c.mesh === 'grid' || c.mesh === 'disc'
			this.draw_gpu_mesh(gm, user_tex, user_nrm, user_mr, world, blend, !c.double_sided && !flat, null, run)
			if (outlined && !flat) this.draw_outline(gpu.hull_for(`prim:${c.mesh}`, () => model3d.primitive(c.mesh)), c, world, !c.unlit, !c.double_sided, null, run)
		}
		this.fs[fs_fog * 4 + 3] = 0
	}

	draw_skinned(s: SkinnedModel3D, world: Mat4) {
		if (s.data === null) return
		const gpu = this.gpu!
		const m = s.data
		const key = model_key(m)
		const em = this.rgb(s.emissive, 1)
		const flash = this.level(s.flash)
		this.set_fs(fs_emissive, em[0] + flash, em[1] + flash, em[2] + flash, this.level(s.rim))
		this.set_fs(fs_uv, 1, 1, 0, 0)
		const tint = s.color
		for (let i = 0; i < m.meshes.length; i++) {
			const me = m.meshes[i]
			const gm = gpu.mesh_for(`${key}:${i}`, me)
			if (gm === null) continue
			const img = this.model_texture(m, key, me.texture) ?? gpu.white!
			const nrm = this.model_texture(m, key, me.normal_texture)
			const mr = this.model_texture(m, key, me.mr_texture)
			this.set_material(s.pbr, me.metallic, me.roughness, nrm !== null, mr !== null, s.receive_shadow, s.normal_strength)
			this.set_tint(tint, me)
			this.draw_gpu_mesh(gm, img, nrm, mr, world, 'opaque', false, gm.skinned ? s.skin : null)
			if (s.outline_width > 0) this.draw_outline(gpu.hull_for(`${key}:${i}`, () => me), s, world, true, false, gm.skinned ? s.skin : null, null)
		}
	}

	// draw_outline draws the line around a mesh (see outline_fs). `fog`: the mesh is in it; `culled`: it is drawn without
	// its back faces.
	draw_outline(hull: GpuMesh | null, o: { outline_width: number; outline_color: Color }, world: Mat4, fog: boolean, culled: boolean, skin: Mat4[] | null, run: Run | null) {
		const gpu = this.gpu!
		if (hull === null || hull.count === 0) return
		const mirrored = is_mirrored(world)
		if (mirrored && culled) return // only the inside of the mesh is drawn: there is nothing to put a line around
		const progs = gpu.ensure_outline()
		if (progs === null) return
		const gl = gpu.gl
		const many = run !== null && run.count > 1
		const skinned = hull.skinned && skin !== null && skin.length > 0
		const p = many ? progs.instanced! : skinned ? progs.skinned : progs.plain
		gl.useProgram(p.prog)
		this.apply_blend(gl, 'opaque')
		// only the far side of the hull shows; a mirroring matrix turns the sides around
		gl.enable(gl.CULL_FACE)
		gl.cullFace(mirrored ? gl.BACK : gl.FRONT)
		const c = this.rgb(o.outline_color, 1)
		const f = fs_fog * 4
		const e = fs_camera * 4
		const fs = this.fs
		gl.uniform4fv(p.fs_params, [c[0], c[1], c[2], this.space, fs[f], fs[f + 1], fs[f + 2], fog ? fs[e + 3] : 0, fs[e], fs[e + 1], fs[e + 2], 0])
		const high = (2 * o.outline_width) / 1080
		if (many) {
			this.draw_copies(hull, p, this.vp, run, [high / this.aspect, high, 0, 0])
		} else {
			this.bind_mesh(gl, hull)
			const slots = this.fill_vs(this.vp, world, skin, skinned)
			this.vs[slots * 4] = high / this.aspect
			this.vs[slots * 4 + 1] = high
			gl.uniform4fv(p.vs_params, this.vs.subarray(0, (slots + 1) * 4))
			gl.drawElements(gl.TRIANGLES, hull.count, hull.index_type, 0)
			this.draw_calls++
		}
		this.triangles += Math.trunc(hull.count / 3) * (many ? run.count : 1)
		gl.cullFace(gl.BACK)
	}

	apply_blend(gl: WebGLRenderingContext, blend: Blend) {
		gl.depthMask(blend === 'opaque')
		if (blend === 'opaque') {
			gl.disable(gl.BLEND)
		} else if (blend === 'alpha') {
			gl.enable(gl.BLEND)
			gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
		} else {
			gl.enable(gl.BLEND)
			gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE, gl.ZERO, gl.ONE)
		}
	}

	// bind_mesh binds a mesh's buffers and its vertex layout (64-byte vertices).
	bind_mesh(gl: WebGLRenderingContext, gm: GpuMesh) {
		gl.bindBuffer(gl.ARRAY_BUFFER, gm.vbuf)
		const stride = 64
		gl.enableVertexAttribArray(0)
		gl.vertexAttribPointer(0, 3, gl.FLOAT, false, stride, 0)
		gl.enableVertexAttribArray(1)
		gl.vertexAttribPointer(1, 3, gl.FLOAT, false, stride, 12)
		gl.enableVertexAttribArray(2)
		gl.vertexAttribPointer(2, 2, gl.FLOAT, false, stride, 24)
		gl.enableVertexAttribArray(3)
		gl.vertexAttribPointer(3, 4, gl.FLOAT, false, stride, 32)
		gl.enableVertexAttribArray(4)
		gl.vertexAttribPointer(4, 4, gl.FLOAT, false, stride, 48)
		gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gm.ibuf)
	}

	// fill_vs writes the vertex shader's uniforms into `vs` (view-projection, model matrix and, when skinned, the
	// bone matrices) and returns how many vec4 slots are used.
	fill_vs(vp: Mat4, world: Mat4, skin: Mat4[] | null, skinned: boolean): number {
		const vs = this.vs
		vs.set(vp.m, 0)
		vs.set(world.m, 16)
		if (!skinned) return vs_static_slots
		const n = Math.min(skin!.length, max_bones)
		for (let bi = 0; bi < n; bi++) {
			const m = skin![bi].m
			const o = (vs_bones + bi * 3) * 4
			for (let row = 0; row < 3; row++) {
				vs[o + row * 4] = m[row]
				vs[o + row * 4 + 1] = m[4 + row]
				vs[o + row * 4 + 2] = m[8 + row]
				vs[o + row * 4 + 3] = m[12 + row]
			}
		}
		return vs_skinned_slots
	}

	// draw_gpu_mesh draws one mesh with its base color texture, its normal and metallic-roughness maps (null = none)
	// and, when this frame has one, the sun's shadow map.
	draw_gpu_mesh(gm: GpuMesh, img: WebGLTexture, nrm: WebGLTexture | null, mr: WebGLTexture | null, world: Mat4, blend: Blend, cull: boolean, skin: Mat4[] | null, run: Run | null = null) {
		if (gm.count === 0) return
		const gpu = this.gpu!
		const gl = gpu.gl
		const many = run !== null && run.count > 1
		const skinned = gm.skinned && skin !== null && skin.length > 0
		const p = many ? gpu.inst!.prog : skinned ? gpu.skin_prog! : gpu.mesh_prog!
		gl.useProgram(p.prog)
		this.apply_blend(gl, blend)
		if (cull) gl.enable(gl.CULL_FACE)
		else gl.disable(gl.CULL_FACE)
		const white = gpu.white!
		gl.activeTexture(gl.TEXTURE1)
		gl.bindTexture(gl.TEXTURE_2D, nrm ?? white)
		gl.activeTexture(gl.TEXTURE2)
		gl.bindTexture(gl.TEXTURE_2D, mr ?? white)
		gl.activeTexture(gl.TEXTURE3)
		gl.bindTexture(gl.TEXTURE_2D, this.shadow_on && gpu.shadow !== null ? gpu.shadow.tex : white)
		gl.activeTexture(gl.TEXTURE0)
		gl.bindTexture(gl.TEXTURE_2D, img)
		gl.uniform4fv(p.fs_params, this.fs)
		if (many) {
			this.draw_copies(gm, p, this.vp, run)
			this.triangles += Math.trunc(gm.count / 3) * run.count
			return
		}
		this.bind_mesh(gl, gm)
		const slots = this.fill_vs(this.vp, world, skin, skinned)
		gl.uniform4fv(p.vs_params, this.vs.subarray(0, slots * 4))
		gl.drawElements(gl.TRIANGLES, gm.count, gm.index_type, 0)
		this.draw_calls++
		this.triangles += Math.trunc(gm.count / 3)
	}

	// ---------- Billboards (particles, trails, shadows) ----------

	group(image_key: string, blend: Blend): number[] {
		const key = `${image_key}|${blend}`
		let g = this.bb.get(key)
		if (!g) {
			g = []
			this.bb.set(key, g)
			this.order.push(key)
		}
		return g
	}

	push_quad(g: number[], a: Vec3, b: Vec3, c: Vec3, d: Vec3, col: number) {
		g.push(a.x, a.y, a.z, 0, 1, col, b.x, b.y, b.z, 1, 1, col, c.x, c.y, c.z, 1, 0, col, d.x, d.y, d.z, 0, 0, col)
	}

	add_shadow(it: DrawItem) {
		if (this.shadow_on) return // the sun's shadow map replaces the blob shadows
		let size = 0
		if (it.kind === 'mesh') {
			const c = it.comp as MeshRenderer3D
			if (c.shadow) size = c.shadow_size
		} else if (it.kind === 'skinned') {
			const c = it.comp as SkinnedModel3D
			if (c.shadow) size = c.shadow_size
		}
		if (size <= 0) return
		const p = it.world.translation_part()
		// fades and grows with the height above the ground
		const h = Math.max(0, p.y)
		const k = Math.max(0, 1 - h / 4)
		if (k <= 0) return
		const s = size * (1 + h * 0.15)
		const y = 0.015
		const g = this.group('shape:soft', 'alpha')
		const col = pack_color(rgba(0, 0, 0, Math.trunc(150 * k)))
		this.push_quad(g, vec3(p.x - s, y, p.z + s), vec3(p.x + s, y, p.z + s), vec3(p.x + s, y, p.z - s), vec3(p.x - s, y, p.z - s), col)
	}

	add_particles(it: DrawItem) {
		const p = it.comp as Particles3D
		if (p.particles.length === 0) return
		const g = this.group(`shape:${p.shape}`, p.additive ? 'additive' : 'alpha')
		const right = this.right
		const up = this.up
		for (const q of p.particles) {
			const t = q.age / q.life
			const size = (p.size_start + (p.size_end - p.size_start) * t) * q.size * 0.5
			if (size <= 0) continue
			const c0 = lerp_color(p.color_start, p.color_alt, q.shade)
			const col = pack_color(lerp_color(c0, p.color_end, t))
			const pos = p.local ? it.world.transform_point(q.pos) : q.pos
			const a = (q.rot * Math.PI) / 180
			const ca = Math.cos(a) * size
			const sa = Math.sin(a) * size
			const rx = right.mul(ca).op_add(up.mul(sa))
			const ry = up.mul(ca).op_sub(right.mul(sa))
			this.push_quad(g, pos.op_sub(rx).op_sub(ry), pos.op_add(rx).op_sub(ry), pos.op_add(rx).op_add(ry), pos.op_sub(rx).op_add(ry), col)
		}
	}

	add_trail(it: DrawItem) {
		const t = it.comp as Trail3D
		const n = t.points.length
		if (n < 2) return
		const g = this.group('shape:white', t.additive ? 'additive' : 'alpha')
		const eye = this.cam!.eye
		const sides: Vec3[] = new Array(n)
		for (let i = 0; i < n; i++) {
			const a = t.points[i > 0 ? i - 1 : 0].pos
			const b = t.points[i + 1 < n ? i + 1 : n - 1].pos
			const dir = b.op_sub(a).normalized()
			const to_eye = eye.op_sub(t.points[i].pos).normalized()
			const k = 1 - t.points[i].age / t.duration
			sides[i] = dir.cross(to_eye).normalized().mul(t.width * 0.5 * k)
		}
		for (let i = 0; i < n - 1; i++) {
			const p0 = t.points[i].pos
			const p1 = t.points[i + 1].pos
			const k = t.points[i].age / t.duration
			const col = pack_color(lerp_color(t.color, t.color_end, k))
			this.push_quad(g, p0.op_sub(sides[i]), p0.op_add(sides[i]), p1.op_add(sides[i + 1]), p1.op_sub(sides[i + 1]), col)
		}
	}

	flush_billboards() {
		for (const key of this.order) {
			const verts = this.bb.get(key)
			if (!verts || verts.length === 0) continue
			const bar = key.lastIndexOf('|')
			const blend = key.slice(bar + 1) as Blend
			const img = this.gpu!.shape(key.slice(0, bar).slice('shape:'.length))
			this.draw_bb_vertices(verts, img, blend, this.vp)
		}
		this.order.length = 0
		this.bb.clear()
	}

	draw_bb_vertices(verts: number[], img: WebGLTexture, blend: Blend | 'premultiplied', mvp: Mat4, prog?: Program) {
		const quads = Math.min(Math.trunc(verts.length / (4 * BB_FLOATS)), max_billboards)
		if (quads === 0) return
		const gpu = this.gpu!
		const gl = gpu.gl
		const f = this.bb_f32
		const u = this.bb_u32
		const nf = quads * 4 * BB_FLOATS
		for (let i = 0; i < nf; i += BB_FLOATS) {
			f[i] = verts[i]
			f[i + 1] = verts[i + 1]
			f[i + 2] = verts[i + 2]
			f[i + 3] = verts[i + 3]
			f[i + 4] = verts[i + 4]
			u[i + 5] = verts[i + 5]
		}
		const p = prog ?? gpu.bb_prog!
		gl.useProgram(p.prog)
		if (p === gpu.bb_prog) gl.uniform4f(p.fs_params, this.space, 0, 0, 0)
		if (blend === 'premultiplied') {
			gl.enable(gl.BLEND)
			gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA)
		} else {
			this.apply_blend(gl, blend)
		}
		gl.disable(gl.CULL_FACE)
		gl.bindBuffer(gl.ARRAY_BUFFER, gpu.bb_vbuf)
		gl.bufferData(gl.ARRAY_BUFFER, new Uint8Array(this.bb_data, 0, nf * 4), gl.STREAM_DRAW)
		const stride = BB_FLOATS * 4
		gl.enableVertexAttribArray(0)
		gl.vertexAttribPointer(0, 3, gl.FLOAT, false, stride, 0)
		gl.enableVertexAttribArray(1)
		gl.vertexAttribPointer(1, 2, gl.FLOAT, false, stride, 12)
		gl.enableVertexAttribArray(2)
		gl.vertexAttribPointer(2, 4, gl.UNSIGNED_BYTE, true, stride, 20)
		gl.disableVertexAttribArray(3)
		gl.disableVertexAttribArray(4)
		gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gpu.bb_ibuf)
		gl.bindTexture(gl.TEXTURE_2D, img)
		gl.uniform4fv(p.vs_params, mvp.m)
		gl.drawElements(gl.TRIANGLES, quads * 6, gl.UNSIGNED_SHORT, 0)
		this.draw_calls++
		this.triangles += quads * 2
	}
}

// model_key: one key per parsed model (its meshes and textures are uploaded once).
const model_ids = new WeakMap<model3d.Model, number>()
let next_model_id = 1
function model_key(m: model3d.Model): string {
	return `model:${model_id(m)}`
}

function model_id(m: model3d.Model): number {
	let id = model_ids.get(m)
	if (id === undefined) {
		id = next_model_id++
		model_ids.set(m, id)
	}
	return id
}

export function new_renderer(db: assets.AssetDatabase): Renderer3D {
	return new Renderer3D(db)
}

// ---------- Install (render3d/install.v) ----------

// register_builtins registers the 3D components for .scene files.
export function register_builtins(r: serialize.Registry) {
	r.register(Transform3D)
	r.register(Camera3D)
	r.register(DirectionalLight3D)
	r.register(PointLight3D)
	r.register(Environment3D)
	r.register(Skybox3D)
	r.register(MeshRenderer3D)
	r.register(SkinnedModel3D)
	r.register(BoneAttach3D)
	r.register(Particles3D)
	r.register(Trail3D)
	r.register(PostProcess3D)
	r.register(Shockwave3D)
}

// install adds 3D to a game: registers the components and draws the 3D world every frame.
export function install(a: App): Renderer3D {
	register_builtins(a.registry)
	const r = new_renderer(a.db)
	r.msaa = a.cfg.msaa
	a.world_data = r
	a.world_draw = (data: unknown, scene: core.Scene, width: number, height: number) => {
		;(data as Renderer3D).draw(a.gfx!, scene, width, height)
	}
	return r
}
