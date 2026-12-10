module editor

import gg
import velo.core
import velo.serialize
import velo.render3d

// Popup menus: the Create menu (toolbar and Hierarchy), the node context menu (right click in the Hierarchy)
// and the Add component menu (Inspector). Typing filters a menu that has a search line; Enter picks the
// first match, Esc closes.

struct MenuItem {
	label   string
	action  string // run by run_action; '' with header = a section title
	header  bool
	enabled bool = true
	hint    string // drawn on the right (a shortcut, the component's category)
}

struct MenuState {
mut:
	open       bool
	at         core.Vec2
	items      []MenuItem
	filterable bool
	filter     string
	scroll     f32
	target     &core.Node = unsafe { nil } // the node the menu acts on (parent for Create)
	rect       Rect
}

const menu_w = f32(250)
const menu_max_h = f32(520)

fn (mut e Editor) open_menu(at core.Vec2, items []MenuItem, filterable bool, target &core.Node) {
	e.commit_edit()
	e.dd_open = false
	e.picker.open = false
	e.menu = MenuState{
		open:       true
		at:         at
		items:      items
		filterable: filterable
		target:     unsafe { target }
	}
}

fn (mut e Editor) close_menu() {
	e.menu.open = false
	e.add_menu_open = false
}

// visible_items: the items that match the filter (headers stay when one of their items matches).
fn (e &Editor) visible_items() []MenuItem {
	q := e.menu.filter.to_lower()
	if q == '' {
		return e.menu.items
	}
	mut out := []MenuItem{}
	mut pending := MenuItem{}
	mut has_pending := false
	for it in e.menu.items {
		if it.header {
			pending = it
			has_pending = true
			continue
		}
		if it.label.to_lower().contains(q) || it.hint.to_lower().contains(q) {
			if has_pending {
				out << pending
				has_pending = false
			}
			out << it
		}
	}
	return out
}

fn (mut e Editor) menu_key(key gg.KeyCode) {
	match key {
		.backspace {
			if e.menu.filter.len > 0 {
				r := e.menu.filter.runes()
				e.menu.filter = r[..r.len - 1].string()
			}
		}
		.enter, .kp_enter {
			for it in e.visible_items() {
				if !it.header && it.enabled {
					e.pick_menu_item(it)
					return
				}
			}
		}
		else {}
	}
}

fn (mut e Editor) menu_char(c u32) {
	if !e.menu.filterable || c < 32 || c == 127 {
		return
	}
	e.menu.filter += rune(c).str()
	e.menu.scroll = 0
}

fn (mut e Editor) pick_menu_item(it MenuItem) {
	target := e.menu.target
	e.close_menu()
	e.run_menu_action(it.action, target)
}

