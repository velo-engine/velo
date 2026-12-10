module editor

import gg
import sokol.sgl
import time
import velo.core
import velo.assets
import velo.serialize
import velo.render
import velo.audio
import velo.scenedoc
import velo.render3d

// Scene/prefab editor: Hierarchy + Scene view (2D or 3D) + Inspector + Assets, with test runs (Play) right inside
// the editor. The 3D components of velo.render3d are registered too, so 3D scenes are edited in a 3D view.
//
//   mut ed := editor.new(assets_dir: 'assets', scene: 'scenes/main.scene')!
//   ed.register[PlayerController]()      // game component, same as app.register
//   ed.run()
//
// The editor must be compiled together with the game's components (V does not load code at runtime),
// so the simplest approach is to give the game program an `--editor` flag (see examples/demo/main.v).
pub struct Config {
pub:
	title       string = 'Velo Editor'
	width       int    = 1440
	height      int    = 860
	assets_dir  string = 'assets'
	scene       string // scene/prefab opened at startup ('' = empty scene)
	game_width  int = 960 // game screen frame drawn in the scene view
	game_height int = 540
}

enum Modal {
	none
	save_as
	make_prefab
	new_node
	rename
	confirm_discard
}

// Action waiting for the user to confirm discarding unsaved changes.
enum PendingAction {
	none
	open_asset
	new_doc
}

enum DragKind {
	none
	move_node // dragging a node in the scene view
	pan       // dragging the view
	hier_node // dragging a node in the hierarchy
	asset     // dragging an asset from the Assets panel
	gizmo     // dragging a move/rotate/scale gizmo handle
	paint     // painting tiles on a TileMap (see tilemap.v)
	slice     // dragging a 9-slice border line in the Inspector (see sprite.v)
	gizmo3    // dragging a 3D gizmo handle (see view3d.v)
	orbit     // turning the 3D view around its pivot
	pan3      // moving the 3D view's pivot
	split     // dragging a border between panels (see layout.v)
	color     // dragging a slider of the color picker (see colorpick.v)
}

