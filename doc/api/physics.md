# `physics`

2D physics on Box2D v3. See [Physics](../2d/physics.md) for the components and their fields.

Register the components with `physics.register_builtins(mut r)`.

## Components

| Component | Purpose |
|---|---|
| `PhysicsWorld` | One Box2D world: `gravity`, `pixels_per_meter`, `fixed_step`, `sub_steps`, `max_steps`. Methods: `raycast`, `raycast_all`, `overlap_circle`, `overlap_box`, `overlap_point`. |
| `RigidBody` | A body: `body_type`, `gravity_scale`, `linear_damping`, `angular_damping`, `fixed_rotation`, `bullet`. Methods: `velocity`, `set_velocity`, `angular_velocity`, `set_angular_velocity`, `apply_force`, `apply_impulse`, `apply_torque`, `mass`, `set_body_type`. |
| `BoxCollider`, `CircleCollider`, `CapsuleCollider` | Shapes with `density`, `friction`, `restitution`, `sensor`, `layer`, `collides_with`, `one_way`, `touching`, `began`, `ended` (lists of `Contact`). |
| `TileMapCollider` | Static colliders for the solid tiles of a TileMap (`solid_tiles`). |
| `HingeJoint`, `SpringJoint`, `RopeJoint`, `WeldJoint` | Joints between two bodies. Fields `other`, `anchor`, `other_anchor`, `length`, `max_length`, and others (see the guide). `is_valid() bool`. |

## Types

- `Contact`: `node` (the other node), `normal`, `point`, `sensor` (bool).
- `RayHit`: `node`, `point`, `normal`, `fraction`.
- `QueryOptions`: `layers []int` to restrict a query.

## Units

World units are pixels, angles are degrees. Mass and density use Box2D units (kg and kg/m²).
