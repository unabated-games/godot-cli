---
title: Run the game and capture a screenshot and the log
description: One Godot command that writes a PNG of the running scene and a log of everything it printed, so a person or an agent can see what a change did.
---

# Run the game and capture a screenshot and the log

`scene validate` tells you a file is well formed. It cannot tell you the HUD ended up behind the background, or that a script threw on the first frame. For that you run the game, and Godot can do that from a terminal with no extra tooling.

## One command

`godot-cli project run --project-root . --json` does everything on this page: it creates the ignored capture folder, runs the headless import, runs the main scene (or `--scene`) for `--frames` frames writing a movie, keeps only the last frame, and returns the frame path, the log path, and every error line from the log with its backtrace. It exits 1 when Godot did not exit cleanly or the log holds an error, which is the signal an agent needs to keep going. `--press move_right@10..40` holds an input action, `--click /root/Main/HUD/Play@20` left-clicks a node, and `--key enter@20` presses a real key, which a button's shortcut sees, so movement and a button's `pressed` signal can be exercised without test code in the game. They are synthetic events inside the running game: the desktop pointer is never moved, and the run's window ignores it, so your own mouse cannot disturb a click. After a click the game's cursor moves off the node, so the frame shows its normal style; `--keep-cursor` leaves it there, and `--hover /root/Main/HUD/Play@20` shows the hover style without clicking. A frame is one physics tick, and the result's `frames_per_second` says how many make a second in this project. `--headless` gives the log alone on a machine without a display, and `--user-arg` passes flags a script can read to trigger a test path. `--read /root/Main/HUD/Score:text` returns a value from the running tree and `--expect '/root/Main/HUD/Score:text=Score: 1'` fails the run when it is something else, headless included. Over MCP the same thing is the `project_run` tool, so an agent without a shell can close the loop, and every `--frame-at` frame comes back as a picture.

The rest of this page is what that command runs, for when you want to do it by hand or adapt it.

## The command

Frames written inside the project get imported as textures on the next run, along with a `shot.wav` Godot writes beside them, and the project fills with `.import` files. So the output goes in a folder Godot is told to skip:

```bash
mkdir -p capture && touch capture/.gdignore
```

A `.gdignore` file makes Godot ignore that folder entirely. Then:

```bash
godot --path . --write-movie capture/shot.png --quit-after 60 --log-file capture/godot.log --no-header
```

That launches the project's main scene, writes one PNG per frame as `capture/shot00000000.png`, `capture/shot00000001.png`, and so on, quits after 60 frames, and writes everything the game printed to `godot.log`. Use the highest-numbered frame; the first one or two can be captured before the scene has drawn.

To run a specific scene, put its path after `--path .`:

```bash
godot --path . scenes/main.tscn --write-movie capture/shot.png --quit-after 5 --log-file capture/godot.log
```

`--write-movie` needs a display. On a machine without one, drop it and keep `--headless` for the log alone.

## What ends up in the log

Everything: `print()` output, `push_warning`, `push_error`, and script errors with a GDScript backtrace.

```
hello from _ready
ERROR: deliberate error
   at: push_error (core/variant/variant_utility.cpp:1024)
   GDScript backtrace (most recent call first):
       [0] _ready (res://scenes/noisy.gd:4)
SCRIPT ERROR: Invalid call. Nonexistent function 'call_something' in base 'Nil'.
   at: _ready (res://scenes/noisy.gd:7)
```

An agent can grep that for `ERROR` and `SCRIPT ERROR` and treat a hit as a failed change. Godot also prints the same text to stdout and stderr, so `2>&1 | tee godot.log` works when you would rather not pass a flag.

## Import first after adding files

Godot keeps a UID for every resource, and it assigns them when it imports the project. A script or scene added from outside the editor has no entry until then, and a run before that logs:

```
WARNING: res://main.tscn:3 - ext_resource, invalid UID: uid://d0ldlsj0t7bwh - using text path instead
```

The id godot-cli wrote is the one Godot will assign (it is derived from the path the same way), so the fix is to let Godot catch up:

```bash
godot --headless --path . --import --quit
```

Opening the project in the editor does the same. Run it once after creating files, before the capture run.

## For agents

The rules file is the place to put this, next to the validate step:

```markdown
After a scene change, run the game and check the result:
  mkdir -p capture && touch capture/.gdignore
  godot --headless --path . --import --quit
  godot --path . --write-movie capture/shot.png --quit-after 60 --log-file capture/godot.log --no-header
Read the highest-numbered capture/shot*.png and capture/godot.log. Any ERROR or SCRIPT ERROR
line means the change is not done.
```

Agents that can read images will look at the frame. Those that cannot still get the log, which is where a broken script shows up.

`godot` has to be on `PATH`. On macOS the binary is inside the app bundle at `/Applications/Godot.app/Contents/MacOS/Godot`; a symlink or a `GODOT` variable in the rules file saves the agent guessing.