@[heap]
pub struct Editor {
pub mut:
	cfg      Config
	db       &assets.AssetDatabase
	registry &serialize.Registry
	loader   &serialize.SceneLoader
	// Save data while playing: kept in memory for the editor session (the game's real save file is not touched).
	play_store   &core.Store = &core.Store{}
	play_editing bool // last frame, a text field in the game had the keyboard
	doc          &scenedoc.Document = unsafe { nil }
mut:
	ctx      &gg.Context      = unsafe { nil }
	renderer &render.Renderer = unsafe { nil }
	ui       Ui
	// scene view
	view_rect Rect
	cam       core.Vec2
	zoom      f32 = 1
	// drag and drop
	drag           DragKind
	drag_node      &core.Node = unsafe { nil }
	drag_start     core.Vec2
	drag_offset    core.Vec2
	drag_active    bool // dragged past the threshold (avoids recording undo on a plain click)
	drag_asset     string
	drop_indicator Rect
	// transform gizmo (see gizmo.v)
	tool               GizmoTool
	tool_local         bool // move axes follow the node's rotation
	gizmo_handle       GizmoHandle
	gizmo_origin       core.Vec2 // node position on screen when the drag started
	gizmo_ax           core.Vec2 // gizmo axes when the drag started
	gizmo_ay           core.Vec2
	gizmo_start_pos    core.Vec2 // world position
	gizmo_start_local  core.Vec2 // local position (restored on cancel)
	gizmo_start_rot    f32
	gizmo_start_scale  core.Vec2
	gizmo_start_angle  f32 // radians, mouse angle around the node
	gizmo_last_angle   f32
	gizmo_turn         f32 // accumulated rotation (radians)
	gizmo_ratio        f32 = 1 // current scale factor
	gizmo_start_world  core.Affine2 // node's world matrix when the drag started
	gizmo_start_anchor core.Vec2    // Sprite anchor when the drag started
	gizmo_child_world  []core.Vec2  // children kept in place while the anchor moves
	gizmo_child_local  []core.Vec2  // restored on cancel
	gizmo_start_rect   render.Rect  // Size tool: the rectangle (node space) when the drag started
	gizmo_start_size   core.Vec2    // restored on cancel
	gizmo_edge         []int = [0, 0] // Size tool: dragged side per axis (-1 / 0 / 1)
	// tile painting (see tilemap.v)
	tile_tool  TileTool
	tile_brush int
	tile_last  []int // cell painted last during a stroke: [col, row]
	// 9-slice border editing (see sprite.v)
	slice_edge   int       // border being dragged: 0 left, 1 top, 2 right, 3 bottom
	slice_origin core.Vec2 // screen position of the preview frame's top-left corner
	slice_k      f32       // preview scale (screen pixels per texture pixel)
	// 3D view (see view3d.v)
	mode      ViewMode
	r3d       &render3d.Renderer3D = unsafe { nil }
	cam3      OrbitCamera
	cam3d     &render3d.Camera3D = &render3d.Camera3D{}
	vp3       core.Mat4 = core.Mat4.identity() // world -> clip space of the 3D view this frame
	vp3_rect  Rect
	eye3      core.Vec3
	g3        Gizmo3
	pass3     Pass3 // what end_frame_pass draws in 3D this frame
	keys_held map[int]bool
	flying    bool // W A S D moved the 3D camera while the right button was held: no tool shortcut
	show_grid bool = true
	lights_2d bool = true // preview core.Lighting + Light2D in the 2D view
	// layout (see layout.v)
	left_w     f32 = 280
	right_w    f32 = 360
	hier_frac  f32 = 0.58
	split_kind int // 0 left column, 1 right column, 2 hierarchy / assets
	view_bar   Rect
	// popup menus (see menus.v)
	menu MenuState
	// color picker (see colorpick.v)
	picker ColorPicker
	// panel
	hier_filter    string
	asset_filter   string
	insp_closed    map[string]bool // inspector sections folded, by component name
	collapsed      map[string]bool // keyed by node path (survives undo)
	hier_rows      []HierRow
	hier_list      Rect
	add_menu_at    core.Vec2
	hier_scroll    f32
	insp_scroll    f32
	asset_scroll   f32
	selected_asset string
	add_menu_open  bool
	// dropdown list (choices, asset picker) — see panels.v
	dd_open   bool
	dd_id     string
	dd_anchor Rect
	dd_labels []string
	dd_values []string
	dd_cur    string
	dd_scroll f32
	dd_node   &core.Node = unsafe { nil }
	dd_comp   int
	dd_field  string
	// number field scrubbing (drag to change the value)
	scrub_id     string
	scrub_x      f32
	scrub_start  f64
	scrub_moved  bool
	scrub_target EditTarget
	// dialogs
	modal         Modal
	modal_message string
	pending       PendingAction
	pending_asset string
	status        string
	status_error  bool
	status_time   i64
	// play mode
	play          &core.Scene = unsafe { nil }
	play_input    &core.Input = unsafe { nil }
	play_selected &core.Node  = unsafe { nil }
	// timing
	last_ticks   i64
	reload_timer f32
}

// new opens the AssetDatabase and registers the engine's built-in components.
pub fn new(cfg Config) !&Editor {
	mut db := assets.open(cfg.assets_dir)!
	mut reg := serialize.new_registry()
	render.register_builtins(mut reg)
	audio.register_builtins(mut reg)
	render3d.register_builtins(mut reg)
	return &Editor{
		cfg:        cfg
		db:         db
		registry:   reg
		loader:     serialize.new_loader(reg, db)
		play_input: &core.Input{}
	}
}

// register registers a game component so the editor can create/edit/save it.
pub fn (mut e Editor) register[T]() {
	e.registry.register[T]()
}

pub fn (mut e Editor) run() {
	e.ctx = gg.new_context(
		bg_color:     c_bg
		width:        e.cfg.width
		height:       e.cfg.height
		window_title: e.cfg.title
		init_fn:      on_init
		frame_fn:     on_frame
		event_fn:     on_event
		cleanup_fn:   on_cleanup
		user_data:    e
	)
	e.ui.ctx = e.ctx
	e.ctx.run()
}