fn (mut e Editor) draw_menu() {
	if !e.menu.open {
		return
	}
	if e.play != unsafe { nil } || e.modal != .none {
		e.close_menu()
		return
	}
	items := e.visible_items()
	search_h := if e.menu.filterable { row_h + 8 } else { f32(4) }
	content_h := f32(items.len) * row_h
	h := f32(if content_h + search_h + 4 > menu_max_h { menu_max_h } else { content_h + search_h + 4 })
	mut x := e.menu.at.x
	if x + menu_w > e.ui.win_w - 4 {
		x = e.ui.win_w - menu_w - 4
	}
	mut y := e.menu.at.y
	if y + h > e.ui.win_h - 4 {
		y = f32(if e.ui.win_h - h - 4 > 4 { e.ui.win_h - h - 4 } else { 4 })
	}
	r := Rect{x, y, menu_w, h}
	e.menu.rect = r
	e.ui.overlay_next = r
	e.ui.layer = 1
	e.ui.reset_clip()
	e.ui.fill(Rect{r.x + 3, r.y + 3, r.w, r.h}, gg.Color{0, 0, 0, 90})
	e.ui.fill(r, c_header)
	e.ui.outline(r, c_accent)
	if e.menu.filterable {
		sr := Rect{r.x + 4, r.y + 4, r.w - 8, row_h}
		e.ui.fill(sr, c_field_focus)
		e.ui.outline(sr, c_border)
		if e.menu.filter == '' {
			e.ui.text_in(sr, 'Search…', c_dim, 6)
		} else {
			e.ui.text_in(sr, e.menu.filter, c_text, 6)
			cx := sr.x + 6 + e.ui.text_width(e.menu.filter) + 1
			e.ui.ctx.draw_line(cx, sr.y + 4, cx, sr.y + sr.h - 4, c_text)
		}
	}
	list := Rect{r.x, r.y + search_h, r.w, r.h - search_h - 2}
	max_scroll := f32(if content_h - list.h > 0 { content_h - list.h } else { 0 })
	if e.ui.hover(r) && e.ui.scroll != 0 {
		e.menu.scroll -= e.ui.scroll * 30
	}
	e.menu.scroll = clampf(e.menu.scroll, 0, max_scroll)
	e.ui.set_clip(list)
	mut picked := -1
	for i, it in items {
		rr := Rect{list.x + 2, list.y + f32(i) * row_h - e.menu.scroll, list.w - 4, row_h}
		if rr.y + rr.h < list.y || rr.y > list.y + list.h {
			continue
		}
		if it.header {
			e.ui.text_in(rr, it.label.to_upper(), c_accent, 6)
			e.ui.ctx.draw_line(rr.x + 6 + e.ui.text_width(it.label.to_upper()) + 6, rr.y + rr.h / 2,
				rr.x + rr.w - 6, rr.y + rr.h / 2, c_border)
			continue
		}
		if it.enabled && e.ui.hover(rr) {
			e.ui.fill(rr, c_select)
		}
		e.ui.text_in(rr, it.label, if it.enabled { c_text } else { c_dim }, 14)
		if it.hint != '' {
			e.ui.ctx.draw_text(int(rr.x + rr.w - 8), int(rr.y + rr.h / 2), it.hint,
				color:          c_dim
				size:           12
				align:          .right
				vertical_align: .middle
			)
		}
		if it.enabled && e.ui.click(rr) {
			picked = i
		}
	}
	if items.len == 0 {
		e.ui.text_in(Rect{list.x, list.y, list.w, row_h}, 'nothing matches', c_dim, 14)
	}
	e.ui.reset_clip()
	if max_scroll > 0 {
		th := list.h * list.h / (list.h + max_scroll)
		ty := list.y + (list.h - th) * e.menu.scroll / max_scroll
		e.ui.fill(Rect{r.x + r.w - 4, ty, 3, th}, c_button_hover)
	}
	e.ui.layer = 0
	if picked >= 0 {
		e.pick_menu_item(items[picked])
	} else if (e.ui.pressed || e.ui.right_pressed) && !e.ui.consumed && !r.has(e.ui.mouse) {
		e.close_menu()
	}
}

// ---------- Menus ----------

struct CreateEntry {
	label  string
	kind   string
	needs  string // component that must be registered for the entry to be offered
	is_3d  bool
	header bool
}

