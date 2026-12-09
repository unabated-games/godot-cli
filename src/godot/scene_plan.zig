//! Expand high-level intent JSON into patch ops and preview plans (no write).

const std = @import("std");
const lex = @import("variant/lex.zig");
const error_details = @import("error_details.zig");
const scene_patch = @import("scene_patch.zig");
const document = @import("text_format/document.zig");

pub const Error = error{
    OutOfMemory,
    InvalidIntent,
    MissingIntentField,
    UnknownRecipe,
    InvalidInput,
} || scene_patch.Error;

pub const PlanOptions = struct {
    project_root: ?[]const u8 = null,
    io: ?std.Io = null,
    seed_path: []const u8 = "res://scene.tscn",
};

pub const StepPlan = struct {
    index: usize,
    recipe: []const u8,
    summary: []const u8,
    op_count: usize,

    pub fn deinit(self: *const StepPlan, allocator: std.mem.Allocator) void {
        allocator.free(self.recipe);
        allocator.free(self.summary);
    }
};

pub const PlanResult = struct {
    patch_json: []const u8,
    steps: []StepPlan,
    preview: ?scene_patch.ApplyResult = null,

    pub fn deinit(self: *PlanResult, allocator: std.mem.Allocator) void {
        allocator.free(self.patch_json);
        for (self.steps) |*step| step.deinit(allocator);
        allocator.free(self.steps);
        if (self.preview) |*preview| preview.deinit(allocator);
    }
};

pub fn planFromInput(
    allocator: std.mem.Allocator,
    input_json: []const u8,
    doc: ?*document.Document,
    options: PlanOptions,
) Error!PlanResult {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, input_json, .{}) catch {
        error_details.record(.{ .field = "intent", .hint = "the document is not valid JSON" });
        return error.InvalidIntent;
    };
    defer parsed.deinit();

    var ops_arena = std.heap.ArenaAllocator.init(allocator);
    defer ops_arena.deinit();
    const ops_alloc = ops_arena.allocator();

    const root = parsed.value;
    if (root != .object) return error.InvalidIntent;

    var step_plans: std.ArrayList(StepPlan) = .empty;
    errdefer {
        for (step_plans.items) |*step| step.deinit(allocator);
        step_plans.deinit(allocator);
    }

    var ops = std.json.Array.init(ops_alloc);

    if (root.object.get("ops")) |existing_ops| {
        if (existing_ops != .array) return error.InvalidIntent;
        for (existing_ops.array.items) |op| try ops.append(op);
        try step_plans.append(allocator, .{
            .index = 0,
            .recipe = try allocator.dupe(u8, "patch"),
            .summary = try allocator.print("passthrough patch ({d} op(s))", .{ops.items.len}),
            .op_count = ops.items.len,
        });
    } else if (root.object.get("steps")) |steps_value| {
        try expandIntentSteps(ops_alloc, steps_value, &ops, &step_plans, allocator);
    } else {
        return error.InvalidIntent;
    }

    const patch_json = try renderPatchJson(allocator, ops_alloc, ops);
    errdefer allocator.free(patch_json);

    var preview: ?scene_patch.ApplyResult = null;
    if (doc) |scene_doc| {
        preview = try scene_patch.applyPatchJson(allocator, scene_doc, patch_json, .{
            .seed_path = options.seed_path,
            .project_root = options.project_root,
            .io = options.io,
            .strict = true,
        });
    }

    return .{
        .patch_json = patch_json,
        .steps = try step_plans.toOwnedSlice(allocator),
        .preview = preview,
    };
}

fn expandIntentSteps(
    ops_alloc: std.mem.Allocator,
    steps_value: std.json.Value,
    ops: *std.json.Array,
    step_plans: *std.ArrayList(StepPlan),
    allocator: std.mem.Allocator,
) Error!void {
    if (steps_value != .array) return error.InvalidIntent;

    for (steps_value.array.items, 0..) |*step_value, index| {
        if (step_value.* != .object) return error.InvalidIntent;
        const step = step_value.object;

        if (step.get("op")) |_| {
            try ops.append(step_value.*);
            try step_plans.append(allocator, .{
                .index = index,
                .recipe = try allocator.dupe(u8, "op"),
                .summary = try allocator.print("direct op {s}", .{try requiredString(step, "op")}),
                .op_count = 1,
            });
            continue;
        }

        const recipe = try requiredString(step, "recipe");
        const before = ops.items.len;
        error_details.setCurrentOp(recipe);
        checkStepFields(recipe, step) catch |err| {
            error_details.noteStep(index);
            return err;
        };
        expandRecipe(ops_alloc, recipe, step, ops) catch |err| {
            error_details.noteStep(index);
            return err;
        };
        const added = ops.items.len - before;

        try step_plans.append(allocator, .{
            .index = index,
            .recipe = try allocator.dupe(u8, recipe),
            .summary = try recipeSummary(allocator, recipe, step, added),
            .op_count = added,
        });
    }
}

