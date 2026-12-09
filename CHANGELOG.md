# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html) once tagged releases exist.

## How to update

When you merge or land user-facing work, add bullets under **`[Unreleased]`** in the right section (`Added`, `Changed`, `Fixed`, `Removed`, `Deprecated`). On release, rename `[Unreleased]` to a dated version heading and start a new empty `[Unreleased]` section.

Agent/tooling changes that affect LLM workflows belong here too (docs, skills, install, error shapes).

---

## [Unreleased]

## [0.32.0] — 2026-12-09

### Added

- **`project run --read` and `--expect` read and assert a value in the running game.** `--read /root/Main/Score:text@29` returns the property as text with its type, in `reads`; without a property it returns the node's class, script and children; without a frame it reads at the last one. `--expect '/root/Main/Score:text@29=Score: 1'` does the same read and compares it, with `=`, `!=`, `<`, `<=`, `>` or `>=`, and a failed one fails the run: `ok` is false, the exit code is 1, and `expectations` gives what was there and why it did not hold. Numbers and vectors compare by value, so `=2` matches `2.0`; a node compares by name or path. A read reports `no_node`, `no_property`, `not_comparable` or `not_reached` instead of a value when it has none, and a frame past `--frames` is refused before Godot starts. Both are repeatable and work headless. A read at frame n sees the tree after that frame's `_physics_process`, `_process` and deferred calls, which is the state the picture `--frame-at n-1` shows. For the length of the run the tree has one extra node at `/root/GodotCliProbe`. A method that takes no arguments is called by writing its brackets, `--expect '/root/Main/Enemies:get_child_count()=2'` or `:is_visible_in_tree()=true`, anywhere in the path, so `:global_basis:get_scale():x=2` reads a part of what a call on a property returns; a method named without them is reported as `is_method` instead of comparing a `Callable`, one that needs arguments as `needs_arguments`, and a part the value before it does not have as `no_property` or `no_method`, with the part in `member`. A node with no property takes `=absent` or `=present`, `--expect /root/LegacyAudio=absent`, which is how to assert that something is gone, since any other expectation on a missing node fails. Until now "the score text changed" was confirmed by reading two pictures. Checked against Godot 4.8 beta 3, windowed and headless.
- **A node can be added under a node inside an instance.** `scene node add --parent /root/Main/HUD/Bar`, where `HUD` is an instance, and the `node_add` and `instance_add` ops, used to fail as `ParentNotFound` unless `Bar` had a section. The node is now written as the editor writes it, `[node name="Extra" type="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="2" unique_id=…]`, put where a save puts it, with the instance marked editable, and `--index` or `index` places it among the instance's own children. A name the instance already has under that parent is refused as `duplicate_node_name`, where before it was written and became an override on the next write, and a parent the instanced scene does not have is `parent_not_found` with the paths it does have. In Godot the new nodes sit where they were put, one and two instances deep.
- **An imported model's nodes are read.** An instance of a `.glb`, `.gltf`, `.fbx`, `.blend`, `.dae` or `.obj` has no `.tscn`: its nodes are in the binary scene Godot's import leaves under `.godot/imported/`, which the `.import` file beside the model names. That scene's node table is now read (and a `.scn` instanced directly), so an override of a model's node gets its `index`, `unique_id` and `parent_id_path`, a node can be added under one, a wrong name is refused with the names the model has, `scene describe` gives each override its class, and the instance's own class is resolved. Only the start of the file and the scene record at its end are decompressed, never the meshes between. A model that has not been imported is taken on trust as before, and the message now says that `project import` is what makes it checkable. Godot gives a model's nodes new ids each time it imports it, so the ids written are those of the import at hand; when they differ Godot finds the node by name, which a run of a scene carrying an older import's ids confirmed. Names, classes and parents matched Godot's own for four of its demo models and two written for the tests, compressed and not, and the ids matched those in Godot's own save of a scene that overrides one.
- **`project move` repoints paths in scripts.** A `preload`, `load` or any other whole string literal naming the moved file, in `.gd`, `.cs`, `.gdshader` and `.gdshaderinc`, is rewritten, and so is a string property in a scene or resource that holds the path, such as an `@export_file`. The result counts them as `script_references_retargeted` and `path_strings_retargeted`. After a move by hand this was the break that stopped the game. Not repointed: a path relative to the script (`preload("enemy.gd")`), one built at run time, and one that is only part of a longer string.
- **`scene validate` checks where a node reference points.** `node_reference_target_missing` fails a listed reference whose path names no node, and `node_reference_wrong_class` one whose node is not of the declared type; Godot sets both to null without a word. Engine classes are judged by the class table and script classes by `class_name` up the script chain, across instances. Not judged: an absolute path, one with `%`, one that leaves the scene, and one into an instance that was not read. Neither fires on any of the 397 demo scenes.
- **An override of a node inside an instance is checked like any other node.** `scene validate` skipped a section with no `type`, so `text = 5` or `textt = "x"` on a label inside an instance passed. Its values are now checked against the class of the node it changes (`property_type_mismatch`), and a name neither that class nor the node's script declares is `unknown_property`, with the nearest name offered; a write that adds such a name says so. For a node of an imported model only the values are checked, since its scene does not say whether it has a script. Nothing new is reported on the 534 demo files or on six demo projects imported with their models. A model's node is read from its binary scene, which says whether the node carries a script: one that carries none has its names checked against its class, so `visibel` on a model's `Node3D` is `unknown_property` too.
- **A `position`, `rotation` or `scale` that stays on a 3D node inside an instance is noted at the write**, as it is for a node of the scene's own, and `scene validate` reports the line too. Most are folded into `transform` now (see below); the note is for the ones that cannot be.
- **A write that leaves a node reference pointing wrong says so.** Setting an exported node variable to a path with no node, or to a node of the wrong class, wrote the line and said nothing until `scene validate`. The write now carries the same message validate gives, once, and not for references that were already wrong.
- **`project run` says when a scene it loads fails `scene validate`.** It validates the scene it ran, the scenes that one instances, and the scenes their scripts name whole in a string such as a `preload`, and `validate_errors`, `validate_kinds`, `validate_scenes` (each failing scene with its count) and a message name what it found. The run does not fail for it: Godot loads such a scene and logs nothing, which is why a clean run did not clear it.
- **`scene describe` marks overrides and second nodes.** A section that overrides a node inside an instance has `override: true` and that node's class as `type`. One with a type and the name of a node the instance already has, which Godot loads as a second node, has `redeclared: true` and `redeclares` with the real node's path, counted in `redeclared_count`, with a message; it used to be shown at the real node's path with nothing to tell the two apart.
- **`project autoload remove <name>…` takes autoloads out by name**, leaving the others and their order, and exits 1 when none of the names was one. `project autoload apply` takes a `remove` list too, with or without `autoloads`. The only way before was `replace_all` with everything that stays.
- **`project validate` follows a renamed file named only by a script.** A `preload` carries no uid, so it looks for the one the old path had: in the project's uid cache, which keeps it until the next import (`found_by: "cached_uid"`), and in any scene that still names the old path beside a uid (`found_by: "scene_uid"`). When nothing still ties the old path to a uid there is no `found_at`.
- **`project validate` asks git where a missing file went.** When nothing in the project ties the old path to a uid or to a file of the same name, and the project is in a git work tree, `found_at` comes from git with `found_by: "git"`: a rename it has committed or staged, or a file it does not track yet whose bytes are those of one it finds deleted. git is run only when a file is missing with no other lead.
- **`stale_import_source`: `project validate` warns of an `.import` file that names where its asset used to be**, left by moving an asset and its `.import` by hand. The game loads the asset either way and the next import rewrites the line. None of the 845 in Godot's demo projects is reported.
- **Every `--frame-at` frame comes back as a picture over MCP**, each named by its path, up to six; only the last one did, so a before and after pair took a second read.
- **`project run` counts the log's warnings.** `warning_count` is always in the result, 0 when there are none, and `warnings` holds the lines when the log has any, and the summary says so; a warning was only in `log_tail`, under a summary that read "no errors". A warning does not fail the run.
- **A write tells Godot's uid cache about the files it names.** A scene or script made since the last import is not in `.godot/uid_cache.bin`, so a run with `--no-import` loaded it by path and warned "invalid UID, using text path instead". A scene write now adds the scene's own uid and those of the files it references, when the project has a cache and each file carries the uid the line gives, and says how many; Godot's next scan writes the same entries.
- **The `camera_3d` and `place_3d` recipes take `rotation_degrees` and `scale`.** `rotation_degrees` turns the node by angles, in Godot's own order, in place of `look_at` (giving both is an error), and `scale` stretches it; the transform agrees with the one Godot saves for the same values to the six places the recipes write.
- **`scene validate` judges a node reference given by `%Name` or from `/root`.** A `%Name` is looked up as Godot does, among the nodes the scene owns that carry `unique_name_in_owner`, so one that names nothing is `node_reference_target_missing` and one of the wrong class `node_reference_wrong_class`. A path that starts with `/` is the new error `node_reference_absolute_path`: Godot follows a node reference while it builds the scene, before the scene is in the tree, so such a path is null at load and logs "Can't use get_node() with absolute paths from outside the active scene tree". Both forms passed unread before.
- **`project move` repoints a path a script gives from its own folder.** `preload("enemy.gd")`, `load("../bosses/boss.tscn")` and `extends "base.gd"` in a `.gd` file are read from that script's folder; one that names the moved file is rewritten to its new `res://` path, and when the script itself moves to another folder each such path in it is written out in full, since its meaning would change with the script's place. They count in `script_references_retargeted`.
- **A scene write pins the uid of a script Godot has not imported yet.** A script with no `.uid` file gets one at the write that names it, holding the uid the scene carries, and the result says so. Godot made that file at its next import from the script's bytes at that moment, so a script edited between `scene new --script` and the first import came up with another uid and the scene loaded with "invalid UID, using text path instead".

### Changed

- **`stale_reference_path`: a reference whose path is gone but whose uid still finds the file is a warning, in both validators.** Godot loads by uid first, so the game runs and only the path written in the scene is stale. `scene validate` called this `uid_path_mismatch`, an error, and told you to import, which changes nothing here; `project validate` passed it in silence. Both now say where the file is and that `scene retarget-ext` rewrites the line, and `project validate` gives the old path as `stale_path` with `found_at`. `uid_path_mismatch` stays an error for a cache that still maps the uid to a file that is gone, which an import mends, and for a uid that belongs to another file that is there, which it now says.
- **godot-cli's id cache follows the files.** `.godot/scene_id_cache.json` kept every path it had ever seen, so a search of the project for a path long since moved still found it there. `project move` now carries a moved file's entries to its new path, and `project import`, `project run` and `project move` drop entries for files that are gone; `project import` reports `id_cache_pruned` when it dropped any.
- **A reference to an instanced model carries the model's uid**, read from its `.import` file, as a reference to a `.tscn` carries the one in its header.
- **`project move` updates Godot's uid cache.** `.godot/uid_cache.bin` maps each uid to a path and Godot follows the uid first, so after a move `scene validate` reported `uid_path_mismatch`, and Godot run without an import looked for the file where it had been, until an import. The move now rewrites the entries of the files it moved, as Godot's own scan does, and reports `uid_cache_updated`; `--import` is no longer needed for the project to validate and run.
- **`position`, `rotation`, `rotation_degrees` and `scale` on a 3D node are written as `transform`.** A Node3D stores only `transform`; the others load, and the editor's next save replaces them. A write now folds them into the one `transform` line, in file order as Godot applies them and in the 32-bit floats Godot holds, so the line is the one a save in the editor writes, to within the last digit of a 32-bit float, and says so, in place of the `never saved` note. On an instance, or a node inside one, the fold starts from the placement the instanced scene gives the node, so scaling it keeps where that scene put it; that placement is followed through every scene between, each one's own override of the node counted. A model's node starts from the transform its imported scene gives it, read from that binary scene. A node with `quaternion`, `basis`, `rotation_order` or a `global_` placement, and a basis that mirrors, are left as written, with the note. Only the nodes a write places are folded: a `position` line the file already had stays as it is, so a write changes no node it was not asked to, and `scene normalize` folds them all. `--no-prepare-save` leaves every line alone. `scene set-property` reports the line the file holds as `written_as`.
- **An override can leave its instance unmarked.** A value set on a node inside an instance adds `[editable path=…]`, which the editor needs to show the node. `scene set-property --no-editable`, and `"editable": false` on the `node_set` op and recipe as `instance_override` already took, write the override without it: the game loads the value the same, and a save in the editor drops an override whose instance is not editable, so it is for a scene the editor will not save. The recipes' summaries say so.
- **`project run`'s help says which result fields are always sent and which can be absent**: `frame` under `--headless`, `log_tail` when the game printed nothing, `import_exit` under `--no-import`, `stderr_tail`, `stray_keys`, `driver_script` and the warning and validate fields come only when they have something to say; counts are sent at 0 and `errors` as an empty list. An expectation's `value` is what the game held.
- **`project validate` runs `scene validate` on every scene.** It checked file references and nothing else, so a project with a node reference to a node that is not there passed it. What `scene validate` finds in each `.tscn` is now in `scene_issues`, each with its file and line, with `scene_error_count`, `scene_warning_count` and `scenes_validated`; an error there exits 1 as a missing file does, and a message counts the warnings, which do not. File references already in `issues` are not listed twice. `--no-scenes` keeps to file references, for a project of thousands of scenes.
- **A node reference that finds no node lists the nodes where the path stops**, so the name that was meant can be read off the message, says which of them fit the type the variable is declared as, and names the `scene set-property <scene> --node-name … --property …` call that sets it, with the path filled in when exactly one node fits.
- **`scene retarget-ext` keeps the session's copy of each scene it writes.** Under the MCP server, or with `GODOT_CLI_SESSION` set, it wrote with no "before" kept, so `scene diff` had nothing to compare; it takes several files, and the copy was made only for commands that take one.
- **A call that leaves out its file says so.** The usage failure promised details and gave none; `details` now names the missing argument and where it goes.
- **A dry run reads as one and shows its text.** `scene set-property --dry-run` says "would update" and `scene retarget-ext --dry-run` "would retarget", with `dry_run` in the result, and both return `preview_sections`, the exact text of each section the write changes, as `scene apply` and `scene normalize` do. The help of `retarget-ext` says the uid is kept and which warnings it is the fix for.
- **`scene set-property` with several properties lists each** in `properties`, with its value and what was written, or `stored_in: "transform"` for a placement folded into that line; `property`, `value` and `written` remain the first. `unchanged` names a placement that left the transform as it was, such as `scale` of 1 on an unscaled node, and the summary and the fold's note say so.
- **The note on a folded placement names the lines it folded** ("wrote position and scale as the one transform line"), and says "would write" on a dry run.
- **A message's fix command names the scene**: `scene retarget-ext <scene> --from … --to …` on a `stale_reference_path`, `scene normalize <scene>` on a `property_not_stored`.
- **The advice that a path to a sibling starts with `../`** is given only where the path's first name found nothing, which is where that mistake stops.
- **`--dry-run`'s option text says what a dry run returns**, on every scene and resource write.
- **`project validate`'s `error_count` and `warning_count` are totals**, so `error_count` is 0 exactly when the command passes; `file_error_count`, `file_warning_count`, `scene_error_count` and `scene_warning_count` are the parts.
- **`scene normalize`'s help says it folds a 3D node's placement** into `transform`, where it said no property was edited.
- **`property_not_stored` names `scene normalize`**, which rewrites the line as the `transform` the node stores.
- **`scene set-property`'s help says what happens to a 3D placement**, and that `--property` and `--remove` can be given in one call.

### Fixed

- **`help` takes a command path given as one argument**, as `help "uid cache list"` arrives from a shell that does not split a variable; it failed as an unknown command.
- **`project move` names a changed file where it ended up.** A scene edited for one file's move and then moved itself, as happens when a folder moves with a scene and its script in it, was listed in `changed_files` at the path it no longer has.
- **`scene validate`'s `uid_path_mismatch` names `project import`**, as `project validate`'s does, where it gave the bare Godot command.
- **The note on a write inside an instance names the `[editable path=…]` it added**, so it is plain which instance was marked when one sits inside another.
- **A node placed under an instance the same patch added had no `parent_id_path`.** The instance has no id until the save gives it one, so an `instance_add` followed in one patch by an override or a new node inside it wrote the section without the path of ids. Godot loads it either way, by name, and the editor adds the field on its next save; it is now written once the ids are assigned, in a dry run's preview too.

