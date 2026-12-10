# `scenedoc`

The editing model for scenes and prefabs. It has no graphics dependency and is unit tested. The editor UI calls it for every change, so every change can be undone.

## Document

| Function | Description |
|---|---|
| `open(mut loader, key string) !&Document` | Open a scene or prefab |
| `new_empty(mut loader, root_name string) &Document` | A new scene |
| `d.root() &core.Node`, `d.title() string` | Root node and title |
| `d.save() !`, `d.save_as(rel_path string) !` | Save |
| `d.close()` | Close |

### Selection and lookup

| Function | Description |
|---|---|
| `d.select(n)`, `d.has_selection() bool` | Selection |
| `d.contains(n) bool`, `d.rel_path(n) string`, `d.find(rel) ?&Node` | Lookup |

### Editing

| Function | Description |
|---|---|
| `d.add_node(mut parent, name) !&Node` | Add a child |
| `d.delete(mut n) !`, `d.duplicate(n) !&Node`, `d.rename(mut n, name) !` | Delete, copy, rename |
| `d.reparent(mut n, mut new_parent, index) !`, `d.move_sibling(mut n, delta) !` | Move in the tree |
| `d.set_node_prop(mut n, prop, v, record bool) !` | Set a node property (`position`, `scale`, ...) |
| `d.add_component(mut n, type_name) !`, `remove_component(mut n, idx) !` | Components |
| `d.set_field(mut n, idx, field, v) !` | Set a component field |
| `d.instantiate_prefab(key, mut parent) !&Node` | Add a prefab instance |
| `d.make_prefab(mut n, rel_path) !string` | Save a node as a prefab |
| `d.unpack(mut n) !` | Turn an instance into plain nodes |

### Prefab queries

`d.is_prefab_owned(n)`, `d.is_instance_root(n)`, `d.reference_of(n)`, `d.node_prop_overridden(n, prop)`, `d.component_in_prefab(n, type)`, `d.field_overridden(n, idx, field)`.

### Undo

`d.checkpoint() !` records a step. `d.undo() !`, `d.redo() !`, `d.can_undo()`, `d.can_redo()`, `d.undo_depth()`, `d.collapse_undo(depth)` (groups steps, for example a drag).

### Play

`d.play_scene() !&core.Scene` builds a separate scene from the current state, for Play mode. `d.poll() ([]assets.AssetEvent, bool)` handles hot reload.

`unique_child_name(parent, base string) string` returns a name not used by the parent's children.