fn on_init(mut e Editor) {
	e.renderer = render.new_renderer(e.ctx, e.db)
	e.renderer.show_shapes = true
	e.r3d = render3d.new_renderer(e.db)
	audio.start() // sounds play while playing the scene
	if e.cfg.scene != '' {
		e.open_doc(e.cfg.scene)
	}
	if e.doc == unsafe { nil } {
		e.doc = scenedoc.new_empty(mut e.loader, 'Scene')
	}
	e.frame_all()
	e.frame_all3()
	e.last_ticks = time.ticks()
}

fn on_cleanup(mut _ Editor) {
	audio.shutdown()
}

// ---------- Loop ----------

fn on_frame(mut e Editor) {
	now := time.ticks()
	mut dt := f32(now - e.last_ticks) / 1000.0
	e.last_ticks = now
	if dt > 0.1 {
		dt = 0.1
	}
	size := gg.window_size()
	e.ui.win_w = f32(size.width)
	e.ui.win_h = f32(size.height)

	// Clicking outside the field being edited = commit the value, BEFORE any other widget handles the click.
	if e.ui.pressed && e.ui.focus != '' && !e.ui.focus_rect.has(e.ui.mouse) {
		e.commit_edit()
	}

	if e.play != unsafe { nil } {
		e.play.update(dt)
		e.play_editing = e.play_input.text_editing // a text field has the keys: Esc goes to it, not Stop
		e.play_input.end_frame()
		e.change_play_scene()
		audio.pump()
	} else if e.doc != unsafe { nil } {
		preview_tree(mut e.doc.scene.root, dt)
		// the scene is not updated while editing: advance its clocks so shader effects (TIME) animate
		e.doc.scene.time += dt
		e.doc.scene.real_time += dt
	}
	e.fly3(dt)

	e.ctx.begin()
	// sokol_gl's default pipeline writes depth, which would hide the 3D pass under the panels' fills: draw the
	// whole 2D UI with the alpha pipeline (no depth writes) instead
	sgl.load_pipeline(e.ctx.pipeline.alpha)
	render.use_world_layer()
	e.pass3 = Pass3{}
	e.ui.layer = 0
	e.ui.modal = e.modal != .none
	e.ui.reset_clip()
	e.layout_and_draw()
	e.ui.reset_clip()
	e.end_frame_pass()

	e.finish_drag()
	e.ui.end_frame()

	e.reload_timer += dt
	if e.reload_timer >= 0.5 {
		e.reload_timer = 0
		e.poll_assets()
	}
}

// preview_tree animates the edited scene's render.Previewable components (particles) while not playing, and
// keeps the 3D ones drawable: models load, 3D particles run (their update changes no saved field).
fn preview_tree(mut n core.Node, dt f32) {
	if !n.active {
		return
	}
	for mut c in n.components {
		if !c.enabled {
			continue
		}
		if mut c is render.Previewable {
			c.preview(dt)
		} else if mut c is render3d.Particles3D {
			c.update(dt)
		} else if mut c is render3d.MeshRenderer3D {
			c.update(dt)
		} else if mut c is render3d.SkinnedModel3D {
			if c.data == unsafe { nil } {
				c.update(0) // loads the model and poses it
			}
		}
	}
	for mut ch in n.children {
		preview_tree(mut ch, dt)
	}
}

fn (mut e Editor) poll_assets() {
	events, rebuilt := e.doc.poll()
	for ev in events {
		e.renderer.on_asset_event(ev)
		if ev.kind in [.unloaded, .removed] {
			mut m := audio.mixer()
			m.forget(ev.id)
		}
		if ev.kind != .unloaded {
			println('[editor] ${ev.kind}: ${ev.path}')
		}
	}
	if rebuilt {
		e.ui.unfocus()
		e.set_status('reloaded because the file changed on disk', false)
	}
}

// ---------- Events ----------

