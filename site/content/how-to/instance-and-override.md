---
title: Instance a scene inside another scene
description: Add a PackedScene instance, override its exported values, and change the nodes inside it, the way the Godot editor writes them.
---

# Instance and override

Putting one scene inside another needs three things in the file: an `ext_resource` of type `PackedScene`, a node carrying `instance=ExtResource("...")`, and `load_steps` counting correctly. Getting one of them wrong gives you a scene Godot opens with an error, which is why this is worth a command rather than an edit.

## Instance by path or by catalog id

```bash
godot-cli scene instance add scenes/main.tscn --parent /root/Main \
  --scene res://enemies/slime.tscn --name Slime --project-root .
```

If the scene has a catalog manifest, use its id instead. The agent-facing version of this workflow is in [teach an agent your sub-scenes]({{ base_url }}/how-to/your-own-components/):

```bash
godot-cli scene instance add scenes/main.tscn --parent /root/Main \
  --catalog-id ui/health_bar --name PlayerHealth --project-root .
```

Either way the file gets both halves:

```text
[gd_scene format=3 load_steps=2]

[ext_resource type="PackedScene" path="res://ui/health_bar/health_bar.tscn" id="1_gpo7l"]

[node name="PlayerHealth" parent="." instance=ExtResource("1_gpo7l") unique_id=1278869255]
```

Add `--unique-name` to set `unique_name_in_owner`, which is Godot's "Access as Unique Name". Scripts on the owner scene can then use `%PlayerHealth` instead of a path that breaks when the layout changes.

## Override values on the instance

An instance keeps its own values for anything exported by the instanced scene's root script. Set them with the `instance_override` patch op:

```json
{
  "ops": [
    { "op": "instance_override", "path": "/root/Main/PlayerHealth", "property": "max_health", "value": "150" },
    { "op": "instance_override", "path": "/root/Main/PlayerHealth", "property": "label_text", "value": "\"Player\"" }
  ]
}
```

```bash
godot-cli scene apply scenes/main.tscn --patch override.json --project-root . --json
```

String values keep their quotes inside the JSON string, as `"\"Player\""` above, because the value is Variant text, and a Variant string carries its own quotes. `catalog show <id>` lists the export names and their types if you are not sure what an instance accepts.

## Change a node inside the instance

A node inside the instanced scene, as opposed to the instance root, is changed by naming its full path:

```bash
godot-cli scene set-property scenes/main.tscn \
  --node /root/Main/HUD/Bar/Label --property text --value '"Score"' --project-root .
```

In a patch, `node_set` with the same path does it, or `instance_override` with `child`:

```json
{ "op": "instance_override", "path": "/root/Main/HUD", "child": "Bar/Label",
  "property": "text", "value": "\"Score\"" }
```

Either way the scene gains what the editor writes when you tick "Editable Children" and change the node:

```
[node name="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="1" unique_id=22]
text = "Score"

[editable path="HUD"]
```

The section has no `type`. That is what makes it an override: Godot finds the node the instanced scene already has and sets the value on it. A section with a `type` is always a new node, so a scene that redeclares `Bar/Label` with one gets a second label, and the first keeps its text. `scene validate` reports that as `instance_child_redeclared`, and `scene describe` marks the two apart: an override has `override: true` and the class of the node it changes, and a second node has `redeclared: true` with the path of the node it was meant for.

With `--project-root`, godot-cli reads the instanced scene. A path it does not have is refused with the paths it does have, and the section carries the node's place among its siblings and its ids, as above. Without the project root the section is the least that still loads as an override, and the node is taken on trust.

An imported model such as a `.glb` has no `.tscn` to read. Its nodes are in the scene Godot's import leaves under `.godot/imported/`, and godot-cli reads that, so a model's nodes are checked and placed like any other instance's once the project has been imported. Before that they are taken on trust, and the message says to run `project import`. Godot gives a model's nodes new ids each time it imports it, so the ids in the section are those of the import at hand; when they differ, Godot finds the node by name.

