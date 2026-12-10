# `velo` CLI

The `velo` command creates, runs, checks and packages projects. Install it as described in [Getting started](../getting-started.md).

## Commands

| Command | Description |
|---|---|
| `velo new <name>` | Create a project folder with `velo.toml` and `assets/` |
| `velo run [target]` | Build and run. Without a target, runs on desktop. |
| `velo build [target]` | Build and package for a target |
| `velo editor` | Open the scene editor for the project |
| `velo assets [args]` | Asset tool: `list`, `check`, `unused`, `users` (see [Assets](../guide/assets.md)) |
| `velo atlas [dir]` | Mark a folder with `atlas.toml`, or pack it (see [Assets](../guide/assets.md)) |
| `velo optimize [paths]` | Rewrite PNGs in place. `-n` dry run; `--lossless`; `--min-psnr <dB>` |
| `velo deps` | Download the third-party sources (Box2D) |
| `velo doctor` | Show which targets can be built and what is missing |
| `velo home` | Print the engine directory |

## Targets

| Target | Description |
|---|---|
| `desktop` | Default for `build` and `run` |
| `android` | Android APK or App Bundle (`--aab`) |
| `ios` | iOS device build |
| `ios-sim` | iOS Simulator (run only) |
| `web` | Emscripten (WebAssembly) |
| `webgl` | JavaScript and WebGL |

## Common options

| Option | Description |
|---|---|
| `--release`, `-prod` | Release build (optimized) |
| `--debug` | Debug build, no `-prod` |
| `-o <dir>` | Output directory |
| `--zip` | Also create a zip (desktop) |
| `--aab` | Android App Bundle |
| `--map` | Keep a source map (WebGL) |
| `--optimize` | With `run`: ship optimized PNGs |
| `--no-optimize` | With `build`: ship original PNGs |
| `--device <id>` | Device to run on (`auto` by default) |

Environment variables: `VELO_HOME` overrides the engine directory. `VAB_KS_PASS` and `VAB_KS_ALIAS_PASS` provide the Android keystore passwords. `VELO_NO_OPEN=1` stops `velo run webgl` from opening a browser.

## Project settings

See [Platforms](../platforms/README.md#common-velotoml-settings) for `velo.toml`.
