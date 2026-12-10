# `assets`

Asset loading, IDs, metadata and references. See [Assets](../guide/assets.md) for the workflow.

## AssetDatabase

Opened by the app from `assets_dir`. Available to components as `c.assets()`.

| Function | Description |
|---|---|
| `open(root string) !&AssetDatabase` | Open a folder of assets |
| `db.entry(id string) ?&AssetEntry` | The entry of an ID |
| `db.id_of(path string) ?string` / `db.path_of(id string) ?string` | Convert between path and ID |
| `db.resolve(key string) ?string` | Path or ID to ID |
| `db.abs_path(e &AssetEntry) string` | Absolute path on disk |
| `db.mount(prefix string, dir string) !` | Add another folder of assets |
| `db.all() []&AssetEntry`, `db.len() int` | List entries |
| `db.load[T](key string) !&T` | Load (and count a use of) an asset |
| `db.get[T](r AssetRef[T]) !&T` | Get a loaded asset by reference |
| `db.release(id string)` | Release a use |
| `db.loaded_count() int` | Number of loaded assets |
| `db.dependencies(id)`, `dependencies_deep(id)`, `dependents(id)` | Dependency graph |
| `db.unused(roots []string) []string` | Assets no root scene uses |
| `db.missing_references() [][]string` | References to assets that do not exist |
| `db.poll_changes() []AssetEvent` / `drain_events()` | Changes since the last call (hot reload) |

`image_size(path string) !(int, int)` reads an image's size without decoding it.

## AssetRef

```v
r := assets.ref[assets.Texture]('c0149b7d')   // AssetRef[Texture] from an ID
r.is_set() bool
```

`AssetRef[T]` is typed: `AssetRef[AudioClip]` cannot be assigned to a `AssetRef[Texture]` field.

## Meta files

| Function | Description |
|---|---|
| `parse_meta(src string) !Meta` / `read_meta(path) !Meta` | Read a `.meta` file |
| `m.encode() string` / `write_meta(path, m) !` | Write a `.meta` file |
| `new_id() string` | A new random 8-character ID |
| `default_settings(kind AssetKind) map[string]string` | Default import settings |
| `kind_from_ext(path string) AssetKind` | Kind from the file extension |
| `m.setting_int(key string, def int) int` | Read an integer setting |

## Asset types

| Type | Meaning |
|---|---|
| `Texture` | An image. `frame_count()`, `frame_w()`, `frame_h()`, `frame_rect(i)` for sprite sheets. |
| `SceneAsset` | A `.scene` or prefab |
| `TextAsset` | A text file (`.anim`, `.tilerules`, `.json`, ...) |
| `Font` | A `.ttf` or `.otf` file |
| `Shader` | A `.glsl` file |
| `AudioClip` | A `.wav` or `.ogg` file |
| `Model` | A `.fbx`, `.glb` or `.gltf` file |

`AssetKind` values: texture, scene, text, font, shader, audio, model.