A 3D node stores its placement as one `transform` line. Set `position`, `rotation_degrees` or `scale` on an instance, or on a node inside one, and godot-cli writes that line for you, starting from the placement the instanced scene gives the node: scaling a model's arm keeps the arm where the model put it. The result carries the line as `written_as`. When one call sets several properties, `properties` lists each: one folded into the line has `stored_in: "transform"`, and `unchanged` names a placement that left the line as it was, such as a scale of 1 on a node that was not scaled. Only the nodes a write places are rewritten this way; a `position` line already in the file is left for `scene normalize`.

The `[editable path="HUD"]` line is for the editor, which shows a node inside an instance only when the instance is editable and drops an override of one that is not when it saves. The game loads the override either way. For a scene the editor will not save, `--no-editable` (or `"editable": false` on the `node_set` and `instance_override` ops) writes the override without the line.

## Add a node inside the instance

A node can be added under a node the instance brought, which is how a weapon goes in a model's hand or a badge on a component's icon:

```bash
godot-cli scene node add scenes/main.tscn \
  --parent /root/Main/HUD/Bar --name Lives --type Label --project-root .
```

`node_add` and `instance_add` in a patch take the same parent. The section is what the editor writes for it, with the parent's path, the ids that lead to the parent, and the new node's place among the children the instance already has:

```
[node name="Lives" type="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="2" unique_id=1463346331]
```

`--index 0` puts it first. A name the instance already has under that parent is refused as `duplicate_node_name`, since a section with a `type` and that name would be the second node described above, and the hint says how to change the one that is there. A parent the instanced scene does not have is `parent_not_found`, with the paths it does have.

Reach for this when the alternative is a copy of the component, and prefer an `@export` on the component's root when the value is something instances legitimately vary. To mark an instance editable as you add it, pass `--editable` to `scene instance add`.

## Wire a signal

A button that does something needs its `pressed` signal connected to a method somewhere, and the editor stores that in the scene as a `[connection]` section. So does godot-cli:

```bash
godot-cli scene connection add scenes/main.tscn --from /root/Main/Menu/Resume --signal pressed \
  --to /root/Main/Menu --method _on_resume_pressed --project-root .
```

```text
[connection signal="pressed" from="Menu/Resume" to="Menu" method="_on_resume_pressed"]
```

A node *inside* an instance is a valid endpoint too. Godot needs the instance
marked editable first, which the command does for you and says so:

```bash
godot-cli scene connection add scenes/main.tscn --from /root/Main/HUD/Close \
  --signal pressed --to /root/Main --method _on_close --project-root .
```

```text
/root/Main/HUD/Close is inside the instance at /root/Main/HUD, so the instance is
now marked editable ([editable path=…]), which is what the editor does before you
can connect one of its children
```

With `--project-root` the child is checked against the scene it lives in, so a
typo fails here rather than silently at run time. `scene extract --editable`
leaves a freshly extracted instance open for exactly this.

The method lives in the receiving node's script, which you still write. What you no longer write is `$Resume.pressed.connect(_on_resume_pressed)` in `_ready()`, which is where an agent puts it when the scene has no way to hold it. Open the scene in Godot and the Node dock shows the connection like any other.

`--deferred`, `--one-shot`, `--binds '["quit"]'`, and `--unbinds 1` map to Godot's connect flags. `scene connection list` prints every connection with viewport paths, `scene node get` includes the ones touching a node, and `scene diff` reports connections added or removed. Renaming or reparenting a node rewrites its connections' paths, and removing a node removes them.

## Removing an instance

`scene node remove <path>` deletes the instance node. The `ext_resource` stays, since another node may still reference it. To drop that too:

```json
{ "op": "ext_remove", "id": "1_gpo7l" }
```

The op fails if anything still references the id, so removing in that order is safe.
