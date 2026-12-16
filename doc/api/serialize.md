# `serialize`

Reads and writes `.scene` files and prefabs, and reflects components.

## SceneLoader

| Function | Description |
|---|---|
| `new_loader(registry &Registry, db &AssetDatabase) &SceneLoader` | Create a loader |
| `l.load_scene(key string) !&core.Scene` | Load a scene |
| `l.new_scene(mut root core.Node) &core.Scene` | Wrap a node tree as a scene |
| `l.load_document(key string) !&core.Node` | Load a file as a node tree (used by the editor) |
| `l.instantiate(key string) !&core.Node` | Create a prefab instance |
| `l.save_node(n &core.Node) !string` | Text of a node, saving only overrides |
| `l.save_to_file(n &core.Node, path string) !` | Save a node to a file |

## Parsing

| Function | Description |
|---|---|
| `parse(src string, file string) !NodeDesc` | Parse `.scene` text. Errors include the file and line. |
| `parse_value_text(src string) !Value` | Parse one value, such as `[1, 2]` |
| `set_fields[T](mut obj T, props map[string]Value) !` | Set fields by name |
| `dump_fields[T](obj T) map[string]Value` | Read fields as values |
| `describe_fields[T]() []FieldInfo` | Field names, types and attributes (used by the Inspector) |

`NodeDesc` and `ComponentDesc` are the parsed form of a node and a component.

## Registry

```v
mut r := serialize.new_registry()
r.register[PlayerController]()
r.names()                       // registered component names
r.get('PlayerController')       // ComponentType?
```

## Values

`Value` holds one parsed value. Conversions: `as_f64()`, `as_bool()`, `as_string()`, `as_asset()`, `as_number_list()`, `as_numbers(n)`, `as_vec2()`, `as_vec3()`, `as_color()`. Constructors: `vec2_value(p)`, `vec3_value(p)`, `color_value(c)`. `to_text()` writes a value back as text.

## Attributes on fields

- `@['hide']`: not serialized.
- `@['choices: a|b']`: a fixed set of values (shown as buttons in the editor).
