---
title: Verify a change by running the game
description: One command imports, runs the scene, captures the frame and the log, and fails on any error, so a change is not done until it passes. Presses and clicks exercise movement and buttons without test code in the game.
---

# Verify a change by running the game

`scene validate` tells you the file is well formed and that its property values
are the right types. It cannot tell you the HUD ended up behind the background,
that a button does nothing, or that a script threw on the first frame. For that
you run the game.

```bash
godot-cli project run --project-root . --json
```

That imports the project, runs the main scene for sixty frames while writing a
movie, keeps the last frame, and reads the log back. It exits 1 when Godot did
not exit cleanly or the log holds an `ERROR` or `SCRIPT ERROR` line, which is
the signal that says the change is not finished. Over MCP the same thing is the
`project_run` tool, and the frame comes back as an image the agent can look at,
with one for each `--frame-at` frame, named by its path, up to six.

The result names what you need:

| Field | What it is |
|-------|------------|
| `frame` | Path of the last PNG. Read it: a run can pass with a wrong layout |
| `log`, `log_tail` | The log file, and its last 40 lines inline |
| `errors`, `error_count` | Every `ERROR` / `SCRIPT ERROR` line with its backtrace |
| `exit`, `import_exit` | Godot's exit codes for the run and the import pass |
| `frames_written`, `duration_ms` | What the run actually did |
| `frames_per_second` | The project's physics tick rate, so how many frames make a second |
| `stray_keys` | Keys that reached the game without the run sending them; present only when there were any |
| `reads`, `expectations` | What `--read` and `--expect` found in the running tree; see below |
| `warning_count`, `warnings` | The number of warnings in the log, 0 when there are none, and the lines when there are some. They do not fail the run |
| `validate_errors`, `validate_kinds`, `validate_scenes` | Present when a scene the run loads fails `scene validate`; see below |

## The loop

Validate, run, read. In a rules file it is three lines:

```markdown
After a scene change:
  godot-cli scene validate <scene> --project-root . --json
  godot-cli project run --project-root . --json
Read data.frame and data.errors. Any error line means the change is not done.
```

The frame matters as much as the log. A scene with a `Control` under a `Node2D`
loads, runs, logs nothing, and draws nothing; the only thing that shows it is
the picture.

## Prove a button works, not just that it exists

A frame shows the button is there. Clicking it shows the wiring is right:

```bash
godot-cli project run --project-root . --frames 30 \
  --click /root/Main/HUD/PlayButton@20 --json
```

That presses the left mouse button at the centre of the node on frame
20 and releases on the next, so a `Button`'s `pressed` signal fires and whatever
it is connected to runs. Your handler's `print` lands in `log_tail`, which is
the evidence that the connection works.

After the release the game's cursor moves off the node, so the last frame shows
the button in its **normal** style rather than its hover style. To see the hover
style instead, keep the cursor there:

```bash
godot-cli project run --project-root . --frames 30 \
  --click /root/Main/HUD/PlayButton@20 --keep-cursor --json
```

A click also presses the button, which may hide it or change the screen. To see
the hover style alone, move the cursor over the node without clicking:

```bash
godot-cli project run --project-root . --frames 30 \
  --hover /root/Main/HUD/PlayButton@10 --json
```

A button with a keyboard shortcut is pressed by its key, not by an input
action: Godot passes only key, joypad-button and shortcut events to a
shortcut, so `--press start_game@20` leaves it untouched. `--key enter@20`
sends a real key, which the shortcut sees and the input map turns into
whatever actions bind it:

```bash
godot-cli project run --project-root . --frames 90 --key enter@20 --json
```

Two runs, two frames, and you have verified both states of a button plus the
signal, without adding a line of test code to the game. Only the game's own
cursor moves; nothing touches the desktop pointer, and the run's window ignores
it, so moving your mouse over the window cannot cancel a click.

This works under `--headless` as well, which is what makes a button's wiring
checkable in CI. The signal fires and the handler's `print` lands in the log;
only the frame is missing.

## Assert a value, so the run fails when it is wrong

A picture shows that the score reads 1. It takes a person, or a model reading
an image, to say so. `--expect` reads the value out of the running game and
fails the run when it is not what you said:

```bash
godot-cli project run --project-root . --frames 40 \
  --click /root/Main/HUD/PlayButton@20 \
  --expect '/root/Main/HUD/Score:text@30=Score: 1' --json
```

The form is `<node>:<property>[@frame]<operator><value>`, with `=`, `!=`, `<`,
`<=`, `>` or `>=`, and without a frame it reads at the end of the run. Numbers
and vectors compare by value, so `=2` holds for `2.0`, and a property that
holds a node compares by its name or path. When one fails, `ok` is false, the
exit code is 1, and the result says what was there:

