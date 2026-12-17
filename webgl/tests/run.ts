// Tests of the WebGL runtime and of tools/v2js:   cd webgl && npm test
//
//  1. language: tests/lang/main.v runs natively (`v run`) and translated to JavaScript; the outputs must match.
//  2. runtime: the engine logic ported to TypeScript (scenes, prefabs, store, screen fit, tweens, physics, ...).
//
// Needs `v` on PATH and `npm install` (esbuild) in webgl/.

import { execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync, existsSync, rmSync, readdirSync, readFileSync } from 'node:fs'
import { join, dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { tmpdir } from 'node:os'

const here = dirname(fileURLToPath(import.meta.url))
const webgl = resolve(here, '..')
const home = resolve(webgl, '..')
let failures = 0
let passes = 0

function check(name: string, ok: boolean, detail = '') {
	if (ok) {
		passes++
	} else {
		failures++
		console.log(`FAIL ${name}${detail ? '\n' + detail : ''}`)
	}
}

function run(cmd: string, args: string[], cwd = home): string {
	return execFileSync(cmd, args, { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env, VELO_HOME: home } })
}

// ---------- 1. language: native V vs translated JavaScript ----------

function language_test() {
	const out = join(tmpdir(), `velo-v2js-test-${process.pid}`)
	rmSync(out, { recursive: true, force: true })
	mkdirSync(out, { recursive: true })
	const v2js = join(out, 'v2js')
	run('v', ['-o', v2js, join(home, 'tools', 'v2js')])
	const lang = join(here, 'lang')
	const native = run('v', ['run', lang])
	run(v2js, [lang, '-o', join(out, 'gen')])
	writeFileSync(join(out, 'gen', 'node_entry.js'), "import { main } from './main.js'\nmain()\n")
	const esbuild = join(webgl, 'node_modules', '.bin', 'esbuild')
	run(esbuild, [join(out, 'gen', 'node_entry.js'), '--bundle', '--format=esm', '--platform=node', `--alias:velo-runtime=${join(webgl, 'runtime', 'index.ts')}`, `--outfile=${join(out, 'bundle.mjs')}`, '--log-level=error'])
	const js = run('node', [join(out, 'bundle.mjs')])
	const a = native.split('\n')
	const b = js.split('\n')
	let diff = ''
	for (let i = 0; i < Math.max(a.length, b.length); i++) {
		if (a[i] !== b[i]) diff += `  line ${i + 1}:\n    v:  ${JSON.stringify(a[i])}\n    js: ${JSON.stringify(b[i])}\n`
	}
	check('language: V and JavaScript print the same', diff === '', diff)
	rmSync(out, { recursive: true, force: true })
}

// ---------- 2. runtime ----------

