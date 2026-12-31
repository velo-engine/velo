# Android and iOS

`velo build <target>` packages the game. `velo run <target>` also installs and starts it and shows its log.

```bash
velo doctor                              # which targets this machine can build, and what is missing
velo run ios-sim                         # iOS Simulator (macOS and Xcode)
velo run android                         # first connected device or running emulator
velo build ios --release                 # signed .app and .ipa for devices
velo build android --release --aab       # Android App Bundle for Google Play
```

Output goes to `build/<target>/` in the project.

## Game code on phones

Games need no code changes for mobile:

- On a phone, `app.new` ignores `assets_dir` and uses the packaged assets.
- The first finger acts as the left mouse button, so UI buttons, scroll views and `input.mouse` work.
- Hot reload is off.
- The window is the whole screen, fitted by the scale mode (see [Screen, camera and draw order](../guide/screen-camera.md)). Lay the game out for the design resolution, and anchor UI with `Widget`.
- `safe_insets` gives the safe area (notch, rounded corners, system bars). Keep HUD controls inside it with `Widget`.

For mobile features that need native SDKs (ads, in-app review, sharing, leaderboards, store locale), see the [mobile modules](../modules/README.md).

## Android

- Built with [vab](https://github.com/vlang/vab). Install it with `v install vab`, then compile it with `v -prod ~/.vmodules/vab`.
- Needs the Android SDK, the NDK and a JDK. Android Studio installs all three. Velo uses Android Studio's bundled JDK when `JAVA_HOME` is not set.
- The APK contains `assets/`. Their PNGs are optimized and staged in `build/android/stage/`. A file list (`velo_assets.txt`) is included. On the first launch after install, the assets are copied to the app's internal storage, because the asset database works on real files.
- Debug builds are signed with a debug key. Set `android.keystore` in `velo.toml` for release signing; the passwords come from the `VAB_KS_PASS` and `VAB_KS_ALIAS_PASS` environment variables.
- Orientation is applied through `android:screenOrientation` (see `ensure_screen_orientation` in `tools/velo/android.v`).
- Before an Android build, `velo` runs the `tools/install.py` script of each module listed in `v.mod` (for example `fbshare` and `gameservices`). This is how their native code is copied into `android/deps/`. See [modules](../modules/README.md).

## iOS

- Requires macOS with Xcode.
- Velo compiles the C that V generates with the Xcode toolchain. V's own iOS step targets 32-bit ARM, so Velo does this itself.
- It bundles `<name>.app` with `assets/` inside and signs it:
  - Simulator: ad hoc signing.
  - Device: your "Apple Development" identity and a provisioning profile for `app.id`. Xcode creates both once you sign in with your Apple ID under *Xcode > Settings > Accounts*. `ios.identity` and `ios.provisioning_profile` in `velo.toml` pick specific ones.
- `[ios.info_plist]` in `velo.toml` adds text entries to `Info.plist`. iOS closes an app that uses the camera, the microphone and the like without the matching `NS...UsageDescription`. Use only keys that Velo does not write itself (see `info_plist` in `tools/velo/ios.v`).
- The iOS build patches two issues in V 0.5.2's generated C (see `tools/velo/ios.v`).

## Physics on mobile

Phones have no system Box2D, so mobile builds compile it from source. The sources are cloned into `thirdparty/box2d` in the engine directory the first time a game that imports `velo.physics` is built (or by `velo deps`).

## Asset IDs

Asset IDs must be stable. Before a build, `velo` runs `velo assets check`, which also creates missing `.meta` files. Commit them.

## Limitations

- Audio backends (AAudio on Android, AudioToolbox and AVFoundation on iOS) are not yet tested on real devices.
- No gamepad or keyboard backend on mobile; touch and mouse focus are what work.
- `app.orientation` locks both platforms.
- The module list is in [modules/README.md](../modules/README.md).
