# API reference

This section lists the main public types and functions of each module. Signatures are shortened: the parameters are named, and the return type follows `->`. Use `v doc velo.<module>` (or the source files linked from each page) for the complete list.

Modules are imported as `velo.<name>` inside the engine, and as `<name>` in a game project that uses the `velo` module. Examples in these pages use the short form.

| Module | Page | Contents |
|---|---|---|
| `core` | [core.md](core.md) | Node, Component, Scene, Input, Store, Locale, Timer, Tween, Camera, lighting, AI, math |
| `app` | [app.md](app.md) | `app.new`, `Config`, the game loop |
| `assets` | [assets.md](assets.md) | `AssetDatabase`, `AssetRef`, `.meta`, asset types |
| `serialize` | [serialize.md](serialize.md) | `.scene` parser, `Registry`, `SceneLoader`, values |
| `render` | [render.md](render.md) | Sprites, labels, UI, particles, tile maps, animators |
| `audio` | [audio.md](audio.md) | `AudioSource`, `Mixer`, decoding |
| `physics` | [physics.md](physics.md) | `PhysicsWorld`, bodies, colliders, joints, queries |
| `kine2d` | [kine2d.md](kine2d.md) | `Kine2D` component, skeleton data, Spine 4.2 |
| `model3d` | [model3d.md](model3d.md) | `Model`, FBX import, `Pose` and `Clip` |
| `render3d` | [render3d.md](render3d.md) | 3D components and `install` |
| `scenedoc` | [scenedoc.md](scenedoc.md) | `Document`: editing model, undo and redo, prefab rules |
| `editor` | [editor.md](editor.md) | `editor.new` and `Editor` |
| `velo` CLI | [velo-cli.md](velo-cli.md) | Commands and options of the `velo` tool |

## Conventions

- Positions and sizes in 2D are `core.Vec2` in screen units. In 3D they are `core.Vec3` in meters.
- Colors are `core.Color` (`core.rgba(r, g, b, a)`), with components 0..255.
- Asset references are `assets.AssetRef[T]`, created from an ID with `assets.ref[T](id)`.
- Functions that can fail return `!T` (error) or `?T` (none). Use `or {}` or `!` to handle them.
- Methods that change a node use `mut`. Read-only access uses `&`.
- Components are registered with `game.register[T]()` (or `registry.register[T]()`) before loading any scene that uses them.
