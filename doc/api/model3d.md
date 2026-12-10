# `model3d`

3D model data that does not need a GPU. Used by `render3d` and by tools and tests.

## Functions

| Function | Description |
|---|---|
| `load_model(path string) !&Model` | Read a model by its extension: `.fbx`, `.glb` or `.gltf` |
| `load_fbx(path string) !&Model` | Read a binary FBX 7.x file |
| `load_gltf(path string) !&Model` | Read a glTF 2.0 file, `.glb` or `.gltf` (buffers and images next to it) |
| `import_gltf(data []u8, dir string) !&Model` | Build a model from the bytes of a `.glb` or `.gltf`; `dir` is where relative URIs are looked up |
| `m.compute_bounds()` | Compute the bounding box |
| `m.sample(clip_index int, time f32, looping bool, mut pose Pose)` | Fill `pose` with the bone transforms of a clip at a time |

## Types

| Type | Contents |
|---|---|
| `Model` | Meshes, skeleton (`Bone`), animation clips (`Clip`), textures (`Image`), bounds |
| `MeshData` | Vertices, normals, UVs, skin weights (4 bones per vertex), indices, material |
| `Bone` | Name, parent index, rest transform |
| `Clip` | Name, duration, baked keys at 30 fps |
| `Pose` | Bone transforms for one moment |
| `Image` | Decoded texture data |
| `FbxDocument`, `FbxNode`, `FbxProp` | Low-level FBX document tree |

Units are converted to meters, and z-up files to y-up, on import (glTF is already meters and y-up).
