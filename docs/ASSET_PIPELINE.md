# Asset pipeline: Blender → .glb → Godot

Every model in the game is made in Blender, exported as a `.glb`, and used through a small
Godot scene that adds behaviour. The game's look (shaders, materials) stays in Godot, so a
style change never needs a re-export.

![The three props in Blender](screenshots/assets/props_blender.png)

## Layout

```
assets/
├── source/                 .gdignore: Godot never imports anything in here
│   ├── blender/<category>/ Asset.blend + Asset.py (the script that built it, if any)
│   ├── textures/           working files for hand-painted textures (source size)
│   └── scripts/            olddays_kit.py, validate.py, export_all.py, render_preview.py
├── models/<category>/      exported .glb files (what Godot imports)
├── textures/<category>/    runtime textures, T_Name.png (small, pixel-exact)
├── materials/              M_Name.tres: the game's materials, matched by name on import
└── import/                 model_post_import.gd (runs on every model import)
```

Categories: `props`, `furniture`, `environment`, `vehicles`, `characters`.

Tools: Blender 5.3 (`blender` on the PATH, or set `BLENDER`), Godot 4.7.2 (set `GODOT`).
Godot's own `.blend` import is not used: sources live under `.gdignore`, and only the
exported `.glb` is part of the game.

## Day to day

```bash
tools/export_assets.sh
```

Validates every `.blend`, exports it to `assets/models/<category>/<Name>.glb`, then runs
Godot's import. Pass `.blend` paths to export only those. A file that breaks a rule is not
exported, and the script says why.

To look at an asset without the game:

```bash
blender -b assets/source/blender/props/Prop_BeerCan_01.blend --python assets/source/scripts/render_preview.py -- /tmp/can.png
```

renders it from three sides. In the game, `tests/item_shots.tscn` takes screenshots of
the held items (see the README).

### Scripted assets

The props and the character are built by Python scripts next to their `.blend`
(`Prop_Cigarette_01.py` …), using the helpers in `olddays_kit.py`: UV-mapped lofts
(cylinders, rounded boxes), plates, boxes, sockets, and textures painted with numpy
(including a 5x7 pixel font). Running one rebuilds both the `.blend` and its texture:

```bash
blender -b --python assets/source/blender/props/Prop_Cigarette_01.py
```

**Once someone edits a `.blend` by hand, its script is out of date: don't run it again
(it overwrites the file).** Either keep working by hand from then on, or put the change
in the script. Say which in the commit.

A kit of many small modules that share textures is one script that writes all of them:
`environment/facade_kit.py` (the apartment modules, `T_Plaster`, `T_Facade`) and
`environment/street_kit.py` (sidewalk, road, bollard, lamp, garden walls, `T_Street`).
Its name is lower case, so it is not mistaken for an asset. Pass module names after
`--` to rewrite only those `.blend` files (the textures are always repainted):

```bash
blender -b --python assets/source/blender/environment/facade_kit.py -- Env_Facade_Shop_01
```

For architecture, `olddays_kit.Builder` builds meshes face by face (boxes, extruded
profiles, walls with holes) and maps each face's texture from where it lies, in metres:
`Tile` repeats a tileable texture (so neighbouring modules line up), `Stretch` fits an
atlas picture to the face, `Area` maps a fixed part of a wall onto a picture, `Sides`
picks one of these by the way a face looks.

## Rules

`validate.py` checks the ones marked ✓.

**Scale and axes.** 1 Blender unit = 1 m, real sizes (a can is 115 mm, a cigarette 84 mm,
a person ~1.75 m, a door 2.0–2.1 m × 0.8–0.9 m, a kerb 0.10–0.15 m). Blender +Z is up
(Godot +Y). Blender -Y is the front: it becomes Godot +Z, the side a held item shows the
camera; Blender +Y becomes Godot -Z, the game's forward. ✓ Object scale is 1 (apply it);
rotations are fine.