fn expandRecipe(ops_alloc: std.mem.Allocator, recipe: []const u8, step: std.json.ObjectMap, ops: *std.json.Array) Error!void {
    if (std.mem.eql(u8, recipe, "add_node")) {
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", try requiredString(step, "parent") },
            .{ "name", try requiredString(step, "name") },
            .{ "type", try requiredString(step, "type") },
        }));
        if (step.get("properties")) |props| {
            const last = &ops.items[ops.items.len - 1];
            if (readBool(step.get("unique_name")) orelse false) {
                // Trial 9 lost `%Score`: the user's properties replaced the
                // synthesised unique_name_in_owner instead of joining it.
                var merged: std.json.ObjectMap = .{};
                if (props == .object) {
                    var it = props.object.iterator();
                    while (it.next()) |entry| try merged.put(ops_alloc, entry.key_ptr.*, entry.value_ptr.*);
                }
                try merged.put(ops_alloc, "unique_name_in_owner", .{ .bool = true });
                try last.object.put(ops_alloc, "properties", .{ .object = merged });
            } else {
                try last.object.put(ops_alloc, "properties", props);
            }
        } else if (readBool(step.get("unique_name")) orelse false) {
            var props: std.json.ObjectMap = .{};
            try props.put(ops_alloc, "unique_name_in_owner", .{ .bool = true });
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", .{ .object = props });
        }
        // Trial 48 reached for `script` here first, then needed a separate
        // assign_ext step, as player_2d already takes one.
        if (step.get("script")) |script_value| {
            if (script_value != .string) return error.InvalidIntent;
            const node_path = try ops_alloc.print("{s}/{s}", .{ try requiredString(step, "parent"), try requiredString(step, "name") });
            const script_hint = try defaultExtHint(ops_alloc, script_value.string, "script");
            defer ops_alloc.free(script_hint);
            try appendAssignExt(ops_alloc, ops, node_path, "script", "Script", script_value.string, script_hint);
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "connect")) {
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "connection_add" },
            .{ "from", try requiredString(step, "from") },
            .{ "signal", try requiredString(step, "signal") },
            .{ "to", try requiredString(step, "to") },
            .{ "method", try requiredString(step, "method") },
        }));
        const last = &ops.items[ops.items.len - 1];
        for ([_][]const u8{ "deferred", "one_shot", "binds", "unbinds" }) |key| {
            if (step.get(key)) |value| try last.object.put(ops_alloc, key, value);
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "instance_catalog")) {
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "instance_add" },
            .{ "parent", try requiredString(step, "parent") },
            .{ "name", try requiredString(step, "name") },
            .{ "catalog_id", try requiredString(step, "catalog_id") },
        }));
        if (readBool(step.get("editable")) orelse false) {
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "editable", .{ .bool = true });
        }
        if (step.get("properties")) |props| {
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", props);
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "instance_scene")) {
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "instance_add" },
            .{ "parent", try requiredString(step, "parent") },
            .{ "name", try requiredString(step, "name") },
            .{ "scene", try requiredString(step, "scene") },
        }));
        if (readBool(step.get("editable")) orelse false) {
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "editable", .{ .bool = true });
        }
        if (step.get("properties")) |props| {
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", props);
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "node_set")) {
        // The op takes a properties object, so the recipe does too: trial 29
        // wrote the object form first, as trials 21 and 23 did for the op.
        if (step.get("properties")) |props| {
            const path = try requiredString(step, "path");
            var op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_set" },
                .{ "path", path },
            });
            try op.object.put(ops_alloc, "properties", props);
            if (readBool(step.get("editable"))) |editable| try op.object.put(ops_alloc, "editable", .{ .bool = editable });
            try ops.append(op);
            return;
        }
        const property = try requiredString(step, "property");
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_set" },
            .{ "path", try requiredString(step, "path") },
            .{ "property", property },
            .{ "value", try scalarText(ops_alloc, step, "value", property) },
        }));
        if (readBool(step.get("editable"))) |editable| try ops.items[ops.items.len - 1].object.put(ops_alloc, "editable", .{ .bool = editable });
        return;
    }

    if (std.mem.eql(u8, recipe, "assign_ext")) {
        const node_path = try requiredString(step, "path");
        const property = try requiredString(step, "property");
        const res_path = if (step.get("res_path")) |v| blk: {
            if (v != .string) return error.InvalidIntent;
            break :blk v.string;
        } else if (step.get("resource_path")) |v| blk: {
            if (v != .string) return error.InvalidIntent;
            break :blk v.string;
        } else {
            error_details.record(.{ .field = "res_path", .hint = "the res:// path of the file to reference, e.g. res://scripts/player.gd" });
            return error.MissingIntentField;
        };
        const ext_type = if (step.get("ext_type") orelse step.get("type")) |v| blk: {
            if (v != .string) return error.InvalidIntent;
            break :blk v.string;
        } else inferExtType(res_path) orelse {
            error_details.record(.{ .field = "ext_type", .value = res_path, .hint = "no class is known for this extension; give ext_type, the resource class Godot expects (Script, Texture2D, PackedScene, AudioStream, or a .tres class such as StyleBoxFlat)" });
            return error.MissingIntentField;
        };
        const id_hint = if (step.get("id_hint")) |v| blk: {
            if (v != .string) return error.InvalidIntent;
            break :blk v.string;
        } else try defaultExtHint(ops_alloc, res_path, property);
        defer if (step.get("id_hint") == null) ops_alloc.free(id_hint);

        try appendAssignExt(ops_alloc, ops, node_path, property, ext_type, res_path, id_hint);
        return;
    }

    if (std.mem.eql(u8, recipe, "instance_override") or std.mem.eql(u8, recipe, "instance_set")) {
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "instance_override" },
            .{ "path", try requiredString(step, "path") },
            .{ "property", try requiredString(step, "property") },
            .{ "value", try scalarText(ops_alloc, step, "value", try requiredString(step, "property")) },
        }));
        const last = &ops.items[ops.items.len - 1];
        if (step.get("child")) |child_value| {
            if (child_value != .string) return error.InvalidIntent;
            try last.object.put(ops_alloc, "child", child_value);
        }
        if (step.get("type")) |type_value| {
            if (type_value != .string) return error.InvalidIntent;
            try last.object.put(ops_alloc, "type", type_value);
        }
        try last.object.put(ops_alloc, "editable", .{ .bool = readBool(step.get("editable")) orelse true });
        return;
    }

    if (std.mem.eql(u8, recipe, "catalog_button")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        const catalog_id = try requiredString(step, "catalog_id");
        const instance_path = try ops_alloc.print("{s}/{s}", .{ parent, name });

        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "instance_add" },
            .{ "parent", parent },
            .{ "name", name },
            .{ "catalog_id", catalog_id },
        }));
        {
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "editable", .{ .bool = readBool(step.get("editable")) orelse true });
        }

        const label_text = blk: {
            if (step.get("label")) |label_value| {
                if (label_value != .string) return error.InvalidIntent;
                break :blk label_value.string;
            }
            if (step.get("label_text")) |label_value| {
                if (label_value != .string) return error.InvalidIntent;
                break :blk label_value.string;
            }
            break :blk null;
        };

        if (label_text) |text| {
            const child_name = if (step.get("child")) |child_value| blk: {
                if (child_value != .string) return error.InvalidIntent;
                break :blk child_value.string;
            } else "Label";
            const child_type = if (step.get("child_type")) |type_value| blk: {
                if (type_value != .string) return error.InvalidIntent;
                break :blk type_value.string;
            } else if (step.get("type")) |type_value| blk: {
                if (type_value != .string) return error.InvalidIntent;
                break :blk type_value.string;
            } else "Label";

            const quoted = try ops_alloc.print("\"{s}\"", .{text});
            try ops.append(try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "instance_override" },
                .{ "path", instance_path },
                .{ "child", child_name },
                .{ "type", child_type },
                .{ "property", "text" },
                .{ "value", quoted },
            }));
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "editable", .{ .bool = readBool(step.get("editable")) orelse true });
        }
        return;
    }

    // A platform or floor: StaticBody2D with a rectangle collision and an
    // optional sprite. The 2D trial had to build this from raw ops.
    if (std.mem.eql(u8, recipe, "static_body_2d")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        const body_path = try ops_alloc.print("{s}/{s}", .{ parent, name });
        const shape_hint = try shapeIdHint(ops_alloc, step, name);
        defer ops_alloc.free(shape_hint);
        const shape_ref = try ops_alloc.print("SubResource(\"RectangleShape2D_{s}\")", .{shape_hint});
        defer ops_alloc.free(shape_ref);
        const size = if (step.get("size")) |v| (if (v == .string) v.string else return error.InvalidIntent) else "Vector2(64, 16)";

        {
            var body_props: std.json.ObjectMap = .{};
            if (step.get("position")) |pos_value| {
                if (pos_value != .string) return error.InvalidIntent;
                try body_props.put(ops_alloc, "position", .{ .string = try ops_alloc.dupe(u8, pos_value.string) });
            }
            var body_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", parent },
                .{ "name", name },
                .{ "type", "StaticBody2D" },
            });
            if (body_props.count() > 0) try body_op.object.put(ops_alloc, "properties", .{ .object = body_props });
            try ops.append(body_op);
        }
        {
            var props: std.json.ObjectMap = .{};
            try props.put(ops_alloc, "size", .{ .string = try ops_alloc.dupe(u8, size) });
            var sub_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "sub_add" },
                .{ "type", "RectangleShape2D" },
                .{ "id_hint", shape_hint },
            });
            try sub_op.object.put(ops_alloc, "properties", .{ .object = props });
            try ops.append(sub_op);
        }
        {
            var props: std.json.ObjectMap = .{};
            try props.put(ops_alloc, "shape", .{ .string = try ops_alloc.dupe(u8, shape_ref) });
            var op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", body_path },
                .{ "name", "Collision" },
                .{ "type", "CollisionShape2D" },
            });
            try op.object.put(ops_alloc, "properties", .{ .object = props });
            try ops.append(op);
        }
        if (step.get("texture")) |tex| {
            if (tex != .string) return error.InvalidIntent;
            var sprite_props: std.json.ObjectMap = .{};
            try sprite_props.put(ops_alloc, "region_enabled", .{ .bool = true });
            try sprite_props.put(ops_alloc, "region_rect", .{ .string = try ops_alloc.print("Rect2(0, 0, {s})", .{std.mem.trim(u8, size[std.mem.indexOfScalar(u8, size, '(').? + 1 .. size.len - 1], " ")}) });
            try sprite_props.put(ops_alloc, "texture_repeat", .{ .integer = 2 });
            var sprite_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", body_path },
                .{ "name", "Sprite" },
                .{ "type", "Sprite2D" },
            });
            try sprite_op.object.put(ops_alloc, "properties", .{ .object = sprite_props });
            try ops.append(sprite_op);
            const sprite_path = try ops_alloc.print("{s}/Sprite", .{body_path});
            try appendAssignExt(ops_alloc, ops, sprite_path, "texture", "Texture2D", tex.string, try defaultExtHint(ops_alloc, tex.string, "texture"));
        }
        // A filled polygon the size of the collision rectangle, so a wall or
        // floor is visible without a texture. Trial 12's walls were
        // collision-only, and with a following camera the player looked stuck.
        if (step.get("color")) |color_value| {
            if (color_value != .string) return error.InvalidIntent;
            const inner = std.mem.trim(u8, size[(std.mem.indexOfScalar(u8, size, '(') orelse return error.InvalidIntent) + 1 .. size.len - 1], " ");
            const comma = std.mem.indexOfScalar(u8, inner, ',') orelse return error.InvalidIntent;
            const w = std.fmt.parseFloat(f64, std.mem.trim(u8, inner[0..comma], " ")) catch return error.InvalidIntent;
            const h = std.fmt.parseFloat(f64, std.mem.trim(u8, inner[comma + 1 ..], " ")) catch return error.InvalidIntent;
            var fill_props: std.json.ObjectMap = .{};
            try fill_props.put(ops_alloc, "polygon", .{ .string = try ops_alloc.print("PackedVector2Array({d}, {d}, {d}, {d}, {d}, {d}, {d}, {d})", .{ -w / 2, -h / 2, w / 2, -h / 2, w / 2, h / 2, -w / 2, h / 2 }) });
            try fill_props.put(ops_alloc, "color", .{ .string = try ops_alloc.dupe(u8, color_value.string) });
            var fill_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", body_path },
                .{ "name", "Fill" },
                .{ "type", "Polygon2D" },
            });
            try fill_op.object.put(ops_alloc, "properties", .{ .object = fill_props });
            try ops.append(fill_op);
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "player_2d")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        const player_path = try ops_alloc.print("{s}/{s}", .{ parent, name });
        const shape_hint = try shapeIdHint(ops_alloc, step, name);
        defer ops_alloc.free(shape_hint);
        const shape_ref = try ops_alloc.print("SubResource(\"CapsuleShape2D_{s}\")", .{shape_hint});
        defer ops_alloc.free(shape_ref);

        {
            var body_props: std.json.ObjectMap = .{};
            if (step.get("position")) |pos_value| {
                if (pos_value != .string) return error.InvalidIntent;
                try body_props.put(ops_alloc, "position", .{ .string = try ops_alloc.dupe(u8, pos_value.string) });
            }
            var body_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", parent },
                .{ "name", name },
                .{ "type", "CharacterBody2D" },
            });
            if (body_props.count() > 0) {
                try body_op.object.put(ops_alloc, "properties", .{ .object = body_props });
            }
            try ops.append(body_op);
        }

        {
            var props: std.json.ObjectMap = .{};
            try props.put(ops_alloc, "radius", .{ .float = readFloat(step.get("radius")) orelse 8.0 });
            var sub_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "sub_add" },
                .{ "type", "CapsuleShape2D" },
                .{ "id_hint", shape_hint },
            });
            try sub_op.object.put(ops_alloc, "properties", .{ .object = props });
            try ops.append(sub_op);
        }

        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", player_path },
            .{ "name", "Collision" },
            .{ "type", "CollisionShape2D" },
        }));
        {
            var props: std.json.ObjectMap = .{};
            try props.put(ops_alloc, "shape", .{ .string = try ops_alloc.dupe(u8, shape_ref) });
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", .{ .object = props });
        }

        if (readBool(step.get("sprite")) orelse true) {
            const sprite_path = try ops_alloc.print("{s}/Sprite", .{player_path});
            var sprite_props: std.json.ObjectMap = .{};
            if (step.get("modulate")) |mod_value| {
                if (mod_value != .string) return error.InvalidIntent;
                try sprite_props.put(ops_alloc, "modulate", .{ .string = try ops_alloc.dupe(u8, mod_value.string) });
            }
            var sprite_op = try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", player_path },
                .{ "name", "Sprite" },
                .{ "type", "Sprite2D" },
            });
            if (sprite_props.count() > 0) {
                try sprite_op.object.put(ops_alloc, "properties", .{ .object = sprite_props });
            }
            try ops.append(sprite_op);
            if (texturePathFromStep(step)) |texture_path| {
                const tex_hint = try defaultExtHint(ops_alloc, texture_path, "texture");
                defer ops_alloc.free(tex_hint);
                try appendAssignExt(ops_alloc, ops, sprite_path, "texture", "Texture2D", texture_path, tex_hint);
            }
        }

        if (step.get("script")) |script_value| {
            if (script_value != .string) return error.InvalidIntent;
            const script_hint = try defaultExtHint(ops_alloc, script_value.string, "script");
            defer ops_alloc.free(script_hint);
            try appendAssignExt(ops_alloc, ops, player_path, "script", "Script", script_value.string, script_hint);
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "tilemap_layer")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        var attach_parent = parent;

        if (readBool(step.get("with_tilemap")) orelse false) {
            const tilemap_name = if (step.get("tilemap_name")) |n| blk: {
                if (n != .string) return error.InvalidIntent;
                break :blk n.string;
            } else "TileMap";
            try ops.append(try makeOpObject(ops_alloc, &[_]Field{
                .{ "op", "node_add" },
                .{ "parent", parent },
                .{ "name", tilemap_name },
                .{ "type", "TileMap" },
            }));
            attach_parent = try ops_alloc.print("{s}/{s}", .{ parent, tilemap_name });
        }

        if (step.get("tileset")) |tileset_val| {
            if (tileset_val == .string) {
                try ops.append(try makeOpObject(ops_alloc, &[_]Field{
                    .{ "op", "ext_add" },
                    .{ "type", "TileSet" },
                    .{ "path", tileset_val.string },
                    .{ "id_hint", "tileset" },
                }));
            }
        }

        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", attach_parent },
            .{ "name", name },
            .{ "type", "TileMapLayer" },
        }));

        if (step.get("tileset")) |tileset_val| {
            if (tileset_val == .string) {
                var props: std.json.ObjectMap = .{};
                try props.put(ops_alloc, "tile_set", .{ .string = try ops_alloc.dupe(u8, "ExtResource(\"TileSet_tileset\")") });
                const last = &ops.items[ops.items.len - 1];
                try last.object.put(ops_alloc, "properties", .{ .object = props });
            }
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "audio_player")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        const node_type = if (step.get("spatial")) |spatial| blk: {
            if (spatial != .string) return error.InvalidIntent;
            if (std.mem.eql(u8, spatial.string, "3d")) break :blk "AudioStreamPlayer3D";
            break :blk "AudioStreamPlayer2D";
        } else "AudioStreamPlayer2D";

        if (step.get("stream")) |stream_val| {
            if (stream_val == .string) {
                try ops.append(try makeOpObject(ops_alloc, &[_]Field{
                    .{ "op", "ext_add" },
                    .{ "type", "AudioStream" },
                    .{ "path", stream_val.string },
                    .{ "id_hint", "stream" },
                }));
            }
        }

        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", parent },
            .{ "name", name },
            .{ "type", node_type },
        }));

        var props: std.json.ObjectMap = .{};
        var has_props = false;

        if (step.get("stream")) |stream_val| {
            if (stream_val == .string) {
                try props.put(ops_alloc, "stream", .{ .string = try ops_alloc.dupe(u8, "ExtResource(\"AudioStream_stream\")") });
                has_props = true;
            }
        }
        if (readBool(step.get("autoplay")) orelse false) {
            try props.put(ops_alloc, "autoplay", .{ .bool = true });
            has_props = true;
        }
        if (readFloat(step.get("volume_db"))) |volume| {
            try props.put(ops_alloc, "volume_db", .{ .float = volume });
            has_props = true;
        }
        if (has_props) {
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", .{ .object = props });
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "camera_3d")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", parent },
            .{ "name", name },
            .{ "type", "Camera3D" },
        }));
        var props: std.json.ObjectMap = .{};
        try props.put(ops_alloc, "transform", .{ .string = try placementTransform(ops_alloc, recipe, step) });
        if (readBool(step.get("current"))) |current| try props.put(ops_alloc, "current", .{ .bool = current });
        if (readFloat(step.get("fov"))) |fov| try props.put(ops_alloc, "fov", .{ .float = fov });
        const last = &ops.items[ops.items.len - 1];
        try last.object.put(ops_alloc, "properties", .{ .object = props });
        return;
    }

    if (std.mem.eql(u8, recipe, "place_3d")) {
        const path = try requiredString(step, "path");
        var op: std.json.ObjectMap = .{};
        try op.put(ops_alloc, "op", .{ .string = "node_set" });
        try op.put(ops_alloc, "path", .{ .string = try ops_alloc.dupe(u8, path) });
        try op.put(ops_alloc, "property", .{ .string = "transform" });
        try op.put(ops_alloc, "value", .{ .string = try placementTransform(ops_alloc, recipe, step) });
        try ops.append(.{ .object = op });
        return;
    }

    if (std.mem.eql(u8, recipe, "camera_2d")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");

        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", parent },
            .{ "name", name },
            .{ "type", "Camera2D" },
        }));

        if (readFloat(step.get("zoom")) != null or readBool(step.get("enabled")) == false or step.get("position") != null) {
            var props: std.json.ObjectMap = .{};
            if (step.get("position")) |pos_value| {
                if (pos_value != .string) return error.InvalidIntent;
                try props.put(ops_alloc, "position", .{ .string = try ops_alloc.dupe(u8, pos_value.string) });
            }
            if (readFloat(step.get("zoom"))) |zoom| {
                const zoom_text = try ops_alloc.print("Vector2({d}, {d})", .{ zoom, zoom });
                try props.put(ops_alloc, "zoom", .{ .string = zoom_text });
            }
            if (readBool(step.get("enabled")) == false) {
                try props.put(ops_alloc, "enabled", .{ .bool = false });
            }
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", .{ .object = props });
        }
        return;
    }

    if (std.mem.eql(u8, recipe, "ui_panel")) {
        const parent = try requiredString(step, "parent");
        const name = try requiredString(step, "name");
        const panel_path = try ops_alloc.print("{s}/{s}", .{ parent, name });

        try ops.append(try makeOpObject(ops_alloc, &[_]Field{
            .{ "op", "node_add" },
            .{ "parent", parent },
            .{ "name", name },
            .{ "type", "PanelContainer" },
        }));

        if (readBool(step.get("full_rect")) orelse false) {
            var props: std.json.ObjectMap = .{};
            try props.put(ops_alloc, "anchors_preset", .{ .integer = 15 });
            const last = &ops.items[ops.items.len - 1];
            try last.object.put(ops_alloc, "properties", .{ .object = props });
        }

        if (step.get("title")) |title_val| {
            if (title_val == .string) {
                try ops.append(try makeOpObject(ops_alloc, &[_]Field{
                    .{ "op", "node_add" },
                    .{ "parent", panel_path },
                    .{ "name", "Title" },
                    .{ "type", "Label" },
                }));
                var props: std.json.ObjectMap = .{};
                try props.put(ops_alloc, "text", .{ .string = try ops_alloc.dupe(u8, title_val.string) });
                const last = &ops.items[ops.items.len - 1];
                try last.object.put(ops_alloc, "properties", .{ .object = props });
            }
        }
        return;
    }

    error_details.record(.{
        .op = recipe,
        .field = "recipe",
        .value = recipe,
        .hint = "unknown recipe; known: " ++ recipe_names_text,
    });
    return error.UnknownRecipe;
}

