# Editor

The Velo editor edits scenes and prefabs. It is built into your game, so the same components are available in both.

```bash
v run examples/demo --editor      # from the repository
velo editor                       # from a project
```

## Enabling the editor in a game

The editor is compiled **together with** the game's components, because V does not load code at runtime. The game only needs a flag:

```v
if '--editor' in os.args {
	mut ed := editor.new(assets_dir: assets_dir, scene: 'scenes/main.scene')!
	register_components(mut ed.registry)   // same registration function as the game
	ed.run()
	return
}
```

## Layout

| Area | What it does |
|---|---|
| **Hierarchy** | Select, add, duplicate, delete and reorder nodes. Drag and drop to reparent; drop on the top or bottom edge of a row to insert before or after. Prefab instances are shown in blue. |
| **Scene view** | Click to select (a Sprite or UITransform rectangle). Clicking a child of a prefab selects the instance root. Drag the body to move freely. Right or middle mouse, or Alt+drag, pans. Mouse wheel zooms. **F** frames all. |
| **Inspector** | Generated from the component registry, so no editor code is needed per component. Fields overridden relative to the prefab are highlighted in yellow. String fields with fixed values (tagged `@[choices: 'a|b']`, such as `draw_mode`, `align`, `body_type`) show one button per value. A sliced or tiled Sprite shows draggable 9-slice border lines. You can add and remove components, assign assets, "Create prefab from this node", "Unpack prefab" and "Open prefab". |
| **Assets** | Double-click a scene or prefab to open it. Drag prefabs or images into the scene view or the Hierarchy. An image becomes a node with a `Sprite`. |
| **Toolbar** | New, Save (Ctrl/Cmd+S), Save as (Ctrl+Shift+S), Undo and Redo (Ctrl+Z, Ctrl+Y), Play and Stop (Ctrl+P) |

## Gizmos and shortcuts

| Key | Tool | Use |
|---|---|---|
| **W** | Move | Drag an arrow to move along one axis, or the square to move freely |
| **E** | Rotate | Drag the ring |
| **R** | Scale | Drag a box to scale one axis; the center box scales uniformly |
| **Y** | Anchor | Drag the pivot circle to move a Sprite's anchor, or click one of the 9 dots on its corners, edges and center. The sprite and its children stay in place; only the pivot used by rotate and scale moves. |
| **U** | Size | Drag a corner or edge handle to resize a UITransform or a Sprite's `size`. The opposite side stays put. |
| **T** | Toggle | Switch between local and global move axes |

Shift snaps: 10 px for moves, 15° for rotation, 0.1 for scale, and 10 for sizes. Esc cancels a drag. Each drag is one undo step. The tools are also available as toolbar buttons.

## Prefabs

- Input fields use `.scene` syntax: numbers, `"strings"`, `[255, 200, 0, 255]`. Asset fields accept a path or an ID and check the asset kind.
- Parts owned by the source prefab can have their values edited, but not deleted, renamed, moved or stripped of components. Adding nodes and components to an instance is allowed.
- Saving writes only what differs from the prefab. Opening a prefab variant and saving it keeps `from`.
- **Hot reload:** editing a prefab in another editor or a text editor updates every instance in the open scene and keeps unsaved overrides.

## Play mode

**Play** builds a separate scene from the current editing state. While playing, the mouse wheel over the scene view is also sent to the game. Every change made during Play is discarded on Stop.

## Particles and tiles in the editor

- A selected ParticleSystem shows every preset as a button, with a live preview. See [2D particles](../2d/particles.md).
- A selected TileMap can be painted with the Paint, Erase, Fill and Pick tools. See [2D tile maps](../2d/tilemaps.md).

## Architecture

All editing logic lives in `scenedoc.Document`, which has no graphics dependency and is unit tested. The `editor/` package is only the UI.

## Limitations

- No copy and paste between scenes.
- No multi-selection.
- No save prompt when closing the window.
- No per-field "Revert" to the prefab value.
- The scene view shows the world without the camera, and it does not draw lights or the 3D world. Play shows them.
- `Widget` and `Layout` run in the game's update, so the scene view shows their saved positions until you press Play.
- The editor is desktop only.
