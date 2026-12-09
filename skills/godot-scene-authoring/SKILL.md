---
name: godot-scene-authoring
description: >-
  Author Godot 4 scenes via godot-cli — editor-like .tscn hierarchy, catalog
  instancing, intents, patches, and batch workflows. Use when creating or
  editing .tscn files, building Godot scene trees, using godot-cli, catalog
  manifests, scene intents, or when the user wants LLM-driven Godot scene
  authoring without hand-editing scene text.
---

# Godot scene authoring (godot-cli)

## Prerequisites

The user has run `install.sh` and sourced the environment:

```bash
source "$HOME/.godot-cli/env.sh"
```

Use `godot-cli` on PATH. Never reference the godot-cli source tree; docs and examples live under `$GODOT_CLI_HOME`.

| Path | Contents |
|------|----------|
| `$GODOT_CLI_HOME/docs/agent_quickstart.md` | Start here: rules, workflow, cheat sheet |
| `$GODOT_CLI_HOME/docs/agent_godot_basics.md` | Projects, scenes, Control layout, running the game |
| `$GODOT_CLI_HOME/docs/agent_scene_authoring.md` | Every recipe and patch op, resources, moving files, UI parity |
| `$GODOT_CLI_HOME/docs/agent_batch_commands.md` | Batch workflows |
| `$GODOT_CLI_HOME/docs/mcp_tools.json` | Command JSON shapes |
| `$GODOT_CLI_HOME/examples/intents/` | Copy-paste intent files |

Targets **Godot 4.6 and later**: every node line carries the `unique_id` the engine added in 4.6.

If the client is connected to `godot-cli mcp` instead, the same commands are tools named `scene_node_add`, `catalog_list`, and so on, with the docs above available as `godot-cli://docs/...` resources; the rules below apply unchanged. `godot-cli://docs/mcp-cheatsheet` is this surface in tool-and-arguments form, and a server started with `--toolset core` serves the thirteen tools that cover most sessions rather than all one hundred.

Work from the Godot project root (`project.godot`). Pass `--json` on every command and `--project-root .` for writes, catalog, validate, apply, and project commands.

## Rules

1. Structure lives in the scene file, as the editor writes it. No hand-edited `.tscn`, no `load().instantiate()` in `_ready()` for static UI or levels.
2. Discover before editing: `scene describe` for the whole scene in one call, `catalog list` for what the project already has (its `when_to_use` / `when_not_to_use` prose says which to pick).
3. Project catalog ids are instanced with `--catalog-id`, and a scene with no catalog entry by its path with `--scene res://...`; `godot/...` builtins are plain nodes.
4. Presentation on nodes, signals as `[connection]` sections (`scene connection add`), resources as `.tres` (`resource new`).
5. Values are Variant text; strings carry their own quotes (`"\"Paused\""`).
6. Files move with `project move`, never `mv`. Repeat `--from` to move several into a `--to` folder ending in `/`, or pass a folder to move it whole.
7. Export presets are written with `project export apply` (option names from `project export options --platform <p>`), never by editing `export_presets.cfg`; `project export build --preset <name>` runs the export.
8. Validate after every edit; run the game and read the frame and the log before reporting done. An input-map change has no scene to validate: `project input validate`, then `project run --press <action>@10..30` on a scene that reacts to it (`--scene res://...` if there is no main scene), and read the log. `--press` sends the action itself, so the bindings are what `project input list` reports. Validate type-checks property values against the node's class and connections against the signals it emits, so a wrong type or a misspelled signal fails there rather than at run time.

## Workflow checklist

```
- [ ] source "$HOME/.godot-cli/env.sh"
- [ ] scene describe <scene> --project-root . --json (tree with properties, connections, refs, scripts)
- [ ] catalog list --project-root . --json (when adding UI or level structure)
- [ ] edit with scene commands, an intent, or a batch, always with --project-root .
- [ ] scene validate <scene> --project-root . --json (project validate checks every scene and every file reference at once)
- [ ] godot-cli project run --project-root . --json (imports, runs 60 frames, fails on any ERROR line; --expect asserts a value in the running game)
- [ ] read data.frame (the last PNG), data.errors and data.warning_count
```

## Command cheat sheet

```bash
godot-cli scene new --output scenes/main.tscn --root-name Main --root-type Node2D --project-root .
godot-cli scene new --output scenes/test.tscn --root-name Test --root-type Node2D --script scripts/test.gd --project-root .
godot-cli scene node add scenes/main.tscn --parent /root/Main --name Player --type CharacterBody2D --project-root .
godot-cli scene instance add scenes/main.tscn --parent /root/Main --name Btn --catalog-id ui/button --project-root .
godot-cli scene connection add scenes/main.tscn --from /root/Main/Btn --signal pressed --to /root/Main --method _on_btn_pressed --project-root .
godot-cli scene apply scenes/main.tscn --intent intents/hud.json --project-root . --json
godot-cli scene apply scenes/main.tscn --patch patch.json --dry-run --project-root . --json
godot-cli resource new --output materials/wood.tres --type StandardMaterial3D --property roughness --value 0.8 --project-root .
godot-cli project apply --project-root . --intent intents/project_bootstrap.json --json
godot-cli scene describe scenes/main.tscn --project-root . --json   # tree, properties, connections, refs, scripts
godot-cli scene extract scenes/main.tscn /root/Main/HUD --output ui/hud.tscn --catalog-id ui/hud \
  --retarget-dropped-connections --project-root .   # subtree to its own scene, instanced back, wiring kept
godot-cli project input apply --project-root . --intent-json '{"actions":[{"name":"jump","events":[{"type":"key","keycode":"space"},{"type":"joypad_button","button":"a","device":0}]}]}' --json
godot-cli project move --project-root . --from scripts/player.gd --to scripts/hero.gd --import --rename-ids
godot-cli batch --file workflow.json --json
godot-cli project run --project-root . --frames 30 --click /root/Main/HUD/Play@20 --json   # click a node; the cursor then leaves it, so the frame shows the normal style (--keep-cursor holds the hover style)
godot-cli project run --project-root . --headless --expect '/root/Main/HUD/Score:text=Score: 0' --json   # the run fails unless the game holds that value
godot-cli scene validate scenes/main.tscn --project-root . --json
godot-cli project validate --project-root . --json   # every scene and every reference to a missing file; each message names its fix command
```

A 3D node stores one `transform` line: set `position`, `rotation_degrees` or `scale` and godot-cli writes that line, as the editor would.

Recipes: `player_2d`, `static_body_2d`, `camera_2d`, `ui_panel`, `tilemap_layer`, `audio_player`, `instance_catalog`, `catalog_button`, `connect`, `assign_ext`, `instance_override`, `node_set`, `add_node`. Patch ops and their fields: `agent_scene_authoring.md`.

## First session prompt (for the user)

```text
Source ~/.godot-cli/env.sh. Author scenes with godot-cli only; no hand-edited .tscn.
Read $GODOT_CLI_HOME/docs/agent_quickstart.md, then agent_godot_basics.md.
Use --json on every command and --project-root . for writes, validate, catalog, and project commands.
Task: ...
```
