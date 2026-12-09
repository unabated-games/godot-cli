# godot-cli agent quickstart

One page. Detail lives in the files at the end; read those when a task needs them, not up front.

## Setup

```bash
curl -fsSL https://raw.githubusercontent.com/unabated-games/godot-cli/main/install.sh | bash
source "$HOME/.godot-cli/env.sh"
godot-cli ping --json
```

`env.sh` puts `godot-cli` on `PATH` and sets `GODOT_CLI_HOME` (install root, docs and examples under it) and `GODOT_CLI_TEMPLATES_ROOT`. Work from the Godot project root, the folder holding `project.godot`. Pass `--json` on every command. In an empty folder, `project new --name <Name>` writes the `project.godot` the project manager would; nothing else creates it.

## When to pass `--project-root`

| Commands | `--project-root` |
|----------|------------------|
| `scene apply`, `scene plan`, `scene new`, `scene node add/remove/…`, `scene instance add`, `scene set-property`, `catalog *` | **Pass** : needed for `res://`, catalog ids, UID cache, save prep |
| `scene validate`, `scene inspect`, `scene refs` | **Pass** : enables UID cache and `res://` resolution checks |
| `project input *` | **Pass** : reads/writes `project.godot` under the project root |
| `project settings *`, `project autoload *` | **Pass** : main scene, display, layer names, autoloads |
| `project export *` | **Pass** : reads/writes `export_presets.cfg` and `.godot/export_credentials.cfg` |
| `scene node list`, `scene node get`, `scene describe`, `scene connection list`, `scene diff` | **Optional** : accepted everywhere; `node list` and `describe` use it to resolve an instanced node to the class it really is, rather than reporting `PackedScene` |

Common `project.godot` keys: `application` → `run/main_scene`, `config/name`; `display` → `window/size/viewport_width`, `window/size/viewport_height`, `window/stretch/mode`; `rendering` and `physics` take the aliases in `project rendering apply` / `project physics apply`. `project apply` takes one intent with `settings`, `input`, `autoload`, `plugins`, `rendering`, and `physics` sections (`$GODOT_CLI_HOME/examples/intents/project_bootstrap.json`).

Agents may pass `--project-root .` on all scene commands when working inside a Godot project; it is only *required* for writes, catalog, and validation that touches project paths.

Through the MCP server there is no `project-root` argument. A server started with `--project-root` is bound to that project, adds the option to every call, and refuses paths outside it; `project_show` reports the absolute root.


## Rules

1. Scenes are authored in the scene file, the way the editor writes them. Never hand-edit `.tscn`, `.tres`, `project.godot`, or `export_presets.cfg` text, and never build static UI or level structure in `_ready()` with `load().instantiate()`; that is for things the game spawns while playing.
2. Discover before editing: `scene node list` for viewport paths (`/root/<Root>/...`), `catalog list` and `catalog show <id>` for components the project already has.
3. A project catalog id is instanced (`scene instance add --catalog-id`), and a scene with no catalog entry by its path (`--scene res://...`); a `godot/...` builtin is a plain node (`scene node add --type`), never instanced.
4. Presentation lives on nodes (`anchor_*`, `grow_*`, `theme_override_*`, `custom_minimum_size`), signals in `[connection]` sections (`scene connection add`), resources in `.tres` files (`resource new`). None of them in `_ready()`.
5. Values are Godot Variant text: `Vector2(1, 2)`, `1.5`, `true`, and a string carries its own quotes, `"\"Paused\""`. A bare word is rejected before anything is written, and so is a field the op or recipe does not take (`id` is not `id_hint`); the failure names the fields it accepts.
6. Move files with `project move`, never `mv`; a plain move leaves every `res://` reference stale. It repoints scenes, resources, `project.godot` and the `preload`/`load` paths in scripts. Repeat `--from` to move several into a `--to` folder ending in `/`, or pass a folder to move it whole.
7. Validate after every edit, then run the game and read the frame and the log. A change with no scene in it, such as the input map, is checked the same way: `project input validate`, then `project run --press <action>@10..30` on a scene that reacts to it (`--scene res://...` when the project has no main scene yet), reading the log. `--press` sends the action itself, not a key or button, so the bindings are what `project input list` reports; a Button's shortcut never sees an action, so press its key with `--key enter@20`. To check state, not a picture, add `--expect '<node>:<property>[@frame]=<value>'`: the run fails when the value is something else, and `--read <node>[:<property>]` returns what is there. A method with no arguments is called by writing its brackets (`:get_child_count()=2`), and `<node>=absent` asserts a node is gone. Both work with `--headless`.

## Workflow

```text
1. scene describe <scene> --project-root . --json     what is there, in one call
2. catalog list --project-root . --json               what exists to reuse
3. edit: scene commands, or scene apply --intent      one write per change
4. scene validate <scene> --project-root . --json     exit 1 on errors
5. project run --project-root . --json               read data.frame and data.errors; --expect asserts a value
```

After deleting, moving or renaming files by hand, `project validate --project-root . --json` lists every reference to a file that is no longer there, across `project.godot`, scenes, resources and scripts. `project run` finds only the ones the run happens to load. It also runs `scene validate` on every scene, so one command answers for the whole project: what it finds inside a scene is in `scene_issues`, each with its file and line.

## Cheat sheet

