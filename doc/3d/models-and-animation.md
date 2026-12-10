# Models and skinned animation

## Model assets

`.fbx`, `.glb` and `.gltf` files are `model` assets.

- **FBX**: binary FBX 7.x, including files from Mixamo, Blender, Maya and the FBX SDK.
- **glTF 2.0**: `.glb` (one binary file) and `.gltf` (JSON, with a `.bin` file and textures next to it, or with everything embedded as data URIs).

`velo.model3d` imports:

- **Meshes**: triangulated and split per material.
- **Skeleton**: bones and their hierarchy.
- **Skin weights**: 4 bones per vertex, up to 64 bones.
- **Animations**: every animation stack, baked to 30 fps clips.
- **Textures**: base color textures, embedded or next to the file.

FBX files are converted to meters and from z-up to y-up. glTF is already meters and y-up, so it is used as is. Parsing happens once per file and is shared by every node that shows it. Skinning runs on the GPU.

`model3d` has no GPU dependency, so tools and tests can read models too:

```v
model := model3d.load_model(path)!          // by extension: .fbx, .glb or .gltf
model := model3d.load_fbx(path)!            // or pick the format yourself (load_gltf for .glb/.gltf)
model.sample(clip_index, time, looping, mut pose)
```

## glTF notes

- **Meshes**: every primitive becomes one mesh with its material's base color (`baseColorFactor`) and base color texture. Triangle lists, strips and fans are read. Missing normals are computed. Sparse accessors and interleaved buffers work.
- **Skeleton**: the bones are the skin joints, the nodes that animations move, and the ancestors of both. A mesh that is not skinned but sits under a bone follows that bone.
- **Animations**: translation, rotation and scale channels with `LINEAR`, `STEP` and `CUBICSPLINE` interpolation, baked to 30 fps clips. A clip without a `name` is called `clip0`, `clip1`, ...
- **Textures**: PNG and JPEG, from a buffer view (usual in `.glb`), a data URI or a file next to the model. Keep the `.bin` and image files of a `.gltf` next to it, and do not rename them.
- **Not read**: Draco and meshopt compressed meshes (export without compression), morph targets, occlusion and emissive maps, a second UV set, `KHR_texture_transform`, cameras and lights.

## Using a model

```
node Hero {
  Transform3D { }
  SkinnedModel3D { model = @asset("a3d0f8b1")  clip = "mixamo.com"  rim = 0.25 }
}
```

From code:

```v
mut hero := node.get_component[render3d.SkinnedModel3D]()!
hero.play('run')                     // cross-fades when `fade` is set
clips := hero.clips()                // names of the model's clips
if hand := hero.bone_world('hand_r') { ... }   // ?core.Mat4: the bone's transform in the world
```

To attach an item to a bone, add a `BoneAttach3D` child node instead of computing the position yourself.

## Limitations

- No real-time shadow maps.
- No normal maps and no PBR materials.
- One UV set.
- ASCII FBX is not read (re-export as binary FBX, or as glTF).
- The WebGL runtime uses GLSL ES 1.0 on WebGL 1, with the same components.