/// A field the recipe does not take is a typo, and dropping it silently costs
/// a run: trial 20's `"id"` for `"id_hint"` wrote a dangling ExtResource.
/// The table above is the reference `scene recipes` prints, so it has to name
/// every field the expander reads.
fn checkStepFields(recipe_name: []const u8, step: std.json.ObjectMap) Error!void {
    const canonical = if (std.mem.eql(u8, recipe_name, "instance_set")) "instance_override" else recipe_name;
    const recipe = for (recipes) |row| {
        if (std.mem.eql(u8, row.name, canonical)) break row;
    } else return; // An unknown recipe reports itself in expandRecipe.

    var it = step.iterator();
    keys: while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.eql(u8, key, "recipe")) continue;
        for (recipe.required) |field| {
            if (std.mem.eql(u8, key, field)) continue :keys;
        }
        for (recipe.optional) |field| {
            if (std.mem.eql(u8, key, field)) continue :keys;
        }
        error_details.record(.{
            .op = recipe_name,
            .field = key,
            .hint = "not a field of this recipe; scene recipes lists every recipe's required and optional fields",
        });
        return error.InvalidIntent;
    }
}

pub const Recipe = struct {
    name: []const u8,
    summary: []const u8,
    required: []const []const u8,
    optional: []const []const u8,
};

