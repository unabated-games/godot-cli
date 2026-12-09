# Open asks

The twelve that stood here after 0.31.1 are built and wait for a release:
reading and asserting a value in the running game, a node added under a node
inside an instance, the names an instance brings checked by `node add`, a
redeclared node marked by `scene describe`, an imported model's nodes read,
`project autoload remove`, the id cache pruned, a renamed scene followed from a
`preload`, paths repointed in scripts, a stale `source_file` reported, every
`--frame-at` frame returned over MCP, and node reference targets checked. The
changelog's unreleased section carries the detail. What building them left
is built too; one note stands:

- **A model's ids change with every import** (note, not an ask). Godot gives
  the nodes of a `.glb` new ids each time it imports it, so the `unique_id`
  and `parent_id_path` on an override are those of the import the write saw.
  Godot finds the node by name when they differ, and the editor rewrites them
  on its next save.

Trial 54 (2026-12-09) drove all of the above on a small project: a model
instanced with a node added under its hand and its tail hidden, a label added
inside a nested instance, a null node reference found and fixed, a folder and
a script moved, an autoload removed, a hand-moved texture found, and ten
headless assertions to prove it. It finished with no hand edits. What it asked
for is built:

- `project move` now rewrites the moved files' entries in `uid_cache.bin`, and
  a 3D node's `position`, `rotation` and `scale` are folded into `transform`
  at the write, on an instance and a node inside one too.

Trial 55 (2026-12-09) repeated part of that task after the fixes, with the
proof limited to one headless run whose own exit was the evidence. It passed
with eleven assertions, among them `get_child_count()=2`,
`is_visible_in_tree()=false` and `/root/LegacyAudio=absent`. Its asks are
built: a call after a property in a read, the stale path a uid gets past, the
note on a 3D override, and `project run` validating the scenes the run loads
through an instance or a `preload` as well as the one it ran.

Trial 56 (2026-12-09) drove what came after: a folder and a script moved with
no import allowed afterwards, a 3D node placed by `position`,
`rotation_degrees` and `scale`, a node reference set by `%Name`, and a script
edited between `scene new --script` and its first use. It passed with nine
assertions in one headless run and no hand edits; the float noise it saw in a
folded transform is fixed, `project run` now counts the log's warnings, `set-property` reports the
`transform` a folded placement became as `written_as`, and `help` takes a
command path quoted as one argument (the trial's shell had passed it that
way). A write now adds the files it names to Godot's uid cache, which ends
the two "invalid UID" warnings its no-import run logged, and the 3D recipes
take `rotation_degrees` and `scale`.

Trial 57 (2026-12-09) drove the last of it, in a git repository with no
import allowed: a renamed scene that only a `preload` named, found through
git; a model instanced, turned, and its arm scaled where the model put it; a
new scene instanced and its lid tilted where that scene put it; a marker
placed with `place_3d` by angles and scale. It passed with eleven assertions
in one headless run, no warnings and no hand edits. The help now says when
`log_tail` is absent and that `scene new` makes missing folders. Its other
three remarks are built: a write folds the placement only of the nodes it
places, an override can leave its instance unmarked (`--no-editable`,
`"editable": false`), and the run's help says which result fields can be
absent.

Trial 58 (2026-12-09) checked those three: a crate instanced and its lid
tilted with `--no-editable`, the diff read for lines of nodes it had not
touched, and one headless run with three assertions. It passed with no hand
edits. What it asked for is built: `project validate` runs `scene validate`
on every scene, a broken node reference lists the nodes where its path stops,
`property_not_stored` names `scene normalize`, and the help of `project run`
and `scene set-property` says what it had to find out by trying.

Trial 59 (2026-12-09) started from the broken project with one instruction:
find everything with one command and fix it from the messages alone. `project
validate` named all three problems, each was fixed from its message, and a
headless run with three assertions passed. Its remarks are built: the help of
`scene normalize` and `scene retarget-ext`, `dry_run` on a retarget, every
name in a multi-property `set-property` result, and a fix command on the
broken-reference message.

Trial 60 (2026-12-09) read the help of each command a message named, ran
its dry run and judged both against what the write then did. It passed with
two assertions in one headless run and no hand edits, and found the help of
`scene retarget-ext`, `scene normalize` and `scene set-property` truthful.
Its six remarks are built: a fix command names the scene, a dry run of
`set-property` and `retarget-ext` says "would" and returns the section text,
the fold note names the lines it folded, `project validate`'s `error_count`
is a total, and a multi-property `set-property` lists each value written.

Trial 61 (2026-12-09) repeated trial 60's task on that build. Every fix
command was ready to run or one substitution from it, each dry run showed
the text the write then made, and the run passed with no hand edits. Its
six small remarks are built: a folded property is marked `stored_in`
`transform`, `unchanged` names a placement that moved nothing,
`property_not_stored` names the scene, the sibling advice is given only where
it applies, `--dry-run`'s option text says what comes back, and
`warning_count` is always in a run's result.

Trial 62 (2026-12-09) checked that round: three values set on a camera in
one command, of which one was folded, one changed nothing and one was a line
of its own, and the result said which was which; `warning_count: 0` answered
for the run's warnings. It passed with three assertions and no hand edits.
Its three findings are built: the broken-reference fix command names the
scene, a call that leaves out its file says which argument is missing, and
the summary and the first property's fields agree with `unchanged` and
`stored_in`. Its three remarks on wording are built too: the broken-reference
message says which of the nodes it lists fit the declared type, `project
validate` counts its warnings in a message, and the fold's note says which of
the lines it folded changed nothing.

Trial 63 (2026-12-09) repeated trial 62's task over the MCP tools and
passed the same way, with every message judged right. What it found is
built: `scene retarget-ext` keeps the session's copy of what it writes, and
the broken-reference fix command carries the path when one node fits.

Trial 64 (2026-12-09) checked those two over the MCP tools: all three fix
commands ran exactly as their messages gave them, and `scene diff` against
the session's copies told what the session had changed in both scenes, the
retargeted one included. It passed with no hand edits and found no fault in
either. Two ideas from its report, for later:

- **A fix as a tool call** (M). Messages give a shell command; over MCP the
  caller turns it into a tool name and arguments by hand. A `fix` field with
  both would save the translation.
- **`scene diff` shows a retarget as one resource removed and one added**
  (S), where the uid and id are the same and only the path changed.

Earlier, trial 47 (2026-11-15) was the first to start from a project someone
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
- 0.31.0 and 0.31.1: a node reference listed in `node_paths` on every write, `node_reference_unlisted`, and `--remove` for a property line; then, from a session's report, an override of a node inside an instance written without a `type`, `--node` paths into an instance, and `instance_child_redeclared` and `instance_child_missing` in `scene validate`.
- 0.29.0: trial 47's six. A `project.godot` with a multi-line string parses, and one that will not is `unparseable_file` rather than "no main scene"; `scene extract` keeps a connection on the extracted node itself, lists only script paths below it, and puts the instance back in its place; `project run --key` presses a real key, which a Button's shortcut sees; `project run --hover` shows a hover style without a click; theme constants are written as ints; `project move` takes several files or a folder. Alongside them, `scene validate` reads scripts and instanced scenes for property names, and checks theme override names against what each class offers. Then trial 48's: a click lost to a real mouse event between press and release (the run's window now ignores the desktop pointer), a stray desktop key named in the result, `add_node` with `script`, a script's float written with its `.0`, theme overrides in the editor's order, a session copy before `project move`, `frames_per_second`, and notes on an unignored `.godot/` and Godot's exit report.