```json
{
  "expectations": [
    { "node": "/root/Main/HUD/Score", "property": "text", "frame": 30,
      "status": "ok", "value": "Score: 0", "type": "String",
      "op": "=", "expected": "Score: 1", "pass": false,
      "reason": "/root/Main/HUD/Score:text is Score: 0 at frame 30, expected = Score: 1" }
  ],
  "expectations_failed": 1
}
```

A method that takes no arguments is called by writing its brackets, and a
node with no property can be said to be there or gone:

```bash
godot-cli project run --project-root . --frames 30 --headless \
  --expect '/root/Main/Enemies:get_child_count()=2' \
  --expect '/root/Main/Player:is_on_floor()=true' \
  --expect /root/LegacyAudio=absent --json
```

The call is a real one, so a method that changes the game changes it. A call
can sit anywhere in the path, so `:global_basis:get_scale():x` reads the x of
the scale of a node's global basis. `=absent` is the only expectation a missing node
passes; `=present` is its opposite. A method named without its brackets comes
back as `is_method` and fails, since what Godot hands over for the bare name is
the method itself, not its result.

`--read` is the same read with nothing to compare, for when you want to know
what is there before deciding what to expect:

```bash
godot-cli project run --project-root . --frames 30 \
  --read /root/Main/HUD --read '/root/Main/Player:position@10' --json
```

A read of a node with no property gives its class, its script and its
children, which is the quickest way to see what a scene really built once its
instances are loaded. A read of a property gives the value as Godot writes it,
with its type. A node or property that is not there comes back as `no_node` or
`no_property` in `status`, not as an error, and an `--expect` on one fails.

Both work under `--headless`, so they are what a headless check can say about
state where a frame cannot be had. A read at frame n sees the tree after that
frame's `_physics_process`, `_process` and deferred calls have run, which is
the state the picture from `--frame-at n-1` shows, since pictures are numbered
from 0. While the run lasts the tree has one extra node, `/root/GodotCliProbe`,
which does the reading.

## Drive a form, so a sign-in is watched rather than reviewed

A screen behind a form cannot be reached by clicking alone. `--type` fills a
field:

```bash
godot-cli project run --project-root . --frames 40 \
  --type '/root/Main/%Email@10=someone@example.com' \
  --type '/root/Main/%Password@14=hunter2' \
  --click /root/Main/Box/Submit@20 --json
```

The field is focused and emptied, then the text goes in as real key events, so
`text_changed` fires and a validating form runs the way it does for a person.
Assigning `LineEdit.text` emits nothing, which is why this does not do that.

The frame number sits between the last `@` of the node path and the first `=`
of the text, so an address in the value and an `=` in a password both survive.
A value can be empty: `%Email@3=` clears the field.

**Leave a frame or two before the click.** The keys are delivered on the frame
after they are sent, so a Submit clicked on the same frame sees the old value.

`--focus <node-path>@<frame>` moves keyboard focus without typing, for a frame
that shows a focus ring or proves a tab order.

Movement works the same way with input actions:

```bash
godot-cli project run --project-root . --frames 60 \
  --press move_right@10..40 --json
```

`move_right@10..40` holds the action from frame 10 to 40. It is sent as a real
`InputEventAction` as well as polled state, so a focused `Control` reacting to
`ui_accept` and a script polling `Input.get_vector` both see it.

## What to watch out for

**`--headless` clicks work; what you lose is the frame.** The headless
display server reports no window size, which would leave the root viewport at
64×64 with every `Control` laid out in that corner, so the run puts the
project's own size back before the first click. Layout and input picking then
match a windowed run, and a `Button` at (960, 540) is pressed at (960, 540).
What headless cannot give you is a picture, so the layout the click landed on
is the part still unverified. Run with a window when the layout is the
question.

**A click that cannot reach its target fails the run.** If the node is laid
out beyond the viewport, or an ancestor has moved it off-screen, the run ends
with the node's position and the viewport size rather than reporting a press
that never happened.

**Frames are numbered from 0, presses and clicks from 1.** `--frame-at 20`
keeps that movie frame as well as the last one, for a mid-run state such as a
menu part-way through opening. One frame is one physics step in both modes:
the run pins Godot's frame rate to the project's
`physics/common/physics_ticks_per_second`, so `--frames 40` is 40 frames on
any machine and `--click …@20` happens at the same point every time.

**On macOS, the run's window takes keyboard focus as it opens.** A key you
type into another app while a run is going lands in the game, and Godot gives
it the same device id as the run's own keys, so the run cannot drop it. It
names it instead: `stray_keys` in the result, and a message with the key and
the frame it arrived on. A run with a stray key proves less than it seems to;
run it again without typing.

**A clean run of a scene that fails `scene validate` says so.** Godot loads
some scenes that are wrong without logging a word: a node reference that
points at nothing is null, and a section that was meant to override a node
adds a second one. So the run validates the scene it ran, the scenes that one
instances and the scenes their scripts `preload`, and when that finds errors
the result has `validate_errors`, `validate_kinds`, `validate_scenes` (each
failing scene with its count) and a message.
The run itself still passes or fails on what Godot did.