fn on_event(ev &gg.Event, mut e Editor) {
	e.ui.mods = ev.modifiers
	match ev.typ {
		.mouse_move {
			e.ui.mouse = core.vec2(ev.mouse_x, ev.mouse_y) // gg already divides by the dpi scale
			if e.play != unsafe { nil } {
				e.play_input.mouse = e.screen_to_world(e.ui.mouse)
			}
		}
		.mouse_down {
			// a press may arrive without a preceding move (tablet, touch, remote input): use its own position
			e.ui.mouse = core.vec2(ev.mouse_x, ev.mouse_y)
			e.ui.on_mouse_down(ev.mouse_button)
			if e.play != unsafe { nil } && e.view_rect.has(e.ui.mouse) && ev.mouse_button == .left {
				e.play_input.mouse_press()
			}
		}
		.mouse_up {
			e.ui.on_mouse_up(ev.mouse_button)
			if e.play != unsafe { nil } && ev.mouse_button == .left {
				e.play_input.mouse_release()
			}
		}
		.mouse_scroll {
			e.ui.scroll += ev.scroll_y
			if e.play != unsafe { nil } && e.view_rect.has(e.ui.mouse) {
				e.play_input.mouse_scroll(ev.scroll_x, ev.scroll_y)
			}
		}
		.char {
			if e.ui.focus != '' {
				e.ui.on_char(ev.char_code)
			} else if e.menu.open {
				e.menu_char(ev.char_code)
			} else if e.play != unsafe { nil } {
				e.play_input.type_char(ev.char_code)
			}
		}
		.key_down {
			e.keys_held[int(ev.key_code)] = true
			if ev.key_repeat && e.play != unsafe { nil } && e.ui.focus == '' {
				e.play_input.key_repeat(int(ev.key_code))
			} else {
				e.on_key_down(ev.key_code)
			}
		}
		.key_up {
			e.keys_held[int(ev.key_code)] = false
			if e.play != unsafe { nil } {
				e.play_input.key_up(int(ev.key_code))
			}
		}
		else {}
	}
}

fn (mut e Editor) on_key_down(key gg.KeyCode) {
	// The focused input field receives keys first.
	if e.ui.focus != '' {
		match e.ui.on_key(key) {
			'commit' { e.commit_edit() }
			'cancel' { e.ui.unfocus() }
			else {}
		}

		if !e.ui.ctrl() {
			return
		}
	}
	if e.modal != .none {
		if key == .escape {
			e.close_modal()
		}
		return
	}
	if e.menu.open {
		if key == .escape {
			e.close_menu()
		} else {
			e.menu_key(key)
		}
		return
	}
	if e.play != unsafe { nil } {
		if (key == .escape && !e.play_editing) || (e.ui.ctrl() && key == .p) {
			e.stop_play()
			return
		}
		e.play_input.key_down(int(key))
		return
	}
	if e.ui.ctrl() {
		match key {
			.s {
				if e.ui.shift() {
					e.ask_save_as()
				} else {
					e.save()
				}
			}
			.z {
				if e.ui.shift() {
					e.redo()
				} else {
					e.undo()
				}
			}
			.y {
				e.redo()
			}
			.d {
				e.duplicate_selected()
			}
			.n {
				e.request(.new_doc, '')
			}
			.p {
				e.start_play()
			}
			else {}
		}

		return
	}
	// right mouse held in the 3D view: W A S D Q E fly the camera (see fly3)
	if e.mode == .d3 && e.ui.right_down && e.view_rect.has(e.ui.mouse)
		&& key in [.w, .a, .s, .d, .q, .e] {
		return
	}
	if e.ui.alt() && key in [.up, .down] {
		e.move_selected(if key == .up { -1 } else { 1 })
		return
	}
	match key {
		.delete, .backspace {
			e.delete_selected()
		}
		.f {
			if e.mode == .d3 {
				e.frame_selected3()
			} else {
				e.frame_selected()
			}
		}
		.escape {
			if e.cancel_transform_drag() {
			} else if e.tile_tool != .none {
				e.set_tile_tool(.none)
			} else {
				e.add_menu_open = false
				e.dd_open = false
				e.picker.open = false
			}
		}
		.b {
			e.set_tile_tool(.paint)
		}
		.x {
			e.set_tile_tool(.erase)
		}
		.g {
			e.set_tile_tool(.fill)
		}
		.i {
			e.set_tile_tool(.pick)
		}
		.w {
			e.set_tool(.move)
		}
		.e {
			e.set_tool(.rotate)
		}
		.r {
			e.set_tool(.scale)
		}
		.y {
			if e.mode == .d2 {
				e.set_tool(.anchor)
			}
		}
		.u {
			if e.mode == .d2 {
				e.set_tool(.size)
			}
		}
		.f2 {
			e.rename_selected()
		}
		.t {
			e.tool_local = !e.tool_local
			e.set_status(if e.tool_local { 'local axes' } else { 'global axes' }, false)
		}
		.left, .right, .up, .down {
			if e.mode == .d2 {
				e.nudge(key)
			}
		}
		else {}
	}
}

