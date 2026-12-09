---
title: Set up a coding agent to author Godot scenes
description: Install the skill or the MCP server, write project rules that keep an agent editing scene files, and recover when it drifts back to building nodes in code.
---

# Set up an agent

Coding agents are good at GDScript and bad at `.tscn`. Left alone, a request for a pause menu comes back as a script that builds the menu at runtime, because that is the shape of most Godot examples online and because scene text is hard to write blind.

Three things change that. The tool turns scene edits into commands. The rules tell the agent which shape you want. The catalog tells it what you have already built, so it has something to reuse.

## 1. Install the CLI and the skill

```bash
curl -fsSL https://raw.githubusercontent.com/unabated-games/godot-cli/main/install.sh | bash
source "$HOME/.godot-cli/env.sh"
install.sh --install-skill
```

The skill lands in `~/.cursor/skills/`, `~/.claude/skills/`, `~/.config/opencode/skills/`, and `~/.agents/skills/`, all as `godot-scene-authoring`. It carries the workflow checklist, the command cheat sheet, and the anti-patterns. Refresh it after an upgrade with `install.sh --skills-only`.

Point agents at `$GODOT_CLI_HOME`, never at a source checkout. The guides they need are installed at `$GODOT_CLI_HOME/docs/`: `agent_quickstart.md` (one page), `agent_godot_basics.md`, `agent_scene_authoring.md`, and `agent_batch_commands.md`, with copy-paste intents in `$GODOT_CLI_HOME/examples/`.

## 2. Write the project rules

Put these in whatever file your harness reads: `AGENTS.md` for Codex and OpenCode, `CLAUDE.md` for Claude Code, a file under `.cursor/rules/` for Cursor. The wording that works is specific about the tool, the order, and the exception:

```markdown
## Scene authoring

Use godot-cli for every change to .tscn, .tres, project.godot, and
export_presets.cfg. Do not hand-edit scene text.

Work from the project root and pass --json. Pass --project-root . for writes,
catalog lookups, validation, and apply.
Over MCP each command is a tool of the same name: its options are fields named
as the option is, minus the leading -- (--dry-run is dry-run), output is always
JSON, and the server supplies the project root, so there is no --json or
--project-root to pass.

Before changing a scene, read it in one call:
  godot-cli scene describe <scene> --project-root . --json

Before adding UI or level structure, check what already exists:
  godot-cli catalog list --project-root . --json
  godot-cli catalog show <id> --project-root . --json

Reuse a project component by instancing it:
  godot-cli scene instance add <scene> --parent <path> --name <Name> \
    --catalog-id <id> --project-root .
A scene with no catalog entry is instanced by its path instead:
  godot-cli scene instance add <scene> --parent <path> --name <Name> \
    --scene res://<path/to/scene.tscn> --project-root .

GDScript files (.gd) are the one thing written by hand: godot-cli authors
scenes, resources and settings, not scripts. Attach a script with
scene new --script or scene ext add.

Static structure lives in the scene file. add_child(load(...).instantiate())
in _ready() is only for objects the game spawns during play, such as
projectiles, enemy waves, or pooled effects. Menus, HUDs, and level layout are
scene content.

Presentation lives on nodes as theme_override_* and layout properties, not in
_ready() styling calls.

Connect signals in the scene, not in _ready():
  godot-cli scene connection add <scene> --from <emitter path> --signal <name> \
    --to <receiver path> --method <method> --project-root .

Export presets: find option names with project export options, set them
with project export apply, check them with project export validate, and prove
them with project export build. validate needs nothing installed; build needs
Godot's export templates for this exact version, a beta included, and
validate says when they are missing:
  godot-cli project export options --platform <platform> --filter <word> \
    --project-root . --json
  godot-cli project export apply --project-root . --json \
    --intent-json '{"presets":[{"name":"Windows","platform":"Windows Desktop",
    "export_path":"build/windows/game.exe","options":{...}}]}'
  godot-cli project export build --preset <name> --project-root . --json

Finish every change with:
  godot-cli scene validate <scene> --project-root . --json
  godot-cli project run --project-root . --json

After files were moved, renamed or deleted outside godot-cli, find every
reference left pointing at nothing, in project.godot, scenes, resources and
scripts:
  godot-cli project validate --project-root . --json
It reads the whole project without starting Godot. project run finds only the
missing files that run happens to load.

A change with no scene in it, such as the input map, is checked the same way:
  godot-cli project input validate --project-root . --json
  godot-cli project run --project-root . --press <action>@10..30 --json
on a scene that reacts to the action (--scene res://... when the project has
no main scene yet), reading the log. --press sends the action itself, not a
key or a button, so it proves code reacting to the action works; the bindings
are what project input list reports. A Button's shortcut never sees an action:
press its key with --key enter@20 instead, which also proves the binding.

For a screen that does not move, --frames 5 is enough; the default, 60, leaves
room for movement and clicks. A frame is one physics tick, so 60 frames is one
second only at Godot's default 60 ticks a second; the result's
frames_per_second gives this project's rate. The run imports first, which
writes a .import file beside each asset and a .uid file beside each script.
Those belong in version control; .godot/ does not. A 3D scene with no Camera3D
is captured through a temporary camera the run adds and never saves, with a
light when the scene has none, and the result says so (no_camera_3d): the game
itself still shows nothing until it has a camera, and is unlit without a light.
Pass --no-auto-camera when the question is what a player will see. The
camera_3d recipe places one and aims it (position, look_at), and place_3d does
the same for any 3D node.

Validation checks property values against the node's class and connections
against the signals that class emits, so a wrong type or a misspelled signal
is an error there rather than a surprise at run time. The run returns the last
frame and every error line from the log, and fails on any of them: read the
frame as well as the log, because a run can pass with a broken layout. To prove
a button works, click it:
  godot-cli project run --project-root . --frames 30 \
    --click <node path>@20 --json

To prove a value, assert it: --expect fails the run when the running game
holds something else, and --read returns what is there (a property, or a
node's class and children). Both work with --headless:
  godot-cli project run --project-root . --frames 30 \
    --expect '<node path>:<property>[@frame]=<value>' --json
A method with no arguments is called by writing its (), as in
:get_child_count()=2, and <node path>=absent asserts a node is gone.

A node inside an instanced scene or an imported model is changed, or given a
child, by its full path (/root/Main/HUD/Bar/Label), in the scene that
instances it. Never copy the component to change one value.
```

