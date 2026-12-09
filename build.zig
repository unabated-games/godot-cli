const std = @import("std");

// Although this function looks imperative, it does not perform the build
// directly and instead it mutates the build graph (`b`) that will be then
// executed by an external runner. The functions in `std.Build` implement a DSL
// for defining build steps and express dependencies between them, allowing the
// build runner to parallelize the build automatically (and the cache system to
// know when a step doesn't need to be re-run).
pub fn build(b: *std.Build) void {
    // Standard target options allow the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});
    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});

    const version_string = b.option([]const u8, "version-string", "Version string embedded in the CLI") orelse "0.32.0";
    // Release date of `version_string`, shown in the man page header. Bumped
    // with the version at release time (see RELEASING.md) rather than read
    // from the clock, so the generated docs stay byte-stable.
    const version_date = b.option([]const u8, "version-date", "Release date (YYYY-MM-DD) of the embedded version") orelse "2026-12-09";

    const version_options = b.addOptions();
    version_options.addOption([]const u8, "version", version_string);
    version_options.addOption([]const u8, "version_date", version_date);
    version_options.addOption([]const u8, "templates_root", "templates");

    // This creates a module, which represents a collection of source files alongside
    // some compilation options, such as optimization mode and linked system libraries.
    // Zig modules are the preferred way of making Zig code available to consumers.
    // addModule defines a module that we intend to make available for importing
    // to our consumers. We must give it a name because a Zig package can expose
    // multiple modules and consumers will need to be able to specify which
    // module they want to access.
    const mod = b.addModule("godot_cli_tools", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .imports = &.{
            .{ .name = "build_options", .module = version_options.createModule() },
        },
    });

    // Here we define an executable. An executable needs to have a root module
    // which needs to expose a `main` function. While we could add a main function
    // to the module defined above, it's sometimes preferable to split business
    // logic and the CLI into two separate modules.
    //
    // If your goal is to create a Zig library for others to use, consider if
    // it might benefit from also exposing a CLI tool. A parser library for a
    // data serialization format could also bundle a CLI syntax checker, for example.
    //
    // If instead your goal is to create an executable, consider if users might
    // be interested in also being able to embed the core functionality of your
    // program in their own executable in order to avoid the overhead involved in
    // subprocessing your CLI tool.
    //
    // If neither case applies to you, feel free to delete the declaration you
    // don't need and to put everything under a single module.
    const exe = b.addExecutable(.{
        .name = "godot-cli",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "godot_cli_tools", .module = mod },
                .{ .name = "build_options", .module = version_options.createModule() },
            },
        }),
    });

    // This declares intent for the executable to be installed into the
    // install prefix when running `zig build` (i.e. when executing the default
    // step). By default the install prefix is `zig-out/` but can be overridden
    // by passing `--prefix` or `-p`.
    // The MCP server embeds the agent docs and example intents as resources.
    // Each file is an anonymous import so `@embedFile` can reach outside src/.
    const embedded_files = [_]struct { name: []const u8, path: []const u8 }{
        .{ .name = "doc_quickstart", .path = "docs/agent_quickstart.md" },
        .{ .name = "doc_godot_basics", .path = "docs/agent_godot_basics.md" },
        .{ .name = "doc_scene_authoring", .path = "docs/agent_scene_authoring.md" },
        .{ .name = "doc_batch_commands", .path = "docs/agent_batch_commands.md" },
        .{ .name = "doc_mcp_cheatsheet", .path = "docs/agent_mcp_cheatsheet.md" },
        .{ .name = "doc_commands", .path = "docs/commands.md" },
        .{ .name = "doc_mcp_tools", .path = "docs/mcp_tools.json" },
        .{ .name = "default_project_icon", .path = "share/default_project_icon.svg" },
        .{ .name = "example_assign_sprite_texture", .path = "share/examples/intents/assign_sprite_texture.json" },
        .{ .name = "example_autoload_game_state", .path = "share/examples/intents/autoload_game_state.json" },
        .{ .name = "example_catalog_button", .path = "share/examples/intents/catalog_button.json" },
        .{ .name = "example_display_stretch", .path = "share/examples/intents/display_stretch.json" },
        .{ .name = "example_enable_sample_plugin", .path = "share/examples/intents/enable_sample_plugin.json" },
        .{ .name = "example_hud_main", .path = "share/examples/intents/hud_main.json" },
        .{ .name = "example_hud_top_bar", .path = "share/examples/intents/hud_top_bar.json" },
        .{ .name = "example_main_scene", .path = "share/examples/intents/main_scene.json" },
        .{ .name = "example_physics_jolt", .path = "share/examples/intents/physics_jolt.json" },
        .{ .name = "example_export_desktop_web", .path = "share/examples/intents/export_desktop_web.json" },
        .{ .name = "example_physics_layers", .path = "share/examples/intents/physics_layers.json" },
        .{ .name = "example_player_with_icon", .path = "share/examples/intents/player_with_icon.json" },
        .{ .name = "example_project_bootstrap", .path = "share/examples/intents/project_bootstrap.json" },
        .{ .name = "example_rendering_forward_plus", .path = "share/examples/intents/rendering_forward_plus.json" },
        .{ .name = "example_wasd_movement", .path = "share/examples/intents/wasd_movement.json" },
        .{ .name = "example_sprite_icon_texture", .path = "share/examples/patches/sprite_icon_texture.json" },
    };
    for (embedded_files) |file| {
        mod.addAnonymousImport(file.name, .{ .root_source_file = b.path(file.path) });
        exe.root_module.addAnonymousImport(file.name, .{ .root_source_file = b.path(file.path) });
    }

    b.installArtifact(exe);

    // This creates a top level step. Top level steps have a name and can be
    // invoked by name when running `zig build` (e.g. `zig build run`).
    // This will evaluate the `run` step rather than the default step.
    // For a top level step to actually do something, it must depend on other
    // steps (e.g. a Run step, as we will see in a moment).
    const run_step = b.step("run", "Run the app");

    // This creates a RunArtifact step in the build graph. A RunArtifact step
    // invokes an executable compiled by Zig. Steps will only be executed by the
    // runner if invoked directly by the user (in the case of top level steps)
    // or if another step depends on it, so it's up to you to define when and
    // how this Run step will be executed. In our case we want to run it when
    // the user runs `zig build run`, so we create a dependency link.
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    // By making the run step depend on the default step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    run_cmd.addPassthruArgs();

    // Creates an executable that will run `test` blocks from the provided module.
    // Here `mod` needs to define a target, which is why earlier we made sure to
    // set the releative field.
    const mod_tests = b.addTest(.{
        .root_module = mod,
    });

    // A run step that will run the test executable.
    const run_mod_tests = b.addRunArtifact(mod_tests);

    // Creates an executable that will run `test` blocks from the executable's
    // root module. Note that test executables only test one module at a time,
    // hence why we have to create two separate ones.
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    // A run step that will run the second test executable.
    const run_exe_tests = b.addRunArtifact(exe_tests);

    // A top level step for running all tests. dependOn can be called multiple
    // times and since the two run steps do not depend on one another, this will
    // make the two of them run in parallel.
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);

    // The Zig tests alone, without the shell-driven CLI smoke tests. Those
    // assume a POSIX shell and POSIX paths, so on Windows they drown a real
    // signal in harness noise -- and a real signal is what this is for: the
    // pointer bug that segfaulted there would have shown up in these.
    const unit_step = b.step("test-unit", "Run the Zig unit tests only (no shell smoke tests)");
    unit_step.dependOn(&run_mod_tests.step);
    unit_step.dependOn(&run_exe_tests.step);

    // The MCP server over a real pipe: both protocol openings, a tool call,
    // a confined path, resources, and the prompt.
    const mcp_smoke = b.addSystemCommand(&.{ "bash", "tools/test_mcp.sh" });
    mcp_smoke.setCwd(b.path("."));
    mcp_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&mcp_smoke.step);

    // Trial 9 and 10 fixes: inline intents, unique_name surviving a
    // properties object, project new, --properties, and the freed-memory
    // path through the in-process invoke that set-property tripped.
    const batch_fixes_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"add_node","parent":"/root/Root","name":"Score","type":"Label","unique_name":true,"properties":{"visible":false}}]}' --json) &&
        \\echo "$out" | grep -q 'unique_name_in_owner' && echo "$out" | grep -q '"intent":"inline"' &&
        \\t=$(mktemp -d) &&
        \\./zig-out/bin/godot-cli scene new --output "$t/main.tscn" --root-name Main --root-type Node2D --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene plan "$t/main.tscn" --intent share/examples/intents/hud_top_bar.json --json >/dev/null &&
        \\./zig-out/bin/godot-cli project new --project-root "$t" --name Smoke --main-scene res://main.tscn --width 640 --height 360 --json | grep -q '"ok":true' &&
        \\grep -q 'config/name="Smoke"' "$t/project.godot" && grep -q 'viewport_height=360' "$t/project.godot" &&
        \\./zig-out/bin/godot-cli project show --project-root "$t" --json | grep -q '"ok":true' &&
        \\! ./zig-out/bin/godot-cli project new --project-root "$t" --name Again --json >/dev/null &&
        \\./zig-out/bin/godot-cli project show --project-root "$t/nope" --json | grep -q 'create one with' &&
        \\./zig-out/bin/godot-cli project settings apply --project-root "$t" --intent-json '{"application":{"config/description":"hi there"}}' --json | grep -q '"ok":true' && grep -q 'config/description="hi there"' "$t/project.godot" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Box --type Node2D --properties '{"visible":false,"position":"Vector2(1, 2)","z_index":3}' --json | grep -q '"ok":true' &&
        \\grep -q 'z_index = 3' "$t/main.tscn" && grep -q 'position = Vector2(1, 2)' "$t/main.tscn" &&
        \\out=$(./zig-out/bin/godot-cli batch --json-body "{\"steps\":[{\"argv\":[\"scene\",\"set-property\",\"$t/main.tscn\",\"--node\",\"/root/Main/Box\",\"--property\",\"z_index\",\"--value\",\"4\",\"--json\"]}]}" --json) &&
        \\echo "$out" | grep -q '"property":"z_index"' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"teleport","parent":"/root/Main","name":"X"}]}' --json | grep -q '"kind":"unknown_recipe"' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"camera_2d","parent":"/root/Main","name":"Cam"},{"recipe":"assign_ext","path":"/root/Main","property":"script"}]}' --json | grep -q '"step":1' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"assign_ext","path":"/root/Main","property":"script","res_path":"res://scripts/main.gd"}]}' --json | grep -q '\\"ext_type\\": \\"Script\\"' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"camera_2d","parent":"/root/Main","name":"Cam","position":"Vector2(320, 180)"}]}' --json | grep -q 'Vector2(320, 180)' &&
        \\./zig-out/bin/godot-cli scene apply "$t/main.tscn" --intent-json '{"steps":[{"recipe":"add_node","parent":"/root/Main","name":"HUD","type":"CanvasLayer"},{"recipe":"add_node","parent":"/root/Main/HUD","name":"Score","type":"Label","properties":{"text":"\"0\"","offset_left":8.0}},{"recipe":"add_node","parent":"/root/Main/HUD","name":"Go","type":"Button"},{"recipe":"connect","from":"/root/Main/HUD/Go","signal":"pressed","to":"/root/Main/HUD","method":"_on_go"},{"recipe":"connect","from":"/root/Main/HUD/Go","signal":"pressed","to":"/root/Main","method":"_on_main_go"}]}' --project-root "$t" --json | grep -q '"ok":true' &&
        \\out=$(./zig-out/bin/godot-cli scene extract "$t/main.tscn" /root/Main/HUD --output ui/hud.tscn --project-root "$t" --json) &&
        \\echo "$out" | grep -q '"moved_nodes":3' && echo "$out" | grep -q '"moved_connections":1' && echo "$out" | grep -q 'crossed the boundary' &&
        \\grep -q 'name="Score" type="Label" parent="."' "$t/ui/hud.tscn" && grep -q 'from="Go" to="."' "$t/ui/hud.tscn" && grep -q 'offset_left = 8.0' "$t/ui/hud.tscn" &&
        \\grep -q 'name="HUD" parent="." unique_id=[0-9]* instance=ExtResource' "$t/main.tscn" && ! grep -q 'name="Score"' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene validate "$t/ui/hud.tscn" --project-root "$t" --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli scene node get "$t/ui/hud.tscn" /root/HUD/Score --json | grep -q '"properties"' &&
        \\out=$(./zig-out/bin/godot-cli scene apply "$t/main.tscn" --patch-json '{"ops":[{"op":"node_remove","path":"/root/Main/HUD","recursive":true}]}' --write-undo-patch "$t/undo.json" --project-root "$t" --json) &&
        \\echo "$out" | grep -q '"ok":true' && grep -q '"instance_add"' "$t/undo.json" && grep -q '"scene": "res://ui/hud.tscn"' "$t/undo.json" &&
        \\./zig-out/bin/godot-cli scene apply "$t/main.tscn" --patch-json '{"ops":[{"op":"add_node","parent":"/root/Main","name":"Menu","type":"Control"},{"op":"teleport"}]}' --project-root "$t" --json | grep -q '"kind":"unknown_patch_op"' &&
        \\./zig-out/bin/godot-cli scene apply "$t/main.tscn" --patch-json '{"ops":[{"op":"add_node","parent":"/root/Main","name":"Menu","type":"Control"}]}' --project-root "$t" --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q 'control_under_node2d' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"node_set","path":"/root/Main/Menu","property":"offset_left","value":15}]}' --json | grep -q '15.0' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"node_set","path":"/root/Main/Menu","property":"visible","value":[1]}]}' --json | grep -q '"kind":"invalid_intent"' &&
        \\out=$(./zig-out/bin/godot-cli scene extract "$t/main.tscn" /root/Main/Menu --output ui/menu.tscn --catalog-id ui/menu --project-root "$t" --json) &&
        \\echo "$out" | grep -q '"catalog_registered":true' && test -f "$t/ui/menu.manifest.json" &&
        \\! ./zig-out/bin/godot-cli project new --project-root "$t/n" --name N --width abc --json >/dev/null 2>&1 &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"instance_catalog","parent":"/root/Root","name":"Btn","catalog_id":"ui/button","properties":{"visible":false}}]}' --project-root test_fixtures/project --json | grep -q 'visible' &&
        \\./zig-out/bin/godot-cli scene instance add "$t/main.tscn" --parent /root/Main --name Btn --scene res://main.tscn --properties '{"visible":false}' --project-root "$t" --json | grep -q '"ok":true' &&
        \\grep -q 'visible = false' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Bad --type Label --properties '{"text":"bare"}' --dry-run --json | grep -q '"field":"text"' &&
        \\./zig-out/bin/godot-cli scene node list "$t/main.tscn" --json | grep -q '"type":"PackedScene"' &&
        \\./zig-out/bin/godot-cli scene recipes --json | grep -q '"name":"static_body_2d"' &&
        \\./zig-out/bin/godot-cli scene plan --intent-json '{"steps":[{"recipe":"static_body_2d","parent":"/root/Main","name":"Floor","size":"Vector2(200, 20)","color":"Color(0.3, 0.5, 0.8, 1)"}]}' --json | grep -q 'PackedVector2Array(-100, -10, 100, -10, 100, 10, -100, 10)' &&
        \\test -s "$t/icon.svg" &&
        \\./zig-out/bin/godot-cli project show --project-root "$t" --json | grep -q '"viewport_width":"640"' &&
        \\head -1 "$t/main.tscn" | grep -q 'uid="uid://' &&
        \\./zig-out/bin/godot-cli resource new --output "$t/box.tres" --type StyleBoxFlat --json | grep -q '"uid":"uid://' &&
        \\./zig-out/bin/godot-cli scene validate "$t/box.tres" --json | grep -q '"kind":"resource"' &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Lbl --type Label --properties '{"offset_left":8,"z_index":2}' --json >/dev/null &&
        \\grep -q 'offset_left = 8.0' "$t/main.tscn" && grep -q 'z_index = 2' "$t/main.tscn" &&
        \\rm -rf "$t"
    });
    batch_fixes_smoke.setCwd(b.path("."));
    batch_fixes_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&batch_fixes_smoke.step);

    const inspect_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene inspect test_fixtures/project/sample.tscn --json --no-validate) &&
        \\echo "$out" | grep -q '"properties"' &&
        \\echo "$out" | grep -q '"kind":"bool"'
    });
    inspect_smoke.setCwd(b.path("."));
    inspect_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&inspect_smoke.step);

    // A project with a uid cache, which is what crashed validate-batch.
    const validate_batch_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene validate-batch test_fixtures/project/sample.tscn test_fixtures/project/sample.tscn --project-root test_fixtures/project --json) || true
        \\echo "$out" | grep -q '"file_count":2'
    });
    validate_batch_smoke.setCwd(b.path("."));
    validate_batch_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&validate_batch_smoke.step);

    // A node reference set through the CLI has to reach the header, and a
    // line taken out has to leave it. One set to a path with no node, or to
    // a node of the wrong class, is said at the write, once.
    const node_refs_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\dir=$(mktemp -d /tmp/godot_cli_node_refs_XXXXXX) &&
        \\trap 'rm -rf "$dir"' EXIT &&
        \\cp test_fixtures/node_refs/project.godot test_fixtures/node_refs/*.gd test_fixtures/node_refs/*.cs "$dir"/ &&
        \\cp test_fixtures/node_refs/listed.tscn "$dir/s.tscn" &&
        \\cd "$dir" && cli="$OLDPWD/zig-out/bin/godot-cli" &&
        \\"$cli" scene set-property s.tscn --node /root/Root/Holder --remove target --project-root . --json | grep -q '"removed":\["target"\]' &&
        \\grep -q 'node_paths=PackedStringArray("others", "from_base")' s.tscn &&
        \\"$cli" scene apply s.tscn --project-root . --patch-json '{"ops":[{"op":"node_set","path":"/root/Root/Holder","property":"target","value":"NodePath(\"../Start\")"},{"op":"node_set","path":"/root/Root/Holder","property":"others","value":null}]}' --json | grep -q 'listed target in node_paths' &&
        \\grep -q 'node_paths=PackedStringArray("from_base", "target")' s.tscn &&
        \\cp "$OLDPWD/test_fixtures/node_refs/unlisted.tscn" u.tscn &&
        \\out=$("$cli" scene validate u.tscn --project-root . --json) || true
        \\test "$(echo "$out" | grep -o '"kind":"node_reference_unlisted"' | wc -l | tr -d ' ')" = 6 &&
        \\cp "$OLDPWD/test_fixtures/node_refs/targets.tscn" t.tscn &&
        \\out=$("$cli" scene validate t.tscn --project-root . --json) || true
        \\test "$(echo "$out" | grep -o '"kind":"node_reference_target_missing"' | wc -l | tr -d ' ')" = 2 &&
        \\test "$(echo "$out" | grep -o '"kind":"node_reference_wrong_class"' | wc -l | tr -d ' ')" = 3 &&
        \\echo "$out" | grep -q 'wrong on node Holder points at ../Score, which is a Label, but the script declares wrong as Button' &&
        \\out=$("$cli" scene validate "$OLDPWD/test_fixtures/node_refs/unique.tscn" --project-root . --json) || true
        \\test "$(echo "$out" | grep -o '"kind":"node_reference_[a-z_]*"' | sort | tr '\n' ' ')" = '"kind":"node_reference_absolute_path" "kind":"node_reference_target_missing" "kind":"node_reference_wrong_class" ' &&
        \\echo "$out" | grep -q 'c on node Holder points at %Nope, and no node the scene owns has that unique name' &&
        \\printf '[gd_scene format=3]\n\n[node name="A" type="Node3D"]\n\n[node name="Box" type="MeshInstance3D" parent="."]\nposition = Vector3(1, 2, 3)\nscale = Vector3(2, 2, 2)\n' > f.tscn && printf 'extends Node3D\n' > fresh.gd &&
        \\out=$("$cli" scene ext add f.tscn --type Script --path res://fresh.gd --project-root . --json) &&
        \\echo "$out" | grep -q 'wrote res://fresh.gd.uid' && ! echo "$out" | grep -q 'node Box:' &&
        \\grep -q '^position = Vector3(1, 2, 3)$' f.tscn && grep -q '^scale = Vector3(2, 2, 2)$' f.tscn && ! grep -q '^transform' f.tscn &&
        \\cp f.tscn fn.tscn && out=$("$cli" scene normalize fn.tscn --project-root . --json) && echo "$out" | grep -q 'node Box: wrote position and scale as the one transform line' &&
        \\grep -q '^transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, 1, 2, 3)$' fn.tscn && ! grep -q '^position' fn.tscn &&
        \\printf '\n[node name="Lamp" type="Node3D" parent="."]\nposition = Vector3(5, 0, 0)\n' >> f.tscn &&
        \\out=$("$cli" scene set-property f.tscn --node /root/A/Box --property visible --value false --project-root . --json) && ! echo "$out" | grep -q 'transform line' &&
        \\out=$("$cli" scene set-property f.tscn --node /root/A/Box --property scale --value 'Vector3(3, 3, 3)' --project-root . --json) &&
        \\echo "$out" | grep -q 'node Box: wrote position and scale as the one transform line' && ! echo "$out" | grep -q 'node Lamp' &&
        \\grep -q '^transform = Transform3D(3, 0, 0, 0, 3, 0, 0, 0, 3, 1, 2, 3)$' f.tscn && grep -q '^position = Vector3(5, 0, 0)$' f.tscn && test "$(grep -c '^transform' f.tscn)" = 1 &&
        \\printf '[gd_scene format=3]\n\n[node name="Part" type="Node3D"]\n\n[node name="Arm" type="Node3D" parent="."]\nposition = Vector3(0, 1, 0)\n' > fpart.tscn &&
        \\"$cli" scene instance add f.tscn --parent /root/A --name P --scene res://fpart.tscn --project-root . --json >/dev/null && cp f.tscn fe.tscn &&
        \\out=$("$cli" scene set-property f.tscn --node /root/A/P/Arm --property scale --value 'Vector3(2, 2, 2)' --no-editable --project-root . --json) &&
        \\echo "$out" | grep -q 'no-editable left the instance unmarked' && echo "$out" | grep -q '"written_as":"transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, 0, 1, 0)"' && ! grep -q '^\[editable' f.tscn &&
        \\"$cli" scene apply fe.tscn --project-root . --intent-json '{"steps":[{"recipe":"node_set","path":"/root/A/P/Arm","property":"visible","value":false,"editable":false}]}' --json | grep -q '"ok":true' && ! grep -q '^\[editable' fe.tscn && grep -q '^visible = false$' fe.tscn &&
        \\"$cli" scene apply fe.tscn --project-root . --intent-json '{"steps":[{"recipe":"instance_override","path":"/root/A/P","child":"Arm","property":"visible","value":true}]}' --json | grep -q '"ok":true' && grep -q '^\[editable path="P"\]$' fe.tscn &&
        \\"$cli" help project run | grep -q 'Sent only when they have something to say' && "$cli" scene recipes --json | grep -q 'editable: false leaves it unmarked' &&
        \\"$cli" help scene set-property | grep -q 'written as the one transform line the node stores' && "$cli" help scene normalize | grep -q 'the fix for a property_not_stored warning' &&
        \\"$cli" scene set-property fn.tscn --node /root/A/Box --properties '{"position":"Vector3(0, 2, 4)","rotation_degrees":"Vector3(-10, 0, 0)"}' --project-root . --dry-run --json > sp.json && grep -q '"properties":\[{"property":"position","value":"Vector3(0, 2, 4)","stored_in":"transform"},{"property":"rotation_degrees"' sp.json && ! grep -q '"unchanged"' sp.json && grep -q 'would update 2 scene properties' sp.json && grep -q '"preview_sections":\["\[node name=\\"Box\\"' sp.json && grep -q 'node Box: would write position and rotation_degrees as the one transform line' sp.json &&
        \\out=$("$cli" scene set-property fn.tscn --node /root/A/Box --properties '{"scale":"Vector3(2, 2, 2)","visible":false}' --project-root . --dry-run --json) && echo "$out" | grep -q '"unchanged":\["scale"\]' && echo "$out" | grep -q 'scale is what node Box already had' && echo "$out" | grep -q '(scale changed nothing)' && echo "$out" | grep -q '"stored_in":"transform"' && echo "$out" | grep -q '{"property":"visible","value":"false","written":"false"}' &&
        \\"$cli" help scene set-property | grep -q 'Do everything short of writing the file' &&
        \\printf '[gd_scene format=3]\n\n[ext_resource type="Script" path="res://holder.gd" id="1"]\n\n[node name="R" type="Node"]\n\n[node name="Holder" type="Node" parent="." node_paths=PackedStringArray("target")]\nscript = ExtResource("1")\ntarget = NodePath("Box/Nope")\n\n[node name="Box" type="Node" parent="Holder"]\n\n[node name="Only" type="Button" parent="Holder/Box"]\n\n[node name="Other" type="Node" parent="Holder/Box"]\n' > sug.tscn &&
        \\("$cli" scene validate sug.tscn --project-root . --json > sug.json || true) &&
        \\grep -q 'node_reference_target_missing' sug.json && grep -q "of those, Only fits the declared type Button" sug.json && grep -q "scene set-property sug.tscn --node-name Holder --property target --value 'NodePath(.\"Box/Only.\")'" sug.json &&
        \\cp f.tscn fs.tscn && GODOT_CLI_SESSION=smoke "$cli" scene retarget-ext fs.tscn --from res://fresh.gd --to res://holder.gd --project-root . --json | grep -q 'first change to this scene in this session' && test -f .godot/godot-cli/session/fs.tscn &&
        \\out=$("$cli" scene retarget-ext f.tscn --from res://fresh.gd --to res://other.gd --project-root . --dry-run --json) && echo "$out" | grep -q '"dry_run":true' && echo "$out" | grep -q 'would retarget 1 ext_resource' && echo "$out" | grep -q '"preview_sections":\["\[ext_resource type=\\"Script\\"' && grep -q 'res://fresh.gd' f.tscn &&
        \\"$cli" project validate --project-root . --json | grep -q "scene set-property [a-z]*\.tscn --node-name [A-Za-z]* --property [a-z_]* --value 'NodePath" &&
        \\out=$("$cli" scene set-property --node-name A --property visible --value false --project-root . --json || true) && echo "$out" | grep -q '"kind":"usage"' && echo "$out" | grep -q '"field":"file"' && echo "$out" | grep -q '<file> is missing' &&
        \\printf '[gd_scene format=3]\n\n[node name="A" type="Node3D"]\nposition = Vector3(1, 0, 0)\n' > fp.tscn && "$cli" scene validate fp.tscn --project-root . --json | grep -q 'scene normalize fp.tscn rewrites the line' && ! "$cli" project validate --project-root . --json | grep -q 'this scene>' &&
        \\out=$("$cli" project validate --project-root . --json || true) && echo "$out" | grep -q '"scene_issues":\[{' && echo "$out" | grep -q '"kind":"node_reference_target_missing"' &&
        \\echo "$out" | grep -q 'The nodes at the place it stops are: ' && echo "$out" | grep -q 'warning(s), which do not fail the check' && echo "$out" | grep -q '"scene_error_count":[1-9]' && echo "$out" | grep -q ',"error_count":[1-9]' && echo "$out" | grep -q '"file_error_count":0' && echo "$out" | grep -q '"ok":false' && echo "$out" | grep -q 'each is in scene_issues with its file and line' &&
        \\out=$("$cli" project validate --project-root . --no-scenes --json || true) && ! echo "$out" | grep -q '"scene_issues"' && echo "$out" | grep -q 'scenes were not validated' &&
        \\test "$(cat fresh.gd.uid)" = "$(grep 'fresh.gd' f.tscn | grep -o 'uid://[a-z0-9]*')" &&
        \\out=$("$cli" scene set-property t.tscn --node /root/Root/Holder --property good --value 'NodePath("../Scor")' --project-root . --json) &&
        \\echo "$out" | grep -q 'good on node Holder points at ../Scor, and there is no node there' &&
        \\! echo "$out" | grep -q 'gone on node Holder' &&
        \\out=$("$cli" scene set-property t.tscn --node /root/Root/Holder --property good --value 'NodePath("../Panel")' --project-root . --json) &&
        \\echo "$out" | grep -q 'good on node Holder points at ../Panel, which is a Control, but the script declares good as Label' &&
        \\out=$("$cli" scene set-property t.tscn --node /root/Root/Holder --property good --value 'NodePath("../Score")' --project-root . --json) &&
        \\! echo "$out" | grep -q 'points at' &&
        \\"$cli" scene validate "$OLDPWD/test_fixtures/node_refs/listed.tscn" --project-root . --json | grep -q '"error_count":0'
    });
    node_refs_smoke.setCwd(b.path("."));
    node_refs_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&node_refs_smoke.step);

    // A value set on a node inside an instance has to be written as an
    // override, which carries no type: with one, Godot adds a second node.
    // An override's names and values are checked against the class and
    // script of the node it changes.
    const instance_override_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\dir=$(mktemp -d /tmp/godot_cli_instance_override_XXXXXX) &&
        \\trap 'rm -rf "$dir"' EXIT &&
        \\cp test_fixtures/instance_override/* "$dir"/ &&
        \\cd "$dir" && cli="$OLDPWD/zig-out/bin/godot-cli" &&
        \\"$cli" scene apply main.tscn --project-root . --patch-json '{"ops":[{"op":"instance_override","path":"/root/Main/HUD","child":"Bar/Label","type":"Label","property":"text","value":"\"Score\""}]}' --json | grep -q 'overrode text on Bar/Label inside instance' &&
        \\grep -q '^\[node name="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="1" unique_id=22\]$' main.tscn &&
        \\out=$("$cli" scene set-property main.tscn --node /root/Main/HUD/Slot --property target --value 'NodePath("../Bar/Label")' --project-root . --json) &&
        \\echo "$out" | grep -q '"instance_override":true' && echo "$out" | grep -q 'listed target in node_paths' &&
        \\grep -q '^\[node name="Slot" parent="HUD" index="1" unique_id=40 node_paths=PackedStringArray("target")\]$' main.tscn &&
        \\test "$(tail -n 1 main.tscn)" = '[editable path="HUD"]' && ! grep -q 'type="Label"' main.tscn &&
        \\out=$("$cli" scene apply main.tscn --project-root . --patch-json '{"ops":[{"op":"node_set","path":"/root/Main/HUD/Bar/Lable","property":"text","value":"\"x\""}]}' --json) || true
        \\echo "$out" | grep -q '"kind":"child_not_in_instance"' && echo "$out" | grep -q 'Bar/Label' &&
        \\out=$("$cli" scene validate redeclared.tscn --project-root . --json) || true
        \\test "$(echo "$out" | grep -o '"kind":"instance_child_redeclared"' | wc -l | tr -d ' ')" = 2 &&
        \\test "$(echo "$out" | grep -o '"kind":"instance_child_missing"' | wc -l | tr -d ' ')" = 1 &&
        \\"$cli" scene normalize redeclared.tscn --project-root . --json | grep -q 'rewrote the section for /root/Main/HUD/Bar/Label as an override' &&
        \\grep -q '^\[node name="Label" parent="HUD/Bar" index="1" unique_id=22\]$' redeclared.tscn &&
        \\! grep -q 'type="Label"\|type="HBoxContainer"' redeclared.tscn &&
        \\cp "$OLDPWD/test_fixtures/instance_override/main.tscn" add.tscn &&
        \\out=$("$cli" scene node add add.tscn --parent /root/Main/HUD/Bar --name Extra --type Label --project-root . --json) &&
        \\echo "$out" | grep -q '"inside_instance":true' && echo "$out" | grep -q '"marked_editable":true' &&
        \\echo "$out" | grep -q 'the scene gains \[editable path=\\"HUD\\"\]' &&
        \\grep -q '^\[node name="Extra" type="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="2" unique_id=[0-9]*\]$' add.tscn &&
        \\"$cli" scene node add add.tscn --parent /root/Main/HUD/Bar/Extra --name Inner --type Control --project-root . --json >/dev/null &&
        \\grep -q '^\[node name="Inner" type="Control" parent="HUD/Bar/Extra" unique_id=[0-9]*\]$' add.tscn &&
        \\"$cli" scene apply add.tscn --project-root . --patch-json '{"ops":[{"op":"node_add","parent":"/root/Main/HUD/Bar","name":"First","type":"Label","index":0},{"op":"instance_add","parent":"/root/Main/HUD/Slot/Icon/Frame","name":"Pip","scene":"res://icon.tscn"}]}' --json >/dev/null &&
        \\grep -q '^\[node name="First" type="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="0" unique_id=[0-9]*\]$' add.tscn &&
        \\grep -q '^\[node name="Extra" type="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="3" ' add.tscn &&
        \\grep -q '^\[node name="Pip" parent="HUD/Slot/Icon/Frame" parent_id_path=PackedInt32Array(200, 30, 2) index="1" unique_id=[0-9]* instance=ExtResource' add.tscn &&
        \\test "$(grep -n 'name="First"' add.tscn | cut -d: -f1)" -lt "$(grep -n 'name="Extra"' add.tscn | cut -d: -f1)" &&
        \\test "$(grep -n 'name="Inner"' add.tscn | cut -d: -f1)" -lt "$(grep -n 'name="Pip"' add.tscn | cut -d: -f1)" &&
        \\grep -q '^\[editable path="HUD/Slot/Icon"\]$' add.tscn &&
        \\"$cli" scene validate add.tscn --project-root . --json | grep -q '"error_count":0' &&
        \\out=$("$cli" scene node add add.tscn --parent /root/Main/HUD/Bar --name Label --type Label --project-root . --json) || true
        \\echo "$out" | grep -q '"kind":"duplicate_node_name"' && echo "$out" | grep -q 'res://hud.tscn already has a node named Label' &&
        \\out=$("$cli" scene node add add.tscn --parent /root/Main/HUD --name Bar --type Label --project-root . --json) || true
        \\echo "$out" | grep -q '"kind":"duplicate_node_name"' &&
        \\out=$("$cli" scene node add add.tscn --parent /root/Main/HUD/Nope --name X --type Label --project-root . --json) || true
        \\echo "$out" | grep -q '"kind":"parent_not_found"' && echo "$out" | grep -q 'Bar/Label' &&
        \\cp "$OLDPWD/test_fixtures/instance_override/main.tscn" ov.tscn &&
        \\"$cli" scene set-property ov.tscn --node /root/Main/HUD/Bar/Label --property txt --value '"x"' --project-root . --json | grep -q 'Label sets txt, which Label does not have and no script adds.*Did you mean text?' &&
        \\"$cli" scene set-property ov.tscn --node /root/Main/HUD/Slot --property plian --value 'NodePath("Icon")' --project-root . --json | grep -q 'Slot sets plian, which neither Control nor res://reader.gd declares.*Did you mean plain?' &&
        \\! "$cli" scene set-property ov.tscn --node /root/Main/HUD/Slot --property plain --value 'NodePath("Icon")' --project-root . --json | grep -q 'Slot sets plain' &&
        \\"$cli" scene set-property ov.tscn --node /root/Main/HUD/Slot/Icon --property bogus --value 1 --project-root . --json | grep -q 'Icon sets bogus, which Control does not have and no script adds' &&
        \\"$cli" scene set-property ov.tscn --node /root/Main/HUD/Bar/Title --property text --value 5 --project-root . --json >/dev/null &&
        \\out=$("$cli" scene validate ov.tscn --project-root . --json) || true
        \\test "$(echo "$out" | grep -o '"kind":"unknown_property"' | wc -l | tr -d ' ')" = 3 &&
        \\test "$(echo "$out" | grep -o '"kind":"property_type_mismatch"' | wc -l | tr -d ' ')" = 1 &&
        \\echo "$out" | grep -q 'Label.text is String, and this value is integer'
    });
    instance_override_smoke.setCwd(b.path("."));
    instance_override_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&instance_override_smoke.step);

    // An instanced model has no .tscn: its nodes are read from the scene
    // Godot's import made, so an override gets its place and id, a new node
    // under one of them gets the path of ids, and a wrong name is refused.
    const imported_model_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\dir=$(mktemp -d /tmp/godot_cli_imported_model_XXXXXX) &&
        \\trap 'rm -rf "$dir"' EXIT &&
        \\cp -R test_fixtures/imported_model/. "$dir"/ &&
        \\cd "$dir" && cli="$OLDPWD/zig-out/bin/godot-cli" &&
        \\"$cli" scene apply main.tscn --project-root . --patch-json '{"ops":[{"op":"instance_add","parent":"/root/Main","name":"Rig","scene":"res://models/rig.gltf"}]}' --json >/dev/null &&
        \\grep -q '^\[ext_resource type="PackedScene" uid="uid://cdtgvnrlo50a7" path="res://models/rig.gltf" id=' main.tscn &&
        \\inst=$(grep -o 'name="Rig" parent="." unique_id=[0-9]*' main.tscn | grep -o '[0-9]*$') &&
        \\out=$("$cli" scene set-property main.tscn --node /root/Main/Rig/Body/Arm --property visible --value false --project-root . --json) &&
        \\echo "$out" | grep -q '"instance_override":true' &&
        \\grep -q "^\[node name=\"Arm\" parent=\"Rig/Body\" parent_id_path=PackedInt32Array($inst, 2081498697) index=\"0\" unique_id=982710050\]$" main.tscn &&
        \\out=$("$cli" scene node add main.tscn --parent /root/Main/Rig/Body/Arm --name Grip --type Node3D --project-root . --json) &&
        \\echo "$out" | grep -q '"inside_instance":true' &&
        \\grep -q '^\[node name="Grip" type="Node3D" parent="Rig/Body/Arm" index="1" unique_id=[0-9]*\]$' main.tscn &&
        \\"$cli" scene node add main.tscn --parent /root/Main/Rig/Tail --name Tip --type Node3D --project-root . --json >/dev/null &&
        \\grep -q "^\[node name=\"Tip\" type=\"Node3D\" parent=\"Rig/Tail\" parent_id_path=PackedInt32Array($inst, 1557304543) index=\"0\" unique_id=[0-9]*\]$" main.tscn &&
        \\grep -q '^\[editable path="Rig"\]$' main.tscn &&
        \\"$cli" scene describe main.tscn --project-root . --json | grep -q '"instance_path":"res://models/rig.gltf","type":"Node3D"' &&
        \\"$cli" scene validate main.tscn --project-root . --json | grep -q '"error_count":0' &&
        \\out=$("$cli" scene set-property main.tscn --node /root/Main/Rig/Body/Arm --property visibel --value false --project-root . --dry-run --json) &&
        \\echo "$out" | grep -q 'Arm sets visibel, which Node3D does not have and no script adds' && echo "$out" | grep -q 'Did you mean visible?' &&
        \\out=$("$cli" scene set-property main.tscn --node /root/Main/Rig/Body/Arm --property scale --value 'Vector3(2, 2, 2)' --project-root . --dry-run --json) &&
        \\echo "$out" | grep -q '"written_as":"transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, 0, 1, 0)"' && ! echo "$out" | grep -q 'never saved' &&
        \\out=$("$cli" scene set-property main.tscn --node /root/Main/Rig/Body/Leg --property visible --value false --project-root . --json) || true
        \\echo "$out" | grep -q '"kind":"child_not_in_instance"' && echo "$out" | grep -q 'Body/Arm/Hand' &&
        \\out=$("$cli" scene node add main.tscn --parent /root/Main/Rig/Body/Arm --name Hand --type Node3D --project-root . --json) || true
        \\echo "$out" | grep -q '"kind":"duplicate_node_name"' &&
        \\"$cli" scene apply main.tscn --project-root . --patch-json '{"ops":[{"op":"instance_add","parent":"/root/Main","name":"Plain","scene":"res://plain_rig.scn"},{"op":"node_set","path":"/root/Main/Plain/Tail","property":"visible","value":"false"}]}' --json >/dev/null &&
        \\grep -q '^\[node name="Tail" parent="Plain" index="1" unique_id=1557304543\]$' main.tscn &&
        \\"$cli" scene apply main.tscn --project-root . --patch-json '{"ops":[{"op":"instance_add","parent":"/root/Main","name":"Chain","scene":"res://models/chain.gltf"}]}' --json >/dev/null &&
        \\"$cli" scene set-property main.tscn --node /root/Main/Chain/Link_000/Link_001/Link_002 --property visible --value false --project-root . --json >/dev/null &&
        \\grep -q '^\[node name="Link_002" parent="Chain/Link_000/Link_001" parent_id_path=PackedInt32Array([0-9]*, 393643123) index="0" unique_id=905970706\]$' main.tscn &&
        \\rm -rf .godot && "$cli" scene set-property main.tscn --node /root/Main/Rig/Tail --property visible --value false --project-root . --json | grep -q 'run project import'
    });
    imported_model_smoke.setCwd(b.path("."));
    imported_model_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&imported_model_smoke.step);

    // The smaller repairs: describe marks a redeclared node, one autoload
    // comes out by name, project validate follows a renamed scene and notes
    // an import file left behind by a hand move, and the id cache follows a
    // move and forgets a file that is gone.
    const repairs_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\dir=$(mktemp -d /tmp/godot_cli_repairs_XXXXXX) &&
        \\trap 'rm -rf "$dir"' EXIT &&
        \\cli="$PWD/zig-out/bin/godot-cli" && fixtures="$PWD/test_fixtures" &&
        \\out=$("$cli" scene describe "$fixtures/instance_override/redeclared.tscn" --project-root "$fixtures/instance_override" --json) &&
        \\echo "$out" | grep -q '"redeclared_count":2' && echo "$out" | grep -q '"redeclared":true,"redeclares":"HUD/Bar/Label"' &&
        \\echo "$out" | grep -q 'scene normalize rewrites them as overrides' &&
        \\mkdir "$dir/auto" && cp "$fixtures"/autoload_project/* "$dir/auto/" && cd "$dir/auto" &&
        \\"$cli" project autoload apply --project-root . --intent-json '{"autoloads":[{"name":"Other","path":"res://main.gd"},{"name":"Third","path":"res://main.gd"}]}' --json >/dev/null &&
        \\out=$("$cli" project autoload remove Other Nope --project-root . --json) &&
        \\echo "$out" | grep -q '"removed":\["Other"\],"not_present":\["Nope"\]' &&
        \\grep -q '^GameState=' project.godot && grep -q '^Third=' project.godot && ! grep -q '^Other=' project.godot &&
        \\! "$cli" project autoload remove Nope --project-root . --json >/dev/null &&
        \\"$cli" project autoload remove Third --project-root . --dry-run --json | grep -q 'would remove 1 autoload' && grep -q '^Third=' project.godot &&
        \\"$cli" project autoload apply --project-root . --intent-json '{"remove":["Third","GameState"]}' --json | grep -q '"removed_names":\["Third","GameState"\]' &&
        \\! grep -q '^\[autoload\]' project.godot &&
        \\mkdir "$dir/ren" && cp -R "$fixtures"/renamed_scene/. "$dir/ren/" && cd "$dir/ren" &&
        \\printf 'extends Node\nconst Level = preload("res://levels/first.tscn")\n' > loader.gd &&
        \\out=$("$cli" project validate --project-root . --json) || true
        \\echo "$out" | grep -q '"file":"loader.gd","line":2,"missing":"res://levels/first.tscn","found_at":"res://stages/opening.tscn","found_by":"scene_uid"' &&
        \\echo "$out" | grep -q '"kind":"stale_import_source","file":"art/moved.png.import","line":10,"source_file":"res://sprites/moved.png"' &&
        \\test "$(echo "$out" | grep -o '"kind":"stale_import_source"' | wc -l | tr -d ' ')" = 1 &&
        \\echo "$out" | grep -q '1 .import file(s) name a source that has moved' &&
        \\if command -v git >/dev/null; then (mkdir "$dir/gitren" && cd "$dir/gitren" && "$cli" project new --project-root . --name Gr --no-vcs --json >/dev/null && mkdir ui screens &&
        \\for n in menu shop hud; do printf '[gd_scene format=3]\n\n[node name="%s" type="Control"]\n' "$n" > "ui/$n.tscn"; done &&
        \\printf 'extends Node\nconst Menu = preload("res://ui/menu.tscn")\nconst Shop = preload("res://ui/shop.tscn")\nconst Hud = preload("res://ui/hud.tscn")\n' > main.gd &&
        \\git init -q . && git add -A && git -c user.name=t -c user.email=t@example.com commit -qm one &&
        \\git mv ui/menu.tscn screens/main_menu.tscn && git -c user.name=t -c user.email=t@example.com commit -qm two &&
        \\git mv ui/shop.tscn screens/store.tscn && mv ui/hud.tscn screens/overlay.tscn &&
        \\gout=$("$cli" project validate --project-root . --json || true) &&
        \\echo "$gout" | grep -q '"missing":"res://ui/menu.tscn","found_at":"res://screens/main_menu.tscn","found_by":"git"' &&
        \\echo "$gout" | grep -q '"missing":"res://ui/shop.tscn","found_at":"res://screens/store.tscn","found_by":"git"' &&
        \\echo "$gout" | grep -q '"missing":"res://ui/hud.tscn","found_at":"res://screens/overlay.tscn","found_by":"git"'); fi &&
        \\mkdir -p .godot && printf '{"version":1,"referrers":{"res://menu.tscn":{"res://art/still.png":"1_a","res://gone.png":"2_b"},"res://old.tscn":{"res://art/still.png":"1_c"}}}' > .godot/scene_id_cache.json &&
        \\"$cli" project move --project-root . --from art/still.png --to art/kept.png --json >/dev/null &&
        \\grep -q '"res://art/kept.png": "1_a"' .godot/scene_id_cache.json &&
        \\! grep -q 'gone.png\|old.tscn\|still.png' .godot/scene_id_cache.json
    });
    repairs_smoke.setCwd(b.path("."));
    repairs_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&repairs_smoke.step);

    const node_list_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene node list test_fixtures/project/sample.tscn --json) &&
        \\echo "$out" | grep -q '"nodes"' &&
        \\echo "$out" | grep -q '"/root/Root/Collision"' &&
        \\out2=$(./zig-out/bin/godot-cli scene node list test_fixtures/project/sample.tscn --project-root test_fixtures/project --json) &&
        \\echo "$out2" | grep -q '"nodes"'
    });
    node_list_smoke.setCwd(b.path("."));
    node_list_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&node_list_smoke.step);

    // The temp path is a directory, not `mktemp /tmp/x_XXXXXX.tscn`: BSD
    // mktemp does not substitute when a suffix follows the Xs, so that form
    // returns the literal path and a second concurrent call fails with
    // "File exists". The two test binaries run in parallel, so this step
    // failed roughly one run in twenty and passed on every retry -- which
    // read as an unexplained flake for two days.
    const scene_author_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\dir=$(mktemp -d /tmp/godot_cli_scene_XXXXXX) &&
        \\tmp="$dir/s.tscn" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp" --root-name Main --root-type Node2D --no-prepare-save &&
        \\./zig-out/bin/godot-cli scene node add "$tmp" --parent /root/Main --name Player --type CharacterBody2D --no-prepare-save &&
        \\subout=$(./zig-out/bin/godot-cli scene sub add "$tmp" --type RectangleShape2D --property size --value "Vector2(16, 32)" --no-prepare-save --json) &&
        \\subid=$(echo "$subout" | grep -o '"id":"[^"]*"' | head -1 | cut -d'"' -f4) &&
        \\./zig-out/bin/godot-cli scene node add "$tmp" --parent /root/Main/Player --name Collision --type CollisionShape2D --property shape --value "SubResource(\"$subid\")" --no-prepare-save &&
        \\out=$(./zig-out/bin/godot-cli scene node list "$tmp" --json) &&
        \\rm -rf "$dir" &&
        \\echo "$out" | grep -q '"/root/Main/Player/Collision"'
    });
    scene_author_smoke.setCwd(b.path("."));
    scene_author_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_author_smoke.step);

    // A reparent to the same parent changes no path, and a %Name reference
    // survives any reparent within the scene; a session was told both broke.
    // --index then orders children without that trick.
    const node_order_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\dir=$(mktemp -d /tmp/godot_cli_order_XXXXXX) && trap 'rm -rf "$dir"' EXIT &&
        \\g=$PWD/zig-out/bin/godot-cli && cd "$dir" &&
        \\printf 'config_version=5\n' > project.godot &&
        \\printf 'extends Node2D\nfunc _ready():\n\t%%Act.show()\n\t%%Actor.hide()\n\t$Bar/Act.show()\n' > s.gd &&
        \\printf '[gd_scene format=3]\n\n[ext_resource type="Script" path="res://s.gd" id="1_s"]\n\n[node name="Main" type="Node2D"]\nscript = ExtResource("1_s")\n\n[node name="Bar" type="HBoxContainer" parent="."]\n' > s.tscn &&
        \\for n in Act Leave Sit; do printf '\n[node name="%s" type="Button" parent="Bar"]\nunique_name_in_owner = true\n' $n >> s.tscn; done &&
        \\printf '\n[node name="Actor" type="Node2D" parent="."]\nunique_name_in_owner = true\n' >> s.tscn &&
        \\same=$($g scene node reparent s.tscn /root/Main/Bar/Act --parent /root/Main/Bar --project-root . --json --dry-run) &&
        \\echo "$same" | grep -q '"parent_changed":false' && echo "$same" | grep -q '"script_refs":0' &&
        \\away=$($g scene node reparent s.tscn /root/Main/Bar/Act --parent /root/Main --project-root . --json --dry-run) &&
        \\echo "$away" | grep -q '"script_refs":1' && echo "$away" | grep -q 'Bar/Act.show' && ! echo "$away" | grep -q '%Act' &&
        \\renamed=$($g scene node rename s.tscn /root/Main/Bar/Act --name Go --project-root . --json --dry-run) &&
        \\echo "$renamed" | grep -q '"script_refs":2' && ! echo "$renamed" | grep -q '%Actor' &&
        \\$g scene node move s.tscn /root/Main/Bar/Leave --index -1 --no-prepare-save >/dev/null &&
        \\$g scene node add s.tscn --parent /root/Main/Bar --name Dance --type Button --index 0 --no-prepare-save >/dev/null &&
        \\[ "$(grep -o 'name="[A-Za-z]*" type="Button"' s.tscn | cut -d'"' -f2 | tr '\n' ' ')" = "Dance Act Sit Leave " ] &&
        \\! $g scene node move s.tscn /root/Main/Bar/Sit --index 4 --json | grep -q '"ok":true' &&
        \\set +e && $g scene node bogus s.tscn --json > bogus.json; code=$? && set -e &&
        \\[ "$code" = 2 ] && grep -q '"kind":"unknown_command"' bogus.json
    });
    node_order_smoke.setCwd(b.path("."));
    node_order_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&node_order_smoke.step);

    const scene_instance_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp) &&
        \\cp test_fixtures/project/test.tscn "$tmp" &&
        \\./zig-out/bin/godot-cli scene instance add "$tmp" --parent /root/Root --name MyButton --scene res://ui/button/button.tscn --project-root test_fixtures/project --no-prepare-save &&
        \\./zig-out/bin/godot-cli scene instance add "$tmp" --parent /root/Root --name CatalogButton --catalog-id ui/button --project-root test_fixtures/project --no-prepare-save &&
        \\grep -q 'instance=ExtResource' "$tmp" &&
        \\grep -q 'res://ui/button/button.tscn' "$tmp" &&
        \\rm -f "$tmp"
    });
    scene_instance_smoke.setCwd(b.path("."));
    scene_instance_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_instance_smoke.step);

    const scene_apply_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp) &&
        \\cp test_fixtures/project/test.tscn "$tmp" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp" --patch test_fixtures/project/patches/player_collision.json --project-root test_fixtures/project --no-prepare-save &&
        \\./zig-out/bin/godot-cli scene node list "$tmp" --json | grep -q '/root/Root/Player/Collision' &&
        \\rm -f "$tmp"
    });
    scene_apply_smoke.setCwd(b.path("."));
    scene_apply_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_apply_smoke.step);

    const scene_plan_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene plan test_fixtures/project/test.tscn \
        \\  --intent test_fixtures/project/intents/hud_player.json \
        \\  --project-root test_fixtures/project --json) &&
        \\echo "$out" | grep -q '"recipe":"player_2d"' &&
        \\echo "$out" | grep -q '"op":"node_add"' &&
        \\echo "$out" | grep -q '"op_count":'
    });
    scene_plan_smoke.setCwd(b.path("."));
    scene_plan_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_plan_smoke.step);

    const scene_plan_catalog_button_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene plan test_fixtures/project/test.tscn \
        \\  --intent test_fixtures/project/intents/start_button_label.json \
        \\  --project-root test_fixtures/project --json) &&
        \\echo "$out" | grep -q '"recipe":"catalog_button"' &&
        \\echo "$out" | grep -q 'instance_override' &&
        \\echo "$out" | grep -q 'Start Game'
    });
    scene_plan_catalog_button_smoke.setCwd(b.path("."));
    scene_plan_catalog_button_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_plan_catalog_button_smoke.step);

    const scene_player_texture_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp /tmp/godot_cli_player_tex.XXXXXX) &&
        \\tmp="${tmp}.tscn" &&
        \\mv "${tmp%.tscn}" "$tmp" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp" --root-name Main --root-type Node2D --no-prepare-save &&
        \\./zig-out/bin/godot-cli scene apply "$tmp" \
        \\  --intent share/examples/intents/player_with_icon.json \
        \\  --project-root test_fixtures/project --no-prepare-save &&
        \\grep -q 'Texture2D_icon' "$tmp" &&
        \\grep -q 'texture = ExtResource("Texture2D_icon")' "$tmp" &&
        \\ext_line=$(grep -nF '[ext_resource' "$tmp" | head -1 | cut -d: -f1) &&
        \\sub_line=$(grep -nF '[sub_resource' "$tmp" | head -1 | cut -d: -f1) &&
        \\test -n "$ext_line" -a -n "$sub_line" -a "$ext_line" -lt "$sub_line" &&
        \\rm -f "$tmp"
    });
    scene_player_texture_smoke.setCwd(b.path("."));
    scene_player_texture_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_player_texture_smoke.step);

    const scene_apply_intent_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp) &&
        \\cp test_fixtures/project/test.tscn "$tmp" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp" \
        \\  --intent test_fixtures/project/intents/hud_player.json \
        \\  --project-root test_fixtures/project --no-prepare-save &&
        \\./zig-out/bin/godot-cli scene node list "$tmp" --json | grep -q '/root/Root/Player' &&
        \\rm -f "$tmp"
    });
    scene_apply_intent_smoke.setCwd(b.path("."));
    scene_apply_intent_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_apply_intent_smoke.step);

    const scene_diff_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene diff test_fixtures/project/test.tscn test_fixtures/project/sample.tscn --properties --json) &&
        \\echo "$out" | grep -q '"diff_count":' &&
        \\echo "$out" | grep -q '"property_diff_count":'
    });
    scene_diff_smoke.setCwd(b.path("."));
    scene_diff_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_diff_smoke.step);

    const scene_undo_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp) &&
        \\snap=$(mktemp) &&
        \\undo=$(mktemp) &&
        \\cp test_fixtures/project/test.tscn "$tmp" &&
        \\cp test_fixtures/project/test.tscn "$snap" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp" \
        \\  --patch test_fixtures/project/patches/player_collision.json \
        \\  --project-root test_fixtures/project --write-undo-patch "$undo" --no-prepare-save &&
        \\./zig-out/bin/godot-cli scene node list "$tmp" --json | grep -q '/root/Root/Player' &&
        \\grep -q 'node_remove' "$undo" &&
        \\./zig-out/bin/godot-cli scene restore "$tmp" --from "$snap" &&
        \\! ./zig-out/bin/godot-cli scene node list "$tmp" --json | grep -q '/root/Root/Player' &&
        \\rm -f "$tmp" "$snap" "$undo"
    });
    scene_undo_smoke.setCwd(b.path("."));
    scene_undo_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_undo_smoke.step);

    const scene_apply_dry_run_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene apply test_fixtures/project/test.tscn \
        \\  --patch test_fixtures/project/patches/player_collision.json \
        \\  --project-root test_fixtures/project --dry-run --json) &&
        \\echo "$out" | grep -q '"preview_diff":' &&
        \\echo "$out" | grep -q '"node_diff_count":'
    });
    scene_apply_dry_run_smoke.setCwd(b.path("."));
    scene_apply_dry_run_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_apply_dry_run_smoke.step);

    const scene_template_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp /tmp/godot_cli_template.XXXXXX) &&
        \\out=$(./zig-out/bin/godot-cli scene template show 2d/character_body --json) &&
        \\echo "$out" | grep -q '"node_count":' &&
        \\echo "$out" | grep -q '/root/Player' &&
        \\./zig-out/bin/godot-cli scene template copy 2d/character_body --output "$tmp" \
        \\  --rename-node Player:Hero --set-property '/root/Hero/visible=false' --no-prepare-save &&
        \\grep -q 'CharacterBody2D' "$tmp" &&
        \\grep -q 'visible = false' "$tmp" &&
        \\grep -q 'name="Hero"' "$tmp" &&
        \\rm -f "$tmp"
    });
    scene_template_smoke.setCwd(b.path("."));
    scene_template_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_template_smoke.step);

    const batch_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli batch --file test_fixtures/batch/ping_twice.json --json) &&
        \\echo "$out" | grep -q '"succeeded_count":2' &&
        \\echo "$out" | grep -q '"step_count":2'
    });
    batch_smoke.setCwd(b.path("."));
    batch_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&batch_smoke.step);

    const rich_inspect_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene inspect test_fixtures/project/rich_variants.tscn --json --no-validate) &&
        \\echo "$out" | grep -q '"kind":"object"' &&
        \\echo "$out" | grep -q '"kind":"typed_array"' &&
        \\echo "$out" | grep -q '"kind":"packed_array"'
    });
    rich_inspect_smoke.setCwd(b.path("."));
    rich_inspect_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&rich_inspect_smoke.step);

    const catalog_scan_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli catalog scan --project-root test_fixtures/project --json) &&
        \\echo "$out" | grep -q '"id":"ui/button"' &&
        \\echo "$out" | grep -q '"valid":true' &&
        \\echo "$out" | grep -q 'button_pressed'
    });
    catalog_scan_smoke.setCwd(b.path("."));
    catalog_scan_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_scan_smoke.step);

    const catalog_show_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli catalog show ui/button --project-root test_fixtures/project --json) &&
        \\echo "$out" | grep -q '"exports_source":"gdscript_heuristic"' &&
        \\echo "$out" | grep -q 'label_text' &&
        \\echo "$out" | grep -q 'button_pressed'
    });
    catalog_show_smoke.setCwd(b.path("."));
    catalog_show_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_show_smoke.step);

    const catalog_builtin_show_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli catalog show godot/ui/Button --json) &&
        \\echo "$out" | grep -q '"source":"builtin"' &&
        \\echo "$out" | grep -q '"class_name":"Button"'
    });
    catalog_builtin_show_smoke.setCwd(b.path("."));
    catalog_builtin_show_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_builtin_show_smoke.step);

    const catalog_validate_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\./zig-out/bin/godot-cli catalog validate --project-root test_fixtures/project --json | grep -q '"valid":true'
    });
    catalog_validate_smoke.setCwd(b.path("."));
    catalog_validate_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_validate_smoke.step);

    const catalog_search_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli catalog search --project-root test_fixtures/project --tags ui,button --json) &&
        \\echo "$out" | grep -q '"id":"ui/button"'
    });
    catalog_search_smoke.setCwd(b.path("."));
    catalog_search_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_search_smoke.step);

    const catalog_export_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli catalog export --project-root test_fixtures/project --output .catalog_export_smoke.md --json) &&
        \\echo "$out" | grep -q '"wrote_file":true' &&
        \\grep -q 'ui/button' test_fixtures/project/.catalog_export_smoke.md &&
        \\rm -f test_fixtures/project/.catalog_export_smoke.md
    });
    catalog_export_smoke.setCwd(b.path("."));
    catalog_export_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_export_smoke.step);

    const project_input_apply_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli project input apply --project-root test_fixtures/project --intent share/examples/intents/wasd_movement.json --dry-run --json) &&
        \\echo "$out" | grep -q 'move_left' &&
        \\echo "$out" | grep -q '"added_count":4'
    });
    project_input_apply_smoke.setCwd(b.path("."));
    project_input_apply_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_input_apply_smoke.step);

    const project_input_list_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/input_map_snippet.godot "$tmp/project.godot" &&
        \\out=$(./zig-out/bin/godot-cli project input list --project-root "$tmp" --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q '"action_count":2' &&
        \\echo "$out" | grep -q 'move_left'
    });
    project_input_list_smoke.setCwd(b.path("."));
    project_input_list_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_input_list_smoke.step);

    const project_settings_apply_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/project.godot "$tmp/project.godot" &&
        \\out=$(./zig-out/bin/godot-cli project settings apply --project-root "$tmp" --intent share/examples/intents/main_scene.json --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q 'run/main_scene' &&
        \\echo "$out" | grep -q '"added_count":1'
    });
    project_settings_apply_smoke.setCwd(b.path("."));
    project_settings_apply_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_settings_apply_smoke.step);

    const project_autoload_list_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/autoload_snippet.godot "$tmp/project.godot" &&
        \\out=$(./zig-out/bin/godot-cli project autoload list --project-root "$tmp" --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q '"autoload_count":2' &&
        \\echo "$out" | grep -q 'GameState'
    });
    project_autoload_list_smoke.setCwd(b.path("."));
    project_autoload_list_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_autoload_list_smoke.step);

    const project_plugins_enable_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/project.godot "$tmp/project.godot" &&
        \\cp -R test_fixtures/project/addons "$tmp/addons" &&
        \\out=$(./zig-out/bin/godot-cli project plugins enable --project-root "$tmp" --plugin sample_plugin --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q '"enabled":true'
    });
    project_plugins_enable_smoke.setCwd(b.path("."));
    project_plugins_enable_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_plugins_enable_smoke.step);

    const project_rendering_apply_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/project.godot "$tmp/project.godot" &&
        \\out=$(./zig-out/bin/godot-cli project rendering apply --project-root "$tmp" --intent share/examples/intents/rendering_forward_plus.json --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q 'renderer/rendering_method' &&
        \\echo "$out" | grep -q '"added_count":3'
    });
    project_rendering_apply_smoke.setCwd(b.path("."));
    project_rendering_apply_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_rendering_apply_smoke.step);

    const project_physics_apply_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/project.godot "$tmp/project.godot" &&
        \\out=$(./zig-out/bin/godot-cli project physics apply --project-root "$tmp" --intent share/examples/intents/physics_jolt.json --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q 'physics/3d/physics_engine' &&
        \\echo "$out" | grep -q '"added_count":2'
    });
    project_physics_apply_smoke.setCwd(b.path("."));
    project_physics_apply_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_physics_apply_smoke.step);

    // Export presets: the example intent writes three presets the way the
    // editor would (validate agrees), a wrong option name is refused with the
    // near miss, and a secret never reaches the committed file.
    const project_export_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) && trap 'rm -rf "$tmp"' EXIT &&
        \\cp test_fixtures/project/project.godot "$tmp/project.godot" &&
        \\g=./zig-out/bin/godot-cli &&
        \\$g project export apply --project-root "$tmp" --intent share/examples/intents/export_desktop_web.json --json > "$tmp/applied.json" &&
        \\grep -q '"created":\["Windows","Linux","Web"\]' "$tmp/applied.json" && grep -q '"gdignore_created":\["build"\]' "$tmp/applied.json" &&
        \\test -f "$tmp/build/.gdignore" &&
        \\grep -q '^"Windows Desktop"="Windows"$' "$tmp/export_presets.cfg" &&
        \\grep -q '^exclude_filter="\*.md, docs/\*"$' "$tmp/export_presets.cfg" &&
        \\GODOT=/nonexistent $g project export validate --project-root "$tmp" --json | grep -q '"error_count":0,"warning_count":0,"matches_editor_save":true' &&
        \\$g project export list --project-root "$tmp" --json | grep -q '"changed_options":{"binary_format/embed_pck":true,"application/product_name":"My Game"}' &&
        \\$g project export options --project-root "$tmp" --platform android --filter export_format --json | grep -q '"choices":\["Export APK","Export AAB","Export AAR"\]' &&
        \\! $g project export apply --project-root "$tmp" --intent-json '{"presets":[{"name":"Linux","options":{"binary_format/embed_pk":true}}]}' --json > "$tmp/refused.json" &&
        \\grep -q '"kind":"unknown_option"' "$tmp/refused.json" && grep -q 'did you mean binary_format/embed_pck' "$tmp/refused.json" &&
        \\$g project export apply --project-root "$tmp" --intent-json '{"presets":[{"name":"Android","platform":"Android","options":{"keystore/release_password":"hunter2","gradle_build/export_format":"AAB"}}]}' --json | grep -q '"secrets_written":\["Android: keystore/release_password"\]' &&
        \\! grep -q hunter2 "$tmp/export_presets.cfg" && grep -q '^keystore/release_password="hunter2"$' "$tmp/.godot/export_credentials.cfg" &&
        \\grep -q '^gradle_build/export_format=1$' "$tmp/export_presets.cfg" &&
        \\! $g project export show --project-root "$tmp" --preset Android --json | grep -q hunter2 &&
        \\$g project export apply --project-root "$tmp" --intent-json '{"remove":["Linux"],"presets":[{"name":"Web","rename":"HTML"}]}' --json | grep -q '"removed":\["Linux"\]' &&
        \\grep -q '^\[preset.2\]$' "$tmp/export_presets.cfg" && ! grep -q '^\[preset.3\]$' "$tmp/export_presets.cfg" &&
        \\grep -q '^name="HTML"$' "$tmp/export_presets.cfg"
    });
    project_export_smoke.setCwd(b.path("."));
    project_export_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_export_smoke.step);

    const project_show_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli project show --project-root test_fixtures/project --json) &&
        \\echo "$out" | grep -q '"input_action_count"' &&
        \\echo "$out" | grep -q 'project summary'
    });
    project_show_smoke.setCwd(b.path("."));
    project_show_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_show_smoke.step);

    const project_apply_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\cp test_fixtures/project/project.godot "$tmp/project.godot" &&
        \\out=$(./zig-out/bin/godot-cli project apply --project-root "$tmp" --intent share/examples/intents/project_bootstrap.json --dry-run --json) &&
        \\rm -rf "$tmp" &&
        \\echo "$out" | grep -q '"section_count":5' &&
        \\echo "$out" | grep -q 'input'
    });
    project_apply_smoke.setCwd(b.path("."));
    project_apply_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_apply_smoke.step);

    const scene_unique_name_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp) &&
        \\cp test_fixtures/project/test.tscn "$tmp" &&
        \\./zig-out/bin/godot-cli scene set-property "$tmp" --node-name Root --property unique_name_in_owner --value true --json >/dev/null &&
        \\grep -q 'unique_name_in_owner = true' "$tmp" &&
        \\rm "$tmp"
    });
    scene_unique_name_smoke.setCwd(b.path("."));
    scene_unique_name_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&scene_unique_name_smoke.step);

    const node_order_validate_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli scene validate test_fixtures/project/bad_node_order.tscn --json || true) &&
        \\echo "$out" | grep -q 'node_parent_order'
    });
    node_order_validate_smoke.setCwd(b.path("."));
    node_order_validate_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&node_order_validate_smoke.step);

    const node_order_normalize_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp) &&
        \\cp test_fixtures/project/bad_node_order.tscn "$tmp" &&
        \\./zig-out/bin/godot-cli scene normalize "$tmp" --json >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli scene validate "$tmp" --json) &&
        \\rm "$tmp" &&
        \\echo "$out" | grep -q '"error_count":0'
    });
    node_order_normalize_smoke.setCwd(b.path("."));
    node_order_normalize_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&node_order_normalize_smoke.step);

    const material_inspect_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli resource inspect test_fixtures/project/sample_material.tres --json --no-validate) &&
        \\echo "$out" | grep -q '"kind":"color"' &&
        \\echo "$out" | grep -q 'albedo_color'
    });
    material_inspect_smoke.setCwd(b.path("."));
    material_inspect_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&material_inspect_smoke.step);

    // `catalog add` scaffolds a JSON manifest, filling scene_uid from the scene
    // header and one signal row per signal the root script declares.
    const catalog_add_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d /tmp/godot_cli_catalog.XXXXXX) &&
        \\cp -R test_fixtures/project/. "$tmp/" &&
        \\rm -f "$tmp/ui/button.manifest.json" "$tmp/instanced_child.manifest.json" &&
        \\out=$(./zig-out/bin/godot-cli catalog add res://ui/button/button.tscn \
        \\  --project-root "$tmp" --summary "A button" --when-to-use "UI" --tags ui,button --json) &&
        \\echo "$out" | grep -q '"signals_scaffolded":1' &&
        \\grep -q '"catalog_format_version": 2' "$tmp/ui/button/button.manifest.json" &&
        \\grep -q '"id": "ui/button/button"' "$tmp/ui/button/button.manifest.json" &&
        \\grep -q '"name": "button_pressed"' "$tmp/ui/button/button.manifest.json" &&
        \\grep -q 'uid://byhqeak2spha2' "$tmp/ui/button/button.manifest.json" &&
        \\scan=$(./zig-out/bin/godot-cli catalog scan --project-root "$tmp" --json) &&
        \\echo "$scan" | grep -q '"id":"ui/button/button"' &&
        \\echo "$scan" | grep -q '"catalog_format_version":2' &&
        \\rm -rf "$tmp"
    });
    catalog_add_smoke.setCwd(b.path("."));
    catalog_add_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_add_smoke.step);

    // --update keeps prose a human wrote and refuses to clobber without it.
    const catalog_update_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d /tmp/godot_cli_catalog_up.XXXXXX) &&
        \\cp -R test_fixtures/project/. "$tmp/" &&
        \\rm -f "$tmp/ui/button.manifest.json" &&
        \\./zig-out/bin/godot-cli catalog add res://instanced_child.tscn \
        \\  --project-root "$tmp" --update --summary "Edited summary" --json >/dev/null &&
        \\grep -q '"summary": "Edited summary"' "$tmp/instanced_child.manifest.json" &&
        \\grep -q 'child_ready' "$tmp/instanced_child.manifest.json" &&
        \\grep -q 'intro animation' "$tmp/instanced_child.manifest.json" &&
        \\if ./zig-out/bin/godot-cli catalog add res://instanced_child.tscn \
        \\     --project-root "$tmp" --json >/dev/null 2>&1; then exit 1; fi &&
        \\rm -rf "$tmp"
    });
    catalog_update_smoke.setCwd(b.path("."));
    catalog_update_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_update_smoke.step);

    // `catalog relink` refuses to guess when the uid cache has not caught up
    // with the move. The repair itself is unit-tested in catalog_relink.zig,
    // which builds its own uid cache rather than needing Godot to regenerate one.
    const catalog_relink_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d /tmp/godot_cli_relink.XXXXXX) &&
        \\cp -R test_fixtures/project/. "$tmp/" &&
        \\rm -f "$tmp/ui/button.manifest.json" "$tmp/instanced_child.manifest.json" &&
        \\./zig-out/bin/godot-cli catalog add res://ui/button/button.tscn \
        \\  --project-root "$tmp" --id ui/button --summary "Standard button" \
        \\  --when-to-use "UI" --tags ui,button --json >/dev/null &&
        \\mkdir -p "$tmp/widgets" && mv "$tmp/ui/button" "$tmp/widgets/button" &&
        \\if ./zig-out/bin/godot-cli catalog validate --project-root "$tmp" >/dev/null 2>&1; then exit 1; fi &&
        \\out=$(./zig-out/bin/godot-cli catalog relink --project-root "$tmp" --json 2>/dev/null || true) &&
        \\echo "$out" | grep -q '"relinked":1' &&
        \\grep -q 'res://widgets/button/button.tscn' "$tmp/widgets/button/button.manifest.json" &&
        \\./zig-out/bin/godot-cli catalog validate --project-root "$tmp" >/dev/null 2>&1 &&
        \\rm -rf "$tmp"
    });
    catalog_relink_smoke.setCwd(b.path("."));
    catalog_relink_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&catalog_relink_smoke.step);

    // A binary resource (.res, .scn) keeps its UID in its own header. With no
    // uid cache, which is every fresh clone, each save once replaced correct
    // references to one with a hash of its bytes, and validate called correct
    // ones stale; a reference to an edited, reimported asset too.
    const binary_uid_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\t=$(mktemp -d) &&
        \\./zig-out/bin/godot-cli project new --project-root "$t" --name Bin --json >/dev/null &&
        \\cp test_fixtures/project/resources/mesh_godot_saved.res "$t/box.res" &&
        \\cp test_fixtures/project/resources/mesh_compressed_godot_saved.res "$t/ball.res" &&
        \\printf 'bytes changed since import' > "$t/tex.png" &&
        \\printf '[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\nuid="uid://n31061k412df"\n' > "$t/tex.png.import" &&
        \\printf '[gd_scene format=3]\n\n[ext_resource type="BoxMesh" uid="uid://bc628hhe4x5yp" path="res://box.res" id="1_box"]\n[ext_resource type="SphereMesh" uid="uid://ci8fbl838ce7m" path="res://ball.res" id="2_ball"]\n[ext_resource type="Texture2D" uid="uid://n31061k412df" path="res://tex.png" id="3_tex"]\n\n[node name="Main" type="Node3D"]\n\n[node name="Box" type="MeshInstance3D" parent="."]\nmesh = ExtResource("1_box")\n\n[node name="Ball" type="MeshInstance3D" parent="."]\nmesh = ExtResource("2_ball")\n\n[node name="Tex" type="Sprite3D" parent="."]\ntexture = ExtResource("3_tex")\n' > "$t/main.tscn" &&
        \\test ! -e "$t/.godot/uid_cache.bin" &&
        \\./zig-out/bin/godot-cli scene set-property "$t/main.tscn" --node /root/Main/Box --property visible --value false --project-root "$t" --json | grep -q '"ok":true' &&
        \\grep -q 'visible = false' "$t/main.tscn" &&
        \\grep -q 'uid="uid://bc628hhe4x5yp" path="res://box.res"' "$t/main.tscn" &&
        \\grep -q 'uid="uid://ci8fbl838ce7m" path="res://ball.res"' "$t/main.tscn" &&
        \\grep -q 'uid="uid://n31061k412df" path="res://tex.png"' "$t/main.tscn" &&
        \\! ./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q stale_uid_for_path &&
        \\sed -i.bak 's/bc628hhe4x5yp/byggqned6p7ih/' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q stale_uid_for_path &&
        \\./zig-out/bin/godot-cli scene normalize "$t/main.tscn" --project-root "$t" --json >/dev/null &&
        \\grep -q 'uid="uid://bc628hhe4x5yp" path="res://box.res"' "$t/main.tscn" &&
        \\test "$(./zig-out/bin/godot-cli uid read "$t/ball.res" | head -1)" = 'uid://ci8fbl838ce7m' &&
        \\./zig-out/bin/godot-cli uid read "$t/ball.res" --json | grep -q '"class":"SphereMesh"' &&
        \\./zig-out/bin/godot-cli uid read "$t/tex.png" --json | grep -q '"source":"import_file"' &&
        \\out=$(./zig-out/bin/godot-cli uid read test_fixtures/project/resources/mesh_no_uid_godot_saved.res --json || true) &&
        \\echo "$out" | grep -q '"kind":"no_uid_recorded"' &&
        \\out=$(./zig-out/bin/godot-cli uid cache lookup res://box.res --project-root "$t" --json || true) &&
        \\echo "$out" | grep -q '"kind":"uid_cache_missing"' &&
        \\./zig-out/bin/godot-cli uid decode uid://tidkmw585t0t --json | grep -q '"data":"1350303725746704497"' &&
        \\test "$(./zig-out/bin/godot-cli uid decode uid://tidkmw585t0t | head -1)" = 1350303725746704497 &&
        \\./zig-out/bin/godot-cli scene new --output "$t/sub.tscn" --root-name Sub --root-type Node3D --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/main.tscn" --parent /root/Main --name Sub --scene res://sub.tscn --project-root "$t" --json >/dev/null &&
        \\grep -q 'uid="uid://[a-z0-9]*" path="res://sub.tscn"' "$t/main.tscn" &&
        \\grep -q '^\[node name="Sub" parent="." unique_id=[0-9]* instance=ExtResource' "$t/main.tscn" &&
        \\! tr '\n' '|' < "$t/main.tscn" | grep -q '\[ext_resource [^|]*||\[ext_resource' &&
        \\rm -rf "$t"
    });
    binary_uid_smoke.setCwd(b.path("."));
    binary_uid_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&binary_uid_smoke.step);

    // Trials 31 and 32's backlog, end to end: a missing node is named, a dry
    // run shows the text it would write and writes nothing, a 3D node's
    // position is flagged as never stored, and the diff reports resources.
    const backlog_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\t=$(mktemp -d) &&
        \\./zig-out/bin/godot-cli project new --project-root "$t" --name Backlog --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene new --output "$t/main.tscn" --root-name Main --root-type Node3D --json >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli scene node get "$t/main.tscn" /root/Nope --json || true) &&
        \\echo "$out" | grep -q '"kind":"node_not_found"' && echo "$out" | grep -q '"field":"node"' &&
        \\cp "$t/main.tscn" "$t/before.tscn" &&
        \\out=$(./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Probe --type MeshInstance3D --properties '{"visible":false}' --project-root "$t" --dry-run --json) &&
        \\echo "$out" | grep -q '"section_text":"\[node name=\\"Probe\\" type=\\"MeshInstance3D\\" parent=\\".\\" unique_id=[0-9]*\]\\nvisible = false\\n"' &&
        \\cmp -s "$t/main.tscn" "$t/before.tscn" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Probe --type MeshInstance3D --properties '{"position":"Vector3(6, 0, 0)"}' --project-root "$t" --json >/dev/null &&
        \\grep -q '^transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 6, 0, 0)$' "$t/main.tscn" &&
        \\! ./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q '"kind":"property_not_stored"' &&
        \\./zig-out/bin/godot-cli scene new --output "$t/hud.tscn" --root-name HUD --root-type Control --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/main.tscn" --parent /root/Main --name HUD --scene res://hud.tscn --project-root "$t" --json >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli scene diff "$t/before.tscn" "$t/main.tscn" --properties --project-root "$t" --json) &&
        \\echo "$out" | grep -q '"section":"ext_resource","path":"res://hud.tscn"' &&
        \\echo "$out" | grep -q '"type_b":"Control"' && echo "$out" | grep -q '"property":"transform"' &&
        \\cp "$t/main.tscn" "$t/pre.tscn" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Snap --type Node3D --project-root "$t" --snapshot "$t/.godot/before.tscn" --json >/dev/null &&
        \\cmp -s "$t/pre.tscn" "$t/.godot/before.tscn" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Dry --type Node3D --project-root "$t" --snapshot "$t/.godot/dry.tscn" --dry-run --json >/dev/null &&
        \\test ! -e "$t/.godot/dry.tscn" &&
        \\cp "$t/.godot/before.tscn" "$t/kept.tscn" &&
        \\./zig-out/bin/godot-cli scene restore "$t/main.tscn" --snapshot "$t/.godot/before.tscn" --json >/dev/null &&
        \\cmp -s "$t/main.tscn" "$t/pre.tscn" && cmp -s "$t/.godot/before.tscn" "$t/kept.tscn" &&
        \\out=$(./zig-out/bin/godot-cli scene apply "$t/main.tscn" --patch-json '{"ops":[{"op":"node_add","parent":"/root/Main","name":"Lamp","type":"OmniLight3D"}]}' --project-root "$t" --dry-run --json) &&
        \\echo "$out" | grep -q '"preview_sections":\["\[node name=\\"Lamp\\" type=\\"OmniLight3D\\"' && cmp -s "$t/main.tscn" "$t/pre.tscn" &&
        \\./zig-out/bin/godot-cli scene apply "$t/main.tscn" --patch-json '{"ops":[{"op":"node_add","parent":"/root/Main","name":"Lamp","type":"OmniLight3D"}]}' --auto-snapshot --project-root "$t" --json | grep -q 'godot-cli/snapshots/main.tscn' &&
        \\cmp -s "$t/pre.tscn" "$t/.godot/godot-cli/snapshots/main.tscn" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Bulb --type OmniLight3D --properties '{"light_energy":2.0,"omni_range":5}' --project-root "$t" --json >/dev/null &&
        \\grep -q '^light_energy = 2.0$' "$t/main.tscn" && grep -q '^omni_range = 5.0$' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Pic --type Sprite3D --properties '{"render_priority":2.0}' --project-root "$t" --json >/dev/null &&
        \\grep -q '^render_priority = 2$' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene set-property "$t/main.tscn" --node /root/Main/Bulb --property light_specular --value 1 --project-root "$t" --json | grep -q '"written":"1.0"' &&
        \\grep -q '^light_specular = 1.0$' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene normalize "$t/main.tscn" --project-root "$t" --dry-run --json | grep -q '"changed":false' &&
        \\cp "$t/main.tscn" "$t/clean.tscn" && sed -i.bak 's/ unique_id=[0-9]*//' "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene normalize "$t/main.tscn" --project-root "$t" --dry-run --json | grep -q '"changed":true' &&
        \\cp "$t/clean.tscn" "$t/main.tscn" &&
        \\./zig-out/bin/godot-cli scene apply "$t/main.tscn" --intent-json '{"steps":[{"recipe":"camera_3d","parent":"/root/Main","name":"Cam","position":[-1.5,1.5,4],"look_at":[-1.5,0,0]},{"recipe":"place_3d","path":"/root/Main/Bulb","position":"Vector3(0, 4, 0)"}]}' --project-root "$t" --json >/dev/null &&
        \\grep -q '^transform = Transform3D(1, 0, 0, 0, 0.936329, 0.351123, 0, -0.351123, 0.936329, -1.5, 1.5, 4)$' "$t/main.tscn" &&
        \\grep -q '^transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 4, 0)$' "$t/main.tscn" &&
        \\rm -rf "$t"
    });
    backlog_smoke.setCwd(b.path("."));
    backlog_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&backlog_smoke.step);

    // The 0.28.0 backlog, end to end, one item after another.
    const backlog_028_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\t=$(mktemp -d) &&
        \\out=$(./zig-out/bin/godot-cli project new --project-root "$t/p" --name Vcs --json) &&
        \\echo "$out" | grep -q '"vcs_files_written":\[".gitignore",".gitattributes"\]' &&
        \\grep -qx '.godot/' "$t/p/.gitignore" && grep -qx '\* text=auto eol=lf' "$t/p/.gitattributes" &&
        \\mkdir "$t/q" && echo '*.tmp' > "$t/q/.gitignore" &&
        \\out=$(./zig-out/bin/godot-cli project new --project-root "$t/q" --name Kept --json) &&
        \\echo "$out" | grep -q 'does not ignore .godot/' && test "$(cat "$t/q/.gitignore")" = '*.tmp' &&
        \\./zig-out/bin/godot-cli project new --project-root "$t/r" --name Bare --no-vcs --json >/dev/null && test ! -e "$t/r/.gitignore" &&
        \\./zig-out/bin/godot-cli project new --project-root "$t/m" --name Mob --godot-version 4.7.2 --renderer mobile --json | grep -q '"godot_version":"4.7"' &&
        \\grep -q '^config/features=PackedStringArray("4.7", "Mobile")$' "$t/m/project.godot" && grep -q '^config/icon="res://icon.svg"$' "$t/m/project.godot" &&
        \\grep -q '^renderer/rendering_method="mobile"$' "$t/m/project.godot" &&
        \\! ./zig-out/bin/godot-cli project new --project-root "$t/bad" --name B --renderer vulkan --json >/dev/null 2>&1 &&
        \\./zig-out/bin/godot-cli project export apply --project-root "$t/p" --intent-json '{"presets":[{"name":"Android","platform":"Android","export_path":"build/a.apk","options":{"keystore/release":"/nowhere/r.keystore","keystore/release_password":"pw","version/code":3}}]}' --json >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli project export apply --project-root "$t/p" --intent-json '{"presets":[{"name":"Android","runnable":true,"options":{"keystore/release_password":"pw2","version/code":4}}]}' --json) &&
        \\echo "$out" | grep -q '{"key":"options/keystore/release_password","secret":true}' && ! echo "$out" | grep -q 'pw2' &&
        \\echo "$out" | grep -q '{"key":"options/version/code","old":3,"new":4}' && echo "$out" | grep -q '{"key":"runnable","old":false,"new":true}' &&
        \\echo "$out" | grep -q '(3 value(s) changed)' &&
        \\out=$(./zig-out/bin/godot-cli project export validate --project-root "$t/p" --json || true) &&
        \\echo "$out" | grep -q '"kind":"missing_file".*"file":".godot/export_credentials.cfg"' &&
        \\out=$(./zig-out/bin/godot-cli project export build --project-root "$t/p" --all --preset Android --json || true) &&
        \\echo "$out" | grep -q '"field":"preset"' &&
        \\./zig-out/bin/godot-cli scene new --output "$t/p/level.tscn" --root-name Level --root-type Node3D --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene node add "$t/p/level.tscn" --parent /root/Level --name Box --type MeshInstance3D --properties '{"position":"Vector3(1, 2, 3)"}' --dry-run --json | grep -q 'node Box: would write position as the one transform line' &&
        \\./zig-out/bin/godot-cli scene node add "$t/p/level.tscn" --parent /root/Level --name Box --type MeshInstance3D --properties '{"position":"Vector3(1, 2, 3)"}' --json | grep -q 'node Box: wrote position as the one transform line' &&
        \\out=$(./zig-out/bin/godot-cli scene set-property "$t/p/level.tscn" --node /root/Level/Box --property visible --value false --json) && ! echo "$out" | grep -q 'never saved' &&
        \\./zig-out/bin/godot-cli scene apply "$t/p/level.tscn" --patch-json '{"ops":[{"op":"node_set","path":"/root/Level/Box","property":"scale","value":"Vector3(2, 2, 2)"}]}' --json | grep -q 'node Box: wrote scale as the one transform line' &&
        \\grep -q '^transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, 1, 2, 3)$' "$t/p/level.tscn" && ! grep -q '^scale' "$t/p/level.tscn" &&
        \\./zig-out/bin/godot-cli scene set-property "$t/p/level.tscn" --node /root/Level/Box --property position --value 'Vector3(0, 0, 9)' --dry-run --json | grep -q '"written_as":"transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 9)"' &&
        \\./zig-out/bin/godot-cli help "scene node add" | grep -q '^godot-cli scene node add ' &&
        \\out=$(./zig-out/bin/godot-cli project input apply --project-root "$t/p" --intent-json '{"actions":[{"name":"save","events":[{"type":"key","keycode":"S","ctrl":true},{"type":"joypad_motion","axis":"left_x","axis_value":-1,"device":0}]}]}' --dry-run --json) &&
        \\echo "$out" | grep -q '"events":\["Ctrl+S (physical)","joypad left_x -1.0 (device 0)"\]' && ! grep -q 'save=' "$t/p/project.godot" &&
        \\./zig-out/bin/godot-cli project input apply --project-root "$t/p" --intent-json '{"actions":[{"name":"fire","events":[{"type":"mouse_button","button":"left"}]}]}' --json >/dev/null &&
        \\./zig-out/bin/godot-cli project input list --project-root "$t/p" --json | grep -q '"events":\["mouse left"\]' &&
        \\mkdir -p "$t/p/scripts" && printf 'extends Node\n' > "$t/p/scripts/probe.gd" &&
        \\out=$(./zig-out/bin/godot-cli scene new --output "$t/p/probe.tscn" --root-name Probe --script scripts/probe.gd --project-root "$t/p" --json) &&
        \\echo "$out" | grep -q '"script":"res://scripts/probe.gd"' && grep -q '^script = ExtResource("1_' "$t/p/probe.tscn" &&
        \\grep -q '\[ext_resource type="Script" uid="uid://[a-z0-9]*" path="res://scripts/probe.gd"' "$t/p/probe.tscn" &&
        \\./zig-out/bin/godot-cli scene validate "$t/p/probe.tscn" --project-root "$t/p" --json | grep -q '"error_count":0' &&
        \\printf 'extends Control\nsignal picked\nfunc _on_base_hit():\n\tpass\n' > "$t/p/scripts/base.gd" &&
        \\printf 'extends "res://scripts/base.gd"\nfunc _on_sit():\n\tpass\n' > "$t/p/scripts/menu.gd" &&
        \\./zig-out/bin/godot-cli scene new --output "$t/p/menu.tscn" --root-name Menu --root-type Control --script scripts/menu.gd --project-root "$t/p" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene node add "$t/p/menu.tscn" --parent /root/Menu --name Sit --type Button --project-root "$t/p" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene apply "$t/p/menu.tscn" --intent-json '{"steps":[{"recipe":"connect","from":"/root/Menu/Sit","signal":"pressed","to":"/root/Menu","method":"_on_sit"},{"recipe":"connect","from":"/root/Menu/Sit","signal":"pressed","to":"/root/Menu","method":"_on_base_hit"},{"recipe":"connect","from":"/root/Menu/Sit","signal":"pressed","to":"/root/Menu/Sit","method":"hide"},{"recipe":"connect","from":"/root/Menu","signal":"picked","to":"/root/Menu","method":"queue_free"}]}' --project-root "$t/p" --json >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli scene validate "$t/p/menu.tscn" --project-root "$t/p" --json) &&
        \\! echo "$out" | grep -q 'unknown_method' && ! echo "$out" | grep -q 'unknown_signal' &&
        \\out=$(./zig-out/bin/godot-cli scene connection add "$t/p/menu.tscn" --from /root/Menu/Sit --signal pressed --to /root/Menu --method _on_sitt --project-root "$t/p" --dry-run --json) &&
        \\echo "$out" | grep -q 'Menu has no method _on_sitt: its script res://scripts/menu.gd and the scripts it extends' &&
        \\./zig-out/bin/godot-cli scene connection add "$t/p/menu.tscn" --from /root/Menu/Sit --signal pressed --to /root/Menu/Sit --method hidee --project-root "$t/p" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene validate "$t/p/menu.tscn" --project-root "$t/p" --json | grep -q '"kind":"unknown_method","message":"Sit has no method hidee' &&
        \\./zig-out/bin/godot-cli project settings set --project-root "$t/p" --section display --key window/size/viewport_width --value 640 --json >/dev/null && grep -q '^window/size/viewport_width=640$' "$t/p/project.godot" &&
        \\./zig-out/bin/godot-cli project settings set --project-root "$t/p" --section application --key config/features --value 'PackedStringArray("4.8", "Mobile")' --json >/dev/null && grep -q '^config/features=PackedStringArray("4.8", "Mobile")$' "$t/p/project.godot" &&
        \\./zig-out/bin/godot-cli project settings set --project-root "$t/p" --section application --key config/description --value 'a game' --json >/dev/null && grep -q '^config/description="a game"$' "$t/p/project.godot" &&
        \\GODOT_CLI_SESSION=one ./zig-out/bin/godot-cli scene node add "$t/p/menu.tscn" --parent /root/Menu --name S1 --type Label --project-root "$t/p" --json | grep -q 'first change to this scene in this session' &&
        \\out=$(GODOT_CLI_SESSION=one ./zig-out/bin/godot-cli scene node add "$t/p/menu.tscn" --parent /root/Menu --name S2 --type Label --project-root "$t/p" --json) && ! echo "$out" | grep -q 'first change' &&
        \\./zig-out/bin/godot-cli scene diff "$t/p/.godot/godot-cli/session/menu.tscn" "$t/p/menu.tscn" --json | grep -q '"summary":"2 difference' &&
        \\GODOT_CLI_SESSION=two ./zig-out/bin/godot-cli scene node add "$t/p/menu.tscn" --parent /root/Menu --name S3 --type Label --project-root "$t/p" --json | grep -q 'first change to this scene in this session' &&
        \\printf '#!/bin/sh\necho 4.8.beta1.official.test\n' > "$t/fakegodot" && chmod +x "$t/fakegodot" && mkdir -p "$t/th/.local/share/godot/export_templates" "$t/th/Library/Application Support/Godot/export_templates" &&
        \\out=$(HOME="$t/th" XDG_DATA_HOME="$t/th/.local/share" APPDATA="$t/th/Library/Application Support" GODOT="$t/fakegodot" ./zig-out/bin/godot-cli project export validate --project-root "$t/p" --json || true) &&
        \\echo "$out" | grep -q '"kind":"export_templates_missing","message":"no export templates for Godot 4.8.beta1' &&
        \\mkdir -p "$t/th/.local/share/godot/export_templates/4.8.beta1" "$t/th/Library/Application Support/Godot/export_templates/4.8.beta1" &&
        \\out=$(HOME="$t/th" XDG_DATA_HOME="$t/th/.local/share" APPDATA="$t/th/Library/Application Support" GODOT="$t/fakegodot" ./zig-out/bin/godot-cli project export validate --project-root "$t/p" --json || true) &&
        \\! echo "$out" | grep -q 'export_templates_missing' &&
        \\h="$t/home" && for d in "$h/Library/Application Support/Godot" "$h/.config/godot"; do mkdir -p "$d" && printf '[resource]\nexport/android/java_sdk_path = ""\nexport/android/android_sdk_path = "%s"\nexport/android/debug_keystore = "%s"\n' "$t/sdk" "$t/debug.keystore" > "$d/editor_settings-4.8.tres"; done &&
        \\out=$(HOME="$h" XDG_CONFIG_HOME="$h/.config" APPDATA="$h/.config" ./zig-out/bin/godot-cli project export validate --project-root "$t/p" --json || true) &&
        \\echo "$out" | grep -q '"kind":"android_java_sdk"' && echo "$out" | grep -q '"kind":"android_sdk"' && echo "$out" | grep -q '"kind":"android_debug_keystore"' &&
        \\mkdir -p "$t/jdk/bin" "$t/sdk/platform-tools" "$t/sdk/build-tools/36.1.0" && touch "$t/jdk/bin/java" "$t/sdk/platform-tools/adb" "$t/sdk/build-tools/36.1.0/apksigner" "$t/debug.keystore" &&
        \\for d in "$h/Library/Application Support/Godot" "$h/.config/godot"; do sed -i.bak "s#java_sdk_path = \"\"#java_sdk_path = \"$t/jdk\"#" "$d/editor_settings-4.8.tres"; done &&
        \\out=$(HOME="$h" XDG_CONFIG_HOME="$h/.config" APPDATA="$h/.config" ./zig-out/bin/godot-cli project export validate --project-root "$t/p" --json || true) &&
        \\! echo "$out" | grep -q '"kind":"android_\(java_sdk\|sdk\|debug_keystore\)"' && echo "$out" | grep -q '"kind":"android_release_keystore".*missing: keystore/release_user' &&
        \\rm -rf "$t"
    });
    backlog_028_smoke.setCwd(b.path("."));
    backlog_028_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&backlog_028_smoke.step);

    // Regression: stdout must respect the shell-owned file offset. With a
    // positional-mode writer every invocation pwrites at offset 0 and clobbers
    // whatever the redirect target already holds.
    const stdout_redirect_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp /tmp/godot_cli_redirect.XXXXXX) &&
        \\echo "leading line that must survive" >"$tmp" &&
        \\./zig-out/bin/godot-cli ping >>"$tmp" &&
        \\./zig-out/bin/godot-cli uid encode 1350303725746704497 >>"$tmp" &&
        \\out=$(cat "$tmp") &&
        \\rm -f "$tmp" &&
        \\[ "$(echo "$out" | sed -n 1p)" = "leading line that must survive" ] &&
        \\[ "$(echo "$out" | sed -n 2p)" = "pong" ] &&
        \\echo "$out" | grep -q 'uid://tidkmw585t0t'
    });
    stdout_redirect_smoke.setCwd(b.path("."));
    stdout_redirect_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&stdout_redirect_smoke.step);

    const godot_bin = b.option([]const u8, "godot", "Path to Godot binary for reference generation") orelse "/Applications/Godot.app/Contents/MacOS/Godot";
    const godot_step = b.step("test-godot", "Import fixtures, generate Godot reference save, run round-trip CLI check");
    const import_cmd = b.addSystemCommand(&.{ "bash", "tools/import_fixtures.sh" });
    import_cmd.setCwd(b.path("."));
    import_cmd.setEnvironmentVariable("GODOT", godot_bin);
    godot_step.dependOn(&import_cmd.step);
    const godot_cmd = b.addSystemCommand(&.{ godot_bin, "--headless", "--path", "test_fixtures/project", "--script", "save_reference.gd" });
    godot_cmd.setCwd(b.path("."));
    godot_cmd.step.dependOn(&import_cmd.step);
    godot_step.dependOn(&godot_cmd.step);
    const sync_session_cmd = b.addSystemCommand(&.{ "bash", "tools/sync_id_session.sh" });
    sync_session_cmd.setCwd(b.path("."));
    sync_session_cmd.step.dependOn(&godot_cmd.step);
    sync_session_cmd.step.dependOn(b.getInstallStep());
    godot_step.dependOn(&sync_session_cmd.step);
    const roundtrip_cmd = b.addRunArtifact(exe);
    roundtrip_cmd.addArgs(&.{ "scene", "round-trip", "test_fixtures/project/sample.tscn", "--dry-run" });
    roundtrip_cmd.step.dependOn(&godot_cmd.step);
    roundtrip_cmd.step.dependOn(b.getInstallStep());
    godot_step.dependOn(&roundtrip_cmd.step);
    // project run against the fixture, headless so it works on a runner with
    // no display; the fixture's SceneTree script logs an error on load, which
    // is exactly what the error extraction is for.
    //
    // The autoload fixture's 24-frame run is the regression for 0.21.0, and
    // both halves of it have to stay. `physics_frames=24` is an equality:
    // Godot paces physics off the wall clock unless `--fixed-fps` says
    // otherwise, while `--quit-after` counts main-loop iterations, so the
    // same run reached frame 11 or 12 before the fix -- and a click at 20
    // was never dispatched while the run still exited 0. The click itself
    // has to be late in the run for that, and aimed at the Play button
    // centred in the 320x180 viewport: a node inside the 64x64 the headless
    // display server leaves behind would pass either way, which is why the
    // fixture missed this to begin with.
    const run_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/project --godot "$GODOT" --scene sample.tscn --frames 3 --headless --json || true) &&
        \\echo "$out" | grep -q '"import_exit":0' && echo "$out" | grep -q '"error_count":' && echo "$out" | grep -q '"log_tail":' &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/project --godot "$GODOT" --scene sample.tscn --frames 4 --headless --no-import --press ui_accept@1..2 --json || true) &&
        \\echo "$out" | grep -q '"presses":1' && test -f test_fixtures/project/.godot/godot-cli/godot_cli_run.gd &&
        \\grep -q 'InputEventAction' test_fixtures/project/.godot/godot-cli/godot_cli_run.gd &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/project --godot "$GODOT" --scene sample.tscn --frames 4 --headless --no-import --click /root/Root@2 --json || true) &&
        \\echo "$out" | grep -q '"clicks":1' &&
        \\grep -q 'const KEEP_CURSOR := false' test_fixtures/project/.godot/godot-cli/godot_cli_run.gd &&
        \\grep -q '_mouse_away()' test_fixtures/project/.godot/godot-cli/godot_cli_run.gd &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/project --godot "$GODOT" --scene sample.tscn --frames 4 --headless --no-import --click /root/Root@2 --keep-cursor --json || true) &&
        \\grep -q 'const KEEP_CURSOR := true' test_fixtures/project/.godot/godot-cli/godot_cli_run.gd &&
        \\test -f test_fixtures/project/.godot/godot-cli/godot.log &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/autoload_project --godot "$GODOT" --frames 6 --headless --click /root/Main/Play@2 --json || true) &&
        \\echo "$out" | grep -q '"error_count":0' &&
        \\grep -q 'autoload fixture score=7' test_fixtures/autoload_project/.godot/godot-cli/godot.log &&
        \\grep -q 'func _initialize' test_fixtures/autoload_project/.godot/godot-cli/godot_cli_run.gd &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/autoload_project --godot "$GODOT" --frames 24 --headless --no-import --click /root/Main/Play@20 --json || true) &&
        \\echo "$out" | grep -q '"error_count":0' &&
        \\grep -q 'autoload fixture physics_frames=24' test_fixtures/autoload_project/.godot/godot-cli/godot.log &&
        \\grep -q 'autoload fixture play pressed' test_fixtures/autoload_project/.godot/godot-cli/godot.log &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/autoload_project --godot "$GODOT" --frames 12 --headless --no-import --read /root/Main:_physics_frames@5 --read /root/GameState:score --read /root/Main --expect '/root/Main:_physics_frames=12' --expect '/root/GameState:score>6' --json) &&
        \\echo "$out" | grep -q '"property":"_physics_frames","frame":5,"status":"ok","value":"5","type":"int"' &&
        \\echo "$out" | grep -q '"class":"Control","script":"res://main.gd","children":\["Play"\]' &&
        \\echo "$out" | grep -q '"expectations_failed":0' && echo "$out" | grep -q '"ok":true' &&
        \\! echo "$out" | grep -q 'godot-cli: read' &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/autoload_project --godot "$GODOT" --frames 12 --headless --no-import --expect '/root/GameState:score=8' --expect '/root/Main/Gone:text=x' --expect '/root/Main=absent' --expect '/root/Main:get_child_count=1' --json || true) &&
        \\echo "$out" | grep -q '"ok":false' && echo "$out" | grep -q '"expectations_failed":4' &&
        \\echo "$out" | grep -q '"reason":"/root/GameState:score is 7 at frame 12, expected = 8"' &&
        \\echo "$out" | grep -q '"status":"no_node"' && echo "$out" | grep -q 'to assert that, expect /root/Main/Gone=absent' &&
        \\echo "$out" | grep -q '"reason":"/root/Main is present at frame 12, expected absent"' &&
        \\echo "$out" | grep -q '"status":"is_method"' && echo "$out" | grep -q 'write get_child_count() to call it' &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root test_fixtures/autoload_project --godot "$GODOT" --frames 6 --headless --no-import --expect '/root/Gone=absent' --expect '/root/GameState=present' --expect '/root/Main:get_child_count()=1' --expect '/root/Main:get_global_rect():size:x>0' --read '/root/Main:get_child()' --read '/root/Main:nope()' --json) &&
        \\echo "$out" | grep -q '"ok":true' && echo "$out" | grep -q '"expectations_failed":0' && echo "$out" | grep -q '"error_count":0' &&
        \\echo "$out" | grep -q '"status":"needs_arguments"' && echo "$out" | grep -q '"status":"no_method"' &&
        \\./zig-out/bin/godot-cli project run --project-root test_fixtures/autoload_project --godot "$GODOT" --frames 3 --headless --no-import --read '/root/Main:get_child_count' --json | grep -q '"hint":"get_child_count is a method: write get_child_count() to call it"' &&
        \\rm -rf test_fixtures/autoload_project/.godot &&
        \\t=$(mktemp -d) && cp test_fixtures/instance_override/* "$t/" &&
        \\./zig-out/bin/godot-cli scene set-property "$t/main.tscn" --node /root/Main/HUD/Bar/Label --property text --value '"over"' --project-root "$t" --json >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://main.tscn --frames 3 --headless --read /root/Main/HUD/Bar --expect '/root/Main/HUD/Bar/Label:text=over' --expect '/root/Main/HUD/Bar/Title:text=title' --json) &&
        \\echo "$out" | grep -q '"children":\["Title","Label"\]' && echo "$out" | grep -q '"expectations_failed":0' &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://redeclared.tscn --frames 2 --headless --no-import --json || true) &&
        \\echo "$out" | grep -q '"validate_errors":' && echo "$out" | grep -q '"validate_kinds":\[[^]]*"instance_child_redeclared"' && echo "$out" | grep -q 'scene validate finds' &&
        \\echo "$out" | grep -q '"validate_scenes":\[{"scene":"res://redeclared.tscn","errors":' &&
        \\rm -rf "$t" &&
        \\t=$(mktemp -d) && cp -R test_fixtures/imported_model/. "$t/" && rm -rf "$t/.godot" &&
        \\./zig-out/bin/godot-cli project import --project-root "$t" --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli scene apply "$t/main.tscn" --project-root "$t" --patch-json '{"ops":[{"op":"instance_add","parent":"/root/Main","name":"Rig","scene":"res://models/rig.gltf"},{"op":"node_set","path":"/root/Main/Rig/Body/Arm","property":"visible","value":"false"},{"op":"node_add","parent":"/root/Main/Rig/Tail","name":"Tip","type":"Node3D"},{"op":"node_add","parent":"/root/Main/Rig/Body","name":"First","type":"Node3D","index":0}]}' --json >/dev/null &&
        \\grep -q '^\[node name="Arm" parent="Rig/Body" parent_id_path=PackedInt32Array([0-9]*, [0-9]*) index="1" unique_id=[0-9]*\]$' "$t/main.tscn" &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://main.tscn --frames 3 --headless --no-import --read /root/Main/Rig/Tail --read /root/Main/Rig/Body --expect '/root/Main/Rig/Body/Arm:visible=false' --json) &&
        \\echo "$out" | grep -q '"children":\["Tip"\]' && echo "$out" | grep -q '"children":\["First","Arm"\]' && echo "$out" | grep -q '"expectations_failed":0' && echo "$out" | grep -q '"error_count":0' &&
        \\./zig-out/bin/godot-cli scene set-property "$t/main.tscn" --node /root/Main/Rig/Tail --property scale --value 'Vector3(2, 2, 2)' --project-root "$t" --json | grep -q '"written_as":"transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, ' &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://main.tscn --frames 3 --headless --no-import --expect '/root/Main/Rig/Tail:global_basis:get_scale():x=2' --expect '/root/Main/Rig/Tail:get_child_count()=1' --read '/root/Main/Rig/Tail:global_basis:nope()' --json) &&
        \\echo "$out" | grep -q '"expectations_failed":0' && echo "$out" | grep -q '"status":"no_method"' && echo "$out" | grep -q '"member":"nope"' && echo "$out" | grep -q '"error_count":0' &&
        \\rm -rf "$t" &&
        \\t=$(mktemp -d) && ./zig-out/bin/godot-cli project new --project-root "$t" --name Stale --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene new --output "$t/part.tscn" --root-name Part --root-type Node2D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene new --output "$t/main.tscn" --root-name Main --root-type Node2D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/main.tscn" --parent /root/Main --name Part --scene res://part.tscn --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli project import --project-root "$t" --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\mkdir "$t/parts" && mv "$t/part.tscn" "$t/parts/part.tscn" &&
        \\./zig-out/bin/godot-cli project import --project-root "$t" --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\out=$(./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json) &&
        \\echo "$out" | grep -q '"kind":"stale_reference_path"' && echo "$out" | grep -q '"error_count":0' && echo "$out" | grep -q 'scene retarget-ext [^ ]* --from res://part.tscn --to res://parts/part.tscn' &&
        \\out=$(./zig-out/bin/godot-cli project validate --project-root "$t" --json) &&
        \\echo "$out" | grep -q '"stale_path":"res://part.tscn"' && echo "$out" | grep -q 'scene retarget-ext main.tscn --from res://part.tscn --to res://parts/part.tscn' && echo "$out" | grep -q '"found_at":"res://parts/part.tscn"' && echo "$out" | grep -q '"missing_files":\[\]' && echo "$out" | grep -q '"error_count":0' &&
        \\./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://main.tscn --frames 3 --headless --no-import --expect /root/Main/Part=present --json | grep -q '"error_count":0' &&
        \\./zig-out/bin/godot-cli scene retarget-ext "$t/main.tscn" --from res://part.tscn --to res://parts/part.tscn --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q '"issues":\[\]' &&
        \\out=$(./zig-out/bin/godot-cli project move --project-root "$t" --from res://parts/part.tscn --to res://kit/piece.tscn --json) &&
        \\echo "$out" | grep -q '"uid_cache_updated":1' && ! echo "$out" | grep -q '"note"' &&
        \\./zig-out/bin/godot-cli scene validate "$t/main.tscn" --project-root "$t" --json | grep -q '"issues":\[\]' &&
        \\./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://main.tscn --frames 3 --headless --no-import --expect /root/Main/Part=present --json | grep -q '"error_count":0' &&
        \\printf 'extends Node\n' > "$t/fresh.gd" &&
        \\out=$(./zig-out/bin/godot-cli scene new --output "$t/fresh.tscn" --root-name Fresh --root-type Node --script res://fresh.gd --project-root "$t" --json) &&
        \\echo "$out" | grep -q 'wrote res://fresh.gd.uid' && echo "$out" | grep -q 'added 2 uid(s) to Godot' &&
        \\printf 'extends Node\nvar later := 1\n' > "$t/fresh.gd" &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://fresh.tscn --frames 3 --headless --no-import --json) &&
        \\echo "$out" | grep -q '"error_count":0' && echo "$out" | grep -q '"warning_count":0' && ! echo "$out" | grep -q '"warnings"' &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://fresh.tscn --frames 3 --headless --json) &&
        \\echo "$out" | grep -q '"error_count":0' && echo "$out" | grep -q '"warning_count":0' && ! echo "$out" | grep -q '"warnings"' &&
        \\./zig-out/bin/godot-cli scene validate "$t/fresh.tscn" --project-root "$t" --json | grep -q '"issues":\[\]' &&
        \\printf '[gd_scene format=3]\n\n[node name="Part" type="Node3D"]\ntransform = Transform3D(0, 0, 1, 0, 1, 0, -1, 0, 0, 1, 0, 0)\n\n[node name="Arm" type="MeshInstance3D" parent="."]\ntransform = Transform3D(0.5, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 0, 2, 0)\n\n[node name="Hand" type="Marker3D" parent="Arm"]\n' > "$t/opart.tscn" &&
        \\./zig-out/bin/godot-cli scene new --output "$t/omain.tscn" --root-name Main --root-type Node3D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/omain.tscn" --parent /root/Main --name Part --scene res://opart.tscn --properties '{"position":"Vector3(4, 5, 6)"}' --project-root "$t" --json | grep -q 'node Part: wrote position as the one transform line a 3D node stores, on top of the placement the instanced scene gives it' &&
        \\./zig-out/bin/godot-cli scene set-property "$t/omain.tscn" --node /root/Main/Part/Arm --property rotation_degrees --value 'Vector3(0, 30, 0)' --project-root "$t" --json | grep -q '"written_as":"transform = Transform3D(0.4330127, 0, 0.25, 0, 0.5, 0, -0.25, 0, 0.4330127, 0, 2, 0)"' &&
        \\./zig-out/bin/godot-cli scene set-property "$t/omain.tscn" --node /root/Main/Part/Arm/Hand --property scale --value 'Vector3(3, 3, 3)' --project-root "$t" --json >/dev/null &&
        \\test "$(grep -c '^transform' "$t/omain.tscn")" = 3 &&
        \\sed -e 's/^transform = Transform3D(0, 0, 1, .*$/position = Vector3(4, 5, 6)/' -e 's/^transform = Transform3D(0.4330127.*$/rotation_degrees = Vector3(0, 30, 0)/' -e 's/^transform = Transform3D(3, .*$/scale = Vector3(3, 3, 3)/' "$t/omain.tscn" > "$t/ohand.tscn" &&
        \\test "$(grep -c '^transform' "$t/ohand.tscn")" = 0 &&
        \\./zig-out/bin/godot-cli project resave ohand.tscn --project-root "$t" --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\test "$(grep '^transform' "$t/omain.tscn")" = "$(grep '^transform' "$t/.godot/godot-cli/resave/ohand.tscn")" &&
        \\./zig-out/bin/godot-cli scene new --output "$t/omid.tscn" --root-name Mid --root-type Node3D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/omid.tscn" --parent /root/Mid --name L --scene res://opart.tscn --properties '{"position":"Vector3(0, 0, 7)"}' --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene set-property "$t/omid.tscn" --node /root/Mid/L/Arm --property position --value 'Vector3(9, 9, 9)' --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene new --output "$t/otop.tscn" --root-name Top --root-type Node3D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/otop.tscn" --parent /root/Top --name M --scene res://omid.tscn --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene set-property "$t/otop.tscn" --node /root/Top/M/L --property scale --value 'Vector3(2, 2, 2)' --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene set-property "$t/otop.tscn" --node /root/Top/M/L/Arm --property rotation_degrees --value 'Vector3(0, 30, 0)' --project-root "$t" --json >/dev/null &&
        \\sed -e 's/^transform = Transform3D(-8.742278e-08, .*$/scale = Vector3(2, 2, 2)/' -e 's/^transform = Transform3D(0.4330127.*$/rotation_degrees = Vector3(0, 30, 0)/' "$t/otop.tscn" > "$t/otophand.tscn" &&
        \\test "$(grep -c '^transform' "$t/otop.tscn")" = 2 && test "$(grep -c '^transform' "$t/otophand.tscn")" = 0 &&
        \\grep -q '^transform = Transform3D(0.4330127, 0, 0.25, 0, 0.5, 0, -0.25, 0, 0.4330127, 9, 9, 9)$' "$t/otop.tscn" &&
        \\./zig-out/bin/godot-cli project resave otophand.tscn --project-root "$t" --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\test "$(grep '^transform' "$t/otop.tscn")" = "$(grep '^transform' "$t/.godot/godot-cli/resave/otophand.tscn")" &&
        \\./zig-out/bin/godot-cli scene new --output "$t/onoed.tscn" --root-name NoEd --root-type Node3D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene instance add "$t/onoed.tscn" --parent /root/NoEd --name P --scene res://opart.tscn --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene set-property "$t/onoed.tscn" --node /root/NoEd/P/Arm --property scale --value 'Vector3(3, 3, 3)' --no-editable --project-root "$t" --json | grep -q 'no-editable left the instance unmarked' &&
        \\! grep -q '^\[editable' "$t/onoed.tscn" &&
        \\out=$(./zig-out/bin/godot-cli project run --project-root "$t" --godot "$GODOT" --scene res://onoed.tscn --frames 3 --headless --expect '/root/NoEd/P/Arm:scale=Vector3(3, 3, 3)' --json) &&
        \\echo "$out" | grep -q '"expectations_failed":0' && echo "$out" | grep -q '"error_count":0' &&
        \\rm -rf "$t" &&
        \\./zig-out/bin/godot-cli project import --project-root test_fixtures/project --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli project resave multi_ext_godot_saved.tscn --project-root test_fixtures/project --godot "$GODOT" --no-import --no-build --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli scene compare-godot test_fixtures/project/multi_ext_godot_saved.tscn test_fixtures/project/.godot/godot-cli/resave/multi_ext_godot_saved.tscn --json | grep -q '"matches_godot_save":true' &&
        \\./zig-out/bin/godot-cli project resave multi_ext_godot_saved.tscn --project-root test_fixtures/project --godot "$GODOT" --no-import --json | grep -q '"built":true' &&
        \\./zig-out/bin/godot-cli scene compare-godot test_fixtures/project/multi_ext_godot_saved.tscn test_fixtures/project/.godot/godot-cli/resave/multi_ext_godot_saved.tscn --json | grep -q '"difference":"node Sample: its type differs from the Godot save"' &&
        \\t=$(mktemp -d) && ./zig-out/bin/godot-cli project new --project-root "$t" --name Resave --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene new --output "$t/main.tscn" --root-name Main --root-type Node3D --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Lamp --type OmniLight3D --properties '{"position":"Vector3(0, 4, 0)","light_energy":2.0}' --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Tilt --type Marker3D --properties '{"position":"Vector3(1, 2, 3)","rotation_degrees":"Vector3(10, 45, 20)","scale":"Vector3(2, 1, 0.5)"}' --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene node add "$t/main.tscn" --parent /root/Main --name Quarter --type Marker3D --properties '{"rotation_degrees":"Vector3(0, 90, 0)","scale":"Vector3(2, 2, 2)"}' --project-root "$t" --json >/dev/null &&
        \\./zig-out/bin/godot-cli project resave main.tscn --project-root "$t" --godot "$GODOT" --json | grep -q '"ok":true' &&
        \\grep -q '^transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 4, 0)$' "$t/.godot/godot-cli/resave/main.tscn" &&
        \\test "$(grep -c '^transform' "$t/main.tscn")" = 3 && test "$(grep '^transform' "$t/main.tscn")" = "$(grep '^transform' "$t/.godot/godot-cli/resave/main.tscn")" &&
        \\grep -q '^transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 4, 0)$' "$t/main.tscn" &&
        \\sed 's/^transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 4, 0)$/position = Vector3(0, 4, 0)/' "$t/main.tscn" > "$t/.godot/hand.tscn" &&
        \\./zig-out/bin/godot-cli scene compare-godot "$t/.godot/hand.tscn" "$t/.godot/godot-cli/resave/main.tscn" --json | grep -q '"difference":"node Lamp: here only: position; the Godot save only: transform"' &&
        \\test -z "$(cd "$t" && find . -path ./.godot -prune -o -newer main.tscn -type f ! -name '*.import' ! -name '*.uid' -print)" &&
        \\cp test_fixtures/resave/reset_on_save.tscn "$t/anim.tscn" &&
        \\./zig-out/bin/godot-cli project resave anim.tscn --project-root "$t" --godot "$GODOT" --no-import --json | grep -q '"ok":true' &&
        \\grep -A1 'name="Sprite"' "$t/.godot/godot-cli/resave/anim.tscn" | grep -q '^position = Vector2(10, 20)$' &&
        \\rm -rf "$t" &&
        \\! ./zig-out/bin/godot-cli project resave multi_ext_godot_saved.tscn --output multi_ext_godot_saved.tscn --project-root test_fixtures/project --godot "$GODOT" --json >/dev/null &&
        \\rm -rf test_fixtures/project/.godot/godot-cli
    });
    run_smoke.setCwd(b.path("."));
    run_smoke.setEnvironmentVariable("GODOT", godot_bin);
    run_smoke.step.dependOn(&godot_cmd.step);
    run_smoke.step.dependOn(b.getInstallStep());
    godot_step.dependOn(&run_smoke.step);
    const compare_cmd = b.addRunArtifact(exe);
    compare_cmd.addArgs(&.{
        "scene",                                         "compare-godot", "test_fixtures/project/sample.tscn",
        "test_fixtures/project/sample_godot_saved.tscn", "--json",
    });
    compare_cmd.step.dependOn(&godot_cmd.step);
    compare_cmd.step.dependOn(b.getInstallStep());
    godot_step.dependOn(&compare_cmd.step);
    const normalize_cmd = b.addRunArtifact(exe);
    normalize_cmd.addArgs(&.{
        "scene",                             "normalize",
        "test_fixtures/project/sample.tscn", "--output",
        "zig-out/sample_normalized.tscn",    "--project-root",
        "test_fixtures/project",             "--resource-path",
        "res://sample.tscn",                 "--godot-save-format",
    });
    normalize_cmd.step.dependOn(&godot_cmd.step);
    normalize_cmd.step.dependOn(b.getInstallStep());
    // Byte-identical output depends on the ext_resource ids Godot just wrote, so
    // the session cache has to be synced from that save before normalizing.
    // Without this edge the two steps race, and on a clean checkout — with no
    // stale cache to fall back on — the cmp below fails.
    normalize_cmd.step.dependOn(&sync_session_cmd.step);
    godot_step.dependOn(&normalize_cmd.step);
    const cmp_cmd = b.addSystemCommand(&.{ "cmp", "zig-out/sample_normalized.tscn", "test_fixtures/project/sample_godot_saved.tscn" });
    cmp_cmd.step.dependOn(&normalize_cmd.step);
    godot_step.dependOn(&cmp_cmd.step);

    // Property values written through the Variant parser, checked in the file
    // rather than in the command's own JSON: `sub add --property` used to free
    // the normalized value before the document copied it, so the scene got
    // whatever the allocator left behind.
    const property_value_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\scene="$tmp/props.tscn" &&
        \\./zig-out/bin/godot-cli scene new --output "$scene" --root-name Root --root-type Node2D &&
        \\./zig-out/bin/godot-cli scene sub add "$scene" --type CapsuleShape2D --property radius --value 16.0 &&
        \\./zig-out/bin/godot-cli scene sub add "$scene" --type RectangleShape2D --property size --value "Vector2(16, 32)" &&
        \\./zig-out/bin/godot-cli scene set-property "$scene" --node-name Root --property rotation --value 1.5 &&
        \\grep -q '^radius = 16.0$' "$scene" &&
        \\grep -q '^size = Vector2(16, 32)$' "$scene" &&
        \\grep -q '^rotation = 1.5$' "$scene"
    });
    property_value_smoke.setCwd(b.path("."));
    property_value_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&property_value_smoke.step);

    // A project that has never been opened in Godot has no .godot directory, so
    // the id session cache has nowhere to be written. That used to fail the
    // command *after* the scene was already written.
    const fresh_project_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\touch "$tmp/project.godot" &&
        \\mkdir -p "$tmp/ui" &&
        \\printf '[gd_scene format=3]\n\n[node name="HUD" type="Control"]\n' > "$tmp/ui/hud.tscn" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp/level.tscn" --root-name Level --root-type Node2D &&
        \\./zig-out/bin/godot-cli scene instance add "$tmp/level.tscn" --parent /root/Level \
        \\  --scene res://ui/hud.tscn --name HUD --project-root "$tmp" --json &&
        \\grep -q 'instance=ExtResource' "$tmp/level.tscn"
    });
    fresh_project_smoke.setCwd(b.path("."));
    fresh_project_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&fresh_project_smoke.step);

    // Findings from driving the tool with a fresh agent: a bare word as a
    // property value used to be written verbatim (invalid scene), inspect
    // emitted bare `inf` (invalid JSON), and id_hint ids tripped the validator.
    const agent_findings_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\touch "$tmp/project.godot" && printf 'extends Control\n' > "$tmp/pm.gd" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp/a.tscn" --root-name Main --root-type Control --project-root "$tmp" &&
        \\printf '{ "steps": [ { "recipe": "add_node", "parent": "/root/Main", "name": "Title", "type": "Label", "properties": { "text": "Paused" } } ] }' > "$tmp/bad.json" &&
        \\out=$(./zig-out/bin/godot-cli scene apply "$tmp/a.tscn" --intent "$tmp/bad.json" --project-root "$tmp" --json || true) &&
        \\echo "$out" | grep -q '"kind":"invalid_property_value"' &&
        \\echo "$out" | grep -q '"field":"text"' &&
        \\! grep -q '^text' "$tmp/a.tscn" &&
        \\printf '{ "steps": [ { "recipe": "assign_ext", "path": "/root/Main", "property": "script", "type": "Script", "res_path": "res://pm.gd", "id_hint": "pause_menu" } ] }' > "$tmp/ext.json" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp/a.tscn" --intent "$tmp/ext.json" --project-root "$tmp" --json | grep -q '"ok":true' &&
        \\./zig-out/bin/godot-cli scene validate "$tmp/a.tscn" --project-root "$tmp" --json | grep -q '"issues":\[\]' &&
        \\./zig-out/bin/godot-cli scene set-property "$tmp/a.tscn" --node /root/Main --property probe --value inf --raw-value --project-root "$tmp" &&
        \\./zig-out/bin/godot-cli scene inspect "$tmp/a.tscn" --json | python3 -c 'import json,sys; json.load(sys.stdin)'
    });
    agent_findings_smoke.setCwd(b.path("."));
    agent_findings_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&agent_findings_smoke.step);

    // Signal connections against a scene Godot itself saved: the file has to
    // survive a rewrite byte for byte (binds= [...] spacing, no blank lines
    // between connections), renames have to follow, and a dangling endpoint
    // has to fail validation.
    const connections_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\ref=test_fixtures/project/ui/menu/menu_godot_saved.tscn &&
        \\./zig-out/bin/godot-cli scene normalize "$ref" --output "$tmp/rt.tscn" --project-root test_fixtures/project --resource-path res://ui/menu/menu.tscn &&
        \\cmp "$ref" "$tmp/rt.tscn" &&
        \\cp "$ref" "$tmp/m.tscn" &&
        \\./zig-out/bin/godot-cli scene connection add "$tmp/m.tscn" --from /root/Menu/Bar --signal drag_ended --to /root/Menu --method _on_drag --one-shot --no-prepare-save --json | grep -q '"ok":true' &&
        \\grep -q '^\[connection signal="drag_ended" from="Bar" to="." method="_on_drag" flags=6\]$' "$tmp/m.tscn" &&
        \\./zig-out/bin/godot-cli scene node rename "$tmp/m.tscn" /root/Menu/Box --name Panel --no-prepare-save &&
        \\grep -q 'from="Panel/Quit" to="." method="_on_quit_pressed" flags=3 binds= \["quit"\]' "$tmp/m.tscn" &&
        \\./zig-out/bin/godot-cli scene node remove "$tmp/m.tscn" /root/Menu/Panel/Quit --no-prepare-save &&
        \\! grep -q '_on_quit_pressed' "$tmp/m.tscn" &&
        \\./zig-out/bin/godot-cli scene connection list "$tmp/m.tscn" --json | grep -q '"connection_count":3' &&
        \\printf '[gd_scene format=3]\n\n[node name="Menu" type="Control"]\n\n[connection signal="pressed" from="Gone" to="." method="_on_gone"]\n' > "$tmp/bad.tscn" &&
        \\! ./zig-out/bin/godot-cli scene validate "$tmp/bad.tscn" --json >/dev/null &&
        \\./zig-out/bin/godot-cli scene validate "$tmp/bad.tscn" --json | grep -q connection_node_missing
    });
    connections_smoke.setCwd(b.path("."));
    connections_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&connections_smoke.step);

    // A script's UID lives in its .uid sidecar once Godot has imported it, and
    // stays put when the script is edited. validate must trust the sidecar, and
    // a save with a project root must repair a uid= that disagrees with it (a
    // component copied in from another project). Also: repeated --property.
    const uid_sidecar_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\printf 'config_version=5\n\n[application]\n\nconfig/name="Uid"\n' > "$tmp/project.godot" &&
        \\printf 'extends Node\n' > "$tmp/thing.gd" &&
        \\printf 'uid://bqpgupk3krulf\n' > "$tmp/thing.gd.uid" &&
        \\printf '[gd_scene format=3 load_steps=2]\n\n[ext_resource type="Script" path="res://thing.gd" id="1_a1b2c" uid="uid://d0ldlsj0t7bwh"]\n\n[node name="Main" type="Node" unique_id=1]\nscript = ExtResource("1_a1b2c")\n' > "$tmp/a.tscn" &&
        \\./zig-out/bin/godot-cli scene validate "$tmp/a.tscn" --project-root "$tmp" --json | grep -q stale_uid_for_path &&
        \\./zig-out/bin/godot-cli scene normalize "$tmp/a.tscn" --output "$tmp/a.tscn" --project-root "$tmp" --resource-path res://a.tscn >/dev/null &&
        \\grep -q 'uid="uid://bqpgupk3krulf"' "$tmp/a.tscn" &&
        \\! ./zig-out/bin/godot-cli scene validate "$tmp/a.tscn" --project-root "$tmp" --json | grep -q stale_uid_for_path &&
        \\printf 'extends Node\nfunc _ready() -> void:\n\tpass\n' > "$tmp/thing.gd" &&
        \\! ./zig-out/bin/godot-cli scene validate "$tmp/a.tscn" --project-root "$tmp" --json | grep -q stale_uid_for_path &&
        \\./zig-out/bin/godot-cli scene node add "$tmp/a.tscn" --parent /root/Main --name HUD --type Control --property anchor_right --value 1.0 --property anchor_bottom --value 1.0 --project-root "$tmp" --json | grep -q '"ok":true' &&
        \\grep -q '^anchor_right = 1.0$' "$tmp/a.tscn" && grep -q '^anchor_bottom = 1.0$' "$tmp/a.tscn"
    });
    uid_sidecar_smoke.setCwd(b.path("."));
    uid_sidecar_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&uid_sidecar_smoke.step);

    // Resource authoring against files Godot itself saved, the sub-resource
    // placement fix (they used to land after [resource]), set-property's
    // default section, the static_body_2d recipe, and scene new creating a
    // missing parent directory.
    const resource_authoring_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\touch "$tmp/project.godot" &&
        \\./zig-out/bin/godot-cli resource new --output "$tmp/mat/wood.tres" --type StandardMaterial3D --property albedo_color --value "Color(1, 0.5, 0.25, 1)" --property roughness --value 0.8 --no-uid --project-root "$tmp" >/dev/null &&
        \\cmp "$tmp/mat/wood.tres" test_fixtures/project/resources/mat_godot_saved.tres &&
        \\./zig-out/bin/godot-cli resource new --output "$tmp/shape.tres" --type RectangleShape2D --property size --value "Vector2(64, 16)" --no-uid --project-root "$tmp" >/dev/null &&
        \\cmp "$tmp/shape.tres" test_fixtures/project/resources/shape_godot_saved.tres &&
        \\./zig-out/bin/godot-cli resource new --output "$tmp/theme.tres" --type Theme --no-uid --project-root "$tmp" >/dev/null &&
        \\./zig-out/bin/godot-cli resource sub add "$tmp/theme.tres" --type StyleBoxFlat --property bg_color --value "Color(0.1, 0.1, 0.1, 1)" --property corner_radius_top_left --value 6 --project-root "$tmp" >/dev/null &&
        \\id=$(grep -o 'id="StyleBoxFlat_[^"]*"' "$tmp/theme.tres" | cut -d'"' -f2) &&
        \\./zig-out/bin/godot-cli resource set-property "$tmp/theme.tres" --property Button/styles/normal --value "SubResource(\"$id\")" --project-root "$tmp" >/dev/null &&
        \\./zig-out/bin/godot-cli resource set-property "$tmp/theme.tres" --property Label/colors/font_color --value "Color(1, 1, 1, 1)" --project-root "$tmp" >/dev/null &&
        \\./zig-out/bin/godot-cli resource set-property "$tmp/theme.tres" --property Label/font_sizes/font_size --value 20 --project-root "$tmp" >/dev/null &&
        \\grep -n '^\[' "$tmp/theme.tres" | tr '\n' ' ' | grep -q 'gd_resource.*sub_resource.*resource' &&
        \\./zig-out/bin/godot-cli resource compare-godot "$tmp/theme.tres" test_fixtures/project/resources/theme_godot_saved.tres --json | grep -q '"matches_godot_save":true' &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp/scenes/m.tscn" --root-name Main --root-type Node2D --project-root "$tmp" >/dev/null &&
        \\printf '{ "steps": [ { "recipe": "static_body_2d", "parent": "/root/Main", "name": "Ground", "size": "Vector2(640, 16)" } ] }' > "$tmp/g.json" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp/scenes/m.tscn" --intent "$tmp/g.json" --project-root "$tmp" --json | grep -q '"applied_count":3' &&
        \\grep -q 'type="StaticBody2D"' "$tmp/scenes/m.tscn" && grep -q '^size = Vector2(640, 16)$' "$tmp/scenes/m.tscn"
    });
    resource_authoring_smoke.setCwd(b.path("."));
    resource_authoring_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&resource_authoring_smoke.step);

    // project.godot as Godot writes it (blank line before and after each
    // section header) has to survive a settings edit byte for byte.
    const project_godot_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\cp test_fixtures/project/project_godot_saved.godot "$tmp/project.godot" &&
        \\./zig-out/bin/godot-cli project settings set --project-root "$tmp" --section application --key config/name --value PgRef >/dev/null &&
        \\cmp "$tmp/project.godot" test_fixtures/project/project_godot_saved.godot
    });
    project_godot_smoke.setCwd(b.path("."));
    project_godot_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_godot_smoke.step);

    // The catalog after a folder move, as the relink trial did it: a scene
    // godot-cli created (so no scene_uid), its manifest, and its script move
    // together; relink must find the scene beside the manifest, repoint the
    // manifest, and rewrite the script path inside the scene. Also: export
    // keeps the rules above the digest, and catalog add takes a relative path.
    const relink_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\printf 'config_version=5\n\n[application]\n\nconfig/name="Relink"\n' > "$tmp/project.godot" &&
        \\mkdir -p "$tmp/ui/button" && printf 'extends Button\nsignal tapped\n' > "$tmp/ui/button/button.gd" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp/ui/button/button.tscn" --root-name B --root-type Button --project-root "$tmp" >/dev/null &&
        \\printf '{ "ops": [ { "op": "assign_ext", "path": "/root/B", "property": "script", "type": "Script", "res_path": "res://ui/button/button.gd" } ] }' > "$tmp/p.json" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp/ui/button/button.tscn" --patch "$tmp/p.json" --project-root "$tmp" >/dev/null &&
        \\./zig-out/bin/godot-cli catalog add ui/button/button.tscn --id ui/button --summary "A button" --project-root "$tmp" --json | grep -q '"ok":true' &&
        \\printf '# Rules\n\nKeep me.\n' > "$tmp/AGENTS.md" &&
        \\./zig-out/bin/godot-cli catalog export --project-root "$tmp" --output AGENTS.md >/dev/null &&
        \\./zig-out/bin/godot-cli catalog export --project-root "$tmp" --output AGENTS.md >/dev/null &&
        \\grep -q 'Keep me' "$tmp/AGENTS.md" && [ "$(grep -c '^# Component Catalog' "$tmp/AGENTS.md")" = 1 ] &&
        \\mkdir -p "$tmp/components" && mv "$tmp/ui/button" "$tmp/components/button" && rmdir "$tmp/ui" &&
        \\./zig-out/bin/godot-cli catalog relink --project-root "$tmp" --json | grep -q '"status":"relinked"' &&
        \\grep -q 'res://components/button/button.tscn' "$tmp/components/button/button.manifest.json" &&
        \\grep -q 'path="res://components/button/button.gd"' "$tmp/components/button/button.tscn" &&
        \\./zig-out/bin/godot-cli catalog validate --project-root "$tmp" --json | grep -q '"valid":true'
    });
    relink_smoke.setCwd(b.path("."));
    relink_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&relink_smoke.step);

    // project move: the file, its .uid sidecar, every ext_resource path, and
    // the main-scene setting all move together.
    const project_move_smoke = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d) &&
        \\trap 'rm -rf "$tmp"' EXIT &&
        \\printf 'config_version=5\n\n[application]\n\nconfig/name="Move"\nrun/main_scene="res://scenes/a.tscn"\n' > "$tmp/project.godot" &&
        \\mkdir -p "$tmp/scripts" && printf 'extends Node\n' > "$tmp/scripts/p.gd" && printf 'uid://abc\n' > "$tmp/scripts/p.gd.uid" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp/scenes/a.tscn" --root-name A --root-type Node --project-root "$tmp" >/dev/null &&
        \\printf '{ "ops": [ { "op": "assign_ext", "path": "/root/A", "property": "script", "type": "Script", "res_path": "res://scripts/p.gd", "id_hint": "p" } ] }' > "$tmp/p.json" &&
        \\./zig-out/bin/godot-cli scene apply "$tmp/scenes/a.tscn" --patch "$tmp/p.json" --project-root "$tmp" >/dev/null &&
        \\./zig-out/bin/godot-cli project move --project-root "$tmp" --from scripts/p.gd --to scripts/hero/h.gd --json | grep -q '"references_retargeted":1' &&
        \\test -f "$tmp/scripts/hero/h.gd" && test -f "$tmp/scripts/hero/h.gd.uid" && ! test -e "$tmp/scripts/p.gd" &&
        \\grep -q 'path="res://scripts/hero/h.gd"' "$tmp/scenes/a.tscn" &&
        \\./zig-out/bin/godot-cli project move --project-root "$tmp" --from scripts/hero/h.gd --to scripts/hero/hero.gd --rename-ids --json | grep -q '"ids_renamed":1' &&
        \\grep -q 'id="Script_hero"' "$tmp/scenes/a.tscn" &&
        \\grep -q 'script = ExtResource("Script_hero")' "$tmp/scenes/a.tscn" &&
        \\! grep -q 'Script_p"' "$tmp/scenes/a.tscn" &&
        \\./zig-out/bin/godot-cli project move --project-root "$tmp" --from res://scenes/a.tscn --to res://levels/one.tscn --json | grep -q '"settings_updated":1' &&
        \\grep -q 'run/main_scene="res://levels/one.tscn"' "$tmp/project.godot" &&
        \\./zig-out/bin/godot-cli scene validate "$tmp/levels/one.tscn" --project-root "$tmp" --json | grep -q '"error_count":0' &&
        \\printf 'extends Node\nconst One = preload("res://levels/one.tscn")\nvar backup = "res://levels/one.tscn.bak"\nfunc go():\n\treturn load(\x27res://levels/one.tscn\x27)\n' > "$tmp/scripts/go.gd" &&
        \\./zig-out/bin/godot-cli scene new --output "$tmp/scenes/b.tscn" --root-name B --root-type Node --project-root "$tmp" >/dev/null &&
        \\./zig-out/bin/godot-cli scene set-property "$tmp/scenes/b.tscn" --node /root/B --property editor_description --value '"res://levels/one.tscn"' --project-root "$tmp" >/dev/null &&
        \\out=$(./zig-out/bin/godot-cli project move --project-root "$tmp" --from res://levels/one.tscn --to res://stages/first.tscn --dry-run --json) &&
        \\echo "$out" | grep -q '"script_references_retargeted":2' && echo "$out" | grep -q '"path_strings_retargeted":1' && grep -q 'levels/one.tscn")' "$tmp/scripts/go.gd" &&
        \\out=$(./zig-out/bin/godot-cli project move --project-root "$tmp" --from res://levels/one.tscn --to res://stages/first.tscn --json) &&
        \\echo "$out" | grep -q '"script_references_retargeted":2' && echo "$out" | grep -q '"path_strings_retargeted":1' &&
        \\grep -q '^const One = preload("res://stages/first.tscn")$' "$tmp/scripts/go.gd" &&
        \\grep -q "load('res://stages/first.tscn')" "$tmp/scripts/go.gd" &&
        \\grep -q '^var backup = "res://levels/one.tscn.bak"$' "$tmp/scripts/go.gd" &&
        \\grep -q '^editor_description = "res://stages/first.tscn"$' "$tmp/scenes/b.tscn" &&
        \\./zig-out/bin/godot-cli project validate --project-root "$tmp" --json | grep -q '"error_count":0' &&
        \\mkdir -p "$tmp/pack" && printf 'extends Node\n' > "$tmp/pack/a.gd" &&
        \\printf '[gd_scene format=3]\n\n[ext_resource type="Script" path="res://pack/a.gd" id="1_a"]\n\n[node name="A" type="Node"]\nscript = ExtResource("1_a")\n' > "$tmp/pack/a.tscn" &&
        \\out=$(./zig-out/bin/godot-cli project move --project-root "$tmp" --from res://pack --to res://kit --json) &&
        \\echo "$out" | grep -q '"changed_files":\[[^]]*kit/a.tscn"' && ! echo "$out" | grep -q '"changed_files":\[[^]]*pack/' &&
        \\grep -q 'path="res://kit/a.gd"' "$tmp/kit/a.tscn" &&
        \\printf 'extends Node\nconst A = preload("a.gd")\nconst Go = preload("../scripts/go.gd")\n' > "$tmp/kit/b.gd" &&
        \\./zig-out/bin/godot-cli project move --project-root "$tmp" --from res://kit/a.gd --to res://kit/core/a.gd --json | grep -q '"script_references_retargeted":1' &&
        \\grep -q '^const A = preload("res://kit/core/a.gd")$' "$tmp/kit/b.gd" && grep -q '^const Go = preload("../scripts/go.gd")$' "$tmp/kit/b.gd" &&
        \\./zig-out/bin/godot-cli project move --project-root "$tmp" --from res://kit/b.gd --to res://tools/b.gd --json | grep -q '"script_references_retargeted":1' &&
        \\grep -q '^const Go = preload("res://scripts/go.gd")$' "$tmp/tools/b.gd" &&
        \\./zig-out/bin/godot-cli project validate --project-root "$tmp" --json | grep -q '"error_count":0'
    });
    project_move_smoke.setCwd(b.path("."));
    project_move_smoke.step.dependOn(b.getInstallStep());
    test_step.dependOn(&project_move_smoke.step);

    // Generated CLI surface: the Markdown command reference, the man page, and
    // the shell completions all come from the CommandSpec tree, so they are
    // rebuilt by `zig build docs` and diffed by `zig build docs-check`.
    const docs_step = b.step("docs", "Regenerate command reference, man page, and shell completions");
    const docs_cmd = b.addSystemCommand(&.{
        "bash", "-ec",
        \\mkdir -p docs share/man/man1 share/completions &&
        \\./zig-out/bin/godot-cli reference --output docs/commands.md &&
        \\./zig-out/bin/godot-cli man --output share/man/man1/godot-cli.1 &&
        \\./zig-out/bin/godot-cli completions bash --output share/completions/godot-cli.bash &&
        \\./zig-out/bin/godot-cli completions zsh --output share/completions/_godot-cli &&
        \\./zig-out/bin/godot-cli completions fish --output share/completions/godot-cli.fish
    });
    docs_cmd.setCwd(b.path("."));
    docs_cmd.step.dependOn(b.getInstallStep());
    docs_step.dependOn(&docs_cmd.step);

    const docs_check_step = b.step("docs-check", "Fail if generated docs, man page, or completions are stale");
    const docs_check_cmd = b.addSystemCommand(&.{
        "bash", "-ec",
        \\tmp=$(mktemp -d)
        \\trap 'rm -rf "$tmp"' EXIT
        \\./zig-out/bin/godot-cli reference --output "$tmp/commands.md" >/dev/null
        \\./zig-out/bin/godot-cli man --output "$tmp/godot-cli.1" >/dev/null
        \\./zig-out/bin/godot-cli completions bash --output "$tmp/godot-cli.bash" >/dev/null
        \\./zig-out/bin/godot-cli completions zsh --output "$tmp/_godot-cli" >/dev/null
        \\./zig-out/bin/godot-cli completions fish --output "$tmp/godot-cli.fish" >/dev/null
        \\status=0
        \\for pair in \
        \\  "docs/commands.md $tmp/commands.md" \
        \\  "share/man/man1/godot-cli.1 $tmp/godot-cli.1" \
        \\  "share/completions/godot-cli.bash $tmp/godot-cli.bash" \
        \\  "share/completions/_godot-cli $tmp/_godot-cli" \
        \\  "share/completions/godot-cli.fish $tmp/godot-cli.fish"
        \\do
        \\  set -- $pair
        \\  if ! diff -u "$1" "$2"; then status=1; fi
        \\done
        \\if [ "$status" -ne 0 ]; then
        \\  echo "generated CLI docs are stale — run: zig build docs" >&2
        \\  exit 1
        \\fi
    });
    docs_check_cmd.setCwd(b.path("."));
    docs_check_cmd.step.dependOn(b.getInstallStep());
    docs_check_step.dependOn(&docs_check_cmd.step);

    // Just like flags, top level steps are also listed in the `--help` menu.
    //
    // The Zig build system is entirely implemented in userland, which means
    // that it cannot hook into private compiler APIs. All compilation work
    // orchestrated by the build system will result in other Zig compiler
    // subcommands being invoked with the right flags defined. You can observe
    // these invocations when one fails (or you pass a flag to increase
    // verbosity) to validate assumptions and diagnose problems.
    //
    // Lastly, the Zig build system is relatively simple and self-contained,
    // and reading its source code will allow you to master it.
}