const create_entries = [
	CreateEntry{
		label:  '2D'
		header: true
	},
	CreateEntry{'Empty node', 'empty', '', false, false},
	CreateEntry{'Sprite', 'sprite', 'Sprite', false, false},
	CreateEntry{'Label', 'label', 'Label', false, false},
	CreateEntry{'Particle System', 'particles', 'ParticleSystem', false, false},
	CreateEntry{'Tile Map', 'tilemap', 'TileMap', false, false},
	CreateEntry{'Camera', 'camera', 'Camera', false, false},
	CreateEntry{'Parallax Layer', 'parallax', 'Parallax', false, false},
	CreateEntry{
		label:  'Lights & navigation'
		header: true
	},
	CreateEntry{'Lighting (ambient)', 'lighting', 'Lighting', false, false},
	CreateEntry{'Point Light 2D', 'light2d', 'Light2D', false, false},
	CreateEntry{'Spot Light 2D', 'spot2d', 'Light2D', false, false},
	CreateEntry{'Nav Map', 'navmap', 'NavMap', false, false},
	CreateEntry{'Nav Agent', 'navagent', 'NavAgent', false, false},
	CreateEntry{
		label:  'UI'
		header: true
	},
	CreateEntry{'Canvas', 'canvas', 'Canvas', false, false},
	CreateEntry{'Panel', 'panel', 'Panel', false, false},
	CreateEntry{'Button', 'button', 'Button', false, false},
	CreateEntry{'Toggle', 'toggle', 'Toggle', false, false},
	CreateEntry{'Progress Bar', 'progress', 'ProgressBar', false, false},
	CreateEntry{'Scroll View', 'scroll', 'ScrollView', false, false},
	CreateEntry{'Text Input', 'textinput', 'TextInput', false, false},
	CreateEntry{'Joystick', 'joystick', 'Joystick', false, false},
	CreateEntry{'Layout Group', 'layout', 'Layout', false, false},
	CreateEntry{
		label:  '3D'
		header: true
	},
	CreateEntry{'Empty 3D', 'empty3d', 'Transform3D', true, false},
	CreateEntry{'Cube', 'mesh:cube', 'MeshRenderer3D', true, false},
	CreateEntry{'Sphere', 'mesh:sphere', 'MeshRenderer3D', true, false},
	CreateEntry{'Cylinder', 'mesh:cylinder', 'MeshRenderer3D', true, false},
	CreateEntry{'Capsule', 'mesh:capsule', 'MeshRenderer3D', true, false},
	CreateEntry{'Cone', 'mesh:cone', 'MeshRenderer3D', true, false},
	CreateEntry{'Torus', 'mesh:torus', 'MeshRenderer3D', true, false},
	CreateEntry{'Plane', 'mesh:plane', 'MeshRenderer3D', true, false},
	CreateEntry{'Ground (grid)', 'ground', 'MeshRenderer3D', true, false},
	CreateEntry{'Camera 3D', 'camera3d', 'Camera3D', true, false},
	CreateEntry{'Directional Light', 'sun', 'DirectionalLight3D', true, false},
	CreateEntry{'Point Light', 'point3d', 'PointLight3D', true, false},
	CreateEntry{'Environment (sky, fog)', 'env3d', 'Environment3D', true, false},
	CreateEntry{'Particles 3D', 'particles3d', 'Particles3D', true, false},
	CreateEntry{'Trail 3D', 'trail3d', 'Trail3D', true, false},
	CreateEntry{
		label:  'Audio'
		header: true
	},
	CreateEntry{'Audio Source', 'audio', 'AudioSource', false, false},
]

fn (mut e Editor) open_create_menu(at core.Vec2, parent &core.Node) {
	mut items := []MenuItem{}
	// the current view's kind of nodes first
	for pass in 0 .. 2 {
		want_3d := (pass == 0) == (e.mode == .d3)
		mut in_section := false
		for ce in create_entries {
			if ce.header {
				in_section = (ce.label == '3D') == want_3d
				if in_section {
					items << MenuItem{
						label:  ce.label
						header: true
					}
				}
				continue
			}
			if !in_section {
				continue
			}
			if ce.needs != '' && e.registry.get(ce.needs) == none {
				continue
			}
			items << MenuItem{
				label:  ce.label
				action: 'create:${ce.kind}'
			}
		}
	}
	e.open_menu(at, items, true, parent)
}

// open_node_menu: the right click menu of a Hierarchy row.
fn (mut e Editor) open_node_menu(at core.Vec2, n &core.Node) {
	is_root := voidptr(n) == voidptr(e.doc.scene.root)
	owned := e.doc.is_prefab_owned(n)
	inst := e.doc.is_instance_root(n)
	mut items := [
		MenuItem{
			label:  'Create child…'
			action: 'node:create'
		},
		MenuItem{
			label:   'Rename'
			action:  'node:rename'
			enabled: !owned
			hint:    'F2'
		},
		MenuItem{
			label:   'Duplicate'
			action:  'node:duplicate'
			enabled: !is_root
			hint:    'Ctrl+D'
		},
		MenuItem{
			label:   'Delete'
			action:  'node:delete'
			enabled: !is_root && !owned
			hint:    'Del'
		},
		MenuItem{
			label:  'Frame in view'
			action: 'node:frame'
			hint:   'F'
		},
		MenuItem{
			label:   'Create prefab…'
			action:  'node:prefab'
			enabled: !is_root && !owned
		},
	]
	if inst {
		items << MenuItem{
			label:  'Open prefab'
			action: 'node:open_prefab'
		}
		items << MenuItem{
			label:  'Unpack prefab'
			action: 'node:unpack'
		}
	}
	items << MenuItem{
		label:   'Move up'
		action:  'node:up'
		enabled: !is_root
		hint:    'Alt+↑'
	}
	items << MenuItem{
		label:   'Move down'
		action:  'node:down'
		enabled: !is_root
		hint:    'Alt+↓'
	}
	e.open_menu(at, items, false, n)
}