async function runtime_tests() {
	const V = await import('../runtime/v.ts')
	const core = await import('../runtime/core.ts')
	const assets = await import('../runtime/assets.ts')
	const serialize = await import('../runtime/serialize.ts')
	const render = await import('../runtime/render.ts')
	const physics = await import('../runtime/physics.ts')

	// V helpers
	check('fstr', V.fstr(2) === '2.0' && V.fstr(0.5) === '0.5')
	check('idiv', V.idiv(-7, 2) === -3)
	check('u8', V.u8(256) === 0 && V.u8(-1) === 255)
	check('S.split_into_lines', JSON.stringify(V.S.split_into_lines('a\nb\r\nc\n')) === '["a","b","c"]')
	check('fmt', V.fmt(42, '', 5, 987698, false, true) === '00042' && V.fmt(3.14159, 'f', 0, 2, false, false, true) === '3.14')
	check('eq', V.eq(core.vec2(1, 2), core.vec2(1, 2)) && !V.eq(core.vec2(1, 2), core.vec2(2, 1)))

	// math
	const m = core.Affine2.trs(core.vec2(10, 20), 90, core.vec2(2, 2))
	const p = m.apply(core.vec2(1, 0))
	check('Affine2.trs', Math.abs(p.x - 10) < 1e-9 && Math.abs(p.y - 22) < 1e-9)
	check('Affine2.inverse', m.inverse().apply(p).distance(core.vec2(1, 0)) < 1e-9)
	check('Color.lerp', core.rgba(0, 0, 0, 0).lerp(core.rgba(255, 255, 255, 255), 0.5).r === 128)

	// screen fit (same numbers as tests/screen_test.v)
	const fit = core.fit_screen(core.vec2(1920, 1080), core.vec2(960, 540), 'expand')
	check('fit_screen expand', fit.scale === 2 && fit.view_size.x === 960)
	const tall = core.fit_screen(core.vec2(1000, 1000), core.vec2(960, 540), 'expand')
	check('fit_screen expand tall', Math.abs(tall.view_origin.y - (540 - 960) / 2) < 1e-6)
	const bars = core.fit_screen(core.vec2(1000, 1000), core.vec2(960, 540), 'fit')
	check('fit_screen fit', Math.abs(bars.area_pos.x) < 1e-9 && Math.abs(bars.area_pos.y - (1000 - 540 * (1000 / 960)) / 2) < 1e-6)

	// store
	const st = core.Store.from_text('# save\ncoins = 5\nratio = 0.5\nname = "a \\"b\\""\nmusic = false\n')
	check('Store parse', st.get_int('coins', 0) === 5 && st.get_f64('ratio', 0) === 0.5 && st.get_string('name', '') === 'a "b"' && st.get_bool('music', true) === false)
	st.set_f64('speed', 2)
	check('Store encode', st.encode().includes('speed = 2.0') && st.encode().includes('name = "a \\"b\\""'))

	// scenes: a database from in-memory files
	const files: Record<string, { id: string; kind: string; text?: string; settings?: Record<string, string> }> = {
		'prefabs/coin.scene': { id: 'c0', kind: 'scene', text: 'node Coin {\n  Sprite { size = [32, 32] }\n  Spin { speed = 90 }\n  node Glow { Label { text = "x" } }\n}\n' },
		'prefabs/big.scene': { id: 'b0', kind: 'scene', text: 'node Big from @asset("c0") {\n  scale = [2, 2]\n  Spin { speed = 180 }\n  node Glow { Label { size = 40 } }\n}\n' },
		'scenes/main.scene': {
			id: 'm0',
			kind: 'scene',
			text: 'node Main {\n  node A from @asset("c0") { position = [10, 0] }\n  node B from @asset("b0") { }\n  node "Two words" { z_index = 2 }\n}\n',
		},
		'scenes/loop.scene': { id: 'l0', kind: 'scene', text: 'node L from @asset("l0") { }\n' },
	}
	const manifest: assets.Manifest = { entries: [] }
	const data = new assets.Preloaded()
	for (const [path, f] of Object.entries(files)) {
		manifest.entries.push({ id: f.id, path, kind: f.kind, settings: f.settings ?? {}, deps: [], bytes: 0, hash: 1 })
		if (f.text !== undefined) data.text.set(f.id, f.text)
	}
	const db = new assets.AssetDatabase('assets', manifest, data)
	class Spin extends core.Component {
		static __fields = [{ name: 'speed', type: 'f32' }]
		static __vname = 'main.Spin'
		speed = 1
		ticks = 0
		update(dt: number) {
			this.ticks++
			this.node.rotation += this.speed * dt
		}
	}
	const reg = serialize.new_registry()
	render.register_builtins(reg)
	reg.register(Spin)
	const loader = serialize.new_loader(reg, db)
	const scene = loader.load_scene('scenes/main.scene')
	const b = scene.find('B')!
	check('prefab variant', b.scale.x === 2 && b.get_component<Spin>(Spin)!.speed === 180)
	check('prefab nested override', b.find('Glow')!.get_component<any>(render.Label).size === 40 && b.find('Glow')!.get_component<any>(render.Label).text === 'x')
	check('quoted node name', scene.find('Two words')!.z_index === 2)
	let circular = ''
	try {
		loader.load_scene('scenes/loop.scene')
	} catch (e) {
		circular = String(e)
	}
	check('circular prefab error', circular.includes('circular prefab nesting'), circular)
	let typo = ''
	try {
		serialize.parse('node X {\n  Spin { sped = 1 }\n}', 'x.scene')
		const n = loader.instantiate_source('node X {\n  Spin { sped = 1 }\n}', 'x.scene')
		void n
	} catch (e) {
		typo = String(e)
	}
	check('unknown field error has file:line', typo.includes('x.scene:2') && typo.includes('sped'), typo)
	scene.update(0.5)
	check('component update', Math.abs(scene.find('A')!.rotation - 45) < 1e-9)
	scene.time_scale = 0.5
	scene.update(1)
	check('time_scale', Math.abs(scene.find('A')!.rotation - 90) < 1e-9)
	scene.paused = true
	scene.update(1)
	check('paused', Math.abs(scene.find('A')!.rotation - 90) < 1e-9)
	scene.paused = false
	scene.time_scale = 1
	// destroy during update + instantiate
	const c = scene.instantiate('prefabs/coin.scene', scene.root)
	check('instantiate', c.scene === scene && scene.root.children.includes(c))
	c.destroy()
	check('destroy is deferred', scene.root.children.includes(c))
	scene.update(0)
	check('destroy flushed', !scene.root.children.includes(c))

	// tweens and timers
	const tn = core.Node.new('T')
	scene.add(tn)
	let called = 0
	tn.tween().move_to(core.vec2(100, 0), 1, 'linear').call(() => called++)
	tn.after(0.5, () => called++)
	scene.update(0.5)
	check('tween halfway', Math.abs(tn.position.x - 50) < 1e-9 && called === 1)
	scene.update(0.6)
	check('tween done', tn.position.x === 100 && called === 2)

	// input
	const inp = new core.Input()
	inp.key_down('a')
	check('input pressed', inp.was_pressed('a') && inp.axis_x() === -1)
	inp.end_frame()
	check('input held', !inp.was_pressed('a') && inp.is_down('a'))
	inp.touch_begin(5, core.vec2(1, 1))
	inp.touch_end(5, core.vec2(2, 2), false)
	check('quick tap kept for a frame', inp.touch(5)!.phase === 'began' && inp.mouse_pressed)
	inp.end_frame()
	check('quick tap ends next frame', inp.touch(5)!.phase === 'ended')

	// UI layout
	const ui = core.Scene.new('UI')
	const list = core.Node.new('List').with(V.make(render.UITransform, { size: core.vec2(100, 0), anchor: core.vec2(0, 0) })).with(new render.Layout())
	ui.add(list)
	for (let i = 0; i < 3; i++) list.add_child(core.Node.new(`I${i}`).with(V.make(render.UITransform, { size: core.vec2(80, 20), anchor: core.vec2(0, 0) })))
	list.get_component<any>(render.Layout).arrange()
	check('Layout vertical', list.children[2].position.y === 56 && list.get_component<any>(render.UITransform).size.y === 76)
	const block = render.layout_text('one two three four', 10, 1.25, true, false, 50, 0, 6, { width: (s: string, size: number) => s.length * size * 0.5 })
	check('wrap_lines', JSON.stringify(block.lines) === '["one two","three four"]', JSON.stringify(block.lines))

	// sprite slicing
	const spr = new render.Sprite()
	const tex = new assets.Texture()
	tex.width = 30
	tex.height = 30
	spr.tex = tex
	spr.size = core.vec2(90, 60)
	spr.draw_mode = 'sliced'
	spr.border_left = spr.border_right = spr.border_top = spr.border_bottom = 10
	check('9-slice quads', spr.quads().length === 9)

	// physics: a box falls on a static floor and rests on it
	const ps = core.Scene.new('P')
	ps.root.with(V.make(physics.PhysicsWorld, { gravity: core.vec2(0, 980) }))
	const floor = core.Node.new('Floor')
	floor.position = core.vec2(0, 200)
	floor.with(V.make(physics.BoxCollider, { size: core.vec2(1000, 40) }))
	const box = core.Node.new('Box')
	box.with(new physics.RigidBody()).with(V.make(physics.BoxCollider, { size: core.vec2(40, 40) }))
	ps.add(floor)
	ps.add(box)
	for (let i = 0; i < 180; i++) ps.update(1 / 60)
	check('physics: box rests on the floor', Math.abs(box.position.y - 160) < 3, `y = ${box.position.y}`)
	const col = box.get_component<any>(physics.BoxCollider)
	check('physics: touching', col.is_touching(floor))
	const ray = ps.root.get_component<any>(physics.PhysicsWorld).raycast(core.vec2(0, -100), core.vec2(0, 500))
	check('physics: raycast hits the box first', ray !== null && ray.node === box && Math.abs(ray.point.y - 140) < 3, ray ? `${ray.node.name} ${ray.point.y}` : 'no hit')
	// a ball bounces off a wall
	const bs = core.Scene.new('B')
	bs.root.with(V.make(physics.PhysicsWorld, { gravity: core.vec2(0, 0) }))
	const wall = core.Node.new('Wall')
	wall.position = core.vec2(300, 0)
	wall.with(V.make(physics.BoxCollider, { size: core.vec2(20, 400) }))
	const ball = core.Node.new('Ball').with(new physics.RigidBody()).with(V.make(physics.CircleCollider, { radius: 10, restitution: 1 }))
	bs.add(wall)
	bs.add(ball)
	ball.get_component<any>(physics.RigidBody).set_velocity(core.vec2(400, 0))
	for (let i = 0; i < 90; i++) bs.update(1 / 60)
	check('physics: restitution bounces back', ball.get_component<any>(physics.RigidBody).velocity().x < -300 && ball.position.x < 290, `${ball.position.x} ${ball.get_component<any>(physics.RigidBody).velocity().x}`)

	// draw order (render/renderer.v): pooled draw list, sorted and already-ordered paths, Canvas, y_sort
	const names = (ns: any[]) => ns.map((n) => n.name).join(',')
	{
		const r = core.Node.new('R')
		const a = core.Node.new('A')
		const b = core.Node.new('B')
		const c = core.Node.new('C')
		r.add_child(a)
		r.add_child(b)
		r.add_child(c)
		check('draw order: tree order', names(render.draw_order(r)) === 'R,A,B,C')
		a.z_index = 5
		check('draw order: z_index sorts', names(render.draw_order(r)) === 'R,B,C,A')
		a.z_index = 0
		c.z_index = -1
		check('draw order: negative z', names(render.draw_order(r)) === 'C,R,A,B')
	}
	{
		const root = core.Node.new('Root')
		const hud = core.Node.new('HUD').with(new core.Canvas())
		const a = core.Node.new('A')
		const b = core.Node.new('B')
		b.z_index = -1
		const c = core.Node.new('C')
		const c1 = core.Node.new('C1')
		c1.z_index = 1
		c.add_child(c1)
		const d = core.Node.new('D')
		const hidden = core.Node.new('Hidden')
		hidden.active = false
		for (const n of [hud, a, b, c, d, hidden]) root.add_child(n)
		hud.z_index = -5
		const got = names(render.draw_order(root))
		check('draw order: z, relative z, Canvas last', got === 'B,Root,A,C,D,C1,HUD', got)
		const ys = core.Node.new('YS')
		ys.y_sort = true
		const tree = core.Node.new('Tree')
		tree.position = core.vec2(0, 300)
		tree.add_child(core.Node.new('Leaf'))
		const hero = core.Node.new('Hero')
		hero.position = core.vec2(0, 200)
		ys.add_child(tree)
		ys.add_child(hero)
		check('draw order: y_sort', names(render.draw_order(ys)) === 'YS,Hero,Tree,Leaf')
		hero.position.y = 400
		check('draw order: y_sort follows moves', names(render.draw_order(ys)) === 'YS,Tree,Leaf,Hero')
	}
	// cached local matrix follows in-place changes of position / rotation / scale
	{
		const p = core.Node.new('P')
		const ch = core.Node.new('Ch')
		p.add_child(ch)
		ch.position = core.vec2(10, 0)
		check('local matrix: initial', ch.world_position().x === 10)
		ch.position.x = 20
		check('local matrix: position mutated in place', ch.world_position().x === 20)
		p.scale.x = 2
		check('local matrix: parent scale', ch.world_position().x === 40)
		p.rotation = 90
		const wp = ch.world_position()
		check('local matrix: parent rotation', Math.abs(wp.x) < 1e-9 && Math.abs(wp.y - 40) < 1e-9, `${wp.x} ${wp.y}`)
		const m = ch.local_matrix()
		m.tx = 999
		check('local matrix: returned copy does not touch the cache', ch.world_position().y === 40 && ch.local_matrix().tx === 20)
	}
	// tick: children are snapshotted (on the shared stack) after the node's own components ran, so a child added by
	// its parent's update ticks that same frame
	{
		const ts = core.Scene.new('T')
		let ticks = 0
		class Counter extends core.Component {
			update(_dt: number) { ticks++ }
		}
		class Spawner extends core.Component {
			done = false
			update(_dt: number) {
				if (this.done) return
				this.done = true
				this.node.add_child(core.Node.new('Late').with(new Counter()))
			}
		}
		ts.add(core.Node.new('S').with(new Spawner()))
		ts.update(1 / 60)
		check('tick: child added by the parent updates the same frame', ticks === 1)
		ts.update(1 / 60)
		check('tick: and every frame after', ticks === 2)
	}
	// frame_rect / frame_x / frame_y agree (sprite sheet 4x2 frames of 16x16)
	{
		const t = new assets.Texture()
		t.width = 64
		t.height = 32
		t.frame_width = 16
		t.frame_height = 16
		check('frame_rect: frame 5', JSON.stringify(t.frame_rect(5)) === '[16,16,16,16]')
		check('frame_rect: wraps negative', JSON.stringify(t.frame_rect(-1)) === '[48,16,16,16]')
	}
	// locale (same cases as tests/locale_test.v)
	{
		const loc = new core.Locale()
		loc.add_table('en', '# texts\nmenu.play = Play\ncoins.one = {n} coin\ncoins.other = {n} coins\ngreet = Hi\\n{name}\nonly.en = English\n')
		loc.add_table('vi', 'menu.play = Chơi\ncoins.other = {n} xu\n')
		loc.add_table('pt', 'menu.play = Jogar\n')
		check('locale: normalize_lang', core.normalize_lang('pt_BR.UTF-8') === 'pt-br' && core.normalize_lang('C') === '')
		check('locale: resolve base language', loc.resolve_language('pt-BR') === 'pt' && loc.resolve_language('de') === '')
		check('locale: set_language', loc.set_language('vi') && loc.tr('menu.play') === 'Chơi' && !loc.set_language('de') && loc.language() === 'vi')
		check('locale: fallback to en', loc.tr('only.en') === 'English' && loc.tr('nope') === 'nope' && loc.find('nope') === null)
		check('locale: plurals', loc.tr_n('coins', 1) === '1 xu' && (loc.set_language('en'), loc.tr_n('coins', 1) === '1 coin') && loc.tr_n('coins', 3) === '3 coins')
		check('locale: escapes and args', loc.tr_args('greet', new Map([['name', 'An']])) === 'Hi\nAn')
		check('locale: plural_category', core.plural_category('ru', 22) === 'few' && core.plural_category('ru', 11) === 'many' && core.plural_category('fr', 0) === 'one')
		loc.choose_startup_language('', 'pt')
		check('locale: startup prefers the system language, then the default', loc.language() === (loc.resolve_language(core.system_language()) || 'pt'))

		const s = core.Scene.new('t')
		s.locale = loc
		loc.set_language('en')
		const n = core.Node.new('L')
		s.add(n)
		const l = new render.Label()
		l.text = 'placeholder'
		l.text_key = 'menu.play'
		n.with(l)
		s.update(0.016)
		check('locale: Label text_key', l.text === 'Play')
		loc.set_language('vi')
		s.update(0.016)
		check('locale: Label follows the language', l.text === 'Chơi')
		const l2 = new render.Label()
		l2.text = 'keep me'
		l2.text_key = 'unknown.key'
		s.add(core.Node.new('M').with(l2))
		s.update(0.016)
		check('locale: Label keeps text for an unknown key', l2.text === 'keep me')
	}
}