// ---------- Actions ----------

fn (mut e Editor) set_status(msg string, is_error bool) {
	e.status = msg
	e.status_error = is_error
	e.status_time = time.ticks()
	if is_error {
		eprintln('[editor] ${msg}')
	}
}

fn (mut e Editor) report(err IError) {
	e.set_status(err.msg(), true)
}

fn (mut e Editor) open_doc(key string) {
	mut next := scenedoc.open(mut e.loader, key) or {
		e.report(err)
		return
	}
	if e.doc != unsafe { nil } {
		e.doc.close()
	}
	e.doc = next
	e.ui.unfocus()
	e.collapsed.clear()
	e.hier_scroll = 0
	e.insp_scroll = 0
	e.pick_view_mode()
	e.frame_all()
	e.frame_all3()
	e.set_status('opened ${next.path}', false)
}

// request runs an action that discards unsaved changes — asks first if the document is "dirty".
fn (mut e Editor) request(action PendingAction, asset string) {
	if e.play != unsafe { nil } {
		e.stop_play()
	}
	e.pending = action
	e.pending_asset = asset
	if e.doc.dirty {
		e.modal = .confirm_discard
		e.modal_message = '"${e.doc.path}" has unsaved changes.'
		return
	}
	e.run_pending()
}

fn (mut e Editor) run_pending() {
	match e.pending {
		.open_asset {
			e.open_doc(e.pending_asset)
		}
		.new_doc {
			e.doc.close()
			e.doc = scenedoc.new_empty(mut e.loader, 'Scene')
			e.frame_all()
			e.frame_all3()
			e.set_status('new scene — Ctrl+Shift+S to save', false)
		}
		.none {}
	}

	e.pending = .none
}

fn (mut e Editor) save() {
	if e.doc.path == '' {
		e.ask_save_as()
		return
	}
	e.commit_edit()
	e.doc.save() or {
		e.report(err)
		return
	}
	e.set_status('saved ${e.doc.path}', false)
}

fn (mut e Editor) ask_save_as() {
	e.open_modal(.save_as, if e.doc.path == '' { 'scenes/new.scene' } else { e.doc.path })
}

fn (mut e Editor) undo() {
	e.commit_edit()
	e.doc.undo() or {
		e.report(err)
		return
	}
	e.set_status('undo', false)
}

fn (mut e Editor) redo() {
	e.commit_edit()
	e.doc.redo() or {
		e.report(err)
		return
	}
	e.set_status('redo', false)
}

fn (mut e Editor) add_node() {
	mut parent := if e.doc.has_selection() { e.doc.selected } else { e.doc.scene.root }
	e.doc.add_node(mut parent, 'Node') or {
		e.report(err)
		return
	}
	e.collapsed.delete(e.doc.rel_path(parent))
}

fn (mut e Editor) duplicate_selected() {
	if !e.doc.has_selection() {
		return
	}
	e.doc.duplicate(e.doc.selected) or { e.report(err) }
}

fn (mut e Editor) delete_selected() {
	if !e.doc.has_selection() {
		return
	}
	mut n := e.doc.selected
	e.doc.delete(mut n) or { e.report(err) }
}

fn (mut e Editor) move_selected(delta int) {
	if !e.doc.has_selection() {
		return
	}
	mut n := e.doc.selected
	e.doc.move_sibling(mut n, delta) or { e.report(err) }
}