**Autoloads are fine.** The run injects input through a generated script under
the capture folder, and that script loads your scene after Godot has registered
autoload singletons, so a scene whose script names `GameState` runs normally.

**The capture folder is ignored.** Frames and the log go to
`.godot/godot-cli/`, which carries a `.gdignore`, so Godot never imports the
PNGs as textures. Only the last frame is kept unless you pass `--keep-frames`.

**The window is the project's size.** A run uses `display/window/size` from
`project.godot`, and Godot's own 1152x648 when the project sets none, so the
frame shows what a player would see. `--resolution` overrides it.

**A 3D scene with no camera gets a temporary one.** Without a `Camera3D`, the
game draws only the clear colour. So the run adds a camera for the capture,
framing everything visible, and a light if the scene has none. Neither is
written to the file. The result says so with `no_camera_3d: true` and
`auto_camera: true`. The frame then shows the scene, not what a player will see:
the game still has no camera until you add one, and the `camera_3d` recipe adds
one aimed at a point. `--no-auto-camera` captures what the game itself shows.

**A project with no main scene needs `--scene`.** The run fails at once as
`no_main_scene`, and the hint gives both fixes: pass `--scene res://...`, or set
`application/run/main_scene`. A settings-only change, such as an input map, can
be checked against any scene this way.

## Find missing files the run never reaches

Godot reports a missing file only when something loads it. A run that stays on the title screen says nothing about a texture deleted from a level the player reaches later. `project validate` reads every reference instead, without starting Godot:

```bash
godot-cli project validate --project-root . --json
```

```json
{
  "issues": [
    { "severity": "err", "kind": "missing_file", "file": "levels/cave.tscn", "line": 4,
      "missing": "res://art/bat.png",
      "message": "res://art/bat.png does not exist, so Godot fails to load levels/cave.tscn" }
  ],
  "missing_files": [{ "path": "res://art/bat.png", "references": 1 }],
  "error_count": 1
}
```

It covers `project.godot`, every scene and resource, and every GDScript file. A missing `ext_resource`, `preload`, main scene or autoload is an error. A `load()` of a path that is not there is a warning, because it fails only when that line runs. `scene validate` reports the same `missing_file` error for the one scene it is given.

It also runs `scene validate` on every scene, so it is the one check for the whole project. What it finds inside a scene, such as a node reference to a node that is not there, is in `scene_issues` with the file and line, and an error there fails the command as a missing file does. `--no-scenes` keeps to file references on a project large enough for that to matter.

Run it after files were moved, renamed or deleted by hand. `project move` does not need it, since it repoints every reference as it moves the file, in scenes, resources and scripts.

A reference whose path is gone but whose uid still finds the file is a warning, `stale_reference_path`, not a missing file: Godot loads by uid first, so the game runs. The issue gives the old path as `stale_path` and the file as `found_at`, and `scene retarget-ext --from <old> --to <new>` rewrites the line.

When the project shows where a missing file went, the issue has `found_at` and `found_by`. A scene's reference carries the file's uid, and a file moved by hand keeps its uid, so that is the sure trace (`uid`). A script's `preload` carries none, so for one of those the uid the old path had is looked up in the project's uid cache, which keeps it until the next import (`cached_uid`), and in any scene that still names the old path (`scene_uid`). Failing all of those, the only file of the same name is offered (`name`), and after that git is asked: a rename it has committed or staged, or a file it does not track yet with the bytes of one it finds deleted (`git`).

An asset moved by hand with its `.import` file beside it leaves one more trace: the `.import` file still names the old path as its source. That is a warning, `stale_import_source`. The game loads the asset either way, and the next import rewrites the line.

## Running it by hand

`project run` is a wrapper around commands you can type yourself, which is
worth knowing when you want to adapt it:

```bash
mkdir -p capture && touch capture/.gdignore
godot --headless --path . --import --quit
godot --path . --write-movie capture/shot.png \
  --quit-after 60 --log-file capture/godot.log --no-header
```

The import pass matters after adding files: Godot assigns UIDs there, and a run
before it logs `invalid UID … using text path instead`. `--write-movie` needs a
display; drop it and keep `--headless` for the log alone.

Everything the game prints ends up in the log: `print()`, `push_warning`,
`push_error`, and script errors with a GDScript backtrace:

```text
hello from _ready
ERROR: deliberate error
   at: push_error (core/variant/variant_utility.cpp:1024)
   GDScript backtrace (most recent call first):
       [0] _ready (res://scenes/noisy.gd:4)
```

Grepping that for `ERROR` and treating a hit as a failed change is exactly what
`project run` does for you, along with pulling out the backtrace lines that
follow each one.
