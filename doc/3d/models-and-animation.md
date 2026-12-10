# Models and skinned animation

## Model assets

`.fbx` files are `model` assets. Binary FBX 7.x is supported, including files from Mixamo, Blender, Maya and the FBX SDK.

`velo.model3d` imports:

- **Meshes**: triangulated and split per material.
- **Skeleton**: bones and their hierarchy.
- **Skin weights**: 4 bones per vertex, up to 64 bones.
- **Animations**: every animation stack, baked to 30 fps clips.
- **Textures**: base color textures, embedded or next to the file.

It converts units to meters and converts z-up files to y-up. Parsing happens once per file and is shared by every node that shows it. Skinning runs on the GPU.

`model3d` has no GPU dependency, so tools and tests can read models too:

```v
model := model3d.load_fbx(path)!            // &model3d.Model
model.sample(clip_index, time, looping, mut pose)
```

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
- ASCII FBX and glTF are not read.
- The WebGL runtime uses GLSL ES 1.0 on WebGL 1, with the same components.