fn (mut e Editor) nudge(key gg.KeyCode) {
	if !e.doc.has_selection() || voidptr(e.doc.selected) == voidptr(e.doc.scene.root) {
		return
	}
	step := f32(if e.ui.shift() { 10 } else { 1 })
	d := match key {
		.left { core.vec2(-step, 0) }
		.right { core.vec2(step, 0) }
		.up { core.vec2(0, -step) }
		else { core.vec2(0, step) }
	}

	mut n := e.doc.selected
	e.doc.set_node_prop(mut n, 'position', serialize.vec2_value(n.position + d), true) or {
		e.report(err)
	}
}

// add_asset_to_scene: prefab -> instance; texture -> new node with a Sprite (a textured plane in the 3D view);
// 3D model -> new node with a Transform3D and a SkinnedModel3D (a MeshRenderer3D when it has no bones).
// `at` is the world position in the 2D view (if any); add_asset_at's `at3` the point in the 3D world.
fn (mut e Editor) add_asset_to_scene(id string, mut parent core.Node, at ?core.Vec2) {
	e.add_asset_at(id, mut parent, at, none)
}

fn (mut e Editor) add_asset_at(id string, mut parent core.Node, at ?core.Vec2, at3 ?core.Vec3) {
	entry := e.db.entry(id) or { return }
	depth := e.doc.undo_depth()
	name := entry.path.all_after_last('/').all_before_last('.')
	in_3d := e.mode == .d3
	mut n := unsafe { &core.Node(nil) }
	match entry.kind {
		.scene {
			n = e.doc.instantiate_prefab(id, mut parent) or {
				e.report(err)
				return
			}
		}
		.texture {
			n = e.doc.add_node(mut parent, name) or {
				e.report(err)
				return
			}
			if in_3d {
				e.add_comp(mut n, 'Transform3D', {})
				e.add_comp(mut n, 'MeshRenderer3D', {
					'mesh':    serialize.Value('plane')
					'texture': serialize.Value(id)
				})
			} else {
				e.add_comp(mut n, 'Sprite', {
					'texture': serialize.Value(id)
				})
			}
		}
		.model {
			n = e.doc.add_node(mut parent, name) or {
				e.report(err)
				return
			}
			e.add_comp(mut n, 'Transform3D', {})
			e.add_comp(mut n, 'SkinnedModel3D', {
				'model': serialize.Value(id)
			})
			idx := e.comp_index(n, 'SkinnedModel3D')
			if sk := n.get_component[render3d.SkinnedModel3D]() {
				if idx >= 0 && sk.data != unsafe { nil } && sk.data.bones.len == 0
					&& sk.data.clips.len == 0 {
					// a rigid model: drawn by MeshRenderer3D (no skinning, no animator)
					e.doc.remove_component(mut n, idx) or {}
					e.add_comp(mut n, 'MeshRenderer3D', {
						'model': serialize.Value(id)
					})
				}
			}
		}
		else {
			e.set_status('cannot add ${entry.kind} to the scene', true)
			return
		}
	}

	if p := at3 {
		if mut t := n.get_component[render3d.Transform3D]() {
			t.position = render3d.world_matrix(parent).inverse().transform_point(p)
		}
	} else if p := at {
		n.set_world_position(p)
	}
	e.doc.select(n)
	e.doc.collapse_undo(depth) // add node + assign texture/position = one undo step
	e.collapsed.delete(e.doc.rel_path(parent))
	e.set_status('added ${entry.path}', false)
}

// add_comp adds a component (if the node has none of that type) and sets some of its fields; errors go to the
// status bar.
fn (mut e Editor) add_comp(mut n core.Node, name string, fields map[string]serialize.Value) {
	if e.comp_index(n, name) < 0 {
		e.doc.add_component(mut n, name) or {
			e.report(err)
			return
		}
	}
	idx := e.comp_index(n, name)
	if idx < 0 {
		return
	}
	for k, v in fields {
		e.doc.set_field(mut n, idx, k, v) or { e.report(err) }
	}
}

fn (e &Editor) comp_index(n &core.Node, name string) int {
	for i, c in n.components {
		if core.short_type_name(c.type_name()) == name {
			return i
		}
	}
	return -1
}