Checked before release: `scene validate` and `scene normalize --dry-run` over the 534 scenes and resources of Godot's demo projects give what 0.31.1 gave, file for file, and the same on five of those projects after a Godot import, where their models are now read. `project validate` on the 140 demo projects passes or fails each one as 0.31.1 did, with the scene pass on.

## [0.31.1] — 2026-12-04

### Fixed

- **An override of a node inside an instance added a second node.** The `instance_override` op with `child`, and the `catalog_button` recipe's label, wrote the section with a `type`: `[node name="Bar/Label" parent="HUD" type="Label"]`. Godot reads any section with a `type` as a new node, so the scene gained a node beside the real one, the real one kept its values, nothing was logged and `scene validate` passed. The section is now what the editor writes: `[node name="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="1" unique_id=22]`, with no `type`, the node's own name, its parent's path, and its place and ids from the instanced scene, put where a save puts it, with `[editable path="HUD"]` after the nodes and one more for each instance nested on the way in. With `--project-root` the instanced scene is read, and a `child` it does not have is refused as `child_not_in_instance` with the paths it does have. Without it, or under an imported model such as a `.glb`, the section is the least that still loads as an override. `type` is read past, so older patches apply. Checked against Godot 4.8 beta 3: its own save of a scene with overrides two instances deep came back the same as ours, line for line. Over the demo corpus, the 45 overrides of nodes in readable scenes, across 7 scenes, were stripped and rebuilt with the editor's headers and order.
- **A scene written the old way is repaired.** Any write to it rewrites each such section as the override it was meant to be and says so in a note; `scene normalize` does only that.
- **A node reference on a node inside an instance is listed.** The `node_paths` entry from 0.31.0 was not written for an override section, which has no script line of its own; the instanced scene is now read for it. It was also missed on an instance added earlier in the same patch.
- **A child with the root's name was read as the root.** `parent="Enemy"` under a root called `Enemy` means the child `Enemy`, as it does to Godot, when the root has one. One of Godot's demos has a node at `Enemy/Enemy/AnimationPlayer` that every command saw at `Enemy/AnimationPlayer`.

### Added

- **`scene set-property --node` and the `node_set` op take a path into an instance.** `--node /root/Main/HUD/Bar/Label`, where `HUD` is an instance, writes the override and marks the instance editable, with a message saying so. It used to fail with a hint naming the patch op.
- **`instance_child_redeclared`: `scene validate` fails a section with a `type` that names a node the instanced scene already has**, and one whose name holds a path, which is what the old op wrote. **`instance_child_missing`** warns of an override for a node the instanced scene does not have, which Godot drops on load: the node was renamed or removed there. Neither fires on any of the 397 demo scenes.

## [0.31.0] — 2026-11-30

### Fixed

- **A node reference set through godot-cli stayed null.** A script export typed as a node (`@export var target: Button`, or `[Export] public Button Target` in C#) is stored as a NodePath, and Godot only turns it back into the node when the node's header names the property in `node_paths=PackedStringArray("target")`. Nothing in godot-cli wrote that entry, so the line was there, the scene validated clean, the run logged nothing, and the variable was null. With `--project-root`, every write now reads the node's script, the scripts it extends and an instanced scene's root, lists each such property in the header, and says so in a note. That covers a single node and an `Array` of them, in GDScript and C#, and the engine's own node-typed properties such as `shortcut_context` on a Control. A `NodePath` export, an untyped one and an engine property such as `remote_path` are left as plain paths. The C# reading is by pattern, not a parser, and was not run against a .NET build of Godot. Swept over the demo corpus: no scene of 397 reported, and all 48 references across 19 scenes were found and their headers rebuilt as Godot wrote them once the entries were stripped.

### Added

- **`node_reference_unlisted`: `scene validate` fails a scene with a node reference its header does not list**, with the property, the node and the declared type. Any write to the scene repairs it; `scene normalize` does only that.
- **A property line can be removed.** `scene set-property` and `resource set-property` take `--remove <name>`, repeatable, and a `null` in `--properties` does the same; in a patch, `node_set` with `"value": null`, or a `null` inside its `properties` object. Removing the line is how a property goes back to its default, and until now the only way was to edit the file by hand. The result lists the names under `removed`, and under `not_present` those that had no line. A removed node reference leaves `node_paths` too.

### Changed

- **An undo patch takes back a property that was not there before.** Undoing a `node_set` that added a line used to leave it; the undo now carries `"value": null`.

## [0.30.0] — 2026-11-25

### Added

- **`missing_file`: `scene validate` now fails a scene that names a file which is not there.** An `ext_resource` whose `res://` path does not exist makes Godot refuse the whole scene at run time ("referenced non-existent resource"), and until now such a scene validated clean: only `project run` said so, and only for scenes the run loaded. It is an error, with the line and the path. It is skipped when `--project-root` holds no `project.godot`, and when the project's uid cache maps the reference's uid to another file, since Godot loads by uid first and `uid_path_mismatch` already reports that. It costs one file lookup per reference: on a scene with 16 references, `scene validate` took 3.1 ms before and after.
- **`project validate` finds every reference to a missing file in a project, without starting Godot.** It reads `project.godot`, every `.tscn` and `.tres`, and every `.gd`. Errors: a missing `ext_resource`, a missing `preload` or `extends "..."` path (the script does not compile), the main scene, and an autoload. Warnings: a `load()` of a literal `res://` path, which fails only when the line runs, and other paths in `project.godot` such as the icon. `missing_files` lists each missing path once with how many references name it. Paths built at run time, C#, shaders and folders with `.gdignore` are not read. On a generated project of 6,000 scenes and 3,000 scripts (105,000 references) it took 145 ms and 5 MB; it reads only the first 64 KiB of each scene, where the references are, and looks each path up once. Across Godot's 140 demo projects (534 scenes and resources, 460 scripts, 2,021 references) it reports one error, a `run/main_scene.mobile` naming a scene the demo does not have, and seven warnings, all paths that are not there; `scene validate` reports no `missing_file` on any of the 534. With one reference broken in each of 441 scenes and 57 scripts, both commands named every one. A `.translation` whose `.csv` is present is not reported, since Godot writes it on import; the first draft warned about four in the translation demo.

- **`project validate` says where a missing file went.** A file moved or renamed by hand keeps its uid, in its `.uid` or `.import` sidecar or its own header, so an issue for a reference that carries one has `found_at`, the file with that uid now, and `found_by: "uid"`. Without a uid match, the only file of the same name is offered as `found_by: "name"`. Trial 50 matched five paths by comparing uids itself. The index behind this is built on the first missing file, so a healthy project does not pay for it.
- **`project validate` reports `uid_path_mismatch`** when a reference's path is right but the project's uid cache still maps its uid to a file that is gone. Godot follows the uid before the path, so the scene fails to load until `project import` rewrites the cache, which `project run` does before it runs. Trial 50 retargeted a renamed sound and got a clean `project validate` while `scene validate` still failed.

### Fixed

- **`scene validate-batch` and `resource validate-batch` crashed on any project with a uid cache.** The cache was freed twice for each file. From the shell it was a segfault; over MCP the connection closed, three times in trial 50, which fell back to one `scene validate` per scene. It dates from 0.25.1.

### Changed

- **`project run --help` lists `frames_per_second` and `stray_keys`** among the result data, and says the run's window ignores the desktop pointer. The site covers 0.29.0: `--key`, `--hover`, stray keys and the tick rate on the run pages, theme override colours, order and `unknown_theme_override` on the UI page, the `add_node` recipe's `script`, and a script's float keeping its `.0`.

## [0.29.0] — 2026-11-19

### Added

- **`unknown_property` on scripted and instanced nodes.** A property line that neither the node's class nor its script declares used to pass, because a script might have declared it. With `--project-root`, `scene validate` now reads the script, built-in ones too, and the scripts it extends by path or `class_name`. For an instanced node it reads the instanced scene's root and its script. It warns about anything none of them declares, and suggests the nearest name: `HUD sets max_helht, which neither ProgressBar (the root of res://ui/health_bar.tscn) nor res://ui/bar.gd declares ... Did you mean max_health?`. Godot's loader sets such a line, ignores that it failed, and logs nothing, and the editor's next save drops it. A scene write says so at once, as it does for a 3D `position`. Anything the check cannot read is left alone: a script that defines `_set` or `_get_property_list`, C#, binary scenes and imported models. Across Godot's 396 demo scenes it reports nothing. Of 267 misspellings planted in their scripted and instanced nodes it caught 247, and the 20 it missed are in C# scripts, a binary `.scn` and scenes that inherit an imported model.
- **`unknown_theme_override`: a theme override the node's class does not offer, or of the wrong type.** Control's `_set` stores an override of any name, but only the class's own theme items are drawn with and saved, so `theme_override_colors/font_colour` changes nothing and the editor's next save drops it. `scene validate` and every scene write now say so, and suggest the name meant: the same item under its right data type (`theme_override_constants/font_shadow_color` is a color), or the nearest spelling. A Node2D with a theme override, and a color override set to `5`, are reported too. An instanced node is checked against its scene's root. The names come from the engine binary (`tools/gen_theme_overrides.sh`, `src/godot/theme_overrides.zig`), since the class reference leaves out a few, FileDialog's `load`, `save` and `clear` icons among them; 4.7 offers none that 4.8 lacks, and CI reports any engine that offers one the table does not. None of the 916 theme overrides in Godot's demo scenes is reported, and of 115 misspellings planted in them it caught all but one, inside another scene's instance.
- **`project run --key enter@20`** presses a real key, with `ctrl+`, `shift+`, `alt+` or `meta+` before it and a frame range like `--press`. A Button's shortcut sees it and the input map turns it into the actions that bind it, so one run proves the binding as well as the code. `--press` sends the action itself, which Godot never passes to a shortcut (`Viewport::_push_shortcut_input_internal` takes only key, joypad-button and shortcut events), so trial 47's run passed while its Start shortcut never fired. `--press`'s help now says so.
- **`project run --hover <node>@<frame>`** moves the cursor over a node without clicking, for its hover style. A click presses the button too, which may hide it; trial 47 needed a probe script to see a red hover colour. The hover is re-sent each frame until a click, so the real pointer crossing the window cannot clear it before the frame is taken.
- **`project move` moves several files, or a folder, in one call.** Repeat `--from` with a `--to` folder ending in `/` and each file goes there keeping its name; a folder `--from` moves whole, and the folders it empties are removed. `moves` lists each. Every destination is checked before anything moves, so a clash (`destination_exists`) leaves the project as it was. Trial 47 spent six calls on six files. Over MCP `from` is now an array, and a single string is still accepted, as it is for any repeatable option.
- **The `add_node` intent recipe takes `script`**, as `player_2d` does. Trial 48 reached for it first and needed a separate `assign_ext` step.
- **`project run` reports `frames_per_second`.** A frame is one physics tick, so 60 frames is one second only at Godot's default rate; trial 48's project ran 120 ticks a second, and the docs' "60 is one second" was half a second there. The `--frames` help and the agent rules now say so.
- **`project run` names a key it did not send** (`stray_keys`, with a message). macOS gives the run's window keyboard focus as it opens, so a key typed into another app then lands in the game: a stray P paused one of trial 48's reproduction runs. Godot gives real and synthetic keys the same device id, so the run cannot drop them; it says what reached the game instead.

### Changed

- **The class table, property order and 4.8 export option list come from Godot 4.8-beta3**, and CI's prerelease round trip runs against it. Beta3 renamed `Line3D`, the base of `Trail3D`, to `LineBase3D`; nothing else in the class reference, the registered property order or the export options changed since beta1.

### Fixed

- **A `project.godot` with a multi-line string failed every project command.** Godot writes `config/description` over several lines when it has them, and the parser read one line per value, so `project show`, `project settings get`, `project input list` and the rest failed with a bare `InvalidFormat`, and `project run` said the project had no main scene. 136 of 278 such calls on Godot's own demo projects failed. Values now run to the first newline outside a string or bracket, and all 139 demo `project.godot` files write back byte for byte. A file that still will not parse is `unparseable_file`, naming it, and `project move` refuses before moving anything rather than leave the main scene or an autoload pointing at the old path (trial 47).
- **`scene extract` dropped a connection on the extracted node itself.** The instance keeps that node's name and path, so `[connection signal="pressed" from="StartButton" to="."]` is as valid after the extraction as before, and Save Branch as Scene keeps it. Only a connection reaching a node below it is dropped now. Its script warnings had the same fault, listing `$StartButton.hide()` as crossing a boundary; they now list only paths below the node, and `%Name` for a unique node that moved. The instance also goes back where the node was among its siblings, not last (trial 47).
- **`theme_override_constants/outline_size = 8` was written `8.0`.** `outline_size` is on the list of names written as floats; theme constants and font sizes are ints whatever they are called (trial 47).
- **`project move` said the uid cache was stale when there was none.** The note now appears only when `.godot/uid_cache.bin` exists.
- **A `project run --click` could press nothing.** The desktop pointer sends real motion events to the run's window, and one arriving between a click's press and its release left the press outside the button, so the release pressed nothing. Trial 48's run logged three pause toggles for four inputs with `"clicks":2` and no error, and a reproduction lost one click in five. The run's window now takes no mouse events from the desktop (`mouse_passthrough`), so only the run's own input reaches the game, and each release is preceded by a move back to its point.
- **A whole number for a script's float was written without its `.0`.** A JavaScript MCP client sends `12.0` as `12`, so trial 48's `min_speed: 12.0` came out `min_speed = 12` where the editor writes `12.0`. With `--project-root`, `scene set-property`, `node_set` and `instance_add` now read the node's script (or its instanced scene's root script), and the scripts it extends, and write a float where the variable is typed `float` or defaults to a float literal, and an int where it is an int.
- **Theme overrides were written in the order given.** The editor writes them grouped by data type (colors, constants, fonts, font sizes, icons, styles, sounds) and, within a type, in the order the class binds them, so trial 48's `font_size` before `outline_size` was reordered by the editor's next save. The override table now keeps the engine's order, and a write follows it. Godot's demo scenes all already follow it, and a save changes the same 4 of 396 as before.
- **`project move` took no session "before" copy.** The scenes a move rewrites, the moved ones under their new path, are now copied first as any other write does, so `scene diff` shows a session's moves too. Trial 48's copy of `Main.tscn` was taken after its moves.
- **`project run` says when the project's `.gitignore` does not ignore `.godot/`**, which the run's import fills, and that the `still in use at exit` lines in `stderr_tail` are Godot's shutdown report, which `error_count` leaves out. Trial 48 read the second as a contradiction beside "no errors".
- **`unknown_property` on SoftBody3D's `pinned_points`**, which the class handles in `_set` and the class reference does not list. Godot's soft body demo hit it once instanced nodes were checked.

## [0.28.0] — 2026-10-28

### Added

