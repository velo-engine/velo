# `app`

The game loop, window and platform setup.

## `app.new`

```v
mut game := app.new(
	title: 'My Game',
	width: 960, height: 540, scale_mode: 'expand',
	assets_dir: 'assets', scene: 'scenes/main.scene',
)!
game.register[PlayerController]()
game.run()
```

`app.new(config Config) !&App` returns the application.

## `Config` fields

| Field | Default | Description |
|---|---|---|
| `title` | `'Velo Engine'` | Window and app title |
| `width`, `height` | `960`, `540` | Design resolution in screen units |
| `scale_mode` | `'expand'` | `expand`, `fit`, `fill`, `width`, `height` or `none` |
| `window_width`, `window_height` | `0` | Desktop window size at startup (0 = design size) |
| `assets_dir` | `'assets'` | Folder of assets |
| `scene` | `''` | Startup scene (path or asset ID) |
| `background` | dark blue-gray | Clear color |
| `hot_reload` | `true` | Reload assets and scenes when they change (off on phones) |
| `font_path` | `''` | Path to the default `.ttf` |
| `language` | `'en'` | Language when nothing else selects one |
| `debug_tools` | `true` | F1, F2 and the console (turn off in shipped games) |
| `escape_quits` | `true` | Esc quits on desktop |
| `atlas` | `true` | Draw from the atlas pages built by `velo atlas` |
| `app_id` | from title | Name of the save folder. Keep it once the game ships. |
| `save_file` | `''` | Custom save file path |
| `on_scene_loaded` | nil | Callback `fn (mut a App)` after each scene load |

## `App` methods

| Method | Description |
|---|---|
| `a.register[T]()` | Register a component type |
| `a.load_scene(key string) !` | Load a scene by path or ID |
| `a.run()` | Start the loop (returns when the app quits) |
| `a.loading_progress() f32` | Asset loading progress, 0..1 |

Platform helpers: `app.is_mobile() bool`, `app.is_web() bool`, `app.resolve_font_path(configured, assets_dir string) string`.

The loop, in order: read input, update the scene, draw, check for hot reload.