fn (mut e Editor) start_play() {
	if e.play != unsafe { nil } {
		return
	}
	e.commit_edit()
	mut s := e.doc.play_scene() or {
		e.report(err)
		return
	}
	e.play_input = &core.Input{}
	e.cancel_transform_drag()
	if e.mode == .d3 {
		e.frame_all() // the 3D game draws inside the game frame of the view
	}
	e.setup_play_scene(mut s)
	e.play = s
	e.play_selected = unsafe { nil }
	e.add_menu_open = false
	e.set_status('playing — Esc or the Stop button to return to editing (changes made while playing are not saved)',
		false)
}

fn (mut e Editor) setup_play_scene(mut s core.Scene) {
	s.input = e.play_input
	s.view_size = core.vec2(e.cfg.game_width, e.cfg.game_height)
	s.store = e.play_store
	if s.key == '' {
		s.key = e.doc.asset_id
	}
}

// change_play_scene carries out change_scene while playing (at once, without the fade). Reloading the
// scene being edited plays its current state, unsaved changes included.
fn (mut e Editor) change_play_scene() {
	key := e.play.next_scene
	if key == '' {
		return
	}
	e.play.next_scene = ''
	id := e.db.resolve(key) or { key }
	mut next := if id == e.doc.asset_id && id != '' {
		e.doc.play_scene() or {
			e.report(err)
			return
		}
	} else {
		e.loader.load_scene(key) or {
			e.report(err)
			return
		}
	}
	next.key = id
	e.setup_play_scene(mut next)
	next.take_persistent(mut e.play)
	e.play.unload()
	e.play = next
	e.play_selected = unsafe { nil }
	e.set_status('playing ${e.db.path_of(id) or { key }}', false)
}

fn (mut e Editor) stop_play() {
	if e.play == unsafe { nil } {
		return
	}
	e.play.unload()
	mut m := audio.mixer()
	m.stop_all() // one-shots and music started from code
	audio.pump()
	e.play = unsafe { nil }
	e.play_selected = unsafe { nil }
	e.set_status('stopped', false)
}

// ---------- Input fields: committing values ----------

fn (mut e Editor) commit_edit() {
	if e.ui.focus == '' {
		return
	}
	t := e.ui.target
	text := e.ui.buf.string()
	e.ui.unfocus()
	if t.kind == .prompt {
		e.confirm_modal(text)
		return
	}
	if t.kind == .search {
		e.set_search(t.field, text)
		return
	}
	if t.kind == .none || !e.doc.contains(t.node) {
		return
	}
	e.apply_edit(t, text) or { e.report(err) }
}

fn (mut e Editor) apply_edit(t EditTarget, text string) ! {
	mut n := t.node
	if t.kind == .node_name {
		e.doc.rename(mut n, text)!
		return
	}
	// current value (to merge when only x or y of a Vec2 is edited)
	current := if t.kind == .node_prop {
		node_prop_value(n, t.field)
	} else {
		tname := core.short_type_name(n.components[t.comp].type_name())
		ct := e.registry.get(tname) or { return error('${tname} is not registered') }
		ct.dump(n.components[t.comp])[t.field] or { return error('no field ${t.field}') }
	}
	mut v := match t.value {
		.text { serialize.Value(text) }
		.asset { serialize.Value(text.trim_space()) }
		.number { serialize.Value(parse_number(text)!) }
		.raw { serialize.parse_value_text(text)! }
	}

	if t.part >= 0 {
		mut arr := current as []serialize.Value
		mut parts := arr.clone()
		parts[t.part] = v
		v = serialize.Value(parts)
	}
	if v.to_text() == current.to_text() {
		return
	}
	if t.kind == .node_prop {
		e.doc.set_node_prop(mut n, t.field, v, true)!
	} else if t.field in ['columns', 'rows'] && n.components[t.comp] is render.TileMap {
		// resizing a TileMap keeps every tile at its cell instead of shifting the row-major list
		size := int(v.as_f64()!)
		if size < 1 {
			return error('${t.field} must be at least 1')
		}
		e.doc.checkpoint()!
		if mut tm := n.get_component[render.TileMap]() {
			if t.field == 'columns' {
				tm.resize(size, tm.rows)
			} else {
				tm.resize(tm.columns, size)
			}
		}
	} else {
		e.doc.set_field(mut n, t.comp, t.field, v)!
	}
}

