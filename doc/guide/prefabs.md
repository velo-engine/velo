# Scenes and prefabs

Velo has **one** file format. A scene is simply a prefab chosen as the root when the game runs. Files use the `.scene` extension.

```
node Coin {
  Sprite { texture = @asset("c0149b7d")  size = [32, 32] }
  SpriteAnimator { fps = 10 }
  Pickup { radius = 30  value = 1 }
}
```

## Syntax

- `node Name { ... }`: a node. Node properties: `position`, `rotation`, `scale`, `active`, `z_index`, `y_sort`, `unscaled_time`, `persistent`.
- `ComponentName { field = value }`: a component. Values use `"strings"`, numbers, `true`/`false`, `[x, y]` for vectors and `[r, g, b, a]` for colors.
- `node X from @asset("id") { ... }`: an **instance** of another prefab. The block inside is an **override**.
- A **prefab variant** is a prefab whose root is `from` another prefab (see `prefabs/big_coin.scene`). No separate concept is needed.

## Override rules

There is one rule: everything written in a `from` block is applied on top of a copy of the prefab.

- Existing component: only the written fields are overwritten.
- New component: it is added.
- `node Child {}` with the same name as an existing child: applied recursively as an override.

When saving, an instance writes **only what differs from its source prefab**. Editing a prefab therefore updates every place it is used.

## Errors

Errors include the file name and line number, for example:

```
prefabs/coin.scene:5: Pickup has no serializable field "radis"
```

Circular prefab references are detected and reported.

## Prefabs in code

Prefabs can also be built in code, where the compiler checks types. This suits small effects:

```v
mut fx := core.Node.new('Sparkle')
	.with(&render.ParticleSystem{ texture: tex, rate: 0, burst: 14, looping: false, auto_destroy: true })
```

## Limitations

- Removing a component that a source prefab provides is not possible through an override.
- Scene hot reload rebuilds the whole tree, so **game state (score, positions) is reset** when a scene file is edited.