```bash
# create and build
godot-cli project new --project-root . --name MyGame --main-scene res://scenes/main.tscn --width 640 --height 360
godot-cli scene new --output scenes/main.tscn --root-name Main --root-type Node2D --project-root .
godot-cli scene new --output scenes/test.tscn --root-name Test --root-type Node2D --script scripts/test.gd --project-root .   # script on the root in one call
godot-cli scene node add scenes/main.tscn --parent /root/Main --name HUD --type Control \
  --property anchors_preset --value 15 --property anchor_right --value 1.0 --property anchor_bottom --value 1.0 --project-root .
godot-cli scene instance add scenes/main.tscn --parent /root/Main --name Btn --catalog-id ui/button --project-root .
godot-cli scene connection add scenes/main.tscn --from /root/Main/Btn --signal pressed --to /root/Main --method _on_btn_pressed --project-root .
godot-cli scene apply scenes/main.tscn --intent intents/hud.json --project-root . --json        # recipes: player_2d, static_body_2d, camera_2d, ui_panel, connect, ...
godot-cli scene apply scenes/main.tscn --intent-json '{"steps":[...]}' --project-root . --json           # the same, inline; --patch-json for a patch
godot-cli scene recipes --json                                                                 # every recipe and its fields
godot-cli scene extract scenes/main.tscn /root/Main/HUD --output ui/hud.tscn --catalog-id ui/hud --project-root .   # subtree to its own scene, instanced back
godot-cli scene node add scenes/main.tscn --parent /root/Main --name Box --type Node2D --properties '{"visible":false,"z_index":3}' --project-root .
godot-cli scene apply scenes/main.tscn --patch patch.json --dry-run --project-root . --json     # preview; --write-undo-patch undo.json to record the reverse

# resources, project, files
godot-cli resource new --output materials/wood.tres --type StandardMaterial3D --property roughness --value 0.8 --project-root .
godot-cli project settings set --project-root . --section application --key run/main_scene --value res://scenes/main.tscn
godot-cli project input apply --project-root . --intent intents/wasd_movement.json   # data.actions lists each binding in words, on --dry-run too
godot-cli project input list --project-root . --json                                  # events: ["A (physical)", "joypad left_x -1.0", ...]
godot-cli project export options --project-root . --platform Android --filter keystore --json   # option names, defaults, choices
godot-cli project export apply --project-root . --intent intents/export_desktop_web.json --json  # presets the way the editor writes them
godot-cli project export build --project-root . --preset Linux --json                            # runs the export; needs Godot's export templates
godot-cli project export build --project-root . --all --json                                     # every preset, carrying on past a failure
godot-cli project move --project-root . --from scripts/player.gd --to scripts/hero.gd

# check
godot-cli scene validate scenes/main.tscn --project-root . --json
godot-cli scene describe scenes/main.tscn --project-root . --json   # tree with properties, connections, refs, scripts
godot-cli scene node list scenes/main.tscn --json
godot-cli scene diff before.tscn scenes/main.tscn --properties --json
godot-cli scene diff .godot/godot-cli/session/scenes/main.tscn scenes/main.tscn --json   # everything this session changed (MCP, or GODOT_CLI_SESSION set)
```

## Run the game after a change

```bash
godot-cli project run --project-root . --json          # import, run 60 frames, capture the last frame and the log
```

Read `data.frame` (a PNG) and `data.errors`. A run whose log held an error comes back `ok: false` with a `checks_failed` failure and the data still filled in, the same shape `scene validate` uses when it finds issues. The command fails when Godot did not exit cleanly or the log holds an `ERROR` or `SCRIPT ERROR` line, so the change is not done until it passes. `--scene res://ui/menu.tscn` runs one scene, `--frames 5` is enough for a static screen, `--press move_right@10..40` holds an input action so the frame shows the player having moved, `--click /root/Main/HUD/PauseButton@20` clicks a node so a button's signal fires (the cursor then leaves the node, so the frame shows its normal style; `--keep-cursor` holds the hover style instead), `--headless` gives the log alone on a machine without a display, and `--user-arg` passes a flag your script can read to trigger a test path. The same loop by hand:

```bash
mkdir -p capture && touch capture/.gdignore
godot --headless --path . --import --quit
godot --path . --write-movie capture/shot.png --quit-after 60 --log-file capture/godot.log --no-header
```

## Over MCP

The server has one tool per command, named with underscores: `scene_node_add`, `project_run`. Starting it with `--toolset core` serves the thirteen that cover most sessions instead of all one hundred, which matters for a client that loads every schema up front, and `godot-cli://docs/mcp-cheatsheet` is this surface in tool-and-arguments form. Those thirteen are `project_new`, `project_show`, `project_input_apply`, `scene_new`, `scene_describe`, `scene_apply`, `scene_instance_add`, `scene_connection_add`, `resource_new`, `catalog_list`, `catalog_add`, `scene_validate`, `project_run`. `project_run` returns the frame as an image and the last lines of the log; `--press move_right@10..40` holds an input action over a frame range and `--click /root/Main/HUD/PauseButton@20` clicks a node, so movement and buttons can be seen working; after a click the cursor moves off the node, so the frame shows its normal style, and `--keep-cursor` keeps it there for the hover style. The documents below are resources: `godot-cli://docs/recipes` is the short one to read before writing an intent.

## Read next

| File | When |
|------|------|
| `agent_godot_basics.md` (MCP: `godot-cli://docs/godot-basics`) | Before the first UI or level: what a project is, one root per scene, why `anchors_preset` alone leaves a Control at 0 by 0, which containers stack children, the capture recipe in full |
| `agent_scene_authoring.md` (MCP: `godot-cli://docs/scene-authoring`) | Every recipe and patch op, resources, moving files, UI editor parity, the follow-ups table, anti-patterns |
| `agent_batch_commands.md` (MCP: `godot-cli://docs/batch`) | Several commands in one process, with `stop`, `continue`, or `atomic` |
| `mcp_tools.json` | JSON request shape for every command |
| `examples/intents/` (MCP: `godot-cli://examples/intents/<name>.json`) | Copy-paste intents: `player_with_icon.json`, `wasd_movement.json`, `project_bootstrap.json`, `hud_top_bar.json` |