- **`project new` writes `config/features` and `config/icon`, as the project manager does.** The features name the Godot version, from `--godot-version` or the Godot on the path, and the renderer, from `--renderer` (`forward_plus`, `mobile` or `gl_compatibility`, with the `[rendering]` lines the project manager adds for the last two). godot-cli reads the version back to choose the input-map layout and the export option list, so a project it made used to get the newest of each whatever Godot it was for. The file matches Godot 4.7's and 4.8's own save of it byte for byte.
- **`project new` writes the `.gitignore` and `.gitattributes` the project manager writes.** The `.gitignore` holds `.godot/` and `/android/`; `.godot/` is Godot's cache and where export secrets go, so without it one `git add .` committed `.godot/export_credentials.cfg`. A file already there is kept, with a message when an existing `.gitignore` does not ignore `.godot/`. `--no-vcs` skips both. `vcs_files_written` lists what was written.
- **`project export apply` says what it changed in each preset.** `changes` lists, under each updated preset's name, every value the apply changed, old to new: `[preset.N]` keys, `options/<name>`, `platform`, `rename` and `runnable`. A secret is listed by name with `secret: true`, never by value, and anything not listed was kept. Trial 40 grepped both files to confirm a teammate's settings survived a repair.
- **`project export build --all`** exports every preset to its own `export_path`, carrying on past a failure. `results` holds one entry per preset, with `ok` and what a single build returns, and `built` and `failed` list the names. A preset Godot cannot find, or with no `export_path`, is skipped and says why.
- **`project export validate` warns when this machine has no export templates for the Godot on the path** (`export_templates_missing`), naming the folder it looked in. Trial 43's validate passed and its build then failed for every preset.
- **`project export validate` checks this machine for an Android export.** It reads the editor's own settings file and warns when `export/android/java_sdk_path` is unset or has no `bin/java`, when `export/android/android_sdk_path` is unset or lacks `adb` or an `apksigner`, when there is no debug keystore, and when a release keystore is given in part. Godot refuses an export for each of these, and trial 39 met them only after a full Godot run. They are warnings, since a release may well be signed on another machine.
- **`scene new --script`** attaches a script to the new scene's root, with its uid when `--project-root` finds one. Trial 42 needed `scene new`, `scene ext add` and `scene set-property` for a one-node test scene.
- **Input events in words.** `project input list` gives each action's `events`, and `project input apply` returns `actions` with the same, on a `--dry-run` too: `"A (physical)"`, `"Ctrl+S (physical)"`, `"mouse left"`, `"joypad start"`, `"joypad left_x -1.0"`, with `"(device 0)"` when pinned to one device. Trial 42 read raw `Object(...)` text to confirm its bindings.
- **`unknown_method`: a connection to a method the receiver does not have.** `scene validate` follows the receiving node's script, and the scripts it extends by path or by `class_name`, to an engine class, and warns when nothing on the way defines the method. Godot loads such a scene and logs "Method not found" each time the signal fires. Trial 41 connected `_on_sitt` in a dry run unwarned. The class table now carries method names to make this possible (718 classes, 4350 methods), Object's and RefCounted's included.
- **Two checks run on every scene write.** A write that adds a 3D node's `position` (or `rotation`, `scale`, ...), which the editor never stores, or a connection to a method the receiver does not have, says so in `messages` at once, on a `--dry-run` too. Trial 37 set `position` on a 3D node and only learned from `scene validate` afterwards.
- **`scene compare-godot` lists what it left out.** `skipped` names every difference in the parts the comparison does not cover: an ext_resource id, a uid only one side has, `load_steps`, a sub_resource's fields, a connection or other section on one side only. A match with an empty `skipped` means the files agree everywhere. Trial 37 diffed the files by hand to learn that.
- **A session keeps a "before" copy of each scene.** The MCP server, or a shell with `GODOT_CLI_SESSION` set, copies a scene to `.godot/godot-cli/session/<its path>` before the session's first write to it, and says so, so `scene diff` can show what a session changed without `--snapshot` on the first write.
- **`project run` frames a 3D scene that has no camera.** It adds a temporary Camera3D framing everything visible, and a light when the scene has none, for the capture only: neither is written to the file, and `auto_camera` says it happened. The frame used to be the clear colour alone. `--no-auto-camera` captures what the game itself shows.

### Changed

- **A write puts each section's properties in the order the editor writes them.** That is the base class's first, each class's in the order it registers them, a Control's theme overrides after Control's own, then `script`, the script's variables and metadata. godot-cli kept the order they were given, so `mesh` before `transform` on a MeshInstance3D, and the editor's next save reordered them. The order comes from the editor binary (`tools/gen_property_order.sh`, `src/godot/property_order.zig`), since the class reference lists properties alphabetically. A section holding a property it cannot place keeps its order. Across the 396 scenes in Godot's demo projects, a save now changes 4: two that lack unique_ids, and two saved by an editor older than 4.8, whose order 4.8 itself also changes.
- **`project resave` saves a scene the way the editor does.** It used to load the file and save it, so the copy held what the file said: a 3D node's `position` survived into it and matched, where the editor writes `transform` (trial 37). Godot now runs headless with the editor hint and builds the scene as the editor holds one: in edit state, as the edited scene, in a viewport the project's size, for a few frames so deferred updates land. Then it sends the pre-save notification, applies any `reset_on_save` RESET animation, packs and saves with the editor's flag. So `compare-godot` against the copy fails on what the editor would store differently, and says which: `node Lamp: here only: position; the Godot save only: transform`. Nothing outside `.godot/` is written. `--no-build` keeps the old load-and-save, and `built` says which ran. Building at runtime instead, the first attempt, lost scripts and editor-only lines such as `anchors_preset`; across Godot's 396 demo scenes it now saves every one but the 20 that use C#, and matches a plain load-and-save on 325 of the 343 both can handle; the rest differ in imported models' nodes, lines an older editor wrote, or values the scene computes when built.
- **`scene compare-godot` compares properties and their values, not their order**, and names the difference: properties on one side only, or the first value that differs. A different order is listed in `skipped`, since the editor's next save reorders it without changing what it says.
- **The 4.7 export option list comes from Godot 4.7.2**, which raised the default iOS minimum to 15.0 and macOS's to 11.00 (x86_64) and 13.00 (arm64). A project's features name only the minor version, so the list follows the newest release of it.
- **An export issue about an option points at the file holding it.** Each `project export validate` issue has a `file`, and an option set only in `.godot/export_credentials.cfg`, such as a missing keystore, points there and at its section's line, not at the committed file's header.
- **`project settings set` writes numbers, booleans and Godot values unquoted.** `--value 640` was written as the string `"640"`, and `PackedStringArray("4.8", "Mobile")` as a quoted string. A bare word is still quoted, and `--raw` still stores the text exactly.
- **A command-line error inside a handler carries its details.** `project export build` with neither `--preset` nor `--all`, for one, names the field and the fix; before, `failure.details` was null.
- **`unknown_signal` follows a script's `extends`**, so a signal declared in a base script is no longer an error. Godot's finite state machine demo hit it.
- **The rules say how to check a change with no scene in it**: `project input validate`, then `project run --press` on a scene that reacts to the action.
- **CI's export option check ignores what only the macOS editor offers** (App Store, the Xcode tools, the default codesign tool) when it runs on Linux, and an engine older than the table it is checked against is reported, not failed.
- The code uses Zig 0.17's `allocator.print` in place of the deprecated `std.fmt.allocPrint`.

### Fixed

- **A write corrupted multi-line text in a scene.** The parser read a value one line at a time and trimmed each line, so a Label or RichTextLabel's text lost its indentation and had its blank lines moved out of the string, and a line of BBCode starting with `[` was taken for a new section, failing the parse. A value that runs over several lines is now kept whole, byte for byte.
- **A save renamed resource ids Godot keeps.** An ext_resource and a sub_resource may share an id (`"1"` for both is common in files the editor saved before the `Type_xxxxx` ids), and godot-cli treated them as one namespace: every write renamed the sub_resource, and `scene validate` called it `duplicate_scene_id`, an error. A rename now also reaches a node's `instance=ExtResource(...)`.
- **A save gave new unique_ids to overrides inside an instance.** An override section carries the unique_id its node has in its own scene, so every copy of an instance repeats it; godot-cli replaced the repeats, and validate called them `duplicate_node_unique_id`.
- **A scene with a node parented inside an instance crashed every write**, indexing past the node list, and validate called it `node_parent_order`.
- **`groups=[...]` was written `groups= [...]`**, and consecutive `[editable]` lines were split by blank lines; Godot writes neither.
- **`property_type_mismatch` on a node-typed property saved as a path.** `layer_viewport = NodePath("SubViewport")` is how Godot stores a property typed as a node.
- **`unknown_property` on properties a class handles in `_set`**: Bone2D's `length`, PhysicalBone3D's `bone_name`, AudioListener3D's `current` and a few more, which the class reference never lists.
- **`project export build`'s summary said "see errors" when Godot's reason was on the `ERROR:` line itself.** It now quotes it.
- **`project new --dry-run` left `icon.svg` out of what it would write** (trial 43).
- **Sub_resources are written in the order Godot's save writes them**: each after the ones it refers to, reached by walking the nodes in order and each resource's properties sorted by name. They kept the order they were added in, so a material added before a second mesh sat where the editor's save does not put it. `compare-godot` now lists a different sub_resource order in `skipped`, where it said nothing (trial 46). A save still changes only the same 4 of the 396 editor-saved demo scenes.
- **New sub_resources added by separate commands shared one random suffix** (`PlaneMesh_5xgho`, `BoxMesh_5xgho`), because the id generator is reseeded from the scene's path for every command. Each now draws a suffix no sub_resource in the file uses, as the editor gives every resource its own; a second one of a type gets a fresh suffix rather than `_2` (trial 45).
- **`--snapshot` on a write whose file did not exist yet, such as `scene new`, was skipped in silence.** It now says there was nothing to copy (trial 44).
- **A failed `project resave` always said Godot "could not load and save" the file.** It now says which check failed: a non-zero exit, no copy written, or a run that saved and then stopped on a signal (trial 44).
- **Input events name the face buttons by position too**: `joypad a (south)`, since an intent giving `south` came back as `joypad a` (trial 44). `project run` reports `auto_light` beside `auto_camera`, and the rules say `project export validate` needs no export templates while a build needs them for the exact version. The rules also say GDScript files are the one thing written by hand, and when to pass `--no-auto-camera` (trial 45).
- **`scene diff --properties` listed an added sub_resource by id and type only.** Its values are now listed, as an added node's are; trial 43 had to read the file for a new PlaneMesh's `size`.
- **`uid_not_in_cache` said only that a uid was missing from the cache.** It now says that is usual for a file Godot has not imported yet, such as a script just attached with `scene new --script`, and that `project import` clears it.
- **The rules and `--press` say what a press proves**: it sends the action itself, not a key or button, so the bindings are what `project input list` reports. The scene-authoring doc's recipe list gains `camera_3d` and `place_3d`, and the rules say the temporary camera brings a light (trial 43).

Godot's own demo projects (533 scenes and resources the editor saved) were the test bed for the fixes above. 0.27.1 reported 549 issues on them, 476 of the files round-tripped byte for byte, 2 failed to parse, a save would have changed 161 of the 396 scenes, and 7 crashed or failed. Now every file round-trips, the only issues are 58 `control_under_node2d` layout warnings and 3 real missing methods, and a save changes 2 scenes, both only by gaining the unique_ids the editor adds.

## [0.27.1] — 2026-10-27

### Fixed

- **Godot 4.8-beta1 rewrote the export presets godot-cli wrote for a 4.8 project.** The 4.8 option list came from 4.8-dev7, and beta1 changed it: Linux, macOS and Windows gained `debug/export_debug_symbols`, visionOS lost `capabilities/performance_gaming_tier` and `capabilities/performance_a12`, iOS moved those two, and macOS reordered its architecture choices. So the first save in the beta1 editor added and moved lines nobody had asked for. Nothing was lost, but every preset file showed a diff. The 4.8 list is now generated from the beta1 editor, and a preset godot-cli writes for all seven platforms matches beta1's own save byte for byte. Godot 4.7 projects are not affected.

### Changed

- **The class table is regenerated against Godot 4.8-beta1.** It has one property more and one fewer. `RichTextLabel.resource_access_flags` is new (engine commit `6969b00117`), and `Light3D.shadow_contact_shadows_opacity` is gone (`f2b24fac07`). That property only ever existed in 4.8 prereleases, so a scene still setting it now gets an `unknown_property` warning, which is what beta1 does with the line too.
- **CI's prerelease round-trip job runs Godot 4.8-beta1**, up from dev7. Scenes and export presets round-trip against it there, and an input map godot-cli wrote came through a beta1 save unchanged.
- **godot-cli builds with Zig 0.17.0, and no longer with 0.16.** This only matters when building from source: release binaries and the installer are unchanged. The port was small: `@splat` in place of the removed `**` array repetition, `std.ascii.findIgnoreCase`, the lowercase `builtin.mode` tags, `addPassthruArgs` in `build.zig`, and `zig fmt`'s own `@backingInt` upgrade. The same 275 tests pass, all six release targets build, the Godot 4.7 and 4.8 round trips pass, and the Windows build runs under wine.

## [0.27.0] — 2026-10-13

### Added

- **`project export`: export presets, written the way the editor writes them.** A session asked to set up export settings found nothing in godot-cli for `export_presets.cfg` and had to hand-edit it. That file is easy to break without noticing: Windows must be `Windows Desktop`, a gap in the preset numbering hides every preset after it, and in either case Godot drops the preset on its next save without a word. There are six commands:
  - `list` and `show` read the presets. Secret values are never shown.
  - `options --platform <p>` lists a platform's export options with their defaults, types and choices.
  - `apply` creates, updates, renames and removes presets from an intent. Values are typed by the option, so `"gradle_build/export_format": "AAB"` is written as `1`. A misspelled option is refused with the nearest real name.
  - `validate` reports what Godot would drop or reject. That includes Android settings that need a Gradle build, such as an AAB, and a keystore missing from this machine.
  - `build` runs the export, and names the missing template when there is none. When Godot refuses, it returns the reasons Godot lists under its `ERROR:` header, not just the header.

  A hand-written file is repaired rather than trusted, and nothing in it is lost:
  - A preset past a gap in the numbering is read, where Godot would stop at the gap, and the next write renumbers it.
  - A platform Godot does not match (`Windows`) is corrected by naming the right one. Its settings stay.
  - A secret found in the committed file moves to the credentials file, and the result lists it.

  `list` and `show` flag the presets Godot would skip, with the fix. Trial 39 met this exact file before these changes went in. It got everything right, but only by deleting and retyping Windows, and by reading the raw file to recover the Linux settings the tools could not see. Trial 40 ran the same task after them.

  An export folder inside the project gets a `.gdignore`, as Godot recommends. Without one, Godot imported a web build's icons as project files, and the next `all_resources` export would have packed that build into the game.

  Every option a platform has is written, in the editor's order, so opening the project in the editor changes nothing. Secrets go to `.godot/export_credentials.cfg`, where the editor keeps them, not to the committed file. The command warns when no `.gitignore` covers `.godot/`. Export options appear in no class reference, so the option lists come from the editors themselves: `tools/gen_export_options.sh` has Godot 4.7 and 4.8 each save a full preset for every platform. A preset written from scratch for all seven platforms matches each editor's own save byte for byte, and CI has the real editor re-save presets godot-cli wrote and checks nothing changes. Trial 38 set up Windows, Linux, Web and Android presets from a plain-English request, without a hand edit, and built three of them. The fourth failed only for want of an Android SDK, and the trial's findings are the Android checks, the `.gdignore` and the error reasons above.

- **`scene node move --index`, and `--index` on `scene node add` and `scene node reparent`.** Child order is draw order in 2D and layout order in a container, and nothing could set it. A session building a button bar wanted Leave to stay rightmost after adding two buttons. Its only option was to reparent buttons to the parent they already had, which happens to put a node last. `--index` counts as Godot's `move_child` does: 0 is first and -1 is last. An index past the end is refused, and the error says how many children the parent has. The `node_add` and `node_reparent` patch ops take `index` too, and the undo of a reparent now puts the node back in its old place rather than last.
- **`scene set-property` reports `written`: the text that went into the file.** `value` is still what was given. They differ when a float is given as a whole number: `--value 3` on `light_energy` is written `3.0`. Trial 37 only saw `3.0` by running a diff afterwards. With several properties, as with `value`, it is the first.

### Fixed

- **`project input apply` wrote events in a layout no editor writes, so the editor's next save rewrote every action.** A session applied 28 actions, and the next `godot --headless --import` rewrote all of them with no change in meaning. Godot 4.8 writes each property of an event on its own line, with a space after the colon, after engine commit d3a753d31d. Godot 4.7 and earlier write an event on one line but end it with a line break, so a list reads `)\n, Object(`. godot-cli wrote neither form. It now writes the layout of the project's version, from `config/features`. A project the editor has never opened names no version and gets 4.8's layout, as the export option lists do. A whole-number deadzone is now written `1.0`, as the editor writes it. The 4.7 and 4.8 editors both re-save the result byte for byte, and tests hold both saves as fixtures. A missing `axis_value`, `type`, `events` or `name` in an input intent now names the field; before, the failure had no details.
- **A subcommand that does not exist printed its group's help and exited 0.** `scene node move` on a binary without it looked like it ran, with `--json` too, and trial 41 had to notice that the output was help text. It now fails as `unknown_command` (exit 2), and the message lists the subcommands there are.
- **`project run` ran a project with no window size at 640x360.** Godot opens such a project at 1152x648, so the run showed a smaller window than the game has. In trial 41, a bottom button bar was off-screen in every frame and the run still passed. The fallback is now Godot's own size. The plain `godot` commands in the docs no longer pass `--resolution 640x360` either.
- **`project run` said it ran every frame when the game quit early.** A click on a Quit button ended the run at frame 12 of 30, and the summary said "ran 30 frame(s)". It now says the game quit after 12 of 30.
- **`project run` on a project with no main scene failed late and vaguely.** It imported for eight seconds, failed as `checks_failed` with no details, and pointed at a `stderr_tail` it had not returned. Godot's reason was only in the log. It now fails at once as `no_main_scene`, and the hint names `--scene` and the setting. A failed run's summary now points at `log_tail` when there is no stderr to show. Trial 42 found all three, and the input help now says that `physical` defaults to true.
- **`scene connection add --dry-run` said "connected".** It now says "would connect".
- **`scene node reparent` warned about script references that still work.** The same session reparented a button to the parent it already had, to move it last. Every `%Act` line in the scene's script came back as "moved to another parent, so the reference no longer resolves". Neither part was true:
  - The parent was the same, so no path changed. A reparent to the same parent now lists no references, and its summary says the parent did not change.
  - A `%Name` reference resolves through the scene's root, which a reparent within the scene does not change. A reparent now lists only references by path, `$HUD/Act` and `get_node("HUD/Act")`.

  A rename or a removal still lists `%Name` lines, but only for a node marked `unique_name_in_owner`. Every structural command now matches a reference only up to a name boundary, so `%Act` no longer matches `%Actor`.
