---
title: Edit project.godot from the command line
description: Set the main scene, build an input map, register autoloads, enable plugins, and switch rendering or physics backends.
---

# Edit project settings

`project.godot` is an INI-style file with a few shapes that resist line editing: input actions are brace blocks containing serialized `Object(...)` values, autoloads carry a leading asterisk for singletons, and section order matters. godot-cli parses the file and writes it back rather than matching patterns over lines.

## Look at what is there

```bash
godot-cli project show --project-root . --json
```

```json
{
  "project_name": "Demo",
  "main_scene": "res://main.tscn",
  "input_action_count": 4,
  "autoload_count": 1,
  "enabled_plugin_count": 0
}
```

## Scalar settings

```bash
godot-cli project settings set --project-root . \
  --section application --key run/main_scene --value res://main.tscn

godot-cli project settings list --project-root . --json
godot-cli project settings get --project-root . --section application --key config/name --json
```

A number, `true` or `false`, and Godot's own text for a value, such as `Vector2i(640, 360)` or `PackedStringArray("4.8", "Mobile")`, are written as they are. Anything else is quoted as a string, as `res://main.tscn` is above. `--raw` stores the text exactly as given.

`project settings validate --project-root .` checks that `res://` paths in settings point at files that exist, which catches a main scene that was renamed.

## Input map

Input actions are the fiddliest part of the file, so they are described as an intent and applied as a unit:

```json
{
  "actions": [
    {
      "name": "move_left",
      "events": [
        { "type": "key", "keycode": "A", "physical": true },
        { "type": "joypad_motion", "axis": "left_x", "axis_value": -1.0 }
      ]
    }
  ]
}
```

```bash
godot-cli project input apply --project-root . --intent input.json --json
godot-cli project input list --project-root . --json
```

Both say what each binding is in words, so a binding can be checked without reading `Object(...)` text: `"A (physical)"`, `"Ctrl+S (physical)"`, `"mouse left"`, `"joypad a (south)"`, `"joypad left_x -1.0"`, with `"(device 0)"` when it is pinned to one controller. `apply` returns them under `actions` on a `--dry-run` too, before anything is written.

```
applied 4 input action(s) (4 added, 0 replaced)
```

What lands in the file is the full serialized event Godot expects, in the
layout of the project's Godot version. For Godot 4.8:

```text
[input]
move_left={
"deadzone": 0.5,
"events": [Object(InputEventKey,
"resource_local_to_scene": false,
"resource_name": "",
"device": -1,
...
"physical_keycode": 65,
...
)]
}
```

Godot 4.7 and earlier write each event on one line instead. godot-cli reads the
version from `config/features`, so the editor's next save changes nothing.

Applying the same intent twice replaces each action by name instead of appending a second copy, so re-running after an edit is safe. A ready-made WASD intent ships at `$GODOT_CLI_HOME/examples/intents/wasd_movement.json`.

### Every event type Godot has

| Type | Names it takes |
|------|----------------|
| `key` | A letter or digit, `space`, `escape`, `tab`, `enter`, `backspace`, `delete`, `home`, `end`, the arrows, the page and lock keys, `shift`/`ctrl`/`meta`/`alt`, `f1`–`f12` |
| `mouse_button` | `left`, `right`, `middle`, `wheel_up`, `wheel_down`, `wheel_left`, `wheel_right`, `xbutton1`, `xbutton2` |
| `joypad_button` | `a`/`south`, `b`/`east`, `x`/`west`, `y`/`north`, `back`, `guide`, `start`, `left_stick`/`l3`, `right_stick`/`r3`, `left_shoulder`/`lb`, `right_shoulder`/`rb`, the d-pad, `misc1`, `paddle1`–`4`, `touchpad` |
| `joypad_motion` | `left_x`, `left_y`, `right_x`, `right_y`, `trigger_left`/`LT`, `trigger_right`/`RT`, with `axis_value` |

Names are matched without case, and each type also takes the raw Godot number
(`"keycode": 4194309`, `"button": 15`) for anything not named here.

A `key` or `mouse_button` event takes modifier flags, so a chord is one event:

```json
{ "type": "key", "keycode": "S", "physical": false, "ctrl": true }
```

An event can also name a device, which is what separates two players sharing a
binding. `-1` is Godot's *All Devices* and the default:

```json
{ "name": "player2_jump", "events": [
  { "type": "joypad_button", "button": "a", "device": 1 },
  { "type": "key", "keycode": "space" }
] }
```

`project input apply --help` lists every accepted name, and an unknown one
comes back with the whole set in `details.hint` rather than a bare failure.

## Autoloads

```json
{ "autoloads": [ { "name": "GameState", "path": "res://scripts/game_state.gd", "singleton": true } ] }
```

```bash
godot-cli project autoload apply --project-root . --intent autoload.json --json
godot-cli project autoload validate --project-root . --json
```

```text
[autoload]
GameState="*res://scripts/game_state.gd"
```

The asterisk is how Godot marks a singleton. Autoloads merge by name; pass `replace_all` in the intent when the list should be exactly what you supplied.

To take one out and leave the rest as they are:

```bash
godot-cli project autoload remove GameState --project-root . --json
```

It takes several names, reports any that were not autoloads under `not_present`, and exits 1 when none of them was. In an intent, a `remove` list does the same alongside `autoloads` or on its own: `{ "remove": ["GameState"] }`. A script that names a removed autoload no longer compiles, which `project run` shows.

## Editor plugins

```bash
godot-cli project plugins list --project-root . --json
godot-cli project plugins enable --project-root . --plugin my_addon
godot-cli project plugins disable --project-root . --plugin old_plugin
godot-cli project plugins validate --project-root . --json
```

This toggles plugins that already exist at `addons/<name>/plugin.cfg`. godot-cli does not install from the Asset Library.

## Rendering and physics

Both take short aliases in place of the raw setting keys:

```bash
godot-cli project rendering list --project-root . --json
godot-cli project rendering apply --project-root . --intent rendering_forward_plus.json --json
godot-cli project physics apply --project-root . --intent physics_jolt.json --json
```

`project rendering validate` and `project physics validate` check the values against the ones Godot accepts, so a typo in a driver name fails before you next open the project.

## One intent for everything

`project apply` takes a single document containing any combination of the sections above and writes them in one pass:

```json
{
  "settings": { "application": { "run/main_scene": "res://main.tscn" } },
  "input": { "actions": [ ... ] },
  "autoload": { "autoloads": [ ... ] },
  "rendering": { "method": "forward_plus" }
}
```

```bash
godot-cli project apply --project-root . --intent bootstrap.json --json
```

`$GODOT_CLI_HOME/examples/intents/project_bootstrap.json` is a working example. Every command here takes `--dry-run` to apply in memory and report what would change.
