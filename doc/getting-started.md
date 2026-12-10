# Getting started

This page covers what you need installed, how to run the demos, and how to create your first project.

## Requirements

- **V 0.5.2** or newer (tested with release and master). Install V from [vlang.io](https://vlang.io).
- Graphics use V's built-in `gg` module, which runs on sokol: Metal on macOS, Direct3D 11 on Windows, OpenGL on Linux. Nothing else is needed for desktop.
- **Optional:** the `physics` module (used by the demo) needs [Box2D](https://box2d.org) v3.1+ as a system library:
  - macOS: `brew install box2d`
  - Other systems: build Box2D from source, or run `velo deps` and build with `-d box2d_source`, which compiles Box2D into the game. Mobile builds always do this.

## Run the examples

From the repository root:

```bash
v run examples/demo            # coin collector demo: title screen, arrows/WASD, R more coins, P pause, M menu, Esc quits
v run examples/demo --editor   # scene/prefab editor (see editor/README.md)
v run examples/kine2d          # skeletal animations exported from the Kine2D editor
v run examples/demo3d          # 3D: an FBX character, other characters, particles and lights
v run examples/ui              # UI components and navigation
v run examples/lights          # 2D lighting
v run examples/bench           # sprite batching benchmark
v test tests/                  # unit tests for core, assets, serialize, scenedoc, physics (no GPU needed)
v run tools/assetdb.v examples/demo/assets list
```

## Install the `velo` CLI

The `velo` command builds, runs and packages projects. Build it once and put it on your `PATH`:

```bash
v -o ~/.local/bin/velo tools/velo
```

On Windows (PowerShell), build `velo.exe` into a directory on your `PATH`:

```powershell
$bin = Join-Path $env:USERPROFILE ".local\bin"
New-Item -ItemType Directory -Force -Path $bin | Out-Null
v -o "$bin\velo.exe" tools\velo

$env:PATH = "$bin;$env:PATH"
[Environment]::SetEnvironmentVariable(
    'PATH',
    "$bin;$([Environment]::GetEnvironmentVariable('PATH', 'User'))",
    'User'
)

velo --help
```

Open a new terminal if `velo` is not found. You can also build straight into a directory that is already on `PATH`, for example `v -o C:\Tools\velo.exe tools\velo`.

`velo` runs V with `-path "@vlib|<parent of the repo>|@vmodules"`, so projects find `velo.*` without symlinks or copies. **The repository directory must therefore be named `velo`.** The engine location is baked in when `velo` is built; set `VELO_HOME` to override it.

## Create a project

```bash
velo new mygame && cd mygame
velo editor          # open the scene editor
velo run             # run on desktop
velo run ios-sim     # iOS Simulator (see platforms/android-ios.md)
velo run android     # Android device or emulator
velo run web         # browser, Emscripten build (see platforms/web.md)
velo run webgl       # browser, JavaScript/WebGL build (see platforms/webgl.md)
```

Run `velo doctor` at any time to see which targets this machine can build and what is missing.

A new project has this layout:

```
mygame/
  velo.toml          app settings (name, id, version, icon, build options)
  assets/            scenes, prefabs, sprites, sounds, shaders, locales (each with a .meta file)
  *.v                game code
```

See [platforms/desktop.md](platforms/desktop.md) for shipping a desktop build and [guide/assets.md](guide/assets.md) for how assets work.

## Next steps

1. Read [Architecture](architecture.md) for the module layout.
2. Read [Writing components](guide/components.md) and [Scenes and saved data](guide/scenes-and-saves.md).
3. Open the demo in the editor (`v run examples/demo --editor`) and inspect `examples/demo/assets/scenes/main.scene`.