/// What each recipe takes. `scene recipes` prints this as JSON and the MCP
/// server serves it as godot-cli://docs/recipes; a test checks the names
/// against `recipe_names` and the expander.
pub const recipes = [_]Recipe{
    .{ .name = "add_node", .summary = "One node of any type under a parent, with optional properties", .required = &.{ "parent", "name", "type" }, .optional = &.{ "properties", "unique_name", "script" } },
    .{ .name = "node_set", .summary = "Set a property on an existing node, or several with a properties object; a path into an instance writes an override and marks the instance editable, which editable: false declines", .required = &.{"path"}, .optional = &.{ "property", "value", "properties", "editable" } },
    .{ .name = "assign_ext", .summary = "Register an external file and point a node property at it; ext_type is the resource class Godot expects and is inferred for .gd, .tscn, images, audio, and fonts; a .tres needs it given (StyleBoxFlat, Theme, ...)", .required = &.{ "path", "property", "res_path" }, .optional = &.{ "ext_type", "id_hint", "type", "resource_path" } },
    .{ .name = "connect", .summary = "A [connection] section: signal from one node to a method on another", .required = &.{ "from", "signal", "to", "method" }, .optional = &.{ "deferred", "one_shot", "binds", "unbinds" } },
    .{ .name = "instance_catalog", .summary = "Instance a project catalog entry by id", .required = &.{ "parent", "name", "catalog_id" }, .optional = &.{ "properties", "editable" } },
    .{ .name = "instance_scene", .summary = "Instance a scene by res:// path", .required = &.{ "parent", "name", "scene" }, .optional = &.{ "properties", "editable" } },
    .{ .name = "instance_override", .summary = "Override a property on an instanced scene's root, or on a node inside it named by child, which marks the instance editable as the editor needs to show the node; editable: false leaves it unmarked (the game loads the override, a save in the editor drops it)", .required = &.{ "path", "property", "value" }, .optional = &.{ "child", "type", "editable" } },
    .{ .name = "catalog_button", .summary = "Instance a catalog button and set its label", .required = &.{ "parent", "name", "catalog_id" }, .optional = &.{ "label", "label_text", "child", "child_type", "type", "editable" } },
    .{ .name = "player_2d", .summary = "CharacterBody2D with capsule collision, optional sprite, script, and position", .required = &.{ "parent", "name" }, .optional = &.{ "position", "radius", "texture", "sprite_texture", "texture_path", "script", "modulate", "sprite", "shape_id_hint" } },
    .{ .name = "static_body_2d", .summary = "StaticBody2D with a rectangle collision centred on position, size as Vector2(w, h); texture tiles a sprite, color draws a filled polygon so the body is visible", .required = &.{ "parent", "name" }, .optional = &.{ "position", "size", "texture", "color", "shape_id_hint" } },
    .{ .name = "camera_2d", .summary = "Camera2D; under the player it follows, under the root it sits at position (the origin unless given)", .required = &.{ "parent", "name" }, .optional = &.{ "position", "zoom", "enabled" } },
    .{ .name = "camera_3d", .summary = "Camera3D at position (the origin unless given) facing look_at, each a point as [x, y, z] or \"Vector3(x, y, z)\"; rotation_degrees turns it by angles in place of look_at, and scale stretches it; the transform is written the way the editor writes it", .required = &.{ "parent", "name" }, .optional = &.{ "position", "look_at", "rotation_degrees", "scale", "current", "fov" } },
    .{ .name = "place_3d", .summary = "Set an existing 3D node's transform: at position, and facing look_at when given (its -Z toward the point, as Node3D.look_at turns it), or turned by rotation_degrees, and stretched by scale, each as [x, y, z]", .required = &.{"path"}, .optional = &.{ "position", "look_at", "rotation_degrees", "scale" } },
    .{ .name = "ui_panel", .summary = "Panel with an optional title label", .required = &.{ "parent", "name" }, .optional = &.{ "title", "full_rect" } },
    .{ .name = "tilemap_layer", .summary = "TileMapLayer with an optional tileset", .required = &.{ "parent", "name" }, .optional = &.{ "tileset", "with_tilemap", "tilemap_name" } },
    .{ .name = "audio_player", .summary = "AudioStreamPlayer (or 2D with spatial) with optional stream", .required = &.{ "parent", "name" }, .optional = &.{ "stream", "autoplay", "volume_db", "spatial" } },
};

