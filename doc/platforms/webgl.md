# WebGL (JavaScript)

The WebGL target runs the game in a browser without Emscripten. The game's V code is **translated to JavaScript** and runs on the engine's TypeScript runtime, which draws with WebGL. Downloads are small: the demo is 187 KB of JavaScript (60 KB gzipped) plus its assets. The page starts immediately. Physics works too.

```bash
velo build webgl                 # build/webgl/index.html + game.<hash>.js + assets/ (upload the folder as is)
velo build webgl --release       # minified, no source map
velo run webgl                   # build, serve on http://localhost:8080, open the browser
```

In dev mode, `velo run webgl` watches the project. Editing a `.v` file triggers a full rebuild; editing an asset only re-syncs it, which is fast. The page reloads itself. A build error is shown on the page until you fix it.

Requires [Node.js](https://nodejs.org). The first build installs [esbuild](https://esbuild.github.io) into `webgl/node_modules`. `velo doctor` checks both. Set `VELO_NO_OPEN=1` to stop `velo run webgl` from opening a browser.

## How it works

- `tools/v2js` (built once into `build/tools/` of the engine) reads the game with the V compiler's own parser and type checker. The game must therefore compile (`v -check .`). It is built with `-d webgl`, so `$if webgl ? { ... }` selects web-only code. Every module of the game becomes one ES module, and engine calls go to the runtime.
- `webgl/runtime/` is the engine ported to TypeScript, with the same names and fields:
  - `core`: nodes, scenes, tweens, timers, input, store
  - `serialize`: the `.scene` parser, prefabs and overrides, registry
  - `assets`, `render` (sprites, sliced and tiled sprites, shader effects, labels, UI, particles, tile maps, batched WebGL with an atlas for text)
  - `audio` (WebAudio), `physics`, `kine2d`
  - `model3d` and `render3d`: the same components and shaders, written in GLSL ES 3.0 and rewritten to GLSL ES 1.0 for WebGL 1
- Scenes, prefabs and `.meta` files are used as they are.
- V and JavaScript meet like this: structs are classes (value structs are copied where V copies them), `?T` is the value or `null`, `!T` errors are exceptions, enums are their names (for example `'quad_out'`), and maps are JavaScript `Map`s. Components list their serializable fields in a generated `static __fields`; this replaces the `$for field in T.fields` reflection used on desktop.
- Assets are downloaded before the game starts. `assets.json` lists them, so loading stays synchronous. FBX models are parsed at that stage too, because their arrays are zlib-compressed and browsers inflate only asynchronously. Sounds are decoded up front.
- The 3D world is anti-aliased with `msaa` samples (`app.new(msaa: ...)`, 4 by default, at most 2 on screens with a pixel ratio of 2 or more; 1 turns it off). This needs WebGL 2. The 2D world and the HUD are drawn without it.
- Text uses the browser's fonts, so any language works. `.ttf` and `.otf` font assets also work.
- Saved data goes to `localStorage`, as with `velo build web`.

## Testing the runtime

```bash
cd webgl && npm test
```

This runs the runtime tests and translates `webgl/tests/lang`, a tour of the V language. Its output must match `v run webgl/tests/lang`. In the browser console, `velo` refers to the running app (`velo.scene`, `velo.input`, ...). Debug builds include a source map.

## Limitations

- Not translated: concurrency (`spawn`, `go`, channels, `lock`), C interop, compile-time reflection (`$for`), `$embed_file`, `asm`, and `goto`. v2js reports where they occur.
- The editor is desktop only.
- Numbers are JavaScript doubles. `i64` and `u64` lose precision above 2^53. Integers wrap only on casts and multiplication.
- Strings count UTF-16 units (`len`, `s[i]`). This matches V for ASCII text.
- Physics uses a smaller solver than Box2D: the same components and contacts, but no joints and no continuous collision.
- Scenes and assets are not hot reloaded in place. `velo run webgl` reloads the page instead.
- Not in the WebGL runtime yet: 2D lighting, tile terrains and tile collisions, the `Animator` state machine, the newer Camera fields and `Parallax`, path finding and AI, and the newer particle fields. Each page in this documentation states its own gaps.
