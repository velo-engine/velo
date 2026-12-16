# Writing components

A component is the unit of game logic. It is attached to a node and receives lifecycle calls from the engine.

## Example

Embed `core.Component`, declare `pub mut` fields, and override the lifecycle methods you need:

```v
pub struct PlayerController {
	core.Component
pub mut:
	speed      f32       = 220                 // serialized automatically; can be set in .scene files
	bounds_max core.Vec2 = core.Vec2{936, 530}
	velocity   core.Vec2 @['hide']               // @['hide']: not serialized
}

pub fn (mut p PlayerController) update(dt f32) {
	dir := core.vec2(p.input().axis_x(), p.input().axis_y()).normalized()
	p.node.position = p.node.position + dir.mul(p.speed * dt)
	if mut sprite := p.node.get_component[render.Sprite]() {
		sprite.flip_x = dir.x < 0
	}
}
```

Register it once, before the game runs:

```v
game.register[PlayerController]()
```

## Lifecycle

| Method | When it is called |
|---|---|
| `on_load()` | The component enters the scene. The node already has its parent and sibling components are present. |
| `start()` | Once, right before the first `update`. |
| `update(dt)` | Every frame, while the node is active and the component is enabled. |
| `on_destroy()` | The node is destroyed or the scene is unloaded. |

## Serialized fields

Reflection reads and writes every `pub mut` field, so these types are saved and loaded with no extra code:

`f32`, `f64`, `int`, `bool`, `string`, `[]int`, `core.Vec2`, `core.Vec3`, `core.Color`, `assets.AssetRef[...]`.

Use `@['hide']` to keep a field out of `.scene` files.

## Common APIs

| API | Purpose |
|---|---|
| `node.get_component[T]()` | First component of type `T` on the node, or `none` |
| `node.get_components[T]()` | All components of type `T` on the node |
| `node.get_component_in_children[T]()` | First matching component in the node's children |
| `node.add_component(&T{...})` | Add a component at runtime |
| `node.remove_component(idx)` | Remove a component by index |
| `node.find('Weapon/Muzzle')` | Find a descendant by relative path |
| `scene.find('World/Player')` | Find a node by path from the scene root |
| `node.world_position()` | Position in world space |
| `node.destroy()` | Destroy the node (safe to call during `update`) |
| `scene.instantiate('prefabs/coin.scene', mut parent)` | Create a prefab instance under `parent` |
| `c.scene()`, `c.input()`, `c.assets()` | The owning scene, the input state and the asset database |

## Limitations

- Components are registered by type. A component type must be registered before any scene that uses it is loaded.
- Fields marked `@['hide']` are not saved; their values come from code each time.
