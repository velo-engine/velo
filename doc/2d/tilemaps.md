# Tile maps

`TileMap` is a built-in component that draws a grid of tiles cut from one tileset. The tileset is an ordinary sprite sheet: the `frame_width` and `frame_height` in its `.meta` give the tile size, and a tile is a frame index (left to right, top to bottom). Use `filter: nearest` for pixel art.

```
node Pond {
  position = [312, 66]                     # top-left corner of the map (anchor [0, 0])
  TileMap { tileset = @asset("e71a0c3d")  columns = 7  rows = 3  tile_size = [48, 48]
            tiles = [3, 0, 1, 1, 1, 2, 7, -1, 4, 5, 11, 5, 6, 3, 13, 8, 9, 9, 9, 10, -1] }
}
```

## Fields

| Field | What it does |
|---|---|
| `tileset` | The sprite sheet the tiles come from |
| `columns`, `rows` | Map size in cells. From code, change it with `resize` so tiles keep their cell. |
| `tile_size` | Cell size in world units. `0` = the tileset's frame size. |
| `tiles` | `columns * rows` frame indices, row by row. `-1` = empty. A short list is padded with empty cells. |
| `anchor`, `color` | `[0, 0]` puts the map's top-left corner at the node; `[0.5, 0.5]` centers it. `color` tints. |
| `layout` | How cells sit on the map (see below). Default `orthogonal`. |
| `stagger_odd`, `hex_side` | Offset layouts: shift the odd rows or columns (`false` shifts the even ones). Hex layouts: edge length along the stagger axis; `0` = half the tile. |

## Layouts

| Layout | Cells | Neighbors |
|---|---|---|
| `orthogonal` | Squares | 4 |
| `isometric` | Diamonds. `col` runs down-right and `row` down-left, so the map is a diamond. Drawn back to front. | 4 |
| `staggered` | Diamonds in offset rows (odd rows half a tile right); a rectangular map | 4 (diagonal) |
| `hex_pointy` | Pointy-top hexagons in offset rows | 6 |
| `hex_flat` | Flat-top hexagons in offset columns (odd columns half a tile down) | 6 |

`tile_size` is the box a tile is drawn in: a 64x32 diamond for isometric, or a hexagon's bounding box for hex. The tileset art fills it. Picking uses the real outline, so `world_to_cell` hits the diamond or hexagon, not the box.

## Drawing and code

The map is drawn in one draw call. Only cells inside the screen (or inside a ScrollView or the scene view clip) are submitted, so large maps are cheap. It turns, scales and flips with its node, like a Sprite.

```v
tm.get(col, row)
tm.set(col, row, tile)
tm.fill_rect(...)
tm.flood_fill(col, row, tile)
tm.clear()
tm.resize(cols, rows)
tm.count()
tm.neighbors(col, row)            // cells sharing an edge (for path finding)
tm.cell_polygon(col, row)         // a cell's outline
tm.world_to_cell(p)
tm.tile_at(p)                     // the tile under a world point, e.g. what the player stands on
tm.cell_center(col, row)          // to place objects on the grid
tm.set_tileset(ref)
```

## Painting in the editor

Select the node and paint in the scene view:

| Tool | Key | What it does |
|---|---|---|
| Paint | **B** | Drag to paint with the brush. Click a tile in the Inspector's palette to pick it (this also switches to Paint). |
| Erase | **X** | Drag to empty cells |
| Fill | **G** | Flood-fills the clicked area (cells connected to it with the same tile) with the brush |
| Pick | **I** | Click a cell to use its tile as the brush. An empty cell picks Erase. |

The scene view shows the map grid (each cell's outline for the non-orthogonal layouts) and the cell under the mouse, with the brush previewed in it. Each drag is one undo step. Clicking outside the map still selects other nodes. Esc, or W, E, R, Y, leaves the tile tools. Editing `columns` or `rows` in the Inspector resizes the map and keeps every tile in its cell.

On a prefab instance, painted tiles are an override of the whole `tiles` list. The Inspector shows a `[]int` field such as `tiles` as a value count, not as text.

## Auto-tiling, animated tiles and terrains

A `.tilerules` text asset next to the tileset describes terrains (tiles that choose their frame from their neighbors) and animated tiles:

```
# forest.tilerules
animate 5 frames=5,6,7,6 fps=6                            # tile 5 plays this frame sequence
terrain 1 edges 12 13 14 15 8 9 10 11 4 5 6 7 0 1 2 3      # 16 frames, indexed by the neighbor mask
terrain 2 blob  0 1 2 ... 46  join=1  border=empty         # 47 frames; join: other terrains that connect
```

```
TileMap { tileset = @asset("tiles")  rules = @asset("forest.tilerules")  columns = 20  rows = 12
          terrain = [0, 0, 1, 1, 1, ...] }                # per cell: 0 = none, 1.. = a terrain of the rules
```

- `edges` looks at the 4 neighbors. The frame is `frames[mask]`, where mask = N 1 + E 2 + S 4 + W 8 over the neighbors that belong to the terrain (or to a terrain it `join`s).
- `blob` also looks at the corners. A corner counts only when both of its edges do. That leaves 47 distinct shapes, listed by ascending canonical mask (`render.blob_masks()`).
- `border=same` (default) treats cells outside the map as terrain, so ground runs off the edge. `border=empty` makes the map edge an edge.
- `tm.set_terrain(col, row, id)` paints a terrain (0 erases it). The cell and its 8 neighbors choose their frames again.
- `tiles` is still what is drawn. Cells with a terrain get their frame from the rules, when the map loads, when the rules file changes, and on `set_terrain`. Cells without a terrain keep their hand-painted tile.
- `animate`: every cell showing that tile cycles through the frames, in game time, so pause stops it.
- Editing the `.tilerules` file while the game runs reloads it. A mistake is reported once, with its line, and the old rules stay.

## Collisions

Add `TileMapCollider` next to the TileMap. It needs `velo.physics` and a `PhysicsWorld`.

```
node Walls {
  TileMap { tileset = @asset("tiles")  columns = 20  rows = 12  tiles = [...] }
  TileMapCollider { solid_tiles = [1, 2, 3] }            # tile frames that block; empty = every non-empty tile
}
```

It creates static box colliders for the solid tiles, merged into as few rectangles as possible (child nodes `_solid0`, `_solid1`, ...). It rebuilds them whenever cells change (`set`, `set_terrain`, flood fill, painting). `tm.solid_boxes(solid)` returns the merged cell rectangles for your own use, such as path finding or triggers.

## Limitations

- One layer per TileMap. Use stacked nodes for layers.
- No per-tile flip or rotation.
- Terrains and collisions work with the `orthogonal` layout only.
- The editor does not paint terrains yet. Set `terrain` in the `.scene` file or from code. Hand-painting a tile over a terrain cell is overwritten the next time the rules apply.
- The WebGL runtime does not support terrains or tile collisions yet.
- `tiles` and `terrain` are saved on one line each.
