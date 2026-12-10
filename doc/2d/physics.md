# Physics

2D physics uses [Box2D](https://box2d.org) v3. It is opt-in: register the components alongside the game's own (`physics.register_builtins(mut r)`, see `examples/demo/main.v`). The engine does not link Box2D unless you do.

```
node Main {
  PhysicsWorld { gravity = [0, 980] }                 # on the root, or any ancestor of the bodies
  node Ground {
    position = [480, 520]
    BoxCollider { size = [960, 40] }                  # a collider without a RigidBody is static
  }
  node Ball {
    RigidBody { }                                     # dynamic by default
    CircleCollider { radius = 16  restitution = 0.5 }
  }
}
```

## Components

| Component | What it does |
|---|---|
| `PhysicsWorld` | One Box2D world. Fields: `gravity` (pixels/s², y down), `pixels_per_meter` (default 50), `fixed_step`, `sub_steps`, `max_steps`. It steps in its own `update`, before its children update. |
| `RigidBody` | `body_type` (dynamic, kinematic or static), `gravity_scale`, `linear_damping`, `angular_damping`, `fixed_rotation`, `bullet`. Methods: `velocity()` and `set_velocity`, `angular_velocity()` and `set_angular_velocity`, `apply_force`, `apply_impulse`, `apply_torque`, `mass()`, `set_body_type`. |
| `BoxCollider`, `CircleCollider`, `CapsuleCollider` | A shape (`size` or `radius`, plus `offset`) with `density`, `friction`, `restitution`, `sensor`. On a node with a RigidBody it becomes a shape of that body. Without one, it gets its own static body that follows the node. |

Everything is in world units (pixels) and degrees, like the rest of the engine. Mass and density stay in Box2D units (kg, kg/m²).

The body follows its node in world space, so bodies can live under moved or rotated parents. Setting `node.position` from code teleports the body. Collider shapes use the node's world scale when they load.

## Contacts

Contacts are polled, like `Button.clicked`. Every collider has:

- `touching`: the current contacts
- `began`: contacts that started this frame
- `ended`: contacts that ended this frame

Each entry is a `Contact` with the other `node`, a `normal` pointing toward it, a `point`, and whether it was a `sensor` overlap.

```v
if col := p.node.get_component[physics.CircleCollider]() {
	for c in col.began {
		if c.node.name == 'Spikes' { p.node.destroy() }
	}
}
```

In debug mode (F1) and in the editor, colliders are outlined: green, with sensors in yellow. The renderer draws any component that implements `debug_outline()` and `debug_color()` (`render.DebugShape`).

## Layers and one-way platforms

Every collider has `layer` (0..31) and `collides_with` (a list of layers; empty = all layers). Two colliders touch only when each one's list includes the other's layer:

```
BoxCollider { size = [300, 10]  layer = 3  collides_with = [3] }      # a platform only layer 3 stands on
CircleCollider { radius = 10  layer = 1  collides_with = [0] }        # falls through it, lands on layer 0
```

`one_way = true` on a collider makes it block only what touches it from above (the node's -y side). Things can jump up through it and land on top. It follows the node's rotation. To drop through, switch the player to another layer for a moment.

## Queries

Queries on the `PhysicsWorld` use world units. `layers: [...]` restricts them to those layers. Sensors are never hit.

```v
w.raycast(from, to)                  // the closest hit (node, point, normal, fraction), or none
w.raycast_all(from, to)              // every hit, nearest first
w.overlap_circle(center, radius)     // the nodes touching a circle, each once
w.overlap_box(center, size, rotation)
w.overlap_point(p)                   // e.g. what the mouse is over
```

## Joints

A joint connects two bodies. Put it on the node of a `RigidBody`, and name the other node in `other` (a path from the scene root). With `other` empty, the joint pins to the world. Both nodes need a RigidBody, except the world side. The joint is created on the first frame both bodies exist, and it is removed when either node goes away. Anchors and lengths are in world units; angles are in degrees.

| Joint | What it does | Fields |
|---|---|---|
| `HingeJoint` | The bodies turn around the anchor (a door, a pendulum) | `anchor`, `enable_limit` with `lower_angle` / `upper_angle`, `motor_speed` with `max_motor_torque`, `hertz` / `damping` (torsion spring) |
| `SpringJoint` | Keeps the anchors `length` apart like a spring (`hertz` 0 = rigid) | `anchor`, `other_anchor`, `length` (0 = as they start), `hertz`, `damping`, `min_length`, `max_length` |
| `RopeJoint` | At most `max_length` apart; slack when closer | `anchor`, `other_anchor`, `max_length` |
| `WeldJoint` | Glues the bodies together at the anchor | `anchor`, `hertz`, `damping` |

```
node Door { position = [300, 100]  RigidBody { }  BoxCollider { size = [10, 80] }
            HingeJoint { anchor = [0, -40]  enable_limit = true  lower_angle = -90  upper_angle = 0 } }
node Ball { RigidBody { }  CircleCollider { }  RopeJoint { other = "Level/Ceiling"  max_length = 150 } }
```

`other_anchor` is in the other node's space (a world position when `other` is empty). For hinge and weld joints, the pivot is the single `anchor`, in this node's space. `collide_connected = true` lets the two bodies collide with each other. `joint.is_valid()` reports whether the joint exists yet.

## Limitations

- No polygon or chain shapes.
- No prismatic, wheel or mouse joints; no joint breaking or interpolation.
- Shapes are built once. Changing a collider's fields at runtime does not rebuild them, including `layer` and `one_way`.
- Colliders on child nodes do not join the parent's RigidBody.
- The WebGL runtime uses a smaller solver: no joints and no continuous collision.