/// A short reference for agents: one line per recipe.
pub fn recipesReference(allocator: std.mem.Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    const w = &out.writer;
    try w.writeAll("# Intent recipes\n\nAn intent is {\"steps\": [{\"recipe\": \"<name>\", ...fields}]}. Property values inside a properties object: numbers and booleans are JSON, a string carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a JSON number is written as given (8 stays 8; write 8.0 for a float property).\n\n");
    for (recipes) |recipe| {
        try w.print("- `{s}`: {s}. Required: ", .{ recipe.name, recipe.summary });
        for (recipe.required, 0..) |field, i| try w.print("{s}`{s}`", .{ if (i == 0) "" else ", ", field });
        if (recipe.optional.len != 0) {
            try w.writeAll(". Optional: ");
            for (recipe.optional, 0..) |field, i| try w.print("{s}`{s}`", .{ if (i == 0) "" else ", ", field });
        }
        try w.writeAll("\n");
    }
    return out.toOwnedSlice();
}

pub fn recipesJson(allocator: std.mem.Allocator) !std.json.Value {
    var list: std.json.Array = .init(allocator);
    for (recipes) |recipe| {
        var row: std.json.ObjectMap = .{};
        try row.put(allocator, "name", .{ .string = recipe.name });
        try row.put(allocator, "summary", .{ .string = recipe.summary });
        var req: std.json.Array = .init(allocator);
        for (recipe.required) |f| try req.append(.{ .string = f });
        try row.put(allocator, "required", .{ .array = req });
        var opt: std.json.Array = .init(allocator);
        for (recipe.optional) |f| try opt.append(.{ .string = f });
        try row.put(allocator, "optional", .{ .array = opt });
        try list.append(.{ .object = row });
    }
    return .{ .array = list };
}

test "the recipe table and the name list agree" {
    try std.testing.expectEqual(recipe_names.len, recipes.len);
    for (recipes, recipe_names) |recipe, name| try std.testing.expectEqualStrings(name, recipe.name);
}

/// Every recipe `expandRecipe` accepts, in the order the docs list them. The
/// command descriptions repeat this list; a test keeps the two in step.
pub const recipe_names = [_][]const u8{ "add_node", "node_set", "assign_ext", "connect", "instance_catalog", "instance_scene", "instance_override", "catalog_button", "player_2d", "static_body_2d", "camera_2d", "camera_3d", "place_3d", "ui_panel", "tilemap_layer", "audio_player" };
pub const recipe_names_text = "add_node, node_set, assign_ext, connect, instance_catalog, instance_scene, instance_override, catalog_button, player_2d, static_body_2d, camera_2d, camera_3d, place_3d, ui_panel, tilemap_layer, audio_player";

test "every listed recipe is one expandRecipe accepts" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (recipe_names) |name| {
        var ops: std.json.Array = .init(arena);
        const step: std.json.ObjectMap = .{};
        // A recipe with no fields fails on a missing field, never on its name.
        expandRecipe(arena, name, step, &ops) catch |err| {
            try std.testing.expect(err != error.UnknownRecipe);
        };
    }
    var ops: std.json.Array = .init(arena);
    try std.testing.expectError(error.UnknownRecipe, expandRecipe(arena, "teleport", .{}, &ops));
}

