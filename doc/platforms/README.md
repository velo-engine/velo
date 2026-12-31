# Platforms

| Target | Command | Runtime | Page |
|---|---|---|---|
| Desktop (macOS, Linux, Windows) | `velo build` / `velo run` | Native (gg, sokol) | [desktop.md](desktop.md) |
| Android | `velo build android` / `velo run android` | Native (NativeActivity, vab) | [android-ios.md](android-ios.md) |
| iOS and iOS Simulator | `velo build ios` / `velo run ios-sim` | Native (Xcode) | [android-ios.md](android-ios.md) |
| Web (Emscripten) | `velo build web` / `velo run web` | WebAssembly | [web.md](web.md) |
| Web (WebGL) | `velo build webgl` / `velo run webgl` | JavaScript translated from V, WebGL | [webgl.md](webgl.md) |

Run `velo doctor` to see which targets this machine can build and what is missing.

Most games need no code changes for a new target. Use the design resolution and the `Widget` component so the layout adapts to the screen (see [Screen, camera and draw order](../guide/screen-camera.md)).

## Common `velo.toml` settings

`velo new` creates `velo.toml`. Every key is optional, and defaults come from the directory name.

```toml
[app]
name = "My Game"            # name under the icon
id = "com.example.mygame"   # bundle / package ID
version = "1.0.0"
build = 1                   # increase for every store upload
orientation = "landscape"   # landscape | portrait | any (iOS and Android)
icon = "icon.png"           # square PNG, 1024x1024

[android]
keystore = "release.keystore"   # passwords: VAB_KS_PASS / VAB_KS_ALIAS_PASS environment variables
keystore_alias = "release"

[ios]
min_version = "14.0"
simulator = "iPhone 17"

[ios.info_plist]                # extra text entries of Info.plist
NSCameraUsageDescription = "Scan QR codes."

[build]
exclude = ["sounds/drafts/*", "*.wip.png"]
```

Build options (`optimize_png`, `png_lossy`, `png_min_psnr`) are described in [Assets](../guide/assets.md).
