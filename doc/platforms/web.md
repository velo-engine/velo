# Web (Emscripten)

```bash
velo build web                 # build/web/index.html + .js + .wasm + .data (upload the folder as is)
velo build web --release       # emcc -O3
velo run web                   # build, serve on http://localhost:8080, and open the browser
```

Requires [Emscripten](https://emscripten.org) (`brew install emscripten` on macOS). `velo doctor` checks it.

The project's `assets/` are preloaded at `/assets`, where `app.new` looks for them in a browser. Hot reload is off.

Browsers have no font files, so text uses the first `.ttf` in `assets/fonts/`. Ship a font that covers your language.

For the JavaScript/WebGL alternative, see [WebGL](webgl.md).

## How it works

Velo works around V 0.5.2 with Emscripten in these ways (see `tools/velo/web.v` and `tools/velo/web/emcc.sh`):

- V compiles through a small `emcc` wrapper. It fixes the `stdin`, `stdout` and `stderr` declarations in the generated C for musl, and it uses a copy of `sokol_app.h` with broken JavaScript operators repaired (`) = >`, `!= =`, `== =`). It drops `gg`'s embedded example font when the V install does not ship it.
- `-sGLOBAL_BASE=65536`: V's `vmemcpy` skips copies from addresses below 64 KiB, where wasm keeps static data.
- Boehm GC is compiled from V's sources, single-threaded. It collects only between frames, from a JavaScript timer (`app/web_gc.h`). WebAssembly locals are invisible to a conservative GC, so collecting inside a frame would free live objects.
- No `-prod` flag, because it crashes V maps on wasm. `--release` only raises the Emscripten optimization level.

## Limitations

- No `velo.physics` yet, because Box2D is not built for Emscripten.
- Avoid closures that capture variables (`fn [x] () {}`) in code that runs every frame. V 0.5.2's closure runtime corrupts the wasm heap.
- Files written at runtime (settings, saves) live in memory and are lost on reload.