// component_category: the Add component menu's grouping.
fn component_category(name string) string {
	return match name {
		'Sprite', 'SpriteAnimator', 'Animator', 'Label', 'ParticleSystem', 'TileMap', 'Kine2D' {
			'2D'
		}
		'Camera', 'Parallax', 'Lighting', 'Light2D', 'NavMap', 'NavAgent' {
			'2D world'
		}
		'Canvas', 'UITransform', 'Panel', 'Button', 'Toggle', 'UINav', 'ProgressBar', 'ScrollView',
		'Widget', 'Layout', 'Joystick', 'TextInput' {
			'UI'
		}
		'Transform3D', 'Camera3D', 'DirectionalLight3D', 'PointLight3D', 'Environment3D',
		'MeshRenderer3D', 'SkinnedModel3D', 'BoneAttach3D', 'Particles3D', 'Trail3D' {
			'3D'
		}
		'PhysicsWorld', 'RigidBody', 'BoxCollider', 'CircleCollider', 'CapsuleCollider',
		'TileMapCollider', 'HingeJoint', 'SpringJoint', 'RopeJoint', 'WeldJoint' {
			'Physics'
		}
		'AudioSource' {
			'Audio'
		}
		else {
			'Scripts'
		}
	}
}

fn (mut e Editor) open_component_menu(at core.Vec2, n &core.Node) {
	mut by_cat := map[string][]string{}
	for name in e.registry.names() {
		if _ := n.component_by_type_name(name) {
			continue
		}
		cat := component_category(name)
		by_cat[cat] << name
	}
	order := if e.mode == .d3 {
		['3D', 'Scripts', '2D', '2D world', 'UI', 'Physics', 'Audio']
	} else {
		['2D', '2D world', 'UI', 'Scripts', 'Physics', 'Audio', '3D']
	}
	mut items := []MenuItem{}
	for cat in order {
		names := by_cat[cat] or { continue }
		items << MenuItem{
			label:  cat
			header: true
		}
		for name in names {
			items << MenuItem{
				label:  name
				action: 'comp:${name}'
				hint:   cat
			}
		}
	}
	e.open_menu(at, items, true, n)
	e.add_menu_open = true
}

// ---------- Actions ----------

fn (mut e Editor) run_action(action string) {
	match action {
		'new' { e.request(.new_doc, '') }
		'save' { e.save() }
		'save_as' { e.ask_save_as() }
		else {}
	}
}

fn (mut e Editor) run_menu_action(action string, target &core.Node) {
	if target != unsafe { nil } && !e.doc.contains(target) {
		return
	}
	mut n := unsafe { target }
	if action.starts_with('create:') {
		e.create_node(action.all_after(':'), mut n)
		return
	}
	if action.starts_with('comp:') {
		e.doc.add_component(mut n, action.all_after(':')) or { e.report(err) }
		return
	}
	match action {
		'node:create' {
			e.open_create_menu(e.ui.mouse, n)
		}
		'node:rename' {
			e.doc.select(n)
			e.rename_selected()
		}
		'node:duplicate' {
			e.doc.duplicate(n) or { e.report(err) }
		}
		'node:delete' {
			e.doc.delete(mut n) or { e.report(err) }
		}
		'node:frame' {
			e.doc.select(n)
			if e.mode == .d3 {
				e.frame_selected3()
			} else {
				e.frame_selected()
			}
		}
		'node:prefab' {
			e.doc.select(n)
			e.open_modal(.make_prefab, 'prefabs/${n.name.to_lower().replace(' ', '_')}.scene')
		}
		'node:open_prefab' {
			e.request(.open_asset, n.prefab_id)
		}
		'node:unpack' {
			e.doc.unpack(mut n) or { e.report(err) }
		}
		'node:up' {
			e.doc.move_sibling(mut n, -1) or { e.report(err) }
		}
		'node:down' {
			e.doc.move_sibling(mut n, 1) or { e.report(err) }
		}
		else {}
	}
}

// rename_selected opens the rename dialog for the selected node.
fn (mut e Editor) rename_selected() {
	if !e.doc.has_selection() || e.doc.is_prefab_owned(e.doc.selected) {
		return
	}
	e.open_modal(.rename, e.doc.selected.name)
}

