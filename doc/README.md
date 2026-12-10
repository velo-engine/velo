# Velo Engine Documentation

Velo is a game engine written in [V](https://vlang.io). It uses a **Node + Component** architecture (similar to Unity or Cocos Creator), with a simpler Scene/Prefab model and strict asset management. It targets desktop, Android, iOS, the web (Emscripten and WebGL) and includes a built-in scene/prefab editor.

Start with [Getting started](getting-started.md) if you are new to the engine.

## Contents

| Section | What is in it |
|---|---|
| [Getting started](getting-started.md) | Requirements, installing the `velo` CLI, creating and running a project |
| [Architecture](architecture.md) | Module layout and dependency order |
| [Guides](guide/README.md) | Core concepts: components, scenes, input, localization, debugging, timers, prefabs, cameras, assets, audio |
| [2D](2d/README.md) | Sprites, shaders, UI, particles, lighting, tile maps, 2D animation, physics, path finding and AI |
| [3D](3d/README.md) | The 3D renderer, its components, models and skinned animation |
| [Editor](editor/README.md) | The scene/prefab editor: layout, gizmos, prefab rules, tile painting |
| [Platforms](platforms/README.md) | Building and running for desktop, Android, iOS, the web (Emscripten) and WebGL |
| [Modules](modules/README.md) | Official add-on modules for mobile: AdMob, in-app rating, Facebook share, game services, locale |
| [API reference](api/README.md) | Public types and functions, grouped by module |
| [Limitations and roadmap](limitations.md) | Known limitations and features not yet available |

## Conventions used in these docs

- Code samples in `.scene` syntax show the file format; code samples in `v` are Velo API calls.
- Units: positions and sizes are in **screen units** (pixels of the design resolution) in 2D; **meters** in 3D. Angles are in degrees.
- Colors are written as `[r, g, b, a]` (0-255) in `.scene` files and `core.rgba(...)` in code.
- Every guide ends with a **Limitations** section where it applies.