fn parse_number(text string) !f64 {
	v := serialize.parse_value_text(text.trim_space()) or {
		return error('"${text}" is not a number')
	}
	if v is f64 {
		return v
	}
	return error('"${text}" is not a number')
}

fn node_prop_value(n &core.Node, prop string) serialize.Value {
	return match prop {
		'position' { serialize.vec2_value(n.position) }
		'rotation' { serialize.Value(f64(n.rotation)) }
		'z_index' { serialize.Value(f64(n.z_index)) }
		'y_sort' { serialize.Value(n.y_sort) }
		'unscaled_time' { serialize.Value(n.unscaled_time) }
		'persistent' { serialize.Value(n.persistent) }
		'scale' { serialize.vec2_value(n.scale) }
		else { serialize.Value(n.active) }
	}
}

// ---------- Dialogs ----------

fn (mut e Editor) open_modal(kind Modal, initial string) {
	e.commit_edit()
	e.modal = kind
	e.ui.focus_field('prompt', Rect{}, initial, EditTarget{
		kind: .prompt
	})
}

fn (mut e Editor) close_modal() {
	e.modal = .none
	if e.ui.target.kind == .prompt {
		e.ui.unfocus()
	}
}

fn (mut e Editor) confirm_modal(text string) {
	kind := e.modal
	e.modal = .none
	match kind {
		.save_as {
			e.doc.save_as(text) or {
				e.report(err)
				return
			}
			e.set_status('saved ${e.doc.path}', false)
		}
		.make_prefab {
			if !e.doc.has_selection() {
				return
			}
			mut n := e.doc.selected
			e.doc.make_prefab(mut n, text) or {
				e.report(err)
				return
			}
			e.set_status('created prefab ${e.db.path_of(n.prefab_id) or { text }}', false)
		}
		.rename {
			if e.doc.has_selection() && text.trim_space() != '' {
				mut n := e.doc.selected
				e.doc.rename(mut n, text.trim_space()) or { e.report(err) }
			}
		}
		.new_node {
			depth := e.doc.undo_depth()
			e.add_node()
			if e.doc.has_selection() && text.trim_space() != '' {
				mut n := e.doc.selected
				e.doc.rename(mut n, text) or { e.report(err) }
			}
			e.doc.collapse_undo(depth)
		}
		.confirm_discard {
			e.run_pending()
		}
		.none {}
	}
}

fn (mut e Editor) draw_modal() {
	if e.modal == .none {
		return
	}
	e.ui.layer = 1
	e.ui.reset_clip()
	e.ui.fill(Rect{0, 0, e.ui.win_w, e.ui.win_h}, gg.Color{0, 0, 0, 120})
	title := match e.modal {
		.save_as { 'Save scene as (path within the assets directory)' }
		.make_prefab { 'Create prefab from the selected node (new file path)' }
		.new_node { 'New node name' }
		.rename { 'Rename node' }
		.confirm_discard { e.modal_message }
		.none { '' }
	}

	has_input := e.modal != .confirm_discard
	r := Rect{(e.ui.win_w - 460) / 2, (e.ui.win_h - 130) / 2, 460, 130}
	e.ui.fill(r, c_panel)
	e.ui.outline(r, c_accent)
	e.ui.text(r.x + 14, r.y + 14, title, c_text)
	if has_input {
		field := Rect{r.x + 14, r.y + 44, r.w - 28, 26}
		if e.ui.focus != 'prompt' {
			e.ui.focus_field('prompt', field, '', EditTarget{ kind: .prompt })
		}
		e.ui.draw_field('prompt', field, '', c_text, true)
	} else {
		e.ui.text(r.x + 14, r.y + 50, 'Discard these changes?', c_dim)
	}
	ok_label := if has_input { 'OK' } else { 'Discard' }
	if e.ui.button(Rect{r.x + r.w - 214, r.y + r.h - 40, 100, 26}, ok_label, true) {
		if has_input {
			e.commit_edit() // -> confirm_modal
		} else {
			e.confirm_modal('')
		}
	}
	if e.ui.button(Rect{r.x + r.w - 108, r.y + r.h - 40, 94, 26}, 'Cancel', true) {
		e.close_modal()
	}
	e.ui.layer = 0
}