// Kine2D IK (the port of kine2d/pose.v apply_ik; tests/kine2d_test.v has the same leg).
async function kine2d_ik_tests() {
	const core = await import('../runtime/core.ts')
	const kine2d = await import('../runtime/kine2d.ts')
	const close = (a: number, b: number) => Math.abs(a - b) < 0.01
	const src = `{"canvasSize": {"width": 100, "height": 180},
	  "bones": [{"name": "root", "x": 0, "y": 0}, {"name": "thigh", "id": "b-thigh", "parent": "root", "x": 0, "y": 0},
	    {"name": "shin", "parent": "b-thigh", "x": 0, "y": 50}, {"name": "foot", "parent": "shin", "x": 0, "y": 100},
	    {"name": "toe", "parent": "foot", "x": 10, "y": 100}, {"name": "goal", "parent": "root", "x": 60, "y": 30, "rotation": 30}],
	  "ik": [{"name": "leg", "bones": ["b-thigh", "shin"], "target": "goal", "alignEnd": true}],
	  "animations": {"stand": {"length": 10, "fps": 10, "keyframes": {}}}}`
	const s = kine2d.parse_skeleton(src)
	check('kine2d ik: parse', s.ik.length === 1 && s.ik[0].bones.join() === 'thigh,shin' && s.ik[0].end === 'foot')
	const pose = s.posed(s.animations.get('stand')!, 0)
	const [fx, fy] = s.origin(pose.get('foot')!)
	const [kx, ky] = s.origin(pose.get('shin')!)
	check('kine2d ik: reaches the target', close(fx, 60) && close(fy, 30), `${fx} ${fy}`)
	check('kine2d ik: keeps lengths, bends clockwise', close(Math.hypot(kx, ky), 50) && 60 * ky - 30 * kx > 0)
	check('kine2d ik: alignEnd', close(pose.get('foot')!.rotation, 30))
	const node = core.Node.new('Leg')
	node.position = new core.Vec2(100, 0)
	node.scale = new core.Vec2(2, 2)
	const k = new kine2d.Kine2D()
	node.with(k)
	k.skeleton = s
	k.animation = 'stand'
	k.set_ik_target_world('leg', new core.Vec2(100, 140))
	const w = k.bone_point('foot')!
	check('kine2d ik: world target', close(w.x, 0) && close(w.y, 70), `${w.x} ${w.y}`)
	k.set_ik_mix('leg', 0)
	const z = k.bone_point('foot')!
	check('kine2d ik: mix 0 = keyed pose', close(z.x, 0) && close(z.y, 100))
	k.set_ik_mix('leg', -1)
	k.clear_ik_target('leg')
	const c = k.bone_point('foot')!
	check('kine2d ik: cleared', close(c.x, 60) && close(c.y, 30))
}