- **A whole number given as text for a float property was still written without `.0`.** `scene set-property --property light_energy --value 2` wrote `light_energy = 2`, where the editor writes `2.0`. So did `--property`/`--value` on `scene node add`, `scene sub add` and `resource new`. 0.26.0 fixed this for JSON numbers (`--properties`, patches and intents) and its notes said `set-property` was covered. Only its `--properties` form was. The text path now asks the class table the same way: a float property keeps its `.0` and an int property drops it. `--raw-value` still writes the text as given.
- **`scene validate` called a correct `JSON.data` a type mismatch.** The class table typed it as a resource reference, where any value is right, such as `data = {...}`. The engine's source docs include a page for the Variant type itself, so the table generator read "Variant" as a class name. It now maps Variant to "any value". The class-table drift check found this: against a binary's own class reference it could never report clean.

### Changed

- **`scene diff` takes `before` and `after`, and `scene compare-godot` takes `file` and `reference`.** Over MCP, `scene_diff` took `a` and `b`, and `compare-godot` took `file`, `saved` and `reference`, where `saved` and `reference` were the same thing. Trials 35 and 36 both tripped on it. A single pair for both commands would have meant flipping `scene diff`'s argument order, and that would silently swap "added" and "removed" for every existing caller. So each command names its files for what they are, in the order it already took them. Over MCP the old names `a`, `b` and `saved` still work. On the command line nothing changes: the files are positional, `--reference` stays, and the diff result keeps its `_a`/`_b` keys (a is before).
- **The class table is regenerated against Godot 4.8-dev7**: the new `OpenXRFoveatedInsetViewport` class, FileDialog's `drive_selector_enabled`, `filters_enabled` and `navigation_buttons_enabled`, and two editor settings. AcceptDialog, ConfirmationDialog and FileDialog no longer redeclare `title`, which they now inherit from `Window` with the same type. No class or property that validated before stops validating. The table was generated from the engine source at the dev7 commit, as `CONTRIBUTING.md` says. A `--doctool` dump from a non-Mono binary leaves out the Mono classes and redeclared members.
- **`scene compare-godot` and `project resave` say what a match does not prove.** `project resave` has Godot load the scene and save it without building it, as the editor would before a save. So a line the editor would replace comes back unchanged, and the comparison matches. One such line is `position` on a 3D node, which the editor stores as `transform`. Trial 37 found it. Both descriptions now say so, and name `scene validate`'s `property_not_stored` warning as the check that catches it.
- **CI's prerelease round-trip job runs Godot 4.8-dev7**, up from dev4, three prereleases behind. It exists so a format change shows up here before it shows up in a user's diff, and dev7 had been out a week. The round trip passes against dev7, and the drift check now reports the table as current.

## [0.26.0] — 2026-09-25

### Added

- **The installer works on Windows.** `install.sh` refused on anything but macOS and Linux, so a Windows user unpacked the archive and wired up the env file, the skill and the docs by hand. It now detects Git Bash, MSYS2 and Cygwin, fetches the `.zip` rather than the tarball, unpacks it with whichever of `unzip`, `tar` or PowerShell is present, and installs `godot-cli.exe`. Verified end to end by faking the platform on macOS — real Windows archive, real checksum, real unpack — and the `godot-cli.exe` it installed was then run under wine.
- **`install.ps1`, for Windows without a POSIX shell**: `irm https://raw.githubusercontent.com/unabated-games/godot-cli/main/install.ps1 | iex`, with `-InstallSkill` and `-AddToPath`. Same checksum verification, same layout. **It has not been run on Windows** — there is no PowerShell on any machine its author can reach — so the Git Bash path is the recommended one and the docs say so. Its assumptions about the archive were checked against the real artifact, which caught two mistakes before it shipped.
- **`project resave <file>`: Godot's own save of a scene or resource, as the reference for `scene compare-godot`.** It imports first, unless `--no-import`, then has Godot headless load the file and save a copy. The copy goes to `.godot/godot-cli/resave/<its path>` by default, never over the file itself, which it refuses as `resave_over_source`. Trial 35 wrote that GDScript by hand and ran Godot from the shell to get the same thing. A copy saved to a new path has its ext_resource ids renumbered and its uids left out. That is how Godot writes a save to a new path, and `compare-godot` allows for both.
- **`camera_3d` and `place_3d` recipes place and aim a 3D node.** `camera_3d` adds a `Camera3D` at `position` facing `look_at`, with optional `current` and `fov`. `place_3d` sets an existing 3D node's `transform` the same way. Each point is `[x, y, z]` or `"Vector3(x, y, z)"`. The basis is Godot's `looking_at` (-Z toward the point, +Y up), written row by row. Trial 35's camera, worked out by hand, comes out of `camera_3d` digit for digit, and a Godot re-save of the recipe's output matches it.
- **`uid read <file>`: the UID a file records, read from the file itself**, so it needs no uid cache and works on a fresh clone. It reads a scene or resource header, binary (`.res`, `.scn`) or text, a script's `.uid` sidecar, or an imported asset's `.import` file, and `source` says which. For a binary resource it also reports the class, whether the file is compressed, and the Godot version that saved it. A file that records no UID fails with `no_uid_recorded` and says why. Until now the only route to a binary resource's UID was `uid cache lookup`, which needs the project opened in Godot since the file last changed. Asked for by a user who needed a UID out of a binary resource and had no way to get one.
- **`project run` says when it ran a 3D scene with no camera**: `no_camera_3d: true`, and a message saying that unless a script adds a `Camera3D`, the frame shows only the clear colour, so the run proves the scene loads and not how it looks. It checks the scene and every scene it instances, and says nothing for a headless run or a scene it cannot read. Trials 31 to 34 each had to work out why their frame was grey. Adding a camera to trial 34's level made the note disappear and the meshes appear.
- **`scene compare-godot` compares UIDs, and says what differs.** A scene whose mesh uid had been swapped still reported `matches_godot_save: true`. The scene's uid and each ext_resource's uid are now compared wherever both files carry one. A reference saved from a script leaves them out, so a missing uid is not a difference. On a mismatch, `difference` names the first one. The descriptions now say what is compared and what is not (ext_resource ids, `load_steps`, sub_resources), and that the second positional and `--reference` are the same thing. A node's `instance` is now compared by the scene it names, not by its ext_resource id. Compared literally, every instanced node was a mismatch against a save to a new path, which renumbers those ids; `project resave`'s own test caught it.
- **`scene normalize` reports `changed`: whether the save changes the file.** So `--dry-run` answers "is this already written the way a save writes it?". A dry run also returns `preview_sections`, and says when a save would change only blank lines or section order. `scene apply --dry-run` now also runs the uid refresh a write does, so both previews show a write's exact text.
- **`scene validate` warns about a 3D node placed with `position`, `rotation`, `scale`, `quaternion`, `basis` or a `global_*` property (`property_not_stored`).** Godot loads such a line but never writes one, because a 3D node stores its placement as `transform` (`node_3d.cpp` gives those properties editor-only or no storage). So the editor's next save turns the line into `transform = Transform3D(...)`, a diff nobody asked for. The warning gives the `transform` form to use. Before shipping it was swept against Godot 4.8's own output: every instantiable `Node3D`, `Node2D` and `Control` class (218 of them), moved, rotated and scaled, then saved. Godot wrote `transform` for all 111 3D nodes and `position` for the 2D ones, and the check flagged nothing. No `Node3D` subclass in the class table declares its own property by any of those names.
- **`scene diff` reports resources**: ext_resources added, removed, or changed in type or uid, keyed by path because their local ids are renumbered freely; and sub_resources, keyed by id. With `--properties`, a sub_resource's changed properties are listed too, addressed as `SubResource("id")`. Added and removed nodes carry their `unique_id`, and a node whose `unique_id` changed at the same path is reported as `unique_id_changed`. Trial 32 had to find an added ext_resource through `scene describe`.
- **Every scene and resource write takes `--snapshot <path>`**: a copy of the file as it was before the write, for `scene diff` or `scene restore` afterwards. It is taken once per command, before anything is written, whether the command comes from the shell, a `batch` step, or MCP. A dry run takes none, and on `scene restore`, where `--snapshot` names the file to restore *from*, nothing is copied over it. `scene apply --auto-snapshot` now defaults to `.godot/godot-cli/snapshots/<the scene's path>` under the project root, where Godot imports nothing, instead of beside the scene. Trials 31 to 33 each kept a "before" copy by hand, and trial 32 left MCP to do it.
- **`scene apply --dry-run` returns `preview_sections`**: the exact text of every section a write would add or change, after the same uid refresh and save preparation a write does. Trial 33 needed a patch's text before writing it, and only `scene node add` could show one. On a patch that set a property and added a node, both previewed sections appear verbatim in the file the real write produced.
- **`scene node add --dry-run` and `scene instance add --dry-run` return `section_text`**: the section a write would put in the file, after the same preparation a write does, `unique_id` included. Trial 32 dry-ran an add to see how a property would be written and got no text back. The descriptions say the preview's `unique_id` is the one a write assigns, being seeded from the scene's path. Trial 33 could not tell that, and worked around it with a patch op that pins the id.

### Fixed

- **Saving a scene rewrote correct UIDs on its references to binary resources (`.res`, `.scn`) whenever the project had no `.godot/uid_cache.bin`, which is every fresh clone, since `.godot/` is gitignored.** Any write with `--project-root` did it. In the reproduction, a `set-property` on an unrelated node replaced `uid://bc628hhe4x5yp` with `uid://byggqned6p7ih` and exited 0. Godot then warned `invalid UID … using text path instead` on every load, and the reference no longer survived the file being moved, which is what the UID is for. A binary resource keeps its UID inside its own header, and godot-cli read headers only from `.tscn` and `.tres` files. For anything else it computed a UID from the file's bytes, and those bytes contain the UID, so the hash can never equal it. `scene ext add` of a `.res` with no cache wrote a wrong UID the same way. godot-cli reads the binary header now, including the compressed form the editor saves by default, and a save repairs references the old behaviour damaged. Found while looking into the request above.
- **Rewriting a scene put a blank line between consecutive `[ext_resource]` lines, so even a no-op `scene normalize` of a file Godot saved was not byte-identical.** Godot writes that block as adjacent lines and puts one blank line after it (`ResourceFormatSaverTextInstance::save`), so every scene with two or more ext_resources got a diff on lines nobody had touched, the first time godot-cli wrote it. No Godot-saved fixture had more than one ext_resource, which is how this went unnoticed. A new one, `multi_ext_godot_saved.tscn`, saved by Godot 4.8, has three. Files godot-cli wrote before lose those blank lines on their next edit, as they would on Godot's next save.
- **An added reference put `uid` after `id`, and an instanced node given a `unique_id` put it after `instance=`.** Godot writes `type, uid, path, id` on an ext_resource and ends a node line with `instance`. Both now land where the editor writes them.
- **`scene diff --properties` said nothing about an added node's properties, and gave an instanced node an empty type.** Trial 31 added a mesh with a `transform` and a `mesh`, got `property_diff_count: 0`, and fell back to `diff -u` for its answer. An added node now lists the properties it arrived with, and a removed node the properties it took with it. An instanced node reports its scene's root class when there is a project root, as `scene describe` does, and `PackedScene` when there isn't; `instance_path_a` or `instance_path_b` names the scene. `scene apply --dry-run --preview-properties` shows an added node's properties the same way.
- **`scene node get` on a missing node failed as `command_failed` with the message "Usage".** It now fails as `node_not_found`, naming the argument and the path. It gives the same hint `scene set-property` gives, including the one for a path inside an instanced scene. The two commands now share that code.
- **A float property given a whole number, or a JSON float that happened to be whole, was written without `.0`.** `{"light_energy": 2.0}` came out as `light_energy = 2`, where Godot writes `2.0`. That held through `scene node add --properties`, `scene set-property`, patches and intents. There were two causes. `{d}` prints 2.0 as `2`. And whole numbers were judged by a hand-written list of name prefixes, which matched `energy` but not `light_energy`. The class table now decides wherever the class is known: a float property keeps its fractional part and an int property drops it (`render_priority = 2`). The name list stays only as the fallback for classes the table lacks.
- **The tests against committed Godot saves had never run.** Nothing the test root reaches imported `src/godot/fixtures.zig`, or one test in `src/cli/json_input.zig`, so five tests had never run: three against the committed fixtures, one on JSON requests, and the block that pulls in the rest. `fixtures.zig` did not even compile any more. All 247 tests run now, where 241 did, on every platform, the Windows job included. The five older ones pass.
- **`scene validate` reported correct references to binary resources as `stale_uid_for_path`**, from the same hash. It did the same for a reference to an imported asset after the asset was edited and reimported: Godot keeps the UID in the `.import` file when the bytes change, and validate hashed the new bytes instead of reading it. Its suggested fix, `scene normalize`, could not clear the warning. Both cases now compare against the UID Godot recorded.

### Changed

One change alters JSON output that scripts may read: the UID numbers below are now strings.