**Origins.** Props stand with their base centre at the origin; held items have it where
the code expects (each script's docstring says). Doors on the hinge, wheels at the hub.
Moving parts have their origin at their pivot (the can's tab on its rivet, the flame at
its base, the cigarette paper at the filter end).

**Names.** ✓ Files `Category_Name_NN` (`Prop_BeerCan_01`, `Character_Player_Base`,
`Env_Facade_03`). ✓ Objects in PascalCase, no `.001` suffixes: the game finds parts by
name (`Body/Ember`, `Tab`, `Flame`), so renaming one is a code change.

**Markers.** ✓ An empty named `SOCKET_Name` becomes a `Marker3D` called `Name` in Godot.
Code reads positions from markers (`ItemModel.marker()`), never from copied numbers.
Today: `Tip` (cigarette), `FlameTip` (lighter), `Grip` and `Top` (can), `HandR`,
`HandL` and `Mouth` (character). A socket parented to a bone follows that bone: Godot
imports it as a `BoneAttachment3D` (named after the empty's parent bone, e.g. `hand_R`)
holding the `Marker3D`.

**Materials.** ✓ Every material is named `M_Name` and ✓ has a game material at
`assets/materials/M_Name.tres`. On import, `model_post_import.gd` swaps each Blender
material for that file, so the Blender material is only for previews (give it the same
texture). Game materials are `ShaderMaterial`s with `shaders/retro_model.gdshader`
(albedo texture × colour, lambert, no specular), or unshaded `StandardMaterial3D` for
things that glow (ember, flame). `tests/local/test_rendering.gd` rejects anything else.

**Textures.** ✓ Powers of two, ✓ at most 256 px, ✓ under `assets/textures/`. One atlas
per asset where possible. Painted at the size they are used (no downscaling), in sRGB.
Godot imports them lossless; `project.godot` sets `detect_3d/compress_to` to 0 by default
so Godot doesn't switch them to VRAM compression when it sees them in 3D (`test_assets`
checks it). Filtering is nearest, set in the shader. Props and characters have no
mipmaps (always close to the camera); environment and furniture textures do (✓ in
`test_assets`; set `mipmaps/generate=true` in a new texture's `.import`), or walls
and roads far away turn into flickering noise.

**Budgets** (✓ triangles per file): props 400, furniture 1000, environment modules 1500,
vehicles 2500, characters 3000. Today: cigarette 82, lighter 246, can 344, character
1782, first-person arm 204, facade modules 8-170, kiosk 74, bench 204, lamp 154.

**Collision.** ✓ Simple boxes named `Name-convcolonly` (`kit.collider()`), never the
drawn mesh: Godot turns each into a `StaticBody3D` with a convex shape and doesn't draw
it. ✓ At most 64 vertices each; they need no material or UVs. Everything a player can
walk into has one (✓ in `test_assets` for environment and furniture). Make steps a
player should walk up (a kerb) at most 0.1 m, or give them a lower box in front: the
capsule climbs about 0.12 m. Held items have none (dropped ones use a sphere).

**Skeleton.** ✓ Only characters have an armature, and ✓ it has exactly the humanoid
bones: `hips, spine, chest, neck, head` and, per side, `upperarm, forearm, hand, thigh,
shin, foot` with `.L` / `.R`. The code finds bones by these names. Bones point along the
limb (head at the joint, tail toward the next one); `hips` is the root. ✓ Every vertex
of a skinned mesh has a weight. No animation clips are exported: `PlayerAnimator` poses
the bones in code from movement (walk, run, jump, look, reaching), so the rig is the
contract, not a clip list.

**Export** (`export_all.py`): glTF binary, +Y up, modifiers applied, skins on,
animations off, no cameras or lights, no textures embedded (the game has its own), no
tangents.

## In Godot

Every import of a `.glb` runs `assets/import/model_post_import.gd` (the default import
script for scenes, set in `project.godot` under `[importer_defaults]`): it maps materials
and turns sockets into markers as above, and reports a material without a game file as
an import error.

Gameplay never loads a `.glb` directly. Each model with behaviour has a **wrapper scene**
that inherits from it and adds the script and any effects, e.g.
`game/items/beer/beer_can.tscn`:

```
[node name="BeerCan" instance=ExtResource("Prop_BeerCan_01.glb")]
script = ExtResource("beer_can_model.gd")
```

The cigarette adds its tip smoke particles under `Body/Ember`; the lighter adds a light
under `Flame`. Replacing the `.glb` never changes a gameplay path. Nodes added this way
hang off named parts, so renaming a part in Blender detaches them (Godot warns when the
scene loads, and the tests fail).

Scenery without behaviour (the kiosk, a bench, a lamp) is placed in the level straight
from its `.glb`; it gets a wrapper scene with its first script (a door, a seat).

## Adding a prop

1. Model it in `assets/source/blender/props/Prop_Name_01.blend` (by hand, or with a
   script using `olddays_kit.py`), following the rules above.
2. Paint `assets/textures/props/T_Name.png`; create `assets/materials/M_Name.tres`
   (copy `M_BeerCan.tres` and change the texture).
3. `tools/export_assets.sh assets/source/blender/props/Prop_Name_01.blend`
4. In Godot, right-click the `.glb` > New Inherited Scene, add the script and effects,
   and save it next to the script in `game/`.
5. Run the tests; `test_assets` checks item, character and scenery models
   (Blender-built, materials, budget, texture import, skeleton and markers, colliders).

## Characters

`Character_Player_Base` is everyone's body; only the shirt colour changes per player
(the shirt has its own material, `M_CharacterShirt`, which `player.gd` tints). Rules on
top of the ones above:

- **Facing.** Characters face Blender +Y, the game's forward (Godot -Z), so the model
  needs no turning in Godot; their right side is +X. (Props face -Y because their front
  is the side shown to the camera when held.)
- **Rest pose.** Standing, arms hanging slightly out (6°), feet under the hips. The
  animator measures the limbs from the rest pose (arm lengths, leg length, which way
  each bone points), so proportions can change without code changes.
- **Skinning in a script.** `olddays_kit.py` has `armature()` (bones from head/tail
  points), `weigh()` (weights from a function of the vertex position, e.g. a smooth
  blend across the elbow) and `bind()`; parts are built separately, weighed, then
  `join()`ed into one `Body` mesh (one draw call, two materials).
- **Sockets on bones.** `bone_socket()` puts `SOCKET_HandR` / `SOCKET_HandL` at the grip
  in each hand and `SOCKET_Mouth` at the lips. Held items and the smoke attach to them.
- **First-person arms.** `Character_ArmFP_01` is one right fist and forearm (origin at
  the palm, fingers toward +Y). The left hand uses the same model with x scale -1.
- **Texture.** `T_Character` (256²) holds the face (a 128x64 band wrapped round the
  head), hair, hands, shoes, jeans and a grey shirt (grey so the tint shows).

![The character in Blender](screenshots/assets/character_blender.png)

In the game, `tests/pose_shots.tscn` saves the poses (walk and run cycles, jump,
holding, hand to mouth):

![Poses in the game](screenshots/assets/character_poses.png)

## The street kit

![The kit in Blender](screenshots/assets/street_kit_blender.png)

The level is built from modules, all 1 unit = 1 m, put together in Godot:

- **Facade modules** (`Env_Facade_*`): one 3 m bay of one 3 m storey, its outer face on
  the plane y = 0 looking -Y, the wall 0.25 m thick towards +Y, the origin at the bottom
  middle. Upper storeys: `Wall`, `Window_01..03` (net curtain; shutter half down with an
  air conditioner; old bronze frame), `SmallWindow`, `Stair` (above the entrance),
  `Balcony_01..02` (the second with a satellite dish). Ground floor, with a stone plinth
  reaching 0.3 m below the origin: `GroundWall`, `GroundWindow` (iron grille),
  `Entrance` (door, canopy, number, name plaque, bells, lamp), `Shop_01..03`
  (grocer open; tailor and estate agent with the steel shutter down). `Corner_01..02`
  (0.25 m column) and `Parapet`, `ParapetCorner` finish the building. Walls use
  `M_Plaster` (near white, repeats every 3 m), which the building tints; everything
  else `M_Facade`. Windows are opaque pictures: buildings have no interiors.
- **`ApartmentBlock`** (`game/world/apartment_block.gd`) turns letters into a building
  (`"SEW"`: shop, entrance, window) and `KitAssembly` merges all its modules into one
  mesh with a surface per material and one `StaticBody3D`, so a building costs a few
  draw calls. Changing a module needs only `tools/export_assets.sh`; every building
  picks it up.
- **Street pieces** (`street_kit.py`), 4 m long along X so `KitRow` repeats them:
  `Env_Road_01..02` (8 m across, top 0.02 m), `Env_Sidewalk_01` (2.5 m across, top
  0.11 m, kerb towards -Y with a chamfer and a lower collider so players walk up it),
  `Env_GardenWall_01..02` (plastered, with a pillar; the second with a railing to
  1.8 m, used for the boundary). Single pieces: `Env_Bollard_01`, `Env_StreetLamp_01`
  (arm towards -Y), `Env_Kiosk_01`, `Furniture_Bench_01` (sitting side -Y),
  `Furniture_ShopCrates_01` (two fruit crates and a cigarette tray, front -Y).

To add a module: add a builder to the kit script, run it, add a game material if it
uses a new one, `tools/export_assets.sh`, then give it a letter in `ApartmentBlock`
(or use it in a `KitRow`). Shop signs, the plaque and posters are painted with the
kit's pixel font, which has the Turkish capitals (Ç Ğ İ Ö Ş Ü).

![The street in the game](screenshots/assets/street_in_game.png)

## Current assets

| Asset | Triangles | Texture | Parts the game uses | Markers |
|---|---|---|---|---|
| `Prop_Cigarette_01` | 82 | `T_Cigarette` 64² | `Body/Paper` (scaled as it burns), `Body/Ember` (shown when lit, own copy of `M_CigaretteEmber`) | `Tip` |
| `Prop_Lighter_01` | 246 | `T_Lighter` 64² | `Flame` (shown and flickered while lit) | `FlameTip` |
| `Prop_BeerCan_01` | 344 | `T_BeerCan` 128² | `Tab` (turned to open), `Opening` (shown once open) | `Grip`, `Top` |
| `Character_Player_Base` | 1782 | `T_Character` 256² | `Skeleton3D` (humanoid bones), `Body` (shirt surface tinted per player) | `HandR`, `HandL`, `Mouth` |
| `Character_ArmFP_01` | 204 | `T_Character` 256² | the whole model (first-person hands) | – |
| `Env_Facade_*` (18 modules) | 8-170 | `T_Plaster` 128², `T_Facade` 256² | merged by `ApartmentBlock` | – |
| `Env_Road_01..02`, `Env_Sidewalk_01`, `Env_GardenWall_01..02` | 2-256 | `T_Street` 256², `T_Plaster` | merged by `KitRow` | – |
| `Env_Bollard_01`, `Env_StreetLamp_01` | 150, 154 | `T_Street` 256² | placed as is | – |
| `Env_Kiosk_01` | 74 | `T_Kiosk` 128² | placed as is | – |
| `Furniture_Bench_01` | 204 | `T_Bench` 64² | placed as is | – |
| `Furniture_ShopCrates_01` | 30 | `T_ShopCrates` 128² | the bakkal's display (`game/world/shop_display.tscn`), goods on top | – |

"Harbor Lager" is a made-up brand; the shops, the kiosk's goods and the ice-cream
freezer carry no real brands.

![The props in the game](screenshots/assets/props_in_game.png)