// ---------- 3. runtime source rules ----------

// A class field declared `x: number` without a value starts as undefined (useDefineForClassFields: esbuild emits
// __publicField(this, "x")), so V8 can never store it as a plain number: every fractional value written to it is
// a new heap allocation (in Vec2, Affine2, Color... that was most of the runtime's garbage). Give it a value.
function source_rules_test() {
	const dir = join(webgl, 'runtime')
	const offenders: string[] = []
	for (const f of readdirSync(dir).filter((n) => n.endsWith('.ts')).sort()) {
		let kind = ''
		readFileSync(join(dir, f), 'utf8').split('\n').forEach((line, i) => {
			const decl = line.match(/^(export\s+)?(abstract\s+)?(class|interface)\b/)
			if (decl) kind = decl[3]
			else if (/^[^\s}/]/.test(line)) kind = '' // another top-level declaration
			if (kind === 'class' && /^\t[a-z_0-9]+: number$/.test(line)) offenders.push(`${f}:${i + 1}: ${line.trim()}`)
		})
	}
	check('runtime: class number fields have an initial value (` = 0`)', offenders.length === 0, offenders.join('\n'))
}

// ---------- 3. 3D: math, primitives and FBX import (the same checks as tests/model3d_test.v) ----------

async function model3d_tests() {
	const core = await import('../runtime/core.ts')
	const model3d = await import('../runtime/model3d.ts')
	const close = (a: number, b: number) => Math.abs(a - b) < 1e-4
	const close3 = (a: { x: number; y: number; z: number }, b: { x: number; y: number; z: number }) => close(a.x, b.x) && close(a.y, b.y) && close(a.z, b.z)
	const q = core.Quat.axis_angle(core.vec3(0, 1, 0), 90)
	const m = core.Mat4.trs(core.vec3(1, 2, 3), q, core.vec3(2, 0.5, 1.5))
	const id = m.op_mul(m.inverse())
	check('3d: Mat4 * inverse = identity', [...id.m].every((x, i) => close(x, core.Mat4.identity().m[i])))
	const [t, r, s] = m.decompose()
	check('3d: Mat4.decompose', close3(t, core.vec3(1, 2, 3)) && close3(s, core.vec3(2, 0.5, 1.5)) && close3(r.rotate(core.vec3(1, 0, 0)), q.rotate(core.vec3(1, 0, 0))))
	check('3d: Quat matches its matrix', close3(q.rotate(core.vec3(0, 0, 1)), core.vec3(1, 0, 0)) && close3(core.Mat4.rotation(q).transform_dir(core.vec3(0, 0, 1)), core.vec3(1, 0, 0)))
	const view = core.Mat4.look_at(core.vec3(0, 0, 5), core.vec3(0, 0, 0), core.vec3(0, 1, 0))
	check('3d: look_at', close3(view.transform_point(core.vec3(0, 0, 0)), core.vec3(0, 0, -5)))
	for (const name of model3d.primitive_names) {
		const p = model3d.primitive(name)!
		check(`3d: primitive ${name}`, p.indices.length % 3 === 0 && p.normals.length === p.positions.length && p.uvs.length / 2 === p.positions.length / 3)
	}
	check('3d: unknown primitive', model3d.primitive('nope') === null)
	const path = join(home, 'examples', 'demo3d', 'assets', 'models', 'than_dieu_run.fbx')
	if (existsSync(path)) {
		const data = readFileSync(path)
		const fbx = await model3d.import_fbx(new Uint8Array(data.buffer, data.byteOffset, data.byteLength))
		check('3d: FBX meshes, skeleton, clip, texture', fbx.meshes.length === 1 && fbx.meshes[0].is_skinned() && fbx.bones.length === 41 && fbx.bone_index('Hips') === 0 && fbx.clips.length === 1 && fbx.clips[0].frame_count() === 17 && fbx.textures.length === 1 && fbx.textures[0].bytes.length > 1000, `${fbx.meshes.length} meshes, ${fbx.bones.length} bones, ${fbx.clips.length} clips`)
		check('3d: FBX size and up axis', fbx.min.y > -0.01 && fbx.max.y > 1.6 && fbx.max.y < 2, `${fbx.min.str()} .. ${fbx.max.str()}`)
		const g: InstanceType<typeof core.Mat4>[] = []
		fbx.globals(fbx.rest_pose(), g)
		const sk: InstanceType<typeof core.Mat4>[] = []
		fbx.skin_matrices(g, sk)
		check('3d: FBX rest pose skins to the identity', [...sk[0].m].every((x, i) => Math.abs(x - core.Mat4.identity().m[i]) < 1e-3))
		const me = fbx.meshes[0]
		let ok = true
		for (let v = 0; v < me.vertex_count(); v++) ok &&= Math.abs(me.weights[v * 4] + me.weights[v * 4 + 1] + me.weights[v * 4 + 2] + me.weights[v * 4 + 3] - 1) < 1e-3
		check('3d: FBX skin weights sum to 1', ok)
	}
	let rejected = false
	try {
		await model3d.parse_fbx(new TextEncoder().encode('hello'))
	} catch {
		rejected = true
	}
	check('3d: not an FBX file', rejected)
}