/// `Transform3D(...)` text for a node at `position` (the origin when absent),
/// turned to face `look_at` when given, the way `Node3D.look_at` turns it:
/// -Z toward the target, +Y up (`Basis::looking_at`). Godot writes the basis
/// row by row, then the origin. Trial 35 worked a camera's matrix out by hand;
/// each number is rounded to six places, as that hand-written camera was, and
/// a Godot re-save of it wrote the same text back.
fn placementTransform(allocator: std.mem.Allocator, recipe: []const u8, step: std.json.ObjectMap) Error![]const u8 {
    const position = (try readVec3(recipe, step, "position")) orelse [3]f64{ 0, 0, 0 };
    var rows = [3][3]f64{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    if (try readVec3(recipe, step, "look_at")) |target| {
        const dir = [3]f64{ target[0] - position[0], target[1] - position[1], target[2] - position[2] };
        if (vecLength(dir) < 1e-9) {
            error_details.record(.{ .op = recipe, .field = "look_at", .hint = "look_at is the node's own position; give a point elsewhere" });
            return error.InvalidIntent;
        }
        const z = vecScale(dir, -1.0 / vecLength(dir));
        var x = vecCross(.{ 0, 1, 0 }, z);
        if (vecLength(x) < 1e-6) {
            error_details.record(.{ .op = recipe, .field = "look_at", .hint = "look_at is straight above or below the node, so which way is up is undefined; move one of them sideways a little" });
            return error.InvalidIntent;
        }
        x = vecScale(x, 1.0 / vecLength(x));
        const y = vecCross(z, x);
        for (0..3) |i| rows[i] = .{ x[i], y[i], z[i] };
    }
    // A turn given as angles, in the order a node's own rotation uses: about
    // Y, then X, then Z (`Basis::set_euler`, EULER_ORDER_YXZ).
    if (try readVec3(recipe, step, "rotation_degrees")) |degrees| {
        if (step.get("look_at") != null) {
            error_details.record(.{ .op = recipe, .field = "rotation_degrees", .hint = "give look_at or rotation_degrees, not both: each sets the way the node faces" });
            return error.InvalidIntent;
        }
        const ax = std.math.degreesToRadians(degrees[0]);
        const ay = std.math.degreesToRadians(degrees[1]);
        const az = std.math.degreesToRadians(degrees[2]);
        const cx = @cos(ax);
        const sx = @sin(ax);
        const cy = @cos(ay);
        const sy = @sin(ay);
        const cz = @cos(az);
        const sz = @sin(az);
        rows = .{
            .{ cy * cz + sy * sx * sz, -cy * sz + sy * sx * cz, sy * cx },
            .{ cx * sz, cx * cz, -sx },
            .{ -sy * cz + cy * sx * sz, sy * sz + cy * sx * cz, cy * cx },
        };
    }
    // A scale stretches the node's own axes, which are the columns.
    if (try readVec3(recipe, step, "scale")) |scale| {
        for (0..3) |i| {
            for (0..3) |j| rows[i][j] *= scale[j];
        }
    }
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    out.writer.writeAll("Transform3D(") catch return error.OutOfMemory;
    var first = true;
    for (rows) |row| for (row) |value| {
        try writeComponent(allocator, &out.writer, value, first);
        first = false;
    };
    for (position) |value| try writeComponent(allocator, &out.writer, value, false);
    out.writer.writeAll(")") catch return error.OutOfMemory;
    return out.toOwnedSlice() catch return error.OutOfMemory;
}

fn writeComponent(allocator: std.mem.Allocator, w: *std.Io.Writer, value: f64, first: bool) Error!void {
    var rounded = @round(value * 1e6) / 1e6;
    if (rounded == 0) rounded = 0; // no -0
    const text = lex.formatGodotFloat(allocator, rounded) catch return error.OutOfMemory;
    defer allocator.free(text);
    if (!first) w.writeAll(", ") catch return error.OutOfMemory;
    w.writeAll(text) catch return error.OutOfMemory;
}

/// A point as `[x, y, z]` or as `"Vector3(x, y, z)"`; null when the field is absent.
fn readVec3(recipe: []const u8, step: std.json.ObjectMap, key: []const u8) Error!?[3]f64 {
    const value = step.get(key) orelse return null;
    var out: [3]f64 = undefined;
    switch (value) {
        .array => |items| {
            if (items.items.len != 3) return badVec3(recipe, key);
            for (items.items, 0..) |item, i| out[i] = readFloat(item) orelse return badVec3(recipe, key);
        },
        .string => |text| {
            const trimmed = std.mem.trim(u8, text, " ");
            if (!std.mem.startsWith(u8, trimmed, "Vector3(") or !std.mem.endsWith(u8, trimmed, ")")) return badVec3(recipe, key);
            var parts = std.mem.splitScalar(u8, trimmed["Vector3(".len .. trimmed.len - 1], ',');
            var i: usize = 0;
            while (parts.next()) |part| : (i += 1) {
                if (i == 3) return badVec3(recipe, key);
                out[i] = std.fmt.parseFloat(f64, std.mem.trim(u8, part, " ")) catch return badVec3(recipe, key);
            }
            if (i != 3) return badVec3(recipe, key);
        },
        else => return badVec3(recipe, key),
    }
    return out;
}

fn badVec3(recipe: []const u8, key: []const u8) Error {
    error_details.record(.{ .op = recipe, .field = key, .hint = "a point, as [x, y, z] or \"Vector3(x, y, z)\"" });
    return error.InvalidIntent;
}

fn vecLength(v: [3]f64) f64 {
    return @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
}

fn vecScale(v: [3]f64, k: f64) [3]f64 {
    return .{ v[0] * k, v[1] * k, v[2] * k };
}

fn vecCross(a: [3]f64, b: [3]f64) [3]f64 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

const Field = struct { []const u8, []const u8 };

fn makeOpObject(allocator: std.mem.Allocator, fields: []const Field) Error!std.json.Value {
    var obj: std.json.ObjectMap = .{};
    for (fields) |field| {
        try obj.put(allocator, field[0], .{ .string = try allocator.dupe(u8, field[1]) });
    }
    return .{ .object = obj };
}

fn renderPatchJson(allocator: std.mem.Allocator, ops_alloc: std.mem.Allocator, ops: std.json.Array) Error![]const u8 {
    var root: std.json.ObjectMap = .{};
    try root.put(ops_alloc, "ops", .{ .array = ops });
    const value: std.json.Value = .{ .object = root };
    return try std.json.Stringify.valueAlloc(allocator, value, .{ .whitespace = .indent_2 });
}

fn recipeSummary(allocator: std.mem.Allocator, recipe: []const u8, step: std.json.ObjectMap, op_count: usize) Error![]const u8 {
    if (std.mem.eql(u8, recipe, "player_2d")) {
        const name = step.get("name") orelse {
            error_details.record(.{ .op = recipe, .field = "name" });
            return error.MissingIntentField;
        };
        if (name != .string) return error.InvalidIntent;
        return allocator.print("player_2d {s} ({d} ops)", .{ name.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "instance_catalog")) {
        const id = step.get("catalog_id") orelse {
            error_details.record(.{ .op = recipe, .field = "catalog_id" });
            return error.MissingIntentField;
        };
        if (id != .string) return error.InvalidIntent;
        return allocator.print("instance catalog {s} ({d} ops)", .{ id.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "instance_override") or std.mem.eql(u8, recipe, "instance_set")) {
        const path = step.get("path") orelse {
            error_details.record(.{ .op = recipe, .field = "path" });
            return error.MissingIntentField;
        };
        if (path != .string) return error.InvalidIntent;
        return allocator.print("instance_override {s} ({d} ops)", .{ path.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "catalog_button")) {
        const name = step.get("name") orelse {
            error_details.record(.{ .op = recipe, .field = "name" });
            return error.MissingIntentField;
        };
        if (name != .string) return error.InvalidIntent;
        return allocator.print("catalog_button {s} ({d} ops)", .{ name.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "camera_2d")) {
        const name = step.get("name") orelse {
            error_details.record(.{ .op = recipe, .field = "name" });
            return error.MissingIntentField;
        };
        if (name != .string) return error.InvalidIntent;
        return allocator.print("camera_2d {s} ({d} ops)", .{ name.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "ui_panel")) {
        const name = step.get("name") orelse {
            error_details.record(.{ .op = recipe, .field = "name" });
            return error.MissingIntentField;
        };
        if (name != .string) return error.InvalidIntent;
        return allocator.print("ui_panel {s} ({d} ops)", .{ name.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "tilemap_layer")) {
        const name = step.get("name") orelse {
            error_details.record(.{ .op = recipe, .field = "name" });
            return error.MissingIntentField;
        };
        if (name != .string) return error.InvalidIntent;
        return allocator.print("tilemap_layer {s} ({d} ops)", .{ name.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "audio_player")) {
        const name = step.get("name") orelse {
            error_details.record(.{ .op = recipe, .field = "name" });
            return error.MissingIntentField;
        };
        if (name != .string) return error.InvalidIntent;
        return allocator.print("audio_player {s} ({d} ops)", .{ name.string, op_count });
    }
    if (std.mem.eql(u8, recipe, "assign_ext")) {
        const path = step.get("path") orelse {
            error_details.record(.{ .op = recipe, .field = "path" });
            return error.MissingIntentField;
        };
        const property = step.get("property") orelse {
            error_details.record(.{ .op = recipe, .field = "property" });
            return error.MissingIntentField;
        };
        if (path != .string or property != .string) return error.InvalidIntent;
        return allocator.print("assign_ext {s}.{s} ({d} ops)", .{ path.string, property.string, op_count });
    }
    return allocator.print("{s} ({d} ops)", .{ recipe, op_count });
}

/// A value field that may be a JSON string of Variant text, or a number or
/// boolean, formatted the way a `properties` object formats them.
fn scalarText(allocator: std.mem.Allocator, map: std.json.ObjectMap, key: []const u8, property: []const u8) Error![]const u8 {
    const value = map.get(key) orelse {
        error_details.record(.{ .field = key, .hint = "this recipe needs the field; scene recipes lists every recipe's fields" });
        return error.MissingIntentField;
    };
    return switch (value) {
        .string => |s| s,
        // A recipe does not know the node's class here; the name list decides.
        .integer, .float => (try scene_patch.numberText(allocator, null, property, value)).?,
        .bool => |b| if (b) "true" else "false",
        else => {
            error_details.record(.{ .field = key, .hint = "a string of Variant text (strings carry their own quotes), a number, or a boolean" });
            return error.InvalidIntent;
        },
    };
}

fn requiredString(map: std.json.ObjectMap, key: []const u8) Error![]const u8 {
    const value = map.get(key) orelse {
        error_details.record(.{ .field = key, .hint = "this recipe needs the field; scene recipes lists every recipe's fields" });
        return error.MissingIntentField;
    };
    if (value != .string) {
        error_details.record(.{ .field = key, .hint = "must be a JSON string" });
        return error.InvalidIntent;
    }
    return value.string;
}

/// The resource class Godot expects for a file, from its extension, for
/// `assign_ext` steps that leave `ext_type` out.
fn inferExtType(res_path: []const u8) ?[]const u8 {
    const table = [_]struct { ext: []const u8, class: []const u8 }{
        .{ .ext = ".gd", .class = "Script" },
        .{ .ext = ".cs", .class = "Script" },
        .{ .ext = ".gdshader", .class = "Shader" },
        .{ .ext = ".tscn", .class = "PackedScene" },
        .{ .ext = ".scn", .class = "PackedScene" },
        .{ .ext = ".png", .class = "Texture2D" },
        .{ .ext = ".svg", .class = "Texture2D" },
        .{ .ext = ".jpg", .class = "Texture2D" },
        .{ .ext = ".jpeg", .class = "Texture2D" },
        .{ .ext = ".webp", .class = "Texture2D" },
        .{ .ext = ".wav", .class = "AudioStream" },
        .{ .ext = ".ogg", .class = "AudioStream" },
        .{ .ext = ".mp3", .class = "AudioStream" },
        .{ .ext = ".ttf", .class = "FontFile" },
        .{ .ext = ".otf", .class = "FontFile" },
    };
    for (table) |entry| if (std.ascii.endsWithIgnoreCase(res_path, entry.ext)) return entry.class;
    return null;
}

fn readBool(value: ?std.json.Value) ?bool {
    const v = value orelse return null;
    return switch (v) {
        .bool => |b| b,
        else => null,
    };
}

fn readFloat(value: ?std.json.Value) ?f64 {
    const v = value orelse return null;
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => null,
    };
}

fn texturePathFromStep(step: std.json.ObjectMap) ?[]const u8 {
    const keys = [_][]const u8{ "texture", "sprite_texture", "texture_path" };
    for (keys) |key| {
        if (step.get(key)) |v| {
            if (v == .string) return v.string;
        }
    }
    return null;
}

fn defaultExtHint(ops_alloc: std.mem.Allocator, res_path: []const u8, property: []const u8) Error![]const u8 {
    _ = property;
    const basename = if (std.mem.lastIndexOfScalar(u8, res_path, '/')) |slash|
        res_path[slash + 1 ..]
    else
        res_path;
    if (std.mem.lastIndexOfScalar(u8, basename, '.')) |dot| {
        return ops_alloc.dupe(u8, basename[0..dot]);
    }
    return ops_alloc.dupe(u8, basename);
}

fn appendAssignExt(
    ops_alloc: std.mem.Allocator,
    ops: *std.json.Array,
    node_path: []const u8,
    property: []const u8,
    ext_type: []const u8,
    res_path: []const u8,
    id_hint: []const u8,
) !void {
    var op = try makeOpObject(ops_alloc, &[_]Field{
        .{ "op", "assign_ext" },
        .{ "path", node_path },
        .{ "property", property },
        .{ "ext_type", ext_type },
        .{ "res_path", res_path },
        .{ "id_hint", id_hint },
    });
    try ops.append(op);
    _ = &op;
}

fn shapeIdHint(ops_alloc: std.mem.Allocator, step: std.json.ObjectMap, node_name: []const u8) Error![]const u8 {
    if (step.get("shape_id_hint")) |value| {
        if (value != .string) return error.InvalidIntent;
        return ops_alloc.dupe(u8, value.string);
    }
    return ops_alloc.print("{s}_shape", .{node_name});
}

test "add_node takes a script" {
    const allocator = std.testing.allocator;
    const intent =
        \\{ "steps": [ { "recipe": "add_node", "parent": "/root/Main/UI", "name": "PauseButton",
        \\  "type": "Button", "script": "res://ui/pause_button.gd" } ] }
    ;
    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 2), plan.steps[0].op_count);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "\"assign_ext\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "/root/Main/UI/PauseButton") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "res://ui/pause_button.gd") != null);
}

test "expand player_2d intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    { "recipe": "player_2d", "parent": "/root/Main", "name": "Player" }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 1), plan.steps.len);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "CharacterBody2D") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "CapsuleShape2D_Player_shape") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Sprite2D") != null);
}

test "expand player_2d intent with texture" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "player_2d",
        \\      "parent": "/root/Main",
        \\      "name": "Player",
        \\      "texture": "res://icon.svg"
        \\    }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "id_hint") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "icon") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "assign_ext") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "res://icon.svg") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "texture") != null);
}

