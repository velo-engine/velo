# Architecture

## Repository layout

```
velo/         repo root = the `velo` module (import velo.core, velo.app, ...)
  core/       Node, Component, Scene, Camera/Canvas, Input, Vec2/Color/Affine2   (no graphics dependency)
  assets/     AssetDatabase: .meta files, stable IDs, AssetRef[T], reference counting, dependency graph, hot reload
  atlas/      prebuilt texture atlases (built by `velo atlas` / `velo build`): packer, page border, manifest
  serialize/  .scene format, parser, reflection, Registry, SceneLoader (prefab + override), writer
  render/     Renderer (gg): draw order, Sprite (+ GLSL effects), SpriteAnimator, Animator, Label, ParticleSystem,
              TileMap, lighting, UI components
  render3d/   3D renderer and components: Transform3D, Camera3D, lights, MeshRenderer3D, SkinnedModel3D, Particles3D
  model3d/    3D model data without a GPU: binary FBX import (mesh, skeleton, skin, clips, textures), primitives
  audio/      AudioSource, Mixer (buses, fades, streaming .ogg), output device (sokol_audio)
  physics/    Box2D v3 bindings: PhysicsWorld, RigidBody, colliders, joints (optional)
  kine2d/     plays Kine2D and Spine 4.2 exports: the Kine2D component (optional)
  app/        game loop, input, hot reload, save data
  scenedoc/   scene/prefab editing model: undo/redo, prefab rules, diff-style saving (no GPU needed)
  editor/     editor UI (gg): Hierarchy, Scene view, Inspector, Assets, toolbar
  serialize/  (see above)
  webgl/      WebGL runtime: the engine ported to TypeScript, used by `velo build webgl`
  tools/      velo CLI (tools/velo), asset tool (tools/assetdb.v), atlas tool, V -> JavaScript translator (tools/v2js)
  examples/   demo, demo3d, kine2d, lights, ui, bench
  tests/      unit tests
  doc/        this documentation
```

## Module dependency order

There are no cycles:

```
assets  <-  core  <-  serialize  <-  render / audio  <-  app
serialize  <-  scenedoc  <-  editor      (the editor also uses render)
serialize  <-  physics
render  <-  kine2d                        (imported by the game only)
render  <-  render3d  <-  model3d
```

`core`, `assets`, `serialize`, `scenedoc`, `physics` and `model3d` do not need a GPU. That is why the tests, the asset tool and server-side code can run them directly.

## Runtime model

- **App** (`app.new`) owns the window, the game loop and the asset database. Each frame it reads input, updates the current scene, draws, and checks for hot reload.
- **Scene** holds a root **Node** tree. It owns the camera, the scene's `store` (saved data), the locale and the profiler.
- **Node** is a named object with a transform (position, rotation, scale) and a list of **Components**.
- **Component** embeds `core.Component`, declares `pub mut` fields, and overrides lifecycle methods (`on_load`, `start`, `update`, `on_destroy`). See [guide/components.md](guide/components.md).
- **Registry** maps component names to types, so `.scene` files can create them. Reflection (`$for field in T.fields`) reads and writes fields, so components need no serialization code.

## Next

- [Writing components](guide/components.md)
- [API reference](api/README.md)