Add the [Godot basics]({{ base_url }}/how-to/godot-basics/) to the same file if the agent is new to Godot; the layout mistakes in the trials came from not knowing them, not from ignoring the rules.

The last two lines are the ones that change what an agent delivers. Every trial
that ran the game caught something the file alone could not show: a panel
drawing nothing because it sat under a `Node2D`, a button whose signal was
never wired, a layout that validated cleanly and looked wrong. An agent that
stops at `scene validate` reports "done" from a file it has never seen drawn.

## 3. Give it your components

Rules tell an agent how to build. The catalog tells it what not to rebuild. That workflow has its own guide: [teach an agent your sub-scenes]({{ base_url }}/how-to/your-own-components/).

The short version is one command per component and one export into the rules file:

```bash
godot-cli catalog add res://ui/health_bar/health_bar.tscn --project-root . \
  --id ui/health_bar --summary "Health bar with a label, used in the HUD" --tags ui,hud
godot-cli catalog export --project-root . --output AGENTS.md
```

## 4. Check the work, not the transcript

An agent that says it added a HUD may have added a script that adds a HUD. The file answers it:

```bash
godot-cli scene node list scenes/main.tscn --json
```

If the HUD nodes are in that list, the scene contains the HUD. If the list is short and a script grew, the structure is being built at runtime. [Review and validate changes]({{ base_url }}/how-to/review-changes/) covers the rest of the review.

## When it drifts back to building nodes in code

This usually has one of four causes, and each has a fix.

The component was not in the catalog, so the agent had nothing to instance and fell back to what it knows. Add a manifest and re-export the digest.

The rules never said which shape you wanted. "Use godot-cli" alone is not enough, because instancing at runtime through `load()` is still using Godot. The rule has to name the anti-pattern and its one legitimate use, as in the block above.

The thing it needed had no scene-level form. Until 0.4.0 that was true of signal connections, and the trial that found it produced exactly this: a correct scene plus a `_ready()` that connected the button. If an agent keeps writing runtime code for one specific thing, check whether the tool can express it at all before blaming the rules.

The agent hit an error and worked around it. This is worth reading the transcript for: a failed `scene instance add` followed by a GDScript workaround usually means a missing `--project-root`, or a `res://` path that does not exist. `scene refs --project-root .` lists every external path in a scene and whether it resolves.

## Serve it over MCP instead of a shell

Some harnesses would rather call a tool than run a command. `godot-cli mcp` serves the whole command tree over the Model Context Protocol on stdin and stdout: one tool per command, named the way `mcp_tools.json` names them, with an input schema built from the command's options and arguments. A call returns the same JSON envelope the shell prints, once as text and once as structured content, so a failure still carries the field and value to fix.

Start it with the project pinned:

```bash
godot-cli mcp --project-root .
```

In that mode the server adds `--project-root .` to every call that accepts it, drops the option from the schemas so the agent cannot get it wrong, and refuses any path argument that resolves outside the project before the command runs.

A client that loads every tool schema up front pays for all one hundred tools. `--toolset core` serves the thirteen that cover most sessions instead, and the `godot-cli://docs/mcp-cheatsheet` resource lists the surface in tool-and-arguments form.

The MCP surface is not writes only: `project_run` imports the project, runs it, and returns the last frame **as an image** along with the log's last lines and every error. An agent with no shell can therefore finish the loop (author, validate, run, look at the screen) and can click a button (`click`) or hold an input action (`press`) to prove the wiring works. That is the difference between an agent that reports a HUD is done and one that has seen it.

Claude Code takes the command line directly, or the same shape in `.mcp.json` at the project root:

```bash
claude mcp add godot-cli -- godot-cli mcp --project-root .
```

Cursor reads `.cursor/mcp.json`:

```json
{
  "mcpServers": {
    "godot-cli": {
      "type": "stdio",
      "command": "godot-cli",
      "args": ["mcp", "--project-root", "."]
    }
  }
}
```

OpenCode reads `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "godot-cli": {
      "type": "local",
      "command": ["godot-cli", "mcp", "--project-root", "."],
      "enabled": true
    }
  }
}
```

The agent docs travel with the server as resources, so an agent that has never seen `$GODOT_CLI_HOME` can still read `godot-cli://docs/quickstart` and `godot-cli://docs/godot-basics`, and `godot-cli://catalog` is the live catalog of the pinned project. The `godot-scene-session` prompt opens a session with the same eight rules the skill carries; in Claude Code it appears as a slash command under the server's name. Install the skill as well where the client supports it. The two say the same thing, and a rule the agent reads twice is a rule it keeps.

The server speaks both protocol eras: the `initialize` handshake current clients send, and the stateless 2026-07-28 revision for clients that move to it.

For anything that wraps the CLI its own way, every command also works as a JSON request:

```bash
godot-cli --json --request '{"argv": ["scene", "node", "list", "scenes/main.tscn"]}'
```

`godot-cli reference --format json` prints the whole command surface, every command, option, argument, and value kind, for generating bindings.