// ---------- Creating nodes ----------

fn val_v2(x f64, y f64) serialize.Value {
	return serialize.vec2_value(core.vec2(f32(x), f32(y)))
}

fn val_v3(x f64, y f64, z f64) serialize.Value {
	return serialize.vec3_value(core.vec3(f32(x), f32(y), f32(z)))
}

fn val_color(r u8, g u8, b u8, a u8) serialize.Value {
	return serialize.color_value(core.rgba(r, g, b, a))
}

fn val_num(v f64) serialize.Value {
	return serialize.Value(v)
}

fn val_str(v string) serialize.Value {
	return serialize.Value(v)
}

// create_node adds a ready-made node (see create_entries) under `parent`, selected, as one undo step.
fn (mut e Editor) create_node(kind string, mut parent core.Node) {
	label := create_label(kind)
	is_3d := kind.starts_with('mesh:') || kind in ['empty3d', 'ground', 'camera3d', 'sun', 'point3d',
		'env3d', 'particles3d', 'trail3d']
	is_ui := kind in ['canvas', 'panel', 'button', 'toggle', 'progress', 'scroll', 'textinput',
		'joystick', 'layout']
	depth := e.doc.undo_depth()
	mut n := e.doc.add_node(mut parent, label.replace(' ', '')) or {
		e.report(err)
		return
	}
	match kind {
		'sprite' {
			e.add_comp(mut n, 'Sprite', {})
		}
		'label' {
			e.add_comp(mut n, 'Label', {
				'text': val_str('Label')
			})
		}
		'particles' {
			e.add_comp(mut n, 'ParticleSystem', {})
		}
		'tilemap' {
			e.add_comp(mut n, 'TileMap', {})
		}
		'camera' {
			e.add_comp(mut n, 'Camera', {})
		}
		'parallax' {
			e.add_comp(mut n, 'Parallax', {})
		}
		'lighting' {
			e.add_comp(mut n, 'Lighting', {})
		}
		'light2d' {
			e.add_comp(mut n, 'Light2D', {})
		}
		'spot2d' {
			e.add_comp(mut n, 'Light2D', {
				'kind': val_str('spot')
				'cone': val_num(60)
			})
		}
		'navmap' {
			e.add_comp(mut n, 'NavMap', {})
		}
		'navagent' {
			e.add_comp(mut n, 'NavAgent', {})
		}
		'canvas' {
			e.add_comp(mut n, 'Canvas', {})
		}
		'panel' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(220, 140)
			})
			e.add_comp(mut n, 'Panel', {
				'radius': val_num(8)
			})
		}
		'button' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(160, 44)
			})
			e.add_comp(mut n, 'Panel', {
				'color':  val_color(70, 110, 190, 255)
				'radius': val_num(6)
			})
			e.add_comp(mut n, 'Button', {})
			if mut t := e.doc.add_node(mut n, 'Text') {
				e.add_comp(mut t, 'UITransform', {
					'size': val_v2(160, 44)
				})
				e.add_comp(mut t, 'Label', {
					'text': val_str('Button')
				})
			}
		}
		'toggle' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(36, 36)
			})
			e.add_comp(mut n, 'Panel', {
				'radius': val_num(6)
			})
			if mut c := e.doc.add_node(mut n, 'Checkmark') {
				e.add_comp(mut c, 'UITransform', {
					'size': val_v2(22, 22)
				})
				e.add_comp(mut c, 'Panel', {
					'color':  val_color(110, 210, 130, 255)
					'radius': val_num(4)
				})
			}
			e.add_comp(mut n, 'Toggle', {})
		}
		'progress' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(220, 20)
			})
			e.add_comp(mut n, 'ProgressBar', {})
		}
		'scroll' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(260, 200)
			})
			e.add_comp(mut n, 'Panel', {})
			if mut c := e.doc.add_node(mut n, 'Content') {
				e.add_comp(mut c, 'UITransform', {
					'size':   val_v2(260, 400)
					'anchor': val_v2(0.5, 0)
				})
				c.position = core.vec2(0, -100)
				e.add_comp(mut c, 'Layout', {})
			}
			e.add_comp(mut n, 'ScrollView', {})
		}
		'textinput' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(240, 40)
			})
			e.add_comp(mut n, 'Panel', {
				'color':  val_color(30, 30, 38, 255)
				'radius': val_num(4)
			})
			e.add_comp(mut n, 'TextInput', {
				'placeholder': val_str('Type here…')
			})
		}
		'joystick' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(180, 180)
			})
			if mut b := e.doc.add_node(mut n, 'Base') {
				e.add_comp(mut b, 'UITransform', {
					'size': val_v2(120, 120)
				})
				e.add_comp(mut b, 'Panel', {
					'color':  val_color(255, 255, 255, 50)
					'radius': val_num(60)
				})
				if mut k := e.doc.add_node(mut b, 'Knob') {
					e.add_comp(mut k, 'UITransform', {
						'size': val_v2(54, 54)
					})
					e.add_comp(mut k, 'Panel', {
						'color':  val_color(255, 255, 255, 150)
						'radius': val_num(27)
					})
				}
			}
			e.add_comp(mut n, 'Joystick', {})
		}
		'layout' {
			e.add_comp(mut n, 'UITransform', {
				'size': val_v2(220, 200)
			})
			e.add_comp(mut n, 'Layout', {})
		}
		'empty3d' {
			e.add_comp(mut n, 'Transform3D', {})
		}
		'ground' {
			e.add_comp(mut n, 'Transform3D', {
				'scale': val_v3(20, 1, 20)
			})
			e.add_comp(mut n, 'MeshRenderer3D', {
				'mesh':       val_str('grid')
				'grid_cells': val_num(20)
				'pattern':    val_str('checker')
				'color':      val_color(150, 160, 150, 255)
			})
		}
		'camera3d' {
			e.add_comp(mut n, 'Transform3D', {
				'position': val_v3(0, 4, 10)
				'rotation': val_v3(-18, 0, 0)
			})
			e.add_comp(mut n, 'Camera3D', {})
		}
		'sun' {
			e.add_comp(mut n, 'Transform3D', {
				'position': val_v3(0, 6, 0)
			})
			e.add_comp(mut n, 'DirectionalLight3D', {})
		}
		'point3d' {
			e.add_comp(mut n, 'Transform3D', {
				'position': val_v3(0, 2, 0)
			})
			e.add_comp(mut n, 'PointLight3D', {})
		}
		'env3d' {
			e.add_comp(mut n, 'Environment3D', {})
		}
		'particles3d' {
			e.add_comp(mut n, 'Transform3D', {})
			e.add_comp(mut n, 'Particles3D', {
				'preset': val_str('fire')
			})
		}
		'trail3d' {
			e.add_comp(mut n, 'Transform3D', {})
			e.add_comp(mut n, 'Trail3D', {})
		}
		'audio' {
			e.add_comp(mut n, 'AudioSource', {})
		}
		else {
			if kind.starts_with('mesh:') {
				mesh := kind.all_after(':')
				mut tf := map[string]serialize.Value{}
				if mesh == 'plane' {
					tf['scale'] = val_v3(4, 1, 4)
				} else {
					tf['position'] = val_v3(0, if mesh == 'capsule' { 1.0 } else { 0.5 }, 0)
				}
				e.add_comp(mut n, 'Transform3D', tf)
				e.add_comp(mut n, 'MeshRenderer3D', {
					'mesh':   val_str(mesh)
					'shadow': serialize.Value(mesh != 'plane')
				})
			}
		}
	}
	// place it where the view looks: the 2D view's center, the 3D view's pivot (on the ground for meshes)
	if is_3d {
		if mut t := n.get_component[render3d.Transform3D]() {
			ground := core.vec3(e.cam3.target.x, 0, e.cam3.target.z)
			at := ground + t.position
			t.position = render3d.world_matrix(parent).inverse().transform_point(at)
		}
	} else if !is_ui && kind != 'lighting' && kind != 'navmap' {
		if e.mode == .d2 {
			n.set_world_position(e.cam)
		}
	}
	e.doc.select(n)
	e.doc.collapse_undo(depth)
	e.collapsed.delete(e.doc.rel_path(parent))
	e.set_status('created ${label}', false)
}

fn create_label(kind string) string {
	for ce in create_entries {
		if ce.kind == kind {
			return ce.label.all_before(' (')
		}
	}
	return 'Node'
}
