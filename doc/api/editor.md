# `editor`

The editor UI. It is built into the game together with its components. See [Editor](../editor/README.md) for usage.

## Usage

```v
if '--editor' in os.args {
	mut ed := editor.new(assets_dir: assets_dir, scene: 'scenes/main.scene')!
	register_components(mut ed.registry)   // the same registration function as the game
	ed.run()
	return
}
```

| Function | Description |
|---|---|
| `editor.new(cfg Config) !&Editor` | Create the editor for a project |
| `ed.run()` | Open the window and run until it closes |
| `ed.registry` | The component registry (add the game's components here) |

## Config

| Field | Description |
|---|---|
| `assets_dir` | The project's assets folder |
| `scene` | The scene to open at start |

The editor edits documents through `scenedoc.Document`. See [scenedoc](scenedoc.md).
