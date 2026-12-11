# Limitations and roadmap

This page lists what is not available yet, collected from the individual guides. Each guide also has its own **Limitations** section.

## Engine core

- Scene hot reload rebuilds the whole tree, so game state (score, positions) is reset when a scene file is edited.
- No single compressed pack file for shipped assets.
- No code signing or notarization on macOS.
- No Windows `.exe` icon and no installers.
- Asset pruning for shipped builds (assets no scene uses) is not done.
- Engine `[velo]` messages are not shown in the in-game console.

## Input and platforms

- Gamepads need the game to feed their state; no platform backend calls the gamepad API yet.
- No keyboard or gamepad backend for UI navigation on Android and iOS.
- Audio backends on Android and iOS are not verified on real devices.
- Mobile orientation is locked for both platforms (`app.orientation`).

## Editor

- No copy and paste between scenes.
- No multi-selection.
- No save prompt when closing the window.
- No per-field "Revert" to the prefab value.
- The editor is desktop only.

## 2D

- Rich text has no italic, images or links.
- TextInput has no selection, clipboard or IME candidate window.
- No themes or shared styles for UI.
- One camera at a time; no split screen or minimap.
- Lighting has no shadows, normal maps or post-processing.
- Animator state machines switch without cross-fading; no blend trees or layers.
- Tile maps: one layer per TileMap; terrains and collisions only with the orthogonal layout; the editor cannot paint terrains yet.
- Particles: no sub-emitters or collisions.
- Path finding is grid-based only (no navigation meshes or flow fields).
- Physics: no polygon or chain shapes, no prismatic, wheel or mouse joints.

## 3D

- One directional shadow map; point lights cast no shadows. PBR has no image-based lighting.
- One UV set per mesh.
- ASCII FBX is not read. glTF/GLB is read without Draco compression or morph targets.
- The editor scene view does not show the 3D world.

## WebGL runtime

- Not translated: concurrency, C interop, compile-time reflection, `$embed_file`, `asm`, `goto`.
- Missing: 2D lighting, tile terrains and collisions, `Animator`, newer Camera fields and `Parallax`, path finding and AI, newer particle fields, physics joints and continuous collision.
- 3D models: only binary FBX is read; glTF/GLB models are desktop only for now.
- Numbers are JavaScript doubles: `i64` and `u64` lose precision above 2^53.

## Web (Emscripten)

- No `velo.physics`, because Box2D is not built for Emscripten.
- Closures that capture variables should not run every frame (V 0.5.2 issue).
- Runtime-written files are kept in memory and lost on reload.

## Mobile modules

- Check each module's page for verified device coverage.
- Mock mode does not validate store or SDK configuration.