// ---------- 4. glTF import (the same checks as tests/gltf_test.v) ----------

// tri_gltf: a one-triangle glTF built in code: embedded buffer (positions + indices), one node moved by an animation.
function tri_gltf(): string {
	const buf = new Uint8Array(76)
	const dv = new DataView(buf.buffer)
	;[0, 0, 0, 1, 0, 0, 0, 1, 0].forEach((f, i) => dv.setFloat32(i * 4, f, true))
	;[0, 1, 2, 0].forEach((v, i) => dv.setUint16(36 + i * 2, v, true))
	// animation: times [0, 1], translation y [0,0,0] -> [0,2,0]
	;[0, 1, 0, 0, 0, 0, 2, 0].forEach((f, i) => dv.setFloat32(44 + i * 4, f, true))
	const b64 = Buffer.from(buf).toString('base64')
	return `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
"nodes":[{"name":"tri","mesh":0,"translation":[0,1,0]}],
"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],
"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,0,0,1]}}],
"animations":[{"name":"rise","samplers":[{"input":2,"output":3}],"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}],
"buffers":[{"byteLength":${buf.length},"uri":"data:application/octet-stream;base64,${b64}"}],
"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":8},{"buffer":0,"byteOffset":44,"byteLength":8},{"buffer":0,"byteOffset":52,"byteLength":24}],
"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},
{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"},
{"bufferView":2,"componentType":5126,"count":2,"type":"SCALAR"},
{"bufferView":3,"componentType":5126,"count":2,"type":"VEC3"}]}`
}

