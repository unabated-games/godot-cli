# Open asks

Four left by the instance override fix (2026-12-04), which a session's
report started: an override of a node inside an instance was written with a
`type`, and Godot loaded it as a second node.

- **No node can be added under a node inside an instance** (M). `scene node
  add --parent /root/Main/HUD/Bar` fails as `ParentNotFound` unless `Bar` has an
  override section. The editor writes such a node with its parent's path, a
  `parent_id_path` and an `index`.
- **`node add` does not see the names an instance brings** (S). A new node
  under an instance, named as one of the instance's own children, is written;
  the next write turns it into an override of that child, with a note.
- **`scene describe` shows a redeclared node at the real node's path** (S).
  Trial 53 (2026-12-04) read a scene written the old way and saw one node at
  `Panel/Rows/Title`, with nothing to say it was a second one; `scene validate`
  is what told it. The same trial asked again for a way to read a value from
  the running tree, which is trial 52's ask below.
- **An imported model's nodes are not read** (M). Under an instance of a
  `.glb`, `.gltf` or `.fbx` an override is written without `index` or ids and a
  wrong name is not refused, since the nodes are in Godot's import cache and
  not in a `.tscn`.

Five, from trials 50 and 51 (2026-11-25), which each repaired a copy of the
site's demo game after its files had been moved, renamed and deleted by hand.
Trial 50's other three asks shipped in 0.30.0, and trial 51 confirmed them.

- **No way to remove one autoload** (S). `project autoload apply` merges by
  name, so the trial removed its dead one with `replace_all` and an empty list,
  which only worked because it was the only one. Wanted: `project autoload
  remove <name>`, or a `remove` list in the intent.
- **`.godot/scene_id_cache.json` keeps paths that are gone** (S). It is
  godot-cli's own file, nothing prunes it, and a search of the folder for an old
  path still finds it there.
- **No `found_at` for a renamed scene named only by `preload`** (S). A script
  names a path and no uid, so a rename leaves nothing to follow. Both trials
  worked it out by reading the scene.
- **Nothing repoints a path in a script** (M). `scene retarget-ext` covers
  scenes and resources; a `preload` or `load` literal is edited by hand, and
  after a hand move that was the break that stopped the game.
- **A stale `source_file` in a `.import` file is not reported** (S). Import
  rewrites it, so it matters only to a project run with `--no-import`.

Three more from trial 52 (2026-11-28), which wired a script's node references
into a scene and took two property lines out, with no hand edit and no
workaround:

- **Only the last `--frame-at` frame comes back as an image over MCP** (S).
  The others are paths, so a before and after pair takes a second read.
- **No way to assert a node's property during a run** (M). "The score text
  changed" was confirmed by reading two frames. Wanted: something like
  `--expect /root/Main/Score:text@29="Score: 1"` that fails the run.
- **`scene validate` does not check where a node reference points** (S): that
  the path names a node in the scene, and that its class fits the declared type.

Before that, trial 47 (2026-11-15) was the first to start from a project someone
else built: Godot's own Dodge the Creeps demo, reorganised into folders,
restyled, its Start button extracted into its own scene and a node renamed,
with no hand edit to a scene or `project.godot`. Its six asks are closed below.
The worst was that a multi-line `config/description`, which Godot itself
writes, failed every project command; the corpus sweeps had only ever run
`scene validate`. Trial 48 (2026-11-18) did the same on the 3D Squash the
Creeps demo, adding a pause button, and its asks are closed too; trial 49
repeated its task on a fresh copy with no hand edit and every input landing. One is
left open by choice: `project move` takes one `--to`, so files bound for
three folders take three calls.

## How this list is kept

A trial that hand-edits a `.tscn`, works around a tool, or spends five calls on
something that should take one is reporting a gap, and each of those becomes an
entry here with the trials that hit it and a size (S is an hour or two, M a
day, L several days). Entries are ranked by how much they would change what an
agent produces, weighted by how often a trial actually hit it, and worked
through in that order.