test "expand assign_ext intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "assign_ext",
        \\      "path": "/root/Main/Player/Sprite",
        \\      "property": "texture",
        \\      "ext_type": "Texture2D",
        \\      "res_path": "res://icon.svg",
        \\      "id_hint": "icon"
        \\    }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "id_hint") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "icon") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "assign_ext") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "node_set") == null);
}

test "apply assign_ext texture on scene" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    { "recipe": "player_2d", "parent": "/root/Main", "name": "Player" },
        \\    {
        \\      "recipe": "assign_ext",
        \\      "path": "/root/Main/Player/Sprite",
        \\      "property": "texture",
        \\      "ext_type": "Texture2D",
        \\      "res_path": "res://icon.svg",
        \\      "id_hint": "icon"
        \\    }
        \\  ]
        \\}
    ;

    const scene_text =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Node2D"]
    ;
    var doc = try document.parseBytes(allocator, scene_text);
    defer doc.deinit(allocator);

    var plan = try planFromInput(allocator, intent, &doc, .{ .seed_path = "res://main.tscn" });
    defer plan.deinit(allocator);

    try std.testing.expect(plan.preview != null);
    const preview = plan.preview.?;
    try std.testing.expectEqual(@as(usize, 5), preview.applied_count);
}

test "expand two player_2d intents with shared texture" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "player_2d",
        \\      "parent": "/root/Main",
        \\      "name": "Player",
        \\      "texture": "res://icon.svg"
        \\    },
        \\    {
        \\      "recipe": "player_2d",
        \\      "parent": "/root/Main",
        \\      "name": "Ally",
        \\      "texture": "res://icon.svg",
        \\      "modulate": "Color(0.5, 1, 0.5, 1)",
        \\      "position": "Vector2(120, 0)"
        \\    }
        \\  ]
        \\}
    ;

    const scene_text =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Node2D"]
    ;
    var doc = try document.parseBytes(allocator, scene_text);
    defer doc.deinit(allocator);

    var plan = try planFromInput(allocator, intent, &doc, .{ .seed_path = "res://main.tscn" });
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "CapsuleShape2D_Player_shape") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "CapsuleShape2D_Ally_shape") != null);
    try std.testing.expect(plan.preview != null);
    const preview = plan.preview.?;
    try std.testing.expect(preview.applied_count > 0);
}