async function gltf_tests() {
	const model3d = await import('../runtime/model3d.ts')
	const assets = await import('../runtime/assets.ts')
	const enc = (s: string) => new TextEncoder().encode(s)
	const m = await model3d.import_gltf(enc(tri_gltf()))
	const me = m.meshes[0]
	check('gltf: one mesh of 3 vertices', m.meshes.length === 1 && me.vertex_count() === 3 && me.indices.join() === '0,1,2' && me.normals.length === 9 && me.uvs.length === 6)
	check("gltf: the node's translation is baked into rest positions", me.positions[1] === 1 && me.positions[4] === 1 && me.positions[7] === 2, me.positions.join())
	check('gltf: base color factor', me.color.r === 255 && me.color.g === 0)
	check('gltf: glTF PBR defaults (metallic 1, roughness 1, no maps)', me.metallic === 1 && me.roughness === 1 && me.texture === -1 && me.normal_texture === -1 && me.mr_texture === -1)
	check('gltf: counter-clockwise triangle in the xy plane faces +z', me.normals[2] > 0.99)
	check('gltf: the animated node became a bone', m.bones.length === 1 && m.bones[0].name === 'tri')
	check('gltf: baked 1 s clip at 30 fps', m.clips.length === 1 && m.clips[0].name === 'rise' && m.clips[0].frame_count() === 31 && m.clips[0].t[30][0].y === 2 && m.clips[0].t[0][0].y === 0, `${m.clips.length} clips`)
	check('gltf: bounds', m.max.y === 2)
	// GLB container: valid, but no meshes
	const json = enc('{"asset":{"version":"2.0"},"nodes":[],"meshes":[]}')
	const jlen = (json.length + 3) & ~3
	const glb = new Uint8Array(20 + jlen).fill(0x20)
	const gv = new DataView(glb.buffer)
	gv.setUint32(0, 0x46546c67, true)
	gv.setUint32(4, 2, true)
	gv.setUint32(8, glb.length, true)
	gv.setUint32(12, jlen, true)
	gv.setUint32(16, 0x4e4f534a, true)
	glb.set(json, 20)
	let msg = ''
	try {
		await model3d.import_gltf(glb)
	} catch (e) {
		msg = (e as Error).message
	}
	check('gltf: GLB container without meshes', msg.includes('no meshes'), msg)
	let rejected = false
	try {
		await model3d.import_gltf(enc('hello'))
	} catch {
		rejected = true
	}
	check('gltf: not a glTF file', rejected)
	// a .gltf whose buffer is a separate file, read through the loader
	const ext = tri_gltf().replace(/"uri":"data:[^"]*"/, '"uri":"tri%20data.bin"')
	const bin = Buffer.from(/base64,([^"]*)"/.exec(tri_gltf())![1], 'base64')
	let asked = ''
	const me2 = (await model3d.import_gltf(enc(ext), async (uri) => ((asked = uri), new Uint8Array(bin)))).meshes[0]
	check('gltf: external buffer through the loader', asked === 'tri data.bin' && me2.positions[7] === 2, asked)
	check('gltf: .glb and .gltf are model assets', assets.kind_from_ext('a/b.GLB') === 'model' && assets.kind_from_ext('x.gltf') === 'model' && model3d.is_gltf_path('x.glb') && !model3d.is_gltf_path('x.fbx'))
}

// the parts of the 3D renderer that need no GPU: culling and the choice of point lights
async function render3d_tests() {
	const core = await import('../runtime/core.ts')
	const r3 = await import('../runtime/render3d.ts')
	const v = core.vec3
	const planes = r3.frustum_of(core.Mat4.perspective(60, 1, 0.1, 100)) // from the origin along -z
	check('render3d: culling', r3.sphere_visible(planes, v(0, 0, -10), 1) && !r3.sphere_visible(planes, v(0, 0, 10), 1) && !r3.sphere_visible(planes, v(50, 0, -10), 1) && !r3.sphere_visible(planes, v(0, 0, -150), 1))
	check('render3d: culling keeps what crosses the edge', r3.sphere_visible(planes, v(7, 0, -10), 2))
	const light = (x: number, power: number, range = 5) => ({ index: x, pos: v(x, 0, 0), range, color: core.white, strength: power, power })
	const far = [light(100, 9), light(101, 9), light(102, 9), light(103, 9)]
	const near = [light(1, 1), light(3, 1), light(2, 1)]
	const xs = (ls: { pos: { x: number } }[]) => ls.map((l) => l.pos.x).join()
	check('render3d: lights out of reach do not count', xs(r3.strongest_lights([...far, ...near], v(0, 0, 0), 0.5, true, v(0, 0, 20))) === '1,2,3')
	check('render3d: the 4 strongest lights', xs(r3.strongest_lights([4, 1, 5, 2, 3].map((x) => light(x, 1, 10)), v(0, 0, 0), 0.5, true, v(0, 0, 20))) === '1,2,3,4')
	check('render3d: the ground takes the lights near the eye', xs(r3.strongest_lights([...far, ...near].map((l) => ({ ...l, power: 1 })), v(0, 0, 0), 0, false, v(102, 0, 0))) === '102,101,103,100')
	check('render3d: sRGB curve', r3.to_linear(0) === 0 && Math.abs(r3.to_linear(0.5) - 0.214) < 0.0005 && Math.abs(r3.to_linear(1) - 1) < 1e-6)
	check('render3d: linear light is off by default', !new r3.Environment3D().linear_light)
	const sizes = r3.bloom_sizes(1920, 1080)
	check('render3d: bloom sizes', sizes[0].join() === '960,540' && sizes[sizes.length - 1].join() === '15,8' && r3.bloom_sizes(8, 8).length === 1 && r3.bloom_sizes(1, 1).length === 0)
	const glow = new r3.PostProcess3D()
	check('render3d: bloom is off by default', glow.bloom === 0)
	glow.bloom_threshold = 2
	check('render3d: bloom threshold stays below white without half floats', glow.bloom_range(0, false)[0] < 1 && glow.bloom_range(0, true)[0] > 1)
	// the painted sky: the same noise as the engine's (tests/skybox3d_test.v)
	check('render3d: noise', Math.abs(r3.value_noise(1.25, -3.5, 3) - 0.218189) < 1e-4 && Math.abs(r3.value_noise(40.1, 7.75, 20) - 0.248643) < 1e-4)
	const sky = new r3.Skybox3D()
	check('render3d: sky reflections are off by default', sky.reflections === 0)
	sky.clouds = 0
	sky.sun_size = 0
	const px = sky.procedural_pixels(v(0, 1, 0))
	const has_color = (o: number, c: core.Color) => Math.abs(px[o] - c.r) + Math.abs(px[o + 1] - c.g) + Math.abs(px[o + 2] - c.b) < 6
	check('render3d: painted sky', px.length === 512 * 256 * 4 && has_color(0, sky.top) && has_color(px.length - 4, sky.bottom))
	const sig = sky.painted_signature(v(0, 1, 0))
	sky.reflections = 1
	check('render3d: the sky is painted again only for what changes it', sky.painted_signature(v(0, 1, 0)) === sig && sky.painted_signature(v(1, 0, 0)) !== sig)
	// grading: what is off changes nothing (the same numbers as in tests/effects3d_test.v)
	const post = new r3.PostProcess3D()
	const pu = post.post_uniforms(0, false, 0, 16 / 9, [])
	check('render3d: grading is off by default', pu[4] === 1 && pu[5] === 1 && pu[6] === 1 && pu[14] === 0 && pu[19] === 1 && pu[28] === 0)
	const warm = r3.white_balance(1)
	check('render3d: warmer light', warm[0] > 1 && warm[2] < 1 && Math.abs(warm[0] * 0.2126 + warm[1] * 0.7152 + warm[2] * 0.0722 - 1) < 1e-6)
	const corner = ([x, y]: [number, number]) => Math.hypot(x, y) / 2
	check('render3d: the vignette is 1 in the corners', [0, 0.5, 1].every((r) => Math.abs(corner(r3.vignette_scale(16 / 9, r)) - 1) < (r === 0.5 ? 0.1 : 1e-6)))
	const lut = r3.neutral_lut(16)
	check('render3d: neutral lut', lut.length === 256 * 16 * 4 && [0, 4 * 15, 4 * 16, 4 * 256].map((o) => Array.from(lut.subarray(o, o + 3)).join()).join(' ') === '0,0,0 255,0,0 0,0,17 0,17,0')
	check('render3d: lut sizes', r3.lut_squares(1024, 32) === 32 && r3.lut_squares(512, 32) === 0 && r3.lut_squares(1, 1) === 0)
	// shock waves
	const shock = new r3.Shockwave3D()
	for (let i = 0; i < 6; i++) shock.play_at(v(i, 0, 0))
	check('render3d: at most 4 waves, the oldest goes', shock.waves.length === 4 && shock.waves[0].pos.x === 2)
	shock.update(0.3)
	check('render3d: waves run', shock.waves.length === 4)
	shock.update(0.4)
	check('render3d: and end', shock.waves.length === 0)
	// outlines: every corner of a cube gets one normal, pointing away from its middle
	const model3d = await import('../runtime/model3d.ts')
	const cube = model3d.primitive('cube')!
	const hull = cube.hull()
	check(
		'model3d: hull',
		hull.positions.every((p, i) => Math.abs(hull.normals[i] - Math.sign(p) / Math.sqrt(3)) < 1e-4) && hull.indices.length === cube.indices.length && cube.normals[0] !== hull.normals[0],
	)
	// instancing: what may share a draw call
	const item = (set: object, lights: unknown[] = [], kind = 'mesh') => ({ kind, comp: Object.assign(new r3.MeshRenderer3D(), set), lights }) as any
	const counts = (items: any[], shapes = false) => r3.plan_runs(items, shapes).map((r) => `${r.first}+${r.count}@${r.start}`).join(' ')
	const red = core.rgba(255, 0, 0, 255)
	check('render3d: copies differ in color', counts([item({}), item({ color: red }), item({ mesh: 'sphere' }), item({}), item({})]) === '0+2@0 2+1@2 3+2@2')
	const l = light(1, 1)
	const looks = [{ pbr: true }, { unlit: true }, { rim: 1 }, { emissive: red }, { emissive_strength: 2 }, { metallic: 1 }, { roughness: 0.1 }, { pattern: 'grid' }, { uv_scale: core.vec2(2, 1) }, { uv_offset: core.vec2(0.5, 0) }, { double_sided: true }, { receive_shadow: false }, { normal_strength: 2 }]
	for (const set of looks) {
		const pair = [item({}), item(set)]
		check(`render3d: ${Object.keys(set)[0]} keeps meshes apart`, counts(pair) === '0+1@0 1+1@0')
		check(`render3d: ${Object.keys(set)[0]} does not matter to the shadow map`, counts(pair, true) === '0+2@0')
	}
	check('render3d: other lights keep meshes apart', counts([item({}, [l]), item({}, [l]), item({})]) === '0+2@0 2+1@2')
	check('render3d: grids of other sizes', counts([item({ mesh: 'grid', grid_cells: 2 }), item({ mesh: 'grid', grid_cells: 3 })], true) === '0+1@0 1+1@0')
	check('render3d: skinned models draw alone', counts([item({}, [], 'skinned'), item({}, [], 'skinned')]) === '0+1@0 1+1@0')
}

const only = process.argv[2]
if (!only || only === 'runtime') {
	source_rules_test()
	await runtime_tests()
	await kine2d_ik_tests()
	await model3d_tests()
	await gltf_tests()
	await render3d_tests()
}
if ((!only || only === 'lang') && existsSync(join(webgl, 'node_modules', '.bin', 'esbuild'))) language_test()
console.log(`${passes} passed, ${failures} failed`)
process.exit(failures > 0 ? 1 : 0)
