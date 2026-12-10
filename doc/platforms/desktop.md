# Desktop

## Build and package

```bash
velo build                      # build/desktop/<Name>.app on macOS, build/desktop/<name>/ on Linux and Windows
velo build --zip                # also <name>-<version>-<os>.zip, ready to upload (itch.io, Steam depot, ...)
velo build --debug -o out/      # skip -prod; -o picks the output directory
```

`velo build`:

1. Checks the assets and creates missing `.meta` files (commit them).
2. Compiles with `-prod`.
3. Lays the game out for shipping:
   - **macOS:** an `.app` bundle with `Info.plist` (name, ID, version and build number from `velo.toml`) and an `AppIcon.icns` made from `app.icon`. Assets are in `Contents/Resources/assets`.
   - **Linux and Windows:** a folder with the executable and `assets/` next to it.

A game that uses `velo.physics` is built with Box2D compiled in (`-d box2d_source`), so players do not need Box2D installed.

At run time a game looks for its assets next to the executable (or in the bundle's `Resources`) before the configured path. A shipped game never reads the developer's source folder.

## Source files are not shipped

These are excluded automatically: `*.psd`, `*.ase`, `*.aseprite`, `*.blend`, `*.xcf`, `*.kra`, `*.pxo`, `.DS_Store`, and hidden files. Add more patterns in `velo.toml` under `[build] exclude`. Patterns match the path inside `assets/` and the file name.

## Save data locations

See [Scenes and saved data](../guide/scenes-and-saves.md). Use a stable `app.id` before you ship.

## Limitations

- Assets ship as plain files. There is no single compressed pack file.
- No code signing or notarization on macOS yet.
- No Windows `.exe` icon and no installers.
- Assets that no scene uses are not dropped from the build.
