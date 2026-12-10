# Assets

## Stable IDs and `.meta` files

Every asset has a `.meta` file next to it, created automatically if missing. The meta file holds a stable ID and the import settings. Scenes reference assets by ID, so renaming or moving a file (together with its `.meta`) breaks nothing. **Commit `.meta` files to Git.**

The `.meta` format is `key: value` lines:

```
id: c0149b7d
kind: texture
version: 1
filter: nearest        # pixel art
frame_width: 16        # sprite sheet: SpriteAnimator knows the frame count
frame_height: 16
```

In `.scene` files an asset is referenced as `@asset("id")`. In code, use `AssetRef[T]`.

## Typed references

`AssetRef[T]` is typed: assigning an `AssetRef[AudioClip]` to an `AssetRef[Texture]` field is a compile error. An ID that points to a file of the wrong kind reports a clear error on load.

## Loading and releasing

- `db.load[T](key)` loads an asset; `db.release(id)` releases it.
- `Sprite` loads its texture in `on_load` and releases it in `on_destroy`.
- When nothing uses an asset any more, it is freed. The renderer deletes the texture on the GPU.

## Dependency graph

The database knows which asset uses which, so you can find unused assets, check before deleting, and know exactly what to package for a scene.

```
$ v run tools/assetdb.v examples/demo/assets unused scenes/main.scene
Assets not used by scenes/main.scene:
  9f00aa12  sprites/rock_unused.png

$ v run tools/assetdb.v examples/demo/assets users sprites/coin.png
sprites/coin.png used by:
  d2c8f1a9  prefabs/coin.scene
```

Copying a file together with its `.meta` creates a duplicate ID. The database detects this and assigns a new ID automatically.

## Hot reload

- Edit an image: the new image is drawn immediately.
- Edit a `.scene` or prefab: the scene reloads. A syntax error keeps the old scene.
- Edit a `.glsl`, `.anim`, `.tilerules` or sound file: it reloads in the running game.

## Asset checks

The `velo` build runs `velo assets check` first, which also creates missing `.meta` files. Asset IDs must be stable, so commit the `.meta` files it creates.

## Texture atlas

Images that are drawn together can be packed into shared pages, so sprites that alternate between textures do not switch GPU textures. Atlases are built ahead of time, never at runtime:

```bash
cd assets/sprites && velo atlas    # or: velo atlas assets/sprites
```

`velo atlas [dir]` marks a folder of `assets/` with an `atlas.toml` (or keeps the one already there) and lists the images it packs. Packaged builds (`velo build` for any target, and `velo run` for mobile and web) pack each marked folder into pages in `build/atlas/`, shipped as `assets/library/atlas/`. A game run from the project (`velo run` on desktop, or the editor) draws each texture on its own.

Settings, all optional:

```toml
recursive = true       # also pack images in subfolders (a subfolder with its own atlas.toml is a separate atlas)
exclude = []           # glob patterns on the path relative to the folder, or the file name: ["bg/*", "*_big.png"]
max_size = 512         # images wider or taller than this keep their own texture
page_size = 2048       # largest page; pages are trimmed to what they hold
padding = 1            # edge pixels repeated around each image, so filtering never pulls in a neighbour
```

Textures with `filter: nearest` and `linear` go on separate pages. Sprites without a shader (including sliced and tiled ones) draw from pages. Shaded sprites, meshes and tile maps use the image file, which is shipped too. A page is uploaded when a sprite on one of its textures is first drawn or preloaded, and freed when none of its textures is loaded. A texture whose file changed since the build draws on its own. Set `atlas: false` in `app.new` to turn the atlas off.

**Why it matters:** on Android (BlueStacks, arm64), `examples/bench` with 20,000 sprites on 16 alternating textures took 53 ms per frame, against 19.6 ms on one texture. With the atlas both take 18.4 ms. On desktop and the iOS Simulator the difference was about 5%, so the atlas matters most on phones.

## PNG optimization

`velo build` (every target) ships an optimized copy of each PNG, including the atlas pages. The files in `assets/` are never changed. The optimizer is built into velo (no pngquant or oxipng needed). It decodes each image the way the engine does, then writes the smallest PNG that holds it:

- **Lossless:** the smallest color type that holds the pixels exactly (palette of 1, 2, 4 or 8 bits, gray, gray+alpha, RGB or RGBA), the best row filters, and the strongest deflate. Metadata chunks are dropped.
- **Lossy:** only for images with more than 256 colors. A 256-color palette is used only when the whole image and every 16x16 tile stay above a quality bar (PSNR over the visible pixels, default 40 dB). Flat sprites, UI and pixel art shrink; gradients and photos that would band stay lossless.

Every result is decoded again and checked before use, and a file is replaced only if it gets smaller. Copies are cached in `build/.cache/png/` by content. `velo run` ships the originals for faster iteration, unless given `--optimize`. `velo build --no-optimize` ships them too.

```toml
[build]
optimize_png = true     # false: ship the PNGs as they are
png_lossy = true        # false: lossless only (pixels stay exactly the same)
png_min_psnr = 40.0     # quality bar of the palette, in dB; higher keeps more detail (45 and up is invisible)
```

To shrink source files before committing art, `velo optimize` rewrites PNGs in place using the same settings:

```bash
velo optimize -n                    # dry run on the assets/ of the project here: shows what each file would become
velo optimize                       # rewrite them
velo optimize assets/ui --lossless  # files or folders; --min-psnr 45 for a stricter bar
```

## Limitations

- Shipped assets are plain files. There is no compressed pack file yet.
- Sound files ship as they are; only PNGs are optimized.
- `velo assets unused` does not know that a Kine2D atlas uses its image.