test "expand instance_catalog intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    { "recipe": "instance_catalog", "parent": "/root/Main", "name": "Btn", "catalog_id": "ui/button" }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "instance_add") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "ui/button") != null);
}

test "expand camera_2d intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    { "recipe": "camera_2d", "parent": "/root/Main", "name": "Camera", "zoom": 1.5 }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Camera2D") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Vector2(1.5, 1.5)") != null);
}

test "expand ui_panel intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    { "recipe": "ui_panel", "parent": "/root/Main", "name": "HUD", "title": "Score", "full_rect": true }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "PanelContainer") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Label") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Score") != null);
}

test "expand audio_player intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "audio_player",
        \\      "parent": "/root/Main",
        \\      "name": "Music",
        \\      "stream": "res://audio/music.ogg",
        \\      "autoplay": true,
        \\      "volume_db": -6.0
        \\    }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "AudioStreamPlayer2D") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "AudioStream_stream") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "autoplay") != null);
}

test "expand tilemap_layer intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "tilemap_layer",
        \\      "parent": "/root/Level",
        \\      "name": "Ground",
        \\      "with_tilemap": true,
        \\      "tileset": "res://tiles/grass.tres"
        \\    }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "TileMap") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "TileMapLayer") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "TileSet_tileset") != null);
}

test "expand instance_override intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "instance_override",
        \\      "path": "/root/Main/MyButton",
        \\      "child": "Label",
        \\      "type": "Label",
        \\      "property": "text",
        \\      "value": "\"Play\""
        \\    }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "instance_override") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "MyButton") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Play") != null);
}

test "expand catalog_button intent" {
    const allocator = std.testing.allocator;
    const intent =
        \\{
        \\  "steps": [
        \\    {
        \\      "recipe": "catalog_button",
        \\      "parent": "/root/Main",
        \\      "name": "StartButton",
        \\      "catalog_id": "ui/button",
        \\      "label": "Start Game"
        \\    }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, null, .{});
    defer plan.deinit(allocator);

    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "instance_add") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "instance_override") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "Start Game") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan.patch_json, "editable") != null);
}

test "plan previews against scene" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Node2D"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    const intent =
        \\{
        \\  "steps": [
        \\    { "recipe": "add_node", "parent": "/root/Main", "name": "HUD", "type": "CanvasLayer" }
        \\  ]
        \\}
    ;

    var plan = try planFromInput(allocator, intent, &doc, .{ .seed_path = "res://main.tscn" });
    defer plan.deinit(allocator);

    try std.testing.expect(plan.preview != null);
    try std.testing.expectEqual(@as(usize, 1), plan.preview.?.applied_count);
}

test "an unknown field on an intent step is rejected" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const allocator = arena_state.allocator();

    var ops: std.json.Array = .init(allocator);
    var step_plans: std.ArrayList(StepPlan) = .empty;
    const intent =
        \\{ "steps": [ { "recipe": "add_node", "parent": "/root/Main", "name": "Box", "type": "Node2D", "propertys": {} } ] }
    ;
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, intent, .{});
    defer parsed.deinit();

    try std.testing.expectError(
        error.InvalidIntent,
        expandIntentSteps(allocator, parsed.value.object.get("steps").?, &ops, &step_plans, allocator),
    );
    var details = (error_details.takeJson(allocator) catch null) orelse return error.TestExpectedEqual;
    defer details.deinit(allocator);
    try std.testing.expectEqualStrings("propertys", details.get("field").?.string);
    try std.testing.expectEqual(@as(i64, 0), details.get("step").?.integer);
}

test "every field the recipe expanders read is in the recipe table" {
    // The table is what `scene recipes` prints and what validation checks, so
    // a field the expander reads but the table omits would be rejected.
    const pairs = [_]struct { recipe: []const u8, field: []const u8 }{
        .{ .recipe = "add_node", .field = "unique_name" },
        .{ .recipe = "connect", .field = "one_shot" },
        .{ .recipe = "connect", .field = "unbinds" },
        .{ .recipe = "assign_ext", .field = "resource_path" },
        .{ .recipe = "assign_ext", .field = "type" },
        .{ .recipe = "instance_override", .field = "type" },
        .{ .recipe = "catalog_button", .field = "label_text" },
        .{ .recipe = "catalog_button", .field = "child_type" },
        .{ .recipe = "player_2d", .field = "sprite_texture" },
        .{ .recipe = "player_2d", .field = "texture_path" },
        .{ .recipe = "player_2d", .field = "shape_id_hint" },
        .{ .recipe = "static_body_2d", .field = "shape_id_hint" },
    };
    for (pairs) |pair| {
        const recipe = for (recipes) |row| {
            if (std.mem.eql(u8, row.name, pair.recipe)) break row;
        } else return error.TestExpectedEqual;
        const found = for (recipe.optional) |field| {
            if (std.mem.eql(u8, field, pair.field)) break true;
        } else false;
        if (!found) {
            std.debug.print("recipe {s} is missing field {s}\n", .{ pair.recipe, pair.field });
            return error.TestExpectedEqual;
        }
    }
}

test "camera_3d aims with Godot's look_at, written row by row" {
    // Trial 35's camera, worked out by hand, which rendered Rock and Crate
    // and survived a Godot re-save unchanged.
    const allocator = std.testing.allocator;
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"position": [-1.5, 1.5, 4], "look_at": "Vector3(-1.5, 0, 0)"}
    , .{});
    defer parsed.deinit();
    const text = try placementTransform(allocator, "camera_3d", parsed.value.object);
    defer allocator.free(text);
    try std.testing.expectEqualStrings("Transform3D(1, 0, 0, 0, 0.936329, 0.351123, 0, -0.351123, 0.936329, -1.5, 1.5, 4)", text);

    var plain = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"position": [6, 0, 0]}
    , .{});
    defer plain.deinit();
    const placed = try placementTransform(allocator, "place_3d", plain.value.object);
    defer allocator.free(placed);
    try std.testing.expectEqualStrings("Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 6, 0, 0)", placed);

    // The node Godot saved for these three lines, to six places.
    var turned = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"position": [1, 2, 3], "rotation_degrees": [10, 45, 20], "scale": "Vector3(2, 1, 0.5)"}
    , .{});
    defer turned.deinit();
    const turned_text = try placementTransform(allocator, "place_3d", turned.value.object);
    defer allocator.free(turned_text);
    try std.testing.expectEqualStrings("Transform3D(1.412918, -0.126462, 0.348182, 0.673648, 0.925417, -0.086824, -1.244934, 0.357228, 0.348182, 1, 2, 3)", turned_text);

    var both = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"look_at": [0, 0, -5], "rotation_degrees": [0, 90, 0]}
    , .{});
    defer both.deinit();
    try std.testing.expectError(error.InvalidIntent, placementTransform(allocator, "place_3d", both.value.object));

    var straight_down = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"position": [0, 5, 0], "look_at": [0, 0, 0]}
    , .{});
    defer straight_down.deinit();
    try std.testing.expectError(error.InvalidIntent, placementTransform(allocator, "camera_3d", straight_down.value.object));
}
