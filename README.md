# Velo Engine

Velo is a game engine written in [V](https://vlang.io). It uses a **Node + Component** architecture, similar to Unity or Cocos Creator, with a simpler Scene/Prefab model and strict asset management.

- **2D and 3D** worlds, with a 2D UI system, particles, lighting, tile maps, physics (Box2D), audio and animation.
- **Scene/prefab editor** built into the game, with undo and redo, prefab overrides and live previews.
- **Targets:** desktop (macOS, Linux, Windows), Android, iOS and the iOS Simulator, the web (Emscripten or WebGL).
- **Mobile modules** for ads, in-app review, Facebook sharing, leaderboards and locale: see [doc/modules](doc/modules/README.md).

## Quick start

Requires V 0.5.3 or newer (`gg.render`). Run these from the repository root:

```bash
v run examples/demo               # 2D demo: title screen, arrows/WASD, R more coins, P pause, M menu, Esc quits
v run examples/demo --editor      # scene and prefab editor
v run examples/demo3d             # 3D demo: an FBX character, enemies, particles and lights
v test tests/                     # unit tests (no GPU needed)
```

Install the `velo` CLI to create and build projects:

```bash
v -o ~/.local/bin/velo tools/velo
velo new mygame && cd mygame
velo run                          # desktop
velo run android                  # Android device or emulator
velo run ios-sim                  # iOS Simulator (macOS)
velo run web                      # browser (Emscripten)
velo run webgl                    # browser (JavaScript and WebGL)
```

The repository directory must be named `velo`. Windows steps and details are in [doc/getting-started.md](doc/getting-started.md).

## Documentation

All documentation is in [doc/](doc/README.md).

| Section | Contents |
|---|---|
| [Getting started](doc/getting-started.md) | Requirements, installing the CLI, running examples, creating a project |
| [Architecture](doc/architecture.md) | Module layout, dependency order, runtime model |
| [Guides](doc/guide/README.md) | Components, scenes, input, localization, debugging, timers, prefabs, cameras, assets, audio |
| [2D](doc/2d/README.md) | Sprites and shaders, UI, particles, tile maps, lighting, animation, physics, AI |
| [3D](doc/3d/README.md) | 3D components, models and skinned animation |
| [Editor](doc/editor/README.md) | Editor layout, gizmos, prefab rules, Play mode |
| [Platforms](doc/platforms/README.md) | Desktop, Android, iOS, Web (Emscripten), WebGL |
| [Modules](doc/modules/README.md) | Official modules: AdMob, rating, Facebook share, game services, locale |
| [API reference](doc/api/README.md) | Public types and functions, module by module |
| [Limitations](doc/limitations.md) | What is not available yet |

## Mobile modules

These modules live in the [velo-engine](https://github.com/velo-engine) organization. Each one has a mock mode for desktop and tests.

| Module | Purpose | Android | iOS |
|---|---|---|---|
| [`admob`](doc/modules/admob.md) | Rewarded and interstitial ads | Play Services Ads | Google Mobile Ads |
| [`rating`](doc/modules/rating.md) | In-app review and smart prompts | Play In-App Review, store intent | StoreKit |
| [`fbshare`](doc/modules/facebook-share.md) | Share images and text to Facebook | Share intent | Share sheet |
| [`gameservices`](doc/modules/game-services.md) | Leaderboards | Play Games Services v2 | Game Center |
| [`locale`](doc/modules/locale.md) | Device language and translation catalog | Native configuration | Preferred languages |

## Project layout

```
core/        scene graph, components, input, saved data, timers, tweens, camera model
assets/      asset database, .meta files, references, hot reload
serialize/   .scene format, prefabs and overrides, component registry
render/      2D renderer, sprites, UI, particles, tile maps, lighting, animators
render3d/    3D renderer and components
model3d/     FBX and glTF/GLB import, model data (no GPU)
audio/       mixer, sound decoding, AudioSource
physics/     Box2D bindings: bodies, colliders, joints, queries
kine2d/      Kine2D and Spine 4.2 skeletal animation
scenedoc/    editing model for scenes and prefabs (undo, redo, prefab rules)
editor/      editor user interface
app/         game loop, window, platform hooks
tools/       velo CLI, asset tool, atlas and JavaScript translator
webgl/       WebGL runtime (TypeScript) for `velo build webgl`
examples/    demo, demo3d, kine2d, lights, ui, bench
tests/       unit tests
doc/         documentation
```

## Testing

```bash
v test tests/          # engine tests: core, assets, serialize, scenedoc, physics, animation, models
cd webgl && npm test   # WebGL runtime tests
```

## License

MIT, as declared in [v.mod](v.mod).