- **A UID's number is a decimal string in JSON**: `uid decode`'s `data`, `uid create-for-path`'s `id`, and `uid cache list`'s `id` on every entry. A 64-bit number does not survive a JSON parser that reads numbers as doubles. JavaScript's parser, which Claude Code's MCP client uses, handed trial 30 `5402782583183944000` for `5402782583183943612`. `uid decode` also now prints that number instead of echoing its input back. And `uid create-for-path`'s summary now says what it is, the UID Godot would assign a *new* file, and points at `uid read`: on a binary resource it gives a plausible number that is wrong, and trial 31 named it as the easiest tool to misuse.
- **A missing uid cache fails as `uid_cache_missing`, not `io`.** "Could not read or write a file" read as a filesystem fault, on every fresh clone. The hint now names `project import` and `uid read`, and says what `scene validate` still checks without a cache. An unreadable cache is still `uid_cache_unreadable`.
- **The agent rules say how to instance a scene that has no catalog entry: by its path, with `--scene res://...`.** They showed only `--catalog-id`, and trial 31, whose project had no manifests, had to work the path form out from the tool schema. The fallback is now in the rules block in `how-to/agent-setup.md`, the component guide, the quickstart, the skill, and the MCP session prompt, which all state the same rule.
- **`project import` and `project run` say that the import writes into the project**: a `.import` file beside each asset, a `.uid` file beside each script, and `.godot/`. Trial 31 had been told to change nothing unexpected, and checksummed the whole project to prove what the import had touched. `project import` also says to commit those files, and why.
- **Descriptions corrected after trial 33.** `project run` said it captured "into capture/", but the default is under `.godot/`. The authoring doc called `--project-root` "ignored" on `scene node list` and `scene diff`, but both use it to resolve instanced nodes. `--properties` now says it wins when it and `--property`/`--value` set the same property. `scene diff` documents `instance_of`. The rules block now also says `--frames 5` is enough for a screen that does not move. After trial 34: `--snapshot` says why the copy belongs under `.godot/` (Godot reports a duplicate uid for a copy it can see, and may point `uid://` references at it); `preview_sections` says it comes in file order, with the unique_ids a write assigns; and the authoring doc shows how to place a 3D node with `transform`, basis row by row as Godot writes it. After trial 36: `project resave` says its check is semantic, not byte for byte, and why; and the rules name the `camera_3d` and `place_3d` recipes, and say that with no camera none of the scene appears. The rules' MCP note no longer says options lose "the dashes": only the leading `--` goes, and `--dry-run` is `dry-run`.
- **A pinned MCP server's refusal of a path outside the project says where a scratch copy can go**: under `.godot/`, which Godot does not import and which is normally gitignored. Trials 31 and 32 each kept a "before" copy of a scene to diff against. Trial 32 put its copy in `/tmp`, was refused with no way forward, and ran the godot-cli binary from the shell instead.
- **The agent rules say how they map onto MCP**, which has no `--json` or `--project-root` to pass. They also say that `project run`'s import writes `.import` and `.uid` files, which belong in version control, and that a 3D scene with no `Camera3D` renders a plain grey frame, so such a run proves only that the scene loads.
- **MCP tool descriptions name fields, not command-line flags.** Over MCP an option is a field: `--parent` now reads `` `parent` ``, a pinned server's `--project-root` reads "the server's project root", and "(with --json)" is gone, since MCP output is always JSON. That changes 86 of the 95 flag mentions an agent saw. The rest quote Godot's own command line, such as `godot --headless --path . --import --quit`, and stay as written. Every `properties` description also gains a constructor example (`"position": "Vector2(3, 0)"`, `"mesh": "ExtResource(\"2_rock\")"`). It uses a 2D position because that is what Godot stores: a 3D node stores `transform`, and `position` is never written for it, which trial 32 caught in a first draft that used `Vector3`.

## [0.25.1] — 2026-09-11

### Fixed

- **`scene validate --project-root` segfaulted on Windows whenever the project had a `.godot/uid_cache.bin`.** Not scene-specific: every scene in every such project. The validation context held a pointer to the loaded uid cache, and that pointer was taken inside a function that then returned the struct **by value** — so the caller's copy kept the address of a stack frame that had been left. macOS and Linux survive it because the return slot happens to land where the local was; Windows places the copy elsewhere, and the dereference is a crash with no message. The context is filled in the caller's own storage now, so the pointer is inside the struct it belongs to by construction. Reported by a Windows user who bisected it to the uid cache themselves.

### Changed

- **CI runs the Zig unit tests on Windows** (`zig build test-unit`, a new step that leaves out the shell-driven smoke tests — those assume a POSIX shell and drown the signal).
- **Release binaries are built `ReleaseSafe` rather than `ReleaseFast`.** Undefined behaviour now stops with a panic naming a line instead of a segfault naming nothing — the bug above cost a session of bisection to place, and a message would have placed it in one run. Measured on this workload: 3.0 ms per `scene validate` either way, with the binary 1% larger.

## [0.25.0] — 2026-09-11

### Fixed

- **`scene validate` called every `Packed*Array` property a type mismatch, including on files the editor wrote.** `Line2D.points`, `Polygon2D.polygon`, `Gradient.offsets` and `colors` — anything typed `PackedVector2Array`, `PackedFloat32Array` and the rest. Every one of those is documented as a class, so the generated table gave them the kinds of a resource reference and validate demanded an `ExtResource(...)` where Godot writes `PackedVector2Array(0, 0, 10, 10)`. A repo fixture saved by Godot itself had been failing validation this whole time. Found by sweeping 98 scenes before shipping the table below, which is the whole reason for sweeping.
- **The class table was missing 195 classes** — every class that lives in an engine module or platform rather than `doc/classes`: the tilemap family, `GridMap`, the CSG nodes, the audio streams. The generator only ever scanned `doc/classes`, so `scene validate` skipped all of them in silence. It scans `modules/*/doc_classes` and `platform/*/doc_classes` now. Godot moved the tilemap classes into a module for 4.8, so regenerating without this would have *dropped* `TileMap`, `TileMapLayer`, `TileSet` and `TileSetAtlasSource` from the table.

### Changed

- The class table is regenerated against Godot 4.8: 520 classes to 715. Strictly additive — no class removed, no property rule made stricter, so nothing that passed before can fail now except the two fixture files that are meant to.

### Added

- **`scene validate` reports how wide its result is**: `classes_checked`, and `unknown_classes` for every type the class table does not carry, with a message naming them. A class the table lacks is skipped rather than misjudged, so a clean result read exactly like approval of it — another session had to enumerate its node types by hand to find out whether "all scenes validate" meant anything for the scenes it had. A script's `class_name` or an addon class is expected in that list; a core class means the table is behind the engine.
- **CI reports drift between the committed class table and the engine it tests against**, from `tools/check_class_table.sh`. `src/godot/class_table.zig` carries a `godot_version` and nothing read it, so the table backing every `scene validate` property and signal check could fall behind the engine in silence. It has: against Godot 4.8-dev4 the engine's own class reference carries classes the table does not. Reported, never blocking — regenerating changes what `scene validate` enforces, so it stays a deliberate change. Prompted by another session finding the same shape in their own repo: a content-hash pin nothing verified.

### Fixed

- **An intermittent test-suite failure, roughly one run in twenty, that had gone unexplained for two days.** One CLI smoke test took its temp path from `mktemp /tmp/godot_cli_scene_XXXXXX.tscn`. BSD `mktemp` does not substitute when a suffix follows the `X`s: it returns that literal path, and a second concurrent call fails with `File exists`. The two test binaries run in parallel, so the step raced with itself and passed on every retry. It uses a temp directory now.

## [0.24.0] — 2026-09-10

### Fixed

- **A scene transition inside `project run` left the old screen on top of the new one.** `SceneTree.change_scene_to_file` removes `current_scene` and nothing else, and the generated driver added the scene with `root.add_child` without ever setting `current_scene` — so the old screen stayed in the tree and both drew at once, for the whole rest of the run. Every `--click`- or `--type`-driven transition looked broken. Found while checking a trial's claim that the overlap was a one-frame capture artifact; it was still there twenty frames later.

### Added

- **`project run --type '<node-path>@<frame>=<text>'` fills a form**, so the screen behind a sign-in can be watched rather than code-reviewed. `--press` sends input actions and `--click` clicks a node; neither could type, which left every form-gated transition undrivable. The field is focused and emptied, then the text goes in as **real key events**, so `text_changed` fires and a validating form runs the way it does for a person — assigning `LineEdit.text` emits nothing, which is why this does not do that. Works headless. Requested by another agent's session with a sign-in, a create-account and three password-reset screens it could reach and screenshot but not drive.
- **`project run --focus '<node-path>@<frame>'`** moves keyboard focus without typing, for a frame that shows a focus ring or proves a tab order.
- The frame number is read from between the last `@` of the node path and the first `=` of the text, so `someone@example.com` and a password containing `=` both survive. An empty value clears the field. Typing into anything but a `LineEdit` or `TextEdit` fails the run naming the class it found, and a field that will not take focus fails rather than sending the keys to whatever was focused before.

## [0.23.3] — 2026-09-10

### Fixed

- **`uid cache list` and `uid cache lookup` answered a damaged cache with the bare word `Corrupt`.** 0.23.2 stopped `scene validate` failing on it, but left the two commands someone reaches for *to diagnose that* saying nothing: no path, no cause, no remedy. They now fail with `uid_cache_unreadable`, naming `.godot/uid_cache.bin` and how to rebuild it. Failing is still right there — the cache is what those commands are about — but the answer has to say which file. Prompted by the reporting session's observation that the original failure named the file you passed, "which is exactly where the problem is not".

## [0.23.2] — 2026-09-10

### Fixed

- **A gap in the ext_resource numbering closed a scene to further additions.** The generated id took the *count* of ext_resources plus one, which is only free while the numbering is dense. Remove `2_abc12` from a file holding `1..4` and every later `scene ext add`, `scene instance add`, `assign_ext` and `instance_add` proposed `4_abc12` — already taken — and failed with `DuplicateResourceId`. Neither `--no-id-session` nor `scene normalize` offered a way back. The id is now allocated past the highest index present and stepped forward until free, in one function both the command and the patch paths call. Reported by another agent's session, which had to abandon a scene node and instantiate from code instead — the exact shape this tool exists to avoid.
- **`scene validate` reported `Corrupt` on scenes that were not corrupt.** The word came from the project's `.godot/uid_cache.bin`, not the file being validated: an unreadable cache failed the whole command with `{"kind": "command_failed", "message": "Corrupt"}` on a `scene validate <file>` call, while `scene describe` and Godot itself read the same scene without complaint. The cache belongs to the project and feeds one check, so an unreadable one now costs `stale_uid_for_path` and says so in `messages`, naming the cache path and how to rebuild it. `catalog validate` already tolerated this; the two paths disagreed.
- An unknown option on a command that has subcommands and no options of its own answered `this command takes ` and stopped. It names the subcommands now. Introduced in 0.22.0 by the message that fixed the previous version of this problem.

### Notes

- `scene normalize` still does not renumber ids to close a gap, and should not. Godot renumbers only as a side effect of rebuilding a file from a live scene tree, where it also discards every resource nothing references — checked against 4.8-dev4, which dropped two unreferenced `ext_resource` lines and renumbered the third. Reproducing half of that would write a file Godot would not have written; reproducing all of it would silently delete resources. Allocating past the highest index removes the need.

## [0.23.1] — 2026-09-10

### Fixed

- **A component with no script read as a component whose script could not be parsed.** `catalog show` reported `exports_source: "gdscript_heuristic"` and `script_parse_complete: false` for a scene carrying no script at all — the same answer a script the parser choked on would give — so a correct empty export list was indistinguishable from a failure to read one. There are three states now: `gdscript_heuristic`/`true` (a script was read), `none`/`true` (there is no script, so nothing to export), and `none`/`false` (a script is named and could not be read, which is the only one worth acting on). Found by another agent's session reasoning around it correctly on a bare `LinkButton` entry.
- `script_parse_complete` meant "a script interface was obtained", not what its name and the documentation said. The heuristic parser's own `parse_complete` was hardcoded true and never read, so no value of the field ever indicated a partial parse; the dead flag is gone and the documented meaning now matches the behaviour.

## [0.23.0] — 2026-09-10

### Added

- **Every manifest field the catalog reads can be written by `catalog add`.** `export_root_script`, `function_docs` and `prefer_over_ids` were read by the schema, surfaced by `catalog validate`, and settable only by hand-editing the manifest — in a tool whose first rule is not to hand-edit. New flags: `--export-doc <property>=<meaning>`, `--function-doc <function>=<meaning>`, `--prefer-over-ids`, `--export-root-script`. Reported by another agent's session with 12 catalogued components, six carrying root scripts with 21 exports between them.
- **`@export` documentation, scaffolded the way signals already were.** `catalog add` leaves a row per export the root script declares, `--export-doc` fills it in, and `catalog show` returns each export's `doc` alongside its name, type and default, with `doc_source` saying whether a person wrote it or it is just what the parser found. The script parse gives a caller the names of what it can set; only a person can say what setting one does. The result also reports `exports_scaffolded` and names the rows still blank, since an undocumented export reads to the next caller exactly like one nobody needed to explain.
- **`unresolved_catalog_reference`**: a `related_ids` or `prefer_over_ids` entry naming no component in the project and no builtin is a warning from `catalog validate` rather than a pointer that silently goes nowhere. Listed in the catalog design doc since the beginning and never implemented.

### Changed

- The validation guide and the skill's reference say plainly what a clean `scene validate` does **not** prove. `unknown_property` skips more than it checks — any node with a script, any instanced node, and every namespaced name — and a partial check that says nothing reads exactly like a complete one that found nothing. Raised by the session the check came from.
- The components guide and the skill cover documenting exports, the four new flags, and what `doc_source` means. `export_root_script` had never been documented anywhere a user would look: it is the script to read exports and signals from when they are not on the root node's own.

## [0.22.0] — 2026-09-09

### Fixed

- **`unknown_option` named neither the option nor the command.** `{"kind": "unknown_option", "message": "unknown option", "details": null}` with an empty `command` was the whole answer, which is close to invisible in a piped `--json` workflow. It now names the flag, the command it was given to, every option that command accepts, and the nearest accepted spelling when there is one — and the envelope's `command` is filled in, which it could not be before because the failure happened before the invocation existed. The same details reach MCP clients, where the envelope is all a client gets. Reported by another agent's session, which lost a scene: a rejected `scene node reparent --to` went unnoticed, and a `scene node remove --recursive` ran next on the subtree the reparent had not moved.
- **A missing required option answered with the bare word `Usage`.** No usage text, no name of the option. Required options are enforced in the parser now rather than in each handler, so every command answers with the missing option, the synopsis `--help` would print, and the full set the command requires.

### Added

- **`scene validate` reports a property the class does not have** — `unknown_property`, the thing Godot keeps in the file and silently ignores, so the setting does nothing and nothing says so. A warning rather than an error, because the class table cannot see everything a property may come from: a node with a script attached or an instanced node is skipped entirely, along with namespaced names (`theme_override_constants/…`, `metadata/…`) and the properties Godot registers as internal. `layout_mode` and `anchors_preset` are in that last group, are written into every scene the editor touches, and are absent from the class reference — an earlier draft of this check called every editor-saved scene broken, which is why the exclusions are there and tested.

## [0.21.0] — 2026-09-09

### Fixed

- **`--frames N` did not mean N frames, so input scheduled late in a run never happened.** Godot paces physics off the wall clock while `--quit-after` counts main-loop iterations, and only `--write-movie` forces the two together — which a windowed run gets and a headless one did not. A 40-frame headless run reached physics frame 18 on the machine this was found on, and fewer on a busier one, so `--click …@20` was silently dropped: `ok: true`, `errors: 0`, `clicks: 1`, and a handler that never ran. `--press move@10..30` was held for 9 frames on one run and 10 on the next instead of 21. The run now passes `--fixed-fps` set to the project's `physics/common/physics_ticks_per_second`, so one iteration is one physics step and one frame means the same thing in both modes, on any machine. Reported from another agent's session against 0.20.1.
- **`--click` works under `--headless` now, rather than being documented as not working.** The headless display server reports no window size, which leaves the root viewport at 64×64 with every `Control` laid out in that corner — so a click computed from a real layout landed outside it. The run puts the project's viewport size back before the first click, and layout and input picking then match a windowed run: a `Button` centred at (960, 540) in a 1920×1080 project is pressed at (960, 540) and its `pressed` signal fires. This makes a button's wiring checkable on a machine with no display. What headless still cannot give you is the frame, which is what the run now says instead.
- The claim that clicks need a window is gone from the `--headless` and `--click` help, the verification guide, the skill's troubleshooting table and the MCP cheat sheet. It was mine, and it was wrong twice over: the 64×64 viewport is fixable, and the guard that was supposed to catch a click landing outside it could not fire, because the frame it was scheduled on was never reached.

## [0.20.1] — 2026-09-09

### Added

- **The documentation caught up with eight releases in a day.** The validation guide lists the checks that arrived with the class table (`property_type_mismatch`, `unknown_signal`, `control_under_node2d`) and the `checks_failed` envelope; the project-settings guide carries the whole input vocabulary — every key, mouse button, joypad button and axis name, the modifier flags, and the per-event device; the batch guide covers `properties` on `node_set`, `unique_id`/`index`, and the id suffix; the instance guide covers connecting to a node inside an instance; the components guide covers `--signal-doc` and the prose now in `catalog list`; the refactor guide covers `--retarget-dropped-connections`, `--editable`, `--import` and `--rename-ids`. The README states the 4.6 minimum and shows the run loop.
- A test that fails if `agent_quickstart.md` stops naming a tool the `--toolset core` list serves, since two lists of the same thing drift.

### Fixed

- **The MCP session prompt told agents something that had stopped being true.** It said two `sub_add` ops of one type need an `id_hint` each or their ids collide — which 0.15.0 fixed by giving a colliding generated id a numbered suffix. It now says `id_hint` is for naming a sub-resource a later op must reference. The prompt also leads with `scene_describe` for discovery and says what `scene_validate` checks.
- **The rules block people paste into `AGENTS.md` never told an agent to run the game.** It finished with `scene validate` and `scene node list`, so an agent following it reported "done" from a file it had never seen drawn. It finishes with `scene validate` and `project run` now, with a click example for proving a button works, and says why that line is the one that changes what an agent delivers.
- The skill and its reference name `scene describe`, the validate checks, `scene extract`, the input map, `project move --import --rename-ids`, the `checks_failed` envelope, and the new failure kinds in its troubleshooting table.

## [0.20.0] — 2026-09-08

### Added

- **`catalog list` carries the prose that tells two components apart** — `when_to_use`, `when_not_to_use` and `notes`, when a manifest has them. Choosing between `ui/health_bar` and `ui/meter` cost a `catalog show` per candidate before. Trial 16.
- **An input event can name a device**: `{"type": "joypad_button", "button": "a", "device": 0}` pins a binding to one joypad, for local multiplayer. The default is Godot's `-1`, All Devices, which is what the editor writes.
- **A stated minimum Godot version: 4.6.** Every `[node]` line godot-cli writes carries the `unique_id` the engine added in 4.6 (`faddd60c40`, first released in 4.6-stable), so earlier 4.x is not supported. Said in the README, the getting-started page, the compatibility guide and the agent basics doc. Trial 10.

### Fixed

- **`manifest_res_path` came back empty under `--project-root .`** — the form the quickstart tells every agent to use. `filesystemToResPath` could not relate two relative paths, and returned nothing. The same function seeds resource id generation, so **a scene authored with a relative project root was seeding its ids from the wrong string**: the same scene now gets the same ids whether the root is spelled `.` or absolutely. Reported as a cosmetic gap by trial 16; it was neither cosmetic nor confined to the catalog.

### Closed without a change

- **The `[input]` section's formatting.** A script's `ProjectSettings.save()` rewrites the section with each event property on its own line, which looked like godot-cli writing the wrong shape. It is Godot's *Dictionary* writer; the engine's object writer is inline, which is what godot-cli produces and what the editor saves, and the two parse identically. Matching the dictionary shape would have moved the output away from the editor's. Explained in the compatibility guide.

## [0.19.0] — 2026-09-08

### Added

- **`--frame-at` is repeatable**, so one run can keep frame 0, a mid-run frame, and the last — a before-and-after pair without running twice. The paths come back in `frames_at`. Trial 16.
- **`--log-lines`** sets how much of the log comes back inline; it was fixed at 40. Trial 15.
- **The `node_set` recipe takes a `properties` object**, like the patch op it expands to. Trial 29 wrote the object form first, as two earlier trials did for the op.
- **Undo patches restore a node where it was, with the id it had.** A removal's undo re-added the node as its parent's last child and let save preparation invent a fresh `unique_id`, so the restore was equivalent but never byte for byte. `node_add` takes `unique_id` and `index` now, and a remove records both: applying the undo of a removed middle child reproduces the file exactly. Trials 18 and 19.

### Fixed

- **A click that cannot reach its target fails the run instead of passing quietly.** The headless display server pins the viewport to 64×64 whatever the project's window size says, and ignores any attempt to resize it, so a click computed from a node laid out beyond that corner reached nothing while the run reported success. The harness now compares the point against the viewport and reports where the node was and how big the viewport is. Clicks *do* work headless within that area — the earlier blanket warning that they never arrive was wrong, and the message, the option help and the site guide all say so accurately now.

## [0.18.0] — 2026-09-08

### Added

- **`scene extract --retarget-dropped-connections`** re-points a connection whose emitter moved at the new scene's root instead of dropping it, and names the method the root now needs. Both existing-project trials did that by hand.
- **`scene extract` takes the catalog prose options** — `--tags`, `--when-to-use`, `--when-not-to-use` beside `--summary` — so the entry a refactor produces is as complete as one written deliberately. Trials 17 and 19.
- **`catalog add --signal-doc <signal>=<what it means>`**, repeatable, fills the rows `catalog add` scaffolds for a root script's signals instead of leaving them blank to edit by hand.
- **`project move --import`** runs Godot's headless import after the move, so its uid cache stops mapping the old path and `scene validate` stops reporting `uid_path_mismatch` — which makes "validate after every edit" hold for a move. Trials 17 and 19.
- **`project move --rename-ids`** re-seeds an `ext_resource` id from the new file name, so a `Script_player` id stops naming a file called `hero.gd`. Ids already in use, and Godot's own `1_ab12c` form, are left alone.

### Fixed

- **`scene set-property` refuses a section header attribute** instead of writing a body line the engine ignores. Setting `path` on an `ext_resource` left the header pointing at the old file and added a meaningless `path = …` line, and the command reported success; trial 28 corrupted a scene that way and hand-edited it back. The failure now names the command that does the job — `scene retarget-ext` or `project move` for a path, `scene node rename` or `reparent` for a node's name or parent.

## [0.17.0] — 2026-09-08

### Added

- **`scene connection add` can connect a node inside an instance**, marking the instance editable the way the editor makes you before you can pick the child, and saying so in `messages`. It used to answer `NodeNotFound`; two trials in a row hand-edited a `.tscn` at exactly that point, which is the failure mode this tool exists to prevent. With `--project-root` the child is checked against the scene it lives in, so a typo fails here rather than silently at run time.
- **`scene extract --editable`** leaves the new instance open, so the connection dropped by the extraction can be re-created immediately instead of removing and re-adding the instance.
- **A scripted node's signals are checked against its script.** The `unknown_signal` check used to skip any node carrying a script, since a script can declare signals of its own; with a project root the script is read and only a signal that is neither builtin nor declared is reported. Without one, scripted nodes stay exempt.
- **`mcp --toolset core`** serves the thirteen tools that cover most sessions instead of all ninety-one, for a client that loads every schema up front. Asked for by trials 10, 12, 14 and 15.
- **`godot-cli://docs/mcp-cheatsheet`**, the surface in tool-and-arguments form: the core thirteen, a session end to end, how to read a result, and the resources worth reading. The quickstart's cheat sheet is shell lines; this one is calls. Trials 15 and 16.

## [0.16.0] — 2026-09-08

### Added

- **`scene describe`**: the tree with every node's properties, connections, external references with whether they resolve, and the scripts attached, in one call. Trial 19 spent seven calls learning one existing scene before it could touch it.
- **`scene node list` and `scene describe` resolve an instanced node to the class it really is** when given `--project-root`, instead of reporting `PackedScene` — the most-cited item in the backlog (trials 11, 12, 17, 18). The node also carries `instance_of: "PackedScene"` and the `res://` path it came from.
- **`scene node remove`, `rename` and `reparent` list the script lines that named the node.** `$HUD/Score`, `get_node("HUD/Score")` and `%Score` all still parse after the change and resolve to nothing; the commands report each file and line now, the way `scene extract` already did. Trials 17 and 18.
- **Two site guides the tool had outgrown.** "Verify a change by running the game" covers the loop `project run` exists for — run, read the frame and the log, click a button to prove its wiring, hold an input action for movement — with the headless and frame-numbering caveats; the older run-and-capture page stays as the by-hand version. "Refactor an existing project" covers `scene extract`, `project move`, rename and reparent, undo patches, and the script references a structural change leaves behind. Every command on both pages was run against a real project before publishing.
- The rules block on the agent-setup page and the skill's checklist name `scene describe` as the discovery step, so an agent reaches for one call instead of five.
- The landing page shows the run loop and the class-table checks, and says an MCP agent can run the game and look at the frame; the agent-setup guide says the same where it explains the server.

### Changed

- **`ok` in the JSON envelope follows the exit code.** A `scene validate` that found errors, or a `project run` whose log held one, used to answer `ok: true` beside `error_count: 2` and exit 1, so an MCP client marked the call an error while the body said it was fine. Those commands report `ok: false` with a `checks_failed` failure carrying the summary now, and keep their `data` so the issues are still there to read. Trial 19; the envelope contract in `development_principles.md` and the scripting guide document the shape.

### Fixed

- **A connection into an instance's child is no longer reported as missing.** A scene with `[editable path="Panel"]` and a connection to `Panel/CloseButton` is what Godot writes and the game runs clean, but `scene validate` called it `connection_node_missing` and failed — a false report on a correct scene, which is the worst kind for a check that gates an agent's work. An endpoint that descends into an instanced node is now left alone, since this document cannot see inside the other scene; a genuinely absent node is still caught. Trial 26.
- `scene connection list` accepts `--project-root` like every sibling read command. The quickstart told agents to pass it and the command rejected it with `unknown_option`.

## [0.15.0] — 2026-09-08

### Added

- **`scene validate` type-checks property values against the node's class.** `visible = Vector2(1, 2)` or `text = 5` used to pass every check and run: Godot coerces the value, the file loads, and only the running frame shows the damage. Asked for by trials 17, 18 and 19, and the largest remaining gap in "the file is right". Property and signal types come from a table generated from Godot's own class reference XML (`tools/gen_class_table.py`, 520 classes, 3933 properties, Godot 4.8.0) and committed, so no engine checkout is needed.
- **A connection to a signal the emitter's class does not emit is an error** (`unknown_signal`) — `pressd` for `pressed` used to cost a whole run to find. Trial 19.
- Both checks are conservative by construction: a class or property the table does not carry (`theme_override_*`, `metadata/*`, a script's exported variables), a value that does not parse, and a connection from a scripted node are all left alone. Verified against every scene the trials have produced — 38 of them — with no false report.
- The validator's `control_under_node2d` warning now knows every Control and Node2D class rather than the fifty each its hand-written lists named.

### Changed

- **A generated `sub_resource` id steps aside instead of colliding.** The id is seeded from the scene path and the resource type, so a second `sub_add` of one type in a scene produced the same id and failed `DuplicateResourceId`. It now takes a numbered suffix (`StyleBoxFlat_ab12c_2`), which Godot preserves through a save. Three trials in a row hit this; the last one hand-edited the `.tscn` to get past it, which is the one thing the tool exists to prevent. An `id_hint` you chose yourself still fails when it collides — that name is yours, so a clash is worth hearing about.
- **`node_set` takes a `properties` object**, like `node_add`, instead of one property and value per op; `scene set-property` likewise takes `--properties` and repeatable `--property`/`--value`. Two trials and the maintainer each wrote the object form first and had it rejected.
- **`node_add` takes `unique_name`**, the field its `add_node` recipe already took. It used to be dropped silently, and since 0.13.0 was rejected outright.

## [0.14.0] — 2026-09-08

### Fixed

- **A `--click` under `--headless` now says it verified nothing.** There is no window, so the click never reaches the Control: the run reported `clicks: 1` and exited clean while the button was never pressed — a passing result for the one flag whose job is verification. It comes back with a message saying so. `--press` does work headless (measured: both the polled action state and the `InputEventAction` arrive).
- **`project run --press` / `--click` failed on any project with an autoload.** The generated harness loaded the scene from `_init()`, which Godot runs while it instantiates the custom main loop — before it registers autoload names as script globals (`main.cpp` sets the main loop, loads autoloads, then calls initialize). Any script naming an autoload failed to *compile*, so the scene never loaded and the run died before the game started, while a plain `project run` was fine. The harness loads from `_initialize()` now, which runs after that startup step and keeps press and click frames on the same numbers as before. Reported by a session hitting it on the first button it tried to click; autoloads are near-universal, so in practice these flags only worked on toy projects.
- **The input map could not express half of Godot's controller.** `joypad_button` named 8 of the 26 `JoyButton` values — no shoulders, no stick clicks, no start/back/guide, no paddles — and `joypad_motion` named 4 of the 6 axes, leaving both triggers out. All of them have names now (`left_stick`/`l3`, `right_shoulder`/`rb`, `trigger_left`/`LT`, …), matched without case, and `button` accepts a raw `JoyButton` number the way `axis` already did.
- **Mouse buttons could not be bound at all.** `project input apply` knew `key`, `joypad_button` and `joypad_motion`; Godot's own action map editor also takes `InputEventMouseButton`, so "fire on the left mouse button" had no expression. There is a `mouse_button` event now — `left`, `right`, `middle`, `wheel_up`/`wheel_down`/`wheel_left`/`wheel_right`, `xbutton1`/`xbutton2`, or a number — with the same modifier flags, written with the property shape Godot's own `var_to_str` produces. An unrecognised `type` now lists the four.
- **`key` events reached only letters, digits, space and the arrows.** Escape, Enter, Tab, Backspace, Delete, Home, End, the page keys, the lock keys and F1-F12 now have names, a raw Godot keycode is accepted, and `"ctrl"`, `"shift"`, `"alt"` and `"meta"` on the event write the modifier flags, so `ui_cancel` on Escape and Ctrl+S are expressible. Verified by reading the written map back through Godot: `Escape`, `Enter`, `Ctrl+S`, `F12`, `Tab`, `Left Stick`, `Left Trigger`, `Right Shoulder`.
- **A whole `axis_value` is written `-1.0`, not `-1`.** Godot's `VariantWriter` appends `.0` to a whole float, so every joypad binding godot-cli wrote differed from what the editor writes on the next save.
- An unknown key, joypad button or joypad axis now fails with the field, the value, and every name it accepts, instead of a bare `UnknownJoypadButton`. `project input apply --help` carries the same reference (asked for by trial 16).

## [0.13.0] — 2026-09-07

### Added

- **A field an op or recipe does not take is rejected** instead of dropped, naming the field, the fields the op accepts, and the op's index. Trial 20 wrote `"id"` where `ext_add` takes `id_hint`; the id was ignored, and the `node_set` that referenced it wrote a dangling `ExtResource("MyStyle")`. The recipe table `scene recipes` prints is what intent steps are checked against, so it now lists every field the expanders read — `connect` takes `deferred`, `one_shot`, `binds` and `unbinds`, `catalog_button` takes `label_text`, `child`, `child_type` and `type`, `player_2d` takes `sprite_texture`, `texture_path` and `shape_id_hint`, `static_body_2d` takes `shape_id_hint`, `assign_ext` takes `type` and `resource_path`, and `instance_override` takes `type`.
- **A colliding generated resource id names `id_hint`.** Two `sub_add` ops of one type in a patch get the same generated id and the second failed with the id alone; the failure now says the id comes from the type and the scene and that an `id_hint` on each fixes it. Trial 20 abandoned inline sub-resources over this and wrote four `.tres` files instead.
- Every patch op failure carries `details.step`, the index of the op that failed, the way intent steps already did (asked by trial 19 for `invalid_property_value`).

### Changed

- **`project run --click` moves the cursor off the node after the release**, so the last frame shows the clicked node in its normal style instead of its hover style. Trial 15 could not verify a button's `normal` styling in the same run that clicked it. `--keep-cursor` restores the old behaviour when the hover style is what you want to see. Only the game's own cursor moves — a synthetic `InputEventMouseMotion` through `Input.parse_input_event`; nothing warps the desktop pointer.

## [0.12.0] — 2026-09-04

### Added

- **`scene extract <scene> <node> --output <new.tscn>`**: the editor's Save Branch as Scene. The subtree moves with its properties, unique ids, the resources it uses, and the connections inside it, rewritten relative to the new root; the source gets an instance in its place; `--catalog-id` registers the new scene. Connections that cross the boundary are dropped and listed. Trial 17 rebuilt a HUD by hand from inspected JSON, transcribing 23 properties, because nothing did this.
- `scene node get` returns the node's parsed properties; the trial had to inspect the whole file to learn what was on one node.
- `scene extract --catalog-id` registers the entry after both scenes are written and reports a catalog problem in messages rather than failing a command that did its work (trial 18 hit `ManifestNotFound` after the writes). It also lists the lines of scripts that reach into the moved subtree by path, and reports `written`.
- Patch ops accept the recipe names as aliases (`add_node`, `connect`, `instance_catalog`, `instance_scene`, `instance_set`), and an unknown op names itself and lists the ops. `node_set` and `instance_override` steps take a JSON number or boolean as `value`. `invalid_intent`, `invalid_patch`, `unknown_patch_op`, and `catalog_manifest` failures carry details.
- `scene validate` warns `control_under_node2d` when a known Control class sits directly under a Node2D, the "runs fine, draws nothing" case both existing-project trials lost a run to.
- `project run --frame-at N` keeps that frame as well as the last, for a mid-run state such as a menu open.
- The undo op for `node_reparent` addresses the node at its new path; an automatic snapshot is removed when the apply is rejected before writing.

### Fixed

- **Undo patches for a recursive `node remove` held freed memory.** The property names in the recorded `node_add` ops pointed into the section text that the removal then freed, so the undo file held garbage keys, and a removed instance was recorded as a typeless node. The Debug guard caught it in trial 17. Keys are copied and instances are recorded as `instance_add` now.
- `scene diff --properties` is a flag, but the MCP schema typed it as an object because its name matched the `properties` option elsewhere; flags are never JSON-typed now.
- `project move --dry-run` reports the sidecars a real move would carry, and a real move says that `uid_cache.bin` is stale until the next import.
- The basics doc says why a Control under a Node2D draws nothing, and `project run` says a passing run can still show a wrong layout.

## [0.11.0] — 2026-09-03

### Added

- Intent failures name the step: `missing_field` and `invalid_property_value` details carry `step` (the index in `steps`), the `recipe`, and the `field`, so a bad entry in a long intent is found without bisecting. `assign_ext` infers `ext_type` from the extension (`.gd`, `.tscn`, images, audio, fonts) as its description claimed; a `.tres` still needs it. `camera_2d` takes `position`. The `file` alias on `project * apply` is hidden from the MCP schemas, and path descriptions drop the `res://` boilerplate.
- **`project run --click <node path>@<frame>`** left-clicks the centre of a Control or Node2D on a physics frame and releases on the next, so a Button's `pressed` signal fires without test code in the game. Presses are sent as real `InputEventAction`s as well as polled state, so a focused Control sees `ui_accept`. The capture folder defaults to `.godot/godot-cli`, which Godot never imports and projects already ignore, so a run leaves nothing in the tree.
- **`stale_uid_for_path` compared scene and resource references against a hash of the file**, which a header uid never matches; it compares against the header now. A reference to a scene or `.tres` without a `uid=` gains the one from the target's header, as the editor writes; script and asset references are left as Godot's own save writes them.
- **`project run --press <action>@<first>..<last>`** holds an input action over a range of physics frames, through a generated SceneTree script that loads the scene, so movement and buttons can be exercised and seen in the frame without a hand-written test path. The result also carries the last 40 log lines, and over MCP the frame comes back as an image block, so a client with no file access sees what the game drew. The default resolution is the project's window size.
- **New scenes and resources get a header uid.** `scene new` and `resource new` stamp `uid="uid://..."` the way the editor does (`--no-uid` skips it), so `catalog add` fills `scene_uid` at once and PackedScene references carry the uid; the editor no longer rewrites the header on first save. The `catalog add` message about an empty uid said to run the import, which cannot help; it says what does now.
- Options a command cannot run without are marked required: help and the reference say so, and the MCP schemas list them in `required`, so a client validates before the call is made.
- JSON integers for float properties (`offset_*`, `anchor_*`, `rotation`, `radius`, and other names the editor always writes as floats) are written as `8.0`, matching editor output; the recipes and tool descriptions say why.
- Trial 13 fixes: `scene validate` reports `resource` for a `.tres`; the inline intent and patch options carry a worked example; `assign_ext` documents its `ext_type` values; `static_body_2d` says its size is centred on position; the server instructions name the ten core tools and the prompt's resource fallback; the quickstart has an "Over MCP" section.
- **`project run`**: the verify loop as one command. It creates the `.gdignore`d capture folder, runs the headless import, runs the main scene or `--scene` for `--frames` frames with `--write-movie`, keeps only the last frame (and drops the `.wav`), and returns the frame path, the log path, and every `ERROR` or `SCRIPT ERROR` line with its backtrace. It exits 1 when Godot did not exit cleanly or the log holds an error. `--headless` gives the log alone, `--user-arg` passes flags to `OS.get_cmdline_user_args()`, and the binary comes from `--godot`, `$GODOT`, `PATH`, or the macOS app bundle. Over MCP it is `project_run`, which is the step an agent without a shell could not do; both MCP trials had to borrow Bash for it. `project import` runs the import pass alone.

## [0.10.0] — 2026-09-03

### Added

- `scene plan` and `scene apply` describe the intent and patch shapes and list every recipe in their help text, and `project apply` describes its sections, so an agent reading the MCP tool description does not need the 37 KB guide to learn a recipe's fields. An unknown recipe now fails as `unknown_recipe` with the known names in the details.
- A `properties` object on instances: the `instance_add` patch op, the `instance_catalog` and `instance_scene` recipes, and `scene instance add --properties`. Positioning an instanced widget was eight `node_set` steps in the MCP trial.
- The session prompt is also the resource `godot-cli://prompts/session`, because several clients hide prompts.
- `project show` reports the absolute `project_root`, and the server instructions and quickstart say that the MCP server has no `project-root` argument and why.

### Changed

- Options that take a whole number (`project new --width` and `--height`, `scene connection add --unbinds`, `set-property --section-line`) are declared as integers: the parser rejects anything else and the MCP schema says `integer`.
- `invalid_property_value` names the property that failed rather than `value`, so a multi-property object points at the right entry.
- The quickstart's "Read next" table gives each document's MCP resource URI.
- **`scene recipes`** lists every intent recipe with its required and optional fields, from the same table the expander uses; the MCP server serves it as `godot-cli://docs/recipes`, under 2 KB. Trial 12 read the 37 KB guide for exactly this.
- **`static_body_2d` takes `color`** and adds a filled `Polygon2D` the size of the collision box. Trial 12's walls were collision-only, and with the camera under the player, movement was invisible; the basics doc now says why.
- `project new` writes Godot's default `icon.svg` beside `project.godot` unless one exists (`--no-icon` skips it), since the examples reference `res://icon.svg`.
- `project show` reports the window size and stretch settings.
- The MCP tool schemas leave out the save-preparation and id-session plumbing (`id-session`, `no-id-session`, `godot-save-format`, `normalize-properties`, `no-prepare-save`, `resource-path`) unless the server is started with `--all-options`; the CLI still accepts them everywhere.
- Each `project <section> apply` describes its own intent shape instead of the shared one; `docs/mcp_tools.json` is served as `godot-cli://docs/mcp-tools`; `scene node list` reports instanced nodes as `PackedScene` rather than an empty type; `catalog add` says when `scene_uid` is empty and what to run; the five tool descriptions that still said `--project-root` no longer do; and `set-property` no longer contradicts itself about normalisation.

## [0.9.0] — 2026-09-03

### Added

- **`project new --name`**: creates `project.godot` in an empty folder with the project manager's header, `config_version=5`, and the name, plus `--main-scene`, `--width`, and `--height`. Both agent trials that started from nothing had to hand-write the file, which the rules forbid, because nothing created it. It refuses to overwrite an existing file.
- **Inline JSON for every intent and patch option.** `scene plan` and `scene apply` take `--intent-json` and `--patch-json`; every `project * apply` takes `--intent-json`. An agent working through MCP no longer needs a second tool to write a file into the project first, and the MCP schemas declare these as objects so the model sends JSON rather than a string of JSON.
- **`--properties` on `scene node add`, `resource new`, and `sub add`**: one JSON object instead of parallel `--property` and `--value` lists that have to stay index-aligned. Strings are Variant text, numbers and booleans are formatted. The lists still work and the two can be combined.

### Fixed

- **Results borrowed from a freed invocation through `batch` and the MCP server.** `App.invoke` freed the parsed invocation before the result was serialised, so `scene set-property` returned its property name and value as freed bytes when called as a tool or a batch step. The invocation now lives as long as the arena every caller already provides, and the Debug invalid-UTF-8 guard runs on the server path too.
- The `add_node` recipe dropped `unique_name: true` when the step also carried `properties`, so `%Name` lookups crashed at run time on a scene that validated clean. The two are merged now; the shipped `hud_top_bar.json` combined them.
- The scene-authoring guide claimed strings in `properties` objects are quoted automatically, and `hud_top_bar.json` relied on it; the tool has always required the quotes. The guide and the example match the tool, and `zig build test` plans the example against a scene.
- A missing `project.godot` or intent file failed with a bare `Io` and no path. Both name the path and, for the project file, say to run `project new`.
- The quickstart's `--project-root` table had a paragraph inserted mid-table, which broke its last row.

## [0.8.0] — 2026-09-03

### Added

- **`godot-cli mcp`: a native Model Context Protocol server over stdio.** Every runnable command is a tool, named as `docs/mcp_tools.json` names them, with an input schema generated from the command's options and positional arguments. A call runs in-process and returns the `--json` envelope as text and as structured content, so a failure still carries its details. `--project-root` pins the server to one project: the option is injected into every call, removed from the schemas, and any path argument that resolves outside the project is refused before the command runs. The agent docs and example intents ship inside the binary as `godot-cli://docs/...` and `godot-cli://examples/...` resources, `godot-cli://catalog` is the pinned project's live catalog, and the `godot-scene-session` prompt opens a session with the skill's rules. The server answers both the `initialize` handshake current clients send and the stateless 2026-07-28 revision. A pipe smoke test in `zig build test` exercises both openings.
- Commands declare their positional arguments. `--help` lists them under "Arguments", the man page and the Markdown reference render them, and `reference --format json` carries `positionals` (and now marks `repeatable` options). Before this, the reference knew about options only and an agent had to guess that `scene node remove` takes a file and a node path.

### Fixed

- Seventeen handlers returned their message list as a pointer to a stack temporary (`&.{text}`), which the CLI path survived by luck and the MCP server's Linux build did not. The lists are allocated now.

### Changed

- The mapping from a handler error to a failure envelope, with the duplicate-id, missing-file, node, and patch-field details, is one function shared by the CLI, `batch`, and the MCP server, so every entry point reports the same thing.
- CI runs the Godot round-trip suite as a matrix: 4.7 and 4.7.2 must pass, and the newest 4.8 prerelease (dev4) is reported without blocking. The site and README stop saying newer versions "may work".

## [0.7.1] — 2026-09-03

### Changed

- **The agent quickstart is one page again.** It had grown to 278 lines covering basics, resources, connections, captures, and file moves, and the 2D trial's agent reported its tooling truncating the file mid-read. It now holds the rules, the workflow, a cheat sheet, the capture recipe, and a table of what to read next. The Godot basics and the full capture recipe live in a new `agent_godot_basics.md`; resources, file moves, repeated properties, the follow-ups table, the command examples, and the anti-patterns moved into `agent_scene_authoring.md`. The skill is cut to the same shape. Release archives and `install.sh` ship the new file.

### Added

- Debug builds check every result for invalid UTF-8 before printing it and report `internal_invalid_output` instead. Three bugs today serialised freed memory as JSON strings, each found by an agent reading garbage; the test suite runs Debug builds, so the next one fails a smoke test.

## [0.7.0] — 2026-09-03

### Added

- **`project move --from --to`**: rename or move a file with its `.uid` and `.import` sidecars and repoint everything that referenced it, across every scene and resource in the project, catalog manifests, and `project.godot` settings such as the main scene and autoloads. The refactor trial did this as `mv`, a `grep`, and `scene retarget-ext` per file; it is one command now.
- `scene set-property --section-id <id>` targets an `ext_resource` or `sub_resource` by id, where `--section sub_resource` only ever found the first one.
- `set-property --node` on a path inside an instanced scene fails with `node_not_found` and a hint naming the instance and the `instance_override` op with `child` that reaches it; it returned a bare `Usage`.

### Fixed

- `scene node rename` and `scene node reparent` showed `node add`'s option table in `--help`, the reference, and the completions, and never stated their positional form. Each has its own options and an example in its description.

## [0.6.0] — 2026-09-03

### Added

- `catalog relink` finds a moved scene beside its manifest when there is no `scene_uid` to resolve, which is every scene godot-cli created and Godot has not re-saved, and rewrites the `ext_resource` paths inside the relinked scene that moved with it. A folder move is now one `catalog relink`. Found by the catalog trial, where the documented command could not repair a move at all.
- `catalog export` keeps whatever is in the output file outside the digest: the digest sits between `<!-- godot-cli catalog: begin -->` and `end` markers, replaced in place, so the hand-written rules above it in `AGENTS.md` survive a re-export. A file from before the markers is replaced from its `# Component Catalog` heading.
- `catalog add` takes a project-relative scene path as well as `res://`.
- Templates worth copying: `3d/static_body` ships a `BoxShape3D` and `BoxMesh`, `2d/character_body` a `CapsuleShape2D`, instead of empty collision and mesh nodes.
- Quickstart lists the common `project.godot` keys and the `project apply` sections.

### Fixed

- **`scene validate` inside `batch` reported its path as sixteen bytes of freed memory.** Handlers may return strings borrowed from the step's argv, which the batch runner frees when the step ends; step results are now deep-copied.
- **`scene template show --json` serialised freed memory** for section names and fields, the same class of bug.
- `project input apply` bound a physical Space (and the arrow keys) with both `keycode` and `physical_keycode` set; Godot writes `keycode=0` for a physical binding, and now so does godot-cli.
- `project.godot` sections are written in name order, as `ProjectSettings::_save_settings_text` iterates them, so a section added by `project apply` no longer moves on the editor's next save.
- The `validate` message for `uid_path_mismatch` says the uid cache is stale after a move and how to refresh it.
- The `assign_ext` example in the agent guide showed an id shape the op never produces.

## [0.5.0] — 2026-09-03

### Added

- **Resource authoring.** `resource new --output x.tres --type <Class>` with repeated `--property`/`--value`, `resource sub add|remove`, and `resource ext add|remove`, alongside the existing `resource set-property`, which now targets the `[resource]` section when no target is given (its help said so; it returned a usage error). A material and a shape created this way are byte-identical to Godot's own saves; a theme with a `StyleBoxFlat` sub-resource matches semantically (sub-resource ids are seeded per file). Fixtures saved by Godot 4.8 under `test_fixtures/project/resources/`.
- Intent recipe `static_body_2d`: a `StaticBody2D` with a `RectangleShape2D` collision of `size` and, with `texture`, a `Sprite2D` tiled across it. The 2D trial built its ground from raw patch ops because no recipe covered it.
- `failure.details` on a write that fails names the output path (`{"field": "output", "value": "scenes/main.tscn"}`); it used to be a bare `FileNotFound`.

### Fixed

- `scene new` and `resource new` create a missing parent directory instead of failing.
- A sub-resource added to a `.tres` with no other resources was appended after the `[resource]` section, where Godot does not look for it. Resources now go before the body in both scenes and resource files.
- `project.godot` came back with the blank lines in the wrong places after any `project` edit: three before the first section, none after a header. The writer now lays the file out the way `ProjectSettings::_save_settings_text` does, and a file Godot saved is byte-identical after a settings edit.
- The capture recipe's five frames were too few to see gravity or a following camera act; the recipe and rules text use sixty, one second at 60 FPS.

## [0.4.1] — 2026-09-02

### Added

- `scene node add` and `scene sub add` take `--property`/`--value` more than once, so a Control's anchors go on in one command instead of five. Options declared `repeatable` accumulate in argv order; `Invocation.getOptionAll` reads them.
- Saving with `--project-root` repairs an `ext_resource` `uid=` that disagrees with the project, the situation after copying a component folder in from another project, where Godot warned `invalid UID` on every load until the editor re-saved the scene.

- "Godot project and scene basics" in the agent quickstart and the skill: what a project folder is and why a scene outside it cannot resolve `res://`, one root node per scene, that `anchors_preset` is an editor label and runtime layout needs `anchor_*` and `grow_*` (with the full-rect, centred, and top-left recipes), which containers stack children and which hold one, and the import pass after adding files. Written after two agent trials made the same layout mistake.

### Fixed

- **`scene validate` reported `stale_uid_for_path` after any edit to a script or scene.** It recomputed the UID from the file's current bytes, but Godot assigns a UID once (into a `.gd.uid` sidecar for scripts, into the header for scenes) and keeps it through edits. Scripts are now checked against the sidecar when one exists, scenes against the project's `uid_cache.bin`, and the recomputation is used only for a file Godot has not imported yet. UID lookup for `ext add` and `assign_ext` reads the sidecar first for the same reason.
- The capture recipe wrote frames into the project root, where Godot imported every PNG as a texture on the next run and left a `shot.wav` and a pile of `.import` files behind. The guide, the quickstart, the skill, and the rules text now write into a `capture/` folder holding a `.gdignore`, which Godot skips.

## [0.4.0] — 2026-09-02

### Added

- **Signal connections.** `scene connection list|add|remove` read and write the `[connection signal="pressed" from="Menu/Resume" to="Menu" method="_on_resume_pressed"]` sections the editor's Node dock writes, with `--deferred`, `--one-shot`, `--binds`, and `--unbinds` for Godot's connect flags. Patch ops `connection_add` and `connection_remove`, intent recipe `connect`, undo patches for both, `scene node get` lists a node's connections, and `scene diff` reports added and removed ones. Renaming or reparenting a node rewrites the `from` and `to` paths of its connections; removing a node removes them, as the editor does. This was the one request in the agent trial with no scene-level answer, so the agent connected the button in `_ready()`.
- `scene node list` and `scene node get` report `instance` (the `ext_resource` id) and `instance_path` (its `res://` path) for instanced nodes, which used to show an empty `type`.
- `scene validate` error `connection_node_missing` when a connection's `from` or `to` names a node that is not in the scene.
- Fixture `test_fixtures/project/ui/menu/menu_godot_saved.tscn`, saved by Godot with plain, deferred-with-binds, and one-shot-with-unbinds connections; a smoke test rewrites it byte for byte.

### Fixed

- **Scalar floats were written without the trailing `.0`.** Godot writes `offset_left = 16.0` and `rotation = 1.0` for float properties and drops the `.0` only inside constructors (`Vector2(2, 1.5)`); godot-cli wrote `16` in both places. Verified against a Godot 4.8 save: a scene with both values rewritten by godot-cli is now byte-identical. The site had been stating the wrong rule as a feature.
- **Any scene with signal connections lost byte-exactness on every edit.** The header parser read an unquoted array such as `binds= ["quit"]` as a string and wrote it back quoted (`binds="[\"quit\"]"`), an array containing a space failed to parse the whole file, and the writer put a blank line between connections where Godot writes none. Unquoted header values are kept verbatim, bracketed values are read to their closing bracket, and consecutive connections stay contiguous.

## [0.3.0] — 2026-09-02

### Added

- **`failure.details` for patch and intent errors.** A bare word given as a property value (`"text": "Paused"`) now fails with `invalid_property_value` and details naming the op, the field, the value, and the quoted form to use; it used to be written verbatim as `text = Paused`, which Godot cannot load. A missing required field fails with `missing_field` and the op and field in details instead of a bare `MissingPatchField`. `set-property`, `node add --property`, and `sub add --property` apply the same check unless `--raw-value` is passed.
- `scene set-property --node <viewport path>`, alongside `--node-name`, so it targets nodes the same way every other scene command does.
- The `assign_ext` patch op accepts `ext_type` and the intent recipe accepts `type`, so either spelling works in both places.
- How-to guide [run the game and capture a screenshot and the log](https://unabated-games.github.io/godot-cli/how-to/run-and-capture/), and the same recipe in the agent quickstart and the skill: `--write-movie`, `--quit-after`, and `--log-file` do the whole job, and an import pass after adding files stops the `invalid UID` warning.

- **Documentation site** at [unabated-games.github.io/godot-cli](https://unabated-games.github.io/godot-cli/): an overview, a getting-started guide, and ten how-to guides covering scene authoring, the component catalog, instancing and overrides, batch edits, UI, project settings, review and validation, agent setup, Godot compatibility, and scripting.
- `site/` holds the content and templates; `tools/build_site.py` renders it and fails the build on a broken internal link. The reference page is `docs/commands.md`, regenerated by `zig build docs` during the deploy so the published reference matches the code on `main`.
- `.github/workflows/pages.yml` builds the site on every pull request and deploys it from `main`.

### Fixed

- `scene inspect --json` emitted bare `inf`, `inf_neg`, or `nan` for non-finite floats, which is not JSON. They are emitted as strings using Godot's spellings.
- `scene validate` warned `nonstandard_scene_id` for every id produced by `id_hint` (`Script_pause_menu`, `Texture2D_icon`), so a patch that used the documented feature could never validate clean. Ids of the form `Prefix_name` are accepted; Godot loads any id string and only the editor's generated ids carry the five-character suffix.
- `scene node remove` listed `scene node add`'s options in `--help` and the completions (`--parent`, `--name`, `--type`, ...). It has its own option set now, and `ext remove` and `sub remove` say what their positional argument is.
- The generated Markdown reference escaped nothing, so an option description containing a placeholder such as `<scene>.manifest.json` was read as an HTML tag by Markdown renderers and broke the surrounding table.
- `install.sh` could put a whole URL where the version belonged. When the releases API is unavailable it falls back to the redirect target of the `/latest` page, but it accepted that URL as a tag even when the redirect never reached a tag page — a private repository redirects to a login page — producing a download path with a URL embedded in it. The redirect is now only trusted when it landed on `/releases/tag/`, and the resolved version has to look like one; failing that, the error explains the private-repository case. `tools/test_install_sh.sh` covers both sources failing, lying, and answering, and runs in CI.

## [0.2.0] — 2026-08-28

### Added

- **`godot-cli completions bash|zsh|fish`**, **`godot-cli man`**, and **`godot-cli reference`** — the shell completions, the `godot-cli(1)` man page, and the Markdown command reference are all generated from the same `CommandSpec` tree the parser walks and `--help` prints, so a new command cannot be missing from them.
- `docs/commands.md` — generated reference for every command, option, and exit code.
- `share/completions/` (bash, zsh, fish) and `share/man/man1/godot-cli.1`, both committed and packaged in release archives.
- `zig build docs` regenerates all of the above; `zig build docs-check` fails when the committed copies have drifted, and runs in CI.
- `-Dversion-date` build option — release date of the embedded version, shown in the man page header. Set from a constant rather than the clock so generated output stays byte-stable.
- **`install.sh --from-release`** — installs a published binary instead of building, so godot-cli no longer requires a Zig toolchain. Resolves the latest version (or `--version X.Y.Z`), picks the archive for the running platform, **verifies it against the release `SHA256SUMS` and refuses to install on a mismatch**, and unpacks it into the same prefix layout as a source install. Outside a checkout — piped from `curl` — this is the default mode.
- `install.sh` installs the shell completions and man page, and `env.sh` now sets `MANPATH` and loads completions for the running shell.
- Release archives ship `share/completions/`, `share/man/`, `docs/commands.md`, and `install.sh`, and mirror the repository layout so the installer stages from a release and a checkout identically.
- Releases build for **aarch64 Windows** as well; CI cross-compiles every target a release ships, including `aarch64-linux-musl`.
- Release notes are composed from the CHANGELOG section for the tag (`tools/changelog_section.sh`) plus install and verification instructions, and releases publish directly instead of waiting as a draft.
- Release archives carry a **build provenance attestation** (`gh attestation verify`).
- CI job `generated docs and completions`: `zig build docs-check`, `mandoc -Tlint` on the man page, a parse check of the completions in bash, zsh, and fish, and `shellcheck` over `install.sh` and `tools/*.sh`.
- **`godot-cli reference --format json`** — the whole command surface (every command, option, value kind, and default) as one JSON document, for tools that wrap the CLI.
- `tools/check_mcp_tools.sh` — fails when a runnable command is missing from `docs/mcp_tools.json`, or when the catalog's version does not match the binary's. Runs in CI.
- 13 commands the tool catalog had never listed: `scene template show`, `resource compare-godot`, `catalog add`, `catalog relink`, `project settings set|validate`, `project autoload validate`, `project plugins disable|validate`, `project rendering list|validate`, `project physics list|validate`.

### Fixed

- **`scene sub add --property` wrote freed memory into the scene.** The normalized value was released at the end of the block that produced it, before the document copied it in, so `--value 16.0` could land in the file as `radius = \xfa\xfa`. A smoke test now checks written property text in the file rather than in the command's own output.
- **A write could report failure after succeeding.** With `--project-root` pointing at a project that had never been opened in Godot — no `.godot/` directory — commands wrote the scene and then exited 1 trying to save the id session cache beside it. The directory is created when missing, and a cache that still cannot be written is dropped rather than failing an edit that already landed.
- `scene new` declared `--output` twice — once as required, once inherited from the shared save options. It showed up twice in help and in every completion script. A test now rejects any command that declares an option or subcommand twice.
- `catalog relink --dry-run` was described as generating markdown, which is `catalog export`'s behaviour.
- `catalog scan` still described itself as scanning `.tres` manifests, which 0.1.0 removed.
- Option help lines align in a column again; padding was applied to the value placeholder rather than the whole label, so every description started at a different offset.
- `LICENSE` is the unmodified MIT text again, so GitHub detects the licence. The third-party notice it used to carry lives in `THIRDPARTY.md`, which the README and every release archive already point at.

### Changed

- **README is a landing page**, with the command list moved to the generated reference. New [`docs/getting_started.md`](docs/getting_started.md) covers install, a first scene, `--project-root`, and agent setup; [`docs/README.md`](docs/README.md) indexes every document.
- [`RELEASING.md`](RELEASING.md) documents cutting a release; `.editorconfig`, `.gitattributes` (generated files marked, Godot fixtures never normalised), Dependabot for GitHub Actions, and `CODEOWNERS` added.
- Agent quickstart and catalog design updated: the installer no longer needs a checkout, and the catalog docs no longer describe the `.tres` manifests 0.1.0 removed.
- Global options (`--json`, `--request`, …) are declared once in `cli/spec.zig` and rendered from there by `--help`, the man page, the reference, and every completion script.

## [0.1.0] — 2026-08-14

First public release, under the MIT License.

### Added

- **Catalog manifests are `*.manifest.json`** (`catalog_format_version` 2) — plain data, identified by filename, needing nothing installed in the Godot project to read or write. An agent can author one directly.
- **`catalog add`** — create or update a manifest for a scene. Derives `id` from the scene path, fills `scene_uid` from the scene's `[gd_scene]` header, and scaffolds one row per signal declared by the root script, reusing the GDScript parser behind `catalog show`. `--update` preserves prose already written, drops rows for signals that no longer exist, and adds blank rows for new ones; without it an existing manifest is never overwritten.
- **`catalog relink`** — repoint manifests whose scene has moved. `scene` is a plain path string and Godot does not rewrite it on a move, since its dependency tracking follows `ext_resource` and `uid://` references rather than arbitrary string properties. `scene_uid` survives, so relink resolves it through `.godot/uid_cache.bin` and rewrites the path, preserving `id` and prose. It works from the manifest outward, so it also repairs a manifest that did not travel with its scene. A stale uid cache — a `git mv` with the editor closed — is reported as `unresolved` rather than guessed at. Exits 1 if any manifest is still unrepaired.
- MIT `LICENSE`, `THIRDPARTY.md` recording the Godot Engine (MIT) and PCG (Apache-2.0) code this project ports, and the Apache-2.0 text at `third_party/licenses/`.
- `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, issue and pull request templates.
- CI runs on push and pull request across Linux and macOS, checks formatting, and cross-compiles every supported target. Release workflow builds tagged binaries for Linux (musl), macOS, and Windows on x86_64 and aarch64.
- `scene validate` error `node_parent_order` when a node's `parent=` refers to a node declared later in the file.
- Fixture `test_fixtures/project/bad_node_order.tscn` and smoke tests for validate + normalize.
- Agent docs: **UI authoring (editor parity)** — scene-first Control styling, `@tool` export pattern, unique names, HUD layout, quoted patch strings (`agent_quickstart.md`, `agent_scene_authoring.md`, skill).
- Example intent `hud_top_bar.json` (top bar with ColorRect, MarginContainer, theme overrides, unique name).
- `--unique-name` flag on `scene node add` and `scene instance add` (sets `unique_name_in_owner`).
- Intent `add_node` recipe: optional `"unique_name": true`.
- `install.sh` — local install to `~/.godot-cli` (binary, templates, docs, examples, `env.sh`); `--install-skill` for Cursor, Claude Code, OpenCode, and `~/.agents/skills/`.
- Agent docs: `docs/agent_quickstart.md`, `docs/agent_scene_authoring.md`, `docs/agent_batch_commands.md`.
- Skill package: `skills/godot-scene-authoring/` (symlinked from `.cursor/skills/`).
- Share examples: `share/examples/intents/` and `share/examples/patches/` (e.g. `player_with_icon.json`).
- Scene authoring pipeline: `scene plan`, `scene apply`, patch JSON ops, `scene diff`, undo/snapshot restore.
- Intent recipes: `player_2d`, `camera_2d`, `ui_panel`, `tilemap_layer`, `audio_player`, `instance_catalog`, `catalog_button`, `assign_ext`, `instance_override`, `node_set`, `add_node`.
- Patch op `assign_ext` — get-or-add `ext_resource` by `res://` path and set a node property in one step (reuses existing ids).
- `resource_uid_lookup` — resolve `uid://` for `ext_resource` from `.import`, uid cache, or `create_id_for_path`.
- Component catalog commands and design (`docs/catalog_design.md`).
- `batch` command for chained apply → validate → diff workflows.
- **`project input`** — read/write Input Map actions in `project.godot` (`list`, `apply`, `validate`); idempotent per-action replace via intent JSON (keys, joypad buttons/motion).
- **`project settings`** — scalar sections (`application`, `display`, `layer_names`, …): `list`, `get`, `set`, `apply`, `validate` (checks `res://` paths).
- **`project autoload`** — autoload singletons: `list`, `apply` (merge by name; optional `replace_all`), `validate`.
- **`project plugins`** — editor plugin enable/disable: `list`, `enable`, `disable`, `apply`, `validate` (no install).
- **`project rendering`** — rendering method and platform drivers via friendly aliases (`method`, `driver_windows`, …).
- **`project physics`** — physics engine and gravity via friendly aliases (`engine_3d`, `gravity_3d`, …).
- **`project show`** — summarize project name, main scene, input/autoload/plugin counts, rendering and physics backends.
- **`project apply`** — unified intent JSON applying any combination of `input`, `settings`, `autoload`, `plugins`, `rendering`, `physics` sections in one write.
- Example intents: `wasd_movement.json`, `main_scene.json`, `display_stretch.json`, `physics_layers.json`, `autoload_game_state.json`, `enable_sample_plugin.json`, `rendering_forward_plus.json`, `physics_jolt.json`, `project_bootstrap.json`.
- `project_godot` parser/writer for INI-style sections and brace multiline values (Input Map blocks).
- Validation error `resource_section_order` when `ext_resource` appears after `sub_resource`.
- `DuplicateResourceId` / `DuplicateExtPath` failure `details` in JSON output (`id`, `path`, `section_name`, `existing_line`, …).

### Changed

- `--project-root` accepted on `scene node list`, `scene node get`, and `scene diff` (optional; ignored for file-only reads). Required for writes, catalog, and validation that touches project paths.
- `player_2d` recipe: per-node collision shape ids (`{name}_shape` → `CapsuleShape2D_{name}_shape`); optional `shape_id_hint`, `position`, `modulate`, `script`, and shared texture via path dedup.
- `ext_add` patch op and CLI `scene ext add`: reuse existing `ext_resource` when `res://` path already registered (no error).
- `ext_resource` / `sub_resource` insertion and save preparation enforce Godot section order (`ext_resource` before `sub_resource`).
- `assign_ext` intent recipe emits `assign_ext` patch op instead of separate `ext_add` + `node_set`.
- `id_hint` on ext resources uses `{Type}_{hint}` (e.g. `Texture2D_icon`) so intent references match patch ids.

### Fixed

- `catalog validate` reported garbage `code` and `message` strings for an entry's existing issues whenever a duplicate `id` or `scene` was also found. `pushIssue` shallow-copied the issue list and then freed the strings the copies pointed at, so the worst output landed in exactly the case you most need it readable.
- **Output written to a redirected file could overwrite the target from byte 0.** stdout and stderr writers were constructed in positional mode, so `godot-cli … > out` and `>> out` wrote at the writer's own offset instead of the file offset owned by the shell — clobbering earlier content and previous invocations. Piped and terminal output were unaffected.
- **The project did not compile for Linux or Windows.** Template root resolution called `std.c.getenv` without libc linked, which is a hard compile error on every non-macOS target. Environment access now goes through `std.process.Environ`, and CI cross-compiles all supported targets to keep it that way.
- `Invocation.deinit` did not free parsed positionals or option values, and a repeated option stranded the value it displaced. Harmless under the CLI's arena, a leak for anything embedding the `godot_cli_tools` module.
- `moveSubtreeAfterReparent` leaked its section list, and could double-free sections on a mid-transfer failure.
- `applyCopyMutations` discarded the owned path returned by `renameNode`.
- `zig build test` now passes; it previously failed the whole step on 25 leaked allocations despite every test passing.
- `scene set-property` and `scene node add --property` wrote garbage for bool values (e.g. `unique_name_in_owner = true`) due to use-after-free when formatting Variant text.
- `node_add` / `node_reparent` could leave `[node]` sections in child-before-parent file order (Godot instantiate: “parent path has vanished”). Save preparation and `scene normalize` now topologically sort node sections; reparent moves the subtree block under the new parent.
- Godot parse failure when applying texture after `player_2d` (`Unknown tag 'ext_resource'`) caused by `ext_resource` sections appended after `sub_resource`.
- `player_2d` could not be used twice in one scene (`DuplicateResourceId` on `CapsuleShape2D_shape`).
- Second `player_2d` with `texture` failed when `res://icon.svg` was already an `ext_resource` (now deduped via `assign_ext`).
- `scene validate` did not catch invalid ext/sub section order.

### Removed

- **Resource-backed (`.tres`) catalog manifests.** They carried a `script_class` and pinned the defining GDScript by path as an `ext_resource`, so a project could not open its own manifests unless that script was installed at exactly that path — a dependency godot-cli itself never had, since it parses the file as text. Manifests are JSON only.
- The manifest `uid` field, which existed so an editor could stamp one and which nothing consumed. `id` is the identity and is already uniqueness-checked.
- `catalog scan` no longer reports `tres_files_scanned`; `manifest_files_found` covers it. `scanProject` and `searchCatalog` no longer take a uid cache, since only the `.tres` path used one.