Four trials in a row hand-edited a scene file at some point, and every one of
them was pointing at a real bug or a real gap rather than being careless: a
generated id that collided, a connection that could not cross an instance
boundary, a header attribute written as a property. That is the signal worth
chasing first when the next one turns up.

## Closed since 0.7.0

For the record, the trials' asks that have shipped, by release. The changelog carries the detail.

- 0.7.1: the one-page quickstart and the Godot basics doc.
- 0.8.0: the MCP server, positional arguments in the command tree.
- 0.9.0: `project new`, inline intents and patches, `--properties` objects, the freed-invocation fix, `unique_name` with `properties`, the quoting doc fix, named missing files.
- 0.10.0: intent and patch shapes in the tool help, `unknown_recipe`, `properties` on instances, integer options, the session prompt as a resource, the absolute root from `project show`, `scene recipes`, `color` on static bodies, the default icon, window settings in `project show`, plumbing flags hidden from MCP, the empty `scene_uid` message.
- 0.11.0: `project run` and `project import` with presses, clicks, the log tail, the image result, and the project's resolution; header uids on new files; required options in the schemas; float coercion; step-indexed intent failures; `assign_ext` inference; `camera_2d` position; the header-uid stale check; uids on scene and resource references.
- 0.12.0: `scene extract` with catalog registration and script-reference messages; the recursive-remove undo fix; properties on `scene node get`; op aliases; scalar `node_set` values; details on every failure; `control_under_node2d`; `--frame-at`; the reparent undo fix; snapshot cleanup on a rejected apply.
- 0.13.0: the cursor moves off the node after `project run --click`, so the frame shows the `normal` style, with `--keep-cursor` to hold the hover style; unknown fields on patch ops and intent steps rejected with the accepted list; `id_hint` named when a generated id collides; `step` on every patch op failure.
- 0.14.0: the whole of Godot's keyboard and controller reachable from `project input apply`, with mouse buttons, modifier flags, raw numbers, the reference in its help, and the `axis_value` float fix; `project run --press`/`--click` working on projects with autoloads; a headless `--click` saying it verified nothing.
- 0.15.0: property type checking and unknown-signal detection in `scene validate`, from a generated Godot class table; a colliding generated sub_resource id takes a suffix instead of failing; `properties` on `node_set` and `scene set-property`; `unique_name` on the `node_add` op.
- 0.16.0: the site brought up to date (a "verify a change by running the game" how-to, a "refactor an existing project" how-to, the run loop and the class-table checks on the landing page, `--project-root` on `scene connection list`); `scene describe`; instanced nodes resolved to their real class; script references reported after remove, rename and reparent; `ok` following the exit code; the site brought up to date; `--project-root` on `scene connection list`.
- 0.17.0: connecting a signal to a node inside an instance (marking it editable); `scene extract --editable`; scripted nodes' signals checked against their scripts; `mcp --toolset core`; the MCP cheat sheet resource.
- 0.18.0: `scene extract --retarget-dropped-connections`, `--editable` and the catalog prose options; `project move --import` and `--rename-ids`; `catalog add --signal-doc`; `scene set-property` refusing a header attribute.
- 0.19.0: repeatable `--frame-at` and `--log-lines`; a headless click that cannot reach its target reported instead of passing silently; undo patches restoring child order and unique ids; a `properties` object on the `node_set` recipe.
- 0.20.0: usage prose in `catalog list`; `manifest_res_path` under a relative project root (and with it the id seed); a stated minimum Godot version; a per-event input device; the `[input]` formatting question answered.
- 0.26.0: trial 30's four asks. UID numbers are decimal strings in JSON; a missing uid cache is `uid_cache_missing`; MCP descriptions name fields, not flags, and `properties` has a constructor example; consecutive ext_resources stay adjacent, as Godot writes them. Clearing that last one turned up two more field-order gaps and five tests that had never run, all fixed. Then trial 31's three: `scene diff --properties` lists an added node's properties and resolves an instanced node's class; the agent rules give the `--scene res://...` fallback for a scene with no catalog entry; `project import` and `project run` say what the import writes into the project. Then trial 32's five, and a `scene node get` failure seen in passing: a pinned server's refusal of an outside path says where a scratch copy can go; `scene diff` reports resources and `unique_id` changes; a node or instance add dry run returns the section it would write; `scene validate` flags a 3D node's placement written as `position` and the like, swept against 218 classes Godot saved first; the agent rules cover MCP, the import's files, and camera-less 3D frames; and a missing node is `node_not_found`. Then trial 33's three: `--snapshot` on every write and `--auto-snapshot` under `.godot/`; `preview_sections` on `scene apply --dry-run`; the rules block's frame count. Then the last two: a whole-number float property keeps its `.0`, decided by the class table; and `project run` notes a 3D scene with no camera. Then trial 35's four: `compare-godot` compares uids and names the first difference; `project resave` makes the Godot save it compares against; `normalize` reports `changed`, with a preview on a dry run; and the `camera_3d` and `place_3d` recipes place and aim a 3D node.
- 0.27.0: trial 36's ask, `scene diff` taking `before`/`after` and `compare-godot` taking `file`/`reference`, with the old names still accepted over MCP. Trial 37's: `scene set-property` reports the text it wrote as `written`. A user session's: `project export` for export presets, which godot-cli had no way to write, then trials 38 to 40's `.gdignore`, Godot's refusal reasons, and repair of a hand-written file. Another session's: `scene node move` and `--index`, reparent warnings only for references that break, and `project input apply` in each editor's own layout. Trial 41's: `unknown_command` for a missing subcommand, Godot's own window size, and an early quit said as one. Trial 42's: `no_main_scene`, and a run summary that points at `log_tail`.
- 0.28.0: all fourteen of trials 37 to 42's asks. `project resave` builds the scene as the editor does, so `compare-godot` catches what the editor would store differently, and names the property; `property_not_stored` and the new `unknown_method` run on every write; `compare-godot` lists what it skipped; a session keeps a "before" copy of each scene; `project run` frames a camera-less 3D scene with a temporary camera; `project export validate` checks this machine for an Android export; `project new` writes `config/features`, `config/icon`, the `.gitignore` and `.gitattributes`; `project export apply` returns each preset's changes; `project export build --all`; a credentials issue points at the credentials file; `connection` methods are checked against the receiver's scripts; input events in words; the rules say how to check an input-map change; `scene new --script`. Then the two asks that closing them raised: a write puts properties in the editor's order, from a table dumped from the editor binary, and resave applies `reset_on_save` RESET animations. Then trial 43's: export templates checked by validate, the dry-run icon, an added sub_resource's values in the diff, the `uid_not_in_cache` hint, and what `--press` proves. Sweeping Godot's demo projects for false positives found more: multi-line text corrupted by a write, ext and sub ids treated as one namespace, instance overrides' unique_ids replaced, a crash on a node parented inside an instance, and five validator false positives, all fixed.
- 0.30.0: `missing_file` in `scene validate` and the new `project validate`, which reads every reference in a project without starting Godot. Trial 50's three: `scene validate-batch` freed the uid cache twice and crashed on any imported project, which over MCP closed the connection; `project validate` passed a scene whose path was right while the uid cache still sent its uid to a file that was gone, which Godot fails on; and it named a missing file without saying where it went, which `found_at` now does.
- 0.29.0: trial 47's six. A `project.godot` with a multi-line string parses, and one that will not is `unparseable_file` rather than "no main scene"; `scene extract` keeps a connection on the extracted node itself, lists only script paths below it, and puts the instance back in its place; `project run --key` presses a real key, which a Button's shortcut sees; `project run --hover` shows a hover style without a click; theme constants are written as ints; `project move` takes several files or a folder. Alongside them, `scene validate` reads scripts and instanced scenes for property names, and checks theme override names against what each class offers. Then trial 48's: a click lost to a real mouse event between press and release (the run's window now ignores the desktop pointer), a stray desktop key named in the result, `add_node` with `script`, a script's float written with its `.0`, theme overrides in the editor's order, a session copy before `project move`, `frames_per_second`, and notes on an unignored `.godot/` and Godot's exit report.
