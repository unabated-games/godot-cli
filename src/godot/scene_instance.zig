//! Add instanced PackedScene nodes to `.tscn` documents.

const std = @import("std");
const document = @import("text_format/document.zig");
const tag = @import("text_format/tag.zig");
const node_tree = @import("node_tree.zig");
const scene_edit = @import("scene_edit.zig");
const scene_resources = @import("scene_resources.zig");
const node_section_order = @import("node_section_order.zig");
const project_config = @import("project_config.zig");
const instance_tree = @import("instance_tree.zig");
const error_details = @import("error_details.zig");

pub const Error = error{
    OutOfMemory,
    NoSceneRoot,
    ParentNotFound,
    DuplicateNodeName,
    InvalidNodePath,
    NodeNotFound,
    AmbiguousNodeName,
    NotAnInstance,
    ChildNotInInstance,
} || scene_resources.Error || document.EditError || node_tree.Error || scene_edit.Error;

pub const AddInstanceResult = struct {
    section_index: usize,
    path: []const u8,
    parent_attr: []const u8,
    ext_resource_id: []const u8,
    scene_path: []const u8,
    editable: bool,

    pub fn deinit(self: *const AddInstanceResult, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.parent_attr);
        allocator.free(self.ext_resource_id);
        allocator.free(self.scene_path);
    }
};

/// What a new node under a node an instanced scene brought needs.
pub const Placed = struct {
    placement: scene_edit.Placement,
    /// Viewport paths of the instances on the way to the parent, outermost
    /// first: the editor shows the parent only when each is editable.
    editable: []const []const u8 = &.{},
    /// False when the parent is under an instance whose scene was not read.
    checked: bool = true,
};

fn hasInstanceSection(doc: *const document.Document) bool {
    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        if (section.header.fields.get("instance") != null or section.header.fields.get("instance_placeholder") != null) return true;
    }
    return false;
}

/// Where a new child of `parent_path` goes when that parent came from an
/// instanced scene, or the scene inherits another. Null when the parent is
/// the scene's own node, which the ordinary add places. A name the instance
/// already has under that parent is refused: written, it would be a second
/// node of the same name, which Godot renames on load.
///
/// Everything in the result is allocated in `arena`.
pub fn placeUnderInstance(
    arena: std.mem.Allocator,
    allocator: std.mem.Allocator,
    doc: *const document.Document,
    ctx: instance_tree.Context,
    parent_path: []const u8,
    name: []const u8,
    wanted_index: ?usize,
) Error!?Placed {
    if (!hasInstanceSection(doc)) return null;
    const tree = try instance_tree.build(arena, doc, ctx) orelse return null;
    const fallback = (document.lastNodeSectionIndex(doc) orelse doc.sections.items.len - 1) + 1;
    switch (instance_tree.find(&tree, parent_path)) {
        .missing => |last| {
            // Inside an instance, the scene it comes from is where to look.
            if (instanceAbove(last)) |inst| if (inst != tree.root or tree.root.scene_path != null) {
                const names = try instance_tree.pathsUnder(arena, inst, 24);
                error_details.record(.{
                    .field = "parent",
                    .value = parent_path,
                    .hint = try std.fmt.allocPrint(allocator, "{s} has no node at that path; under its root it has: {s}", .{ inst.scene_path orelse "the instanced scene", if (names.len == 0) "nothing" else try std.mem.join(arena, ", ", names) }),
                });
            };
            return null;
        },
        .unknown => |unread| {
            // An imported model, or no project root: the parent is taken on
            // trust, and the section is the least that loads.
            const prefix_len = "/root/".len + tree.root.name.len + 1;
            if (parent_path.len <= prefix_len) return null;
            const unread_path = try std.fmt.allocPrint(arena, "/root/{s}/{s}", .{ tree.root.name, try instance_tree.attrOf(arena, &tree, unread) });
            return .{
                .placement = .{
                    .parent_attr = try arena.dupe(u8, parent_path[prefix_len..]),
                    .insert_at = node_section_order.insertIndexForNewChild(allocator, doc, unread_path) catch fallback,
                },
                .checked = false,
            };
        },
        .node => |parent| {
            if (parent.child(name)) |existing| {
                if (existing.section_index == null or existing.owner != tree.root) {
                    const scene = scenePathAbove(existing) orelse "the instanced scene";
                    error_details.record(.{
                        .field = "name",
                        .value = name,
                        .hint = try std.fmt.allocPrint(allocator, "{s} already has a node named {s} under {s}; to change it, set its properties with scene set-property --node {s}/{s}, and to add another node give it a different name", .{ scene, name, parent_path, parent_path, name }),
                    });
                }
                return error.DuplicateNodeName;
            }
            const inherited = tree.root.scene_path != null;
            const own = parent == tree.root or parent.owner == tree.root;
            if (own and !inherited) return null;

            const count = parent.children.items.len;
            const index = if (wanted_index) |wanted| @min(wanted, count) else count;
            const made = try arena.create(instance_tree.Node);
            made.* = .{ .name = name, .parent = parent, .owner = tree.root };
            try parent.children.insert(arena, index, made);
            const insert_at = try instance_tree.sectionIndexFor(arena, &tree, made) orelse fallback;

            var id_path: ?[]const u8 = null;
            if (parent.section_index == null and parent != tree.root) {
                if (try instance_tree.idPath(arena, &tree, parent)) |ids| {
                    var text: std.ArrayList(u8) = .empty;
                    try text.appendSlice(arena, "PackedInt32Array(");
                    for (ids, 0..) |id, i| {
                        if (i != 0) try text.appendSlice(arena, ", ");
                        try text.print(arena, "{d}", .{id});
                    }
                    try text.append(arena, ')');
                    id_path = text.items;
                }
            }

            var editable: std.ArrayList([]const u8) = .empty;
            var at: ?*instance_tree.Node = parent.parent;
            while (at) |node| : (at = node.parent) {
                if (node == tree.root) break;
                if (node.scene_path == null) continue;
                try editable.append(arena, try std.fmt.allocPrint(arena, "/root/{s}/{s}", .{ tree.root.name, try instance_tree.attrOf(arena, &tree, node) }));
            }
            std.mem.reverse([]const u8, editable.items);

            return .{
                .placement = .{
                    .parent_attr = try instance_tree.attrOf(arena, &tree, parent),
                    .parent_id_path = id_path,
                    .index = index,
                    .insert_at = insert_at,
                },
                .editable = editable.items,
            };
        },
    }
}

/// How many children `parent_path` has in the loaded tree, for a parent
/// `placeUnderInstance` places under; null for the scene's own nodes, whose
/// children are counted from the document.
pub fn foreignChildCount(allocator: std.mem.Allocator, doc: *const document.Document, ctx: instance_tree.Context, parent_path: []const u8) Error!?usize {
    if (!hasInstanceSection(doc)) return null;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tree = try instance_tree.build(arena, doc, ctx) orelse return null;
    return switch (instance_tree.find(&tree, parent_path)) {
        .missing => null,
        .unknown => 0,
        .node => |parent| if ((parent == tree.root or parent.owner == tree.root) and tree.root.scene_path == null) null else parent.children.items.len,
    };
}

/// A node placed in the middle of its parent's children moves the ones after
/// it along, and their `index` fields with them.
fn shiftSiblingIndexes(allocator: std.mem.Allocator, doc: *document.Document, new_section: usize, parent_attr: []const u8, from: usize) Error!void {
    for (doc.sections.items, 0..) |*section, i| {
        if (i == new_section or !std.mem.eql(u8, section.header.name, "node")) continue;
        const parent = section.header.getString("parent") orelse continue;
        if (!std.mem.eql(u8, parent, parent_attr)) continue;
        const text = section.header.getString("index") orelse continue;
        const index = std.fmt.parseInt(usize, text, 10) catch continue;
        if (index < from) continue;
        var buffer: [24]u8 = undefined;
        try section.header.setStringField(allocator, "index", std.fmt.bufPrint(&buffer, "{d}", .{index + 1}) catch unreachable);
    }
}

/// `scene_edit.addNodeWithOptions`, for a parent anywhere in the tree the
/// scene has once its instances are loaded.
pub fn addNode(
    allocator: std.mem.Allocator,
    doc: *document.Document,
    ctx: instance_tree.Context,
    parent_path: []const u8,
    name: []const u8,
    node_type: []const u8,
    options: scene_edit.AddNodeOptions,
) Error!scene_edit.AddNodeResult {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const placed = try placeUnderInstance(arena, allocator, doc, ctx, parent_path, name, options.index) orelse
        return scene_edit.addNodeWithOptions(allocator, doc, parent_path, name, node_type, options);

    var with_placement = options;
    with_placement.placement = placed.placement;
    var added = try scene_edit.addNodeWithOptions(allocator, doc, parent_path, name, node_type, with_placement);
    errdefer added.deinit(allocator);
    if (placed.placement.index) |index| try shiftSiblingIndexes(allocator, doc, added.section_index, placed.placement.parent_attr, index);
    for (placed.editable) |path| {
        if (try ensureEditable(allocator, doc, path)) added.marked_editable = true;
    }
    added.unchecked = !placed.checked;
    return added;
}

pub fn addPackedSceneInstance(
    allocator: std.mem.Allocator,
    doc: *document.Document,
    seed_path: []const u8,
    parent_path: []const u8,
    node_name: []const u8,
    scene_res_path: []const u8,
    scene_uid: ?[]const u8,
    editable: bool,
) Error!AddInstanceResult {
    return addPackedSceneInstanceIn(allocator, doc, .{}, seed_path, parent_path, node_name, scene_res_path, scene_uid, editable);
}

/// `addPackedSceneInstance` with the project in `ctx`, so the parent can be a
/// node an instanced scene brought.
pub fn addPackedSceneInstanceIn(
    allocator: std.mem.Allocator,
    doc: *document.Document,
    ctx: instance_tree.Context,
    seed_path: []const u8,
    parent_path: []const u8,
    node_name: []const u8,
    scene_res_path: []const u8,
    scene_uid: ?[]const u8,
    editable: bool,
) Error!AddInstanceResult {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const placed = try placeUnderInstance(arena_state.allocator(), allocator, doc, ctx, parent_path, node_name, null);
    const sections_before = doc.sections.items.len;

    var list = try node_tree.collectNodes(allocator, doc);
    defer list.deinit(allocator);

    const scene_root = try findSceneRoot(&list) orelse return error.NoSceneRoot;
    if (hasSiblingName(&list, parent_path, node_name)) return error.DuplicateNodeName;
    const known_parent = node_tree.findByPath(&list, parent_path);
    if (known_parent == null and placed == null) return error.ParentNotFound;

    const parent_attr = if (placed) |p|
        try allocator.dupe(u8, p.placement.parent_attr)
    else
        try scene_edit.viewportPathToParentAttr(allocator, scene_root.name, known_parent.?.path);
    errdefer allocator.free(parent_attr);

    var ext = try scene_resources.getOrAddExtResource(
        allocator,
        doc,
        seed_path,
        "PackedScene",
        scene_res_path,
        scene_uid,
    );
    errdefer ext.deinit(allocator);

    const ext_id = try allocator.dupe(u8, ext.id);
    errdefer allocator.free(ext_id);
    ext.deinit(allocator);

    const instance_ref = try allocator.print("ExtResource(\"{s}\")", .{ext_id});
    errdefer allocator.free(instance_ref);

    var header = tag.Tag{ .name = try allocator.dupe(u8, "node"), .fields = .{} };
    errdefer header.deinit(allocator);
    try header.setStringField(allocator, "name", node_name);
    try header.setStringField(allocator, "parent", parent_attr);
    if (placed) |p| try p.placement.writeTo(allocator, &header);
    try header.setStringField(allocator, "instance", instance_ref);
    allocator.free(instance_ref);

    // The ext_resource added above sits ahead of every node section.
    const insert_at = if (placed) |p| p.placement.insert_at + (doc.sections.items.len - sections_before) else try node_section_order.insertIndexForNewChild(allocator, doc, known_parent.?.path);
    try document.insertSection(doc, allocator, insert_at, .{
        .line = 0,
        .leading_blank_lines = 1,
        .header = header,
        .properties = .empty,
    });
    const section_index = insert_at;
    if (placed) |p| {
        for (p.editable) |path| _ = try ensureEditable(allocator, doc, path);
    }

    const new_path = try allocator.print("{s}/{s}", .{ parent_path, node_name });
    errdefer allocator.free(new_path);

    if (editable) {
        const editable_path = try scene_edit.nodePathPrefixFromViewport(allocator, scene_root.name, new_path);
        defer allocator.free(editable_path);
        try addEditableInstanceSection(allocator, doc, editable_path);
    }

    return .{
        .section_index = section_index,
        .path = new_path,
        .parent_attr = parent_attr,
        .ext_resource_id = ext_id,
        .scene_path = try allocator.dupe(u8, scene_res_path),
        .editable = editable,
    };
}

pub fn readSceneUidFromResPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    project_root: []const u8,
    scene_res_path: []const u8,
) Error!?[]const u8 {
    const fs_path = try project_config.resPathToFilesystem(allocator, project_root, scene_res_path) orelse return null;
    defer allocator.free(fs_path);

    const bytes = std.Io.Dir.cwd().readFileAlloc(io, fs_path, allocator, .unlimited) catch return null;
    defer allocator.free(bytes);

    var parsed = document.parseBytes(allocator, bytes) catch return null;
    defer parsed.deinit(allocator);
    if (parsed.sections.items.len == 0) return null;
    const header = &parsed.sections.items[0].header;
    // Scenes and resources both carry their uid in the first header.
    if (!std.mem.eql(u8, header.name, "gd_scene") and !std.mem.eql(u8, header.name, "gd_resource")) return null;
    if (header.getString("uid")) |uid_text| return try allocator.dupe(u8, uid_text);
    return null;
}

pub fn ensureEditableInstance(allocator: std.mem.Allocator, doc: *document.Document, instance_path: []const u8) Error!void {
    var list = try node_tree.collectNodes(allocator, doc);
    defer list.deinit(allocator);

    const scene_root = try findSceneRoot(&list) orelse return error.NoSceneRoot;
    const instance = node_tree.findByPath(&list, instance_path) orelse return error.NodeNotFound;
    const section = doc.sections.items[instance.section_index];
    if (section.header.getString("instance") == null) return error.NotAnInstance;

    const editable_path = try scene_edit.nodePathPrefixFromViewport(allocator, scene_root.name, instance_path);
    defer allocator.free(editable_path);

    if (hasEditableSection(doc, editable_path)) return;
    try addEditableInstanceSection(allocator, doc, editable_path);
}

pub fn setInstanceProperty(
    allocator: std.mem.Allocator,
    doc: *document.Document,
    instance_path: []const u8,
    property: []const u8,
    value: []const u8,
) Error!void {
    const section_index = try scene_edit.findNodeSectionIndex(allocator, doc, instance_path);
    const section = doc.sections.items[section_index];
    if (section.header.getString("instance") == null) return error.NotAnInstance;
    try scene_edit.setNodeProperty(allocator, doc, instance_path, property, value);
}

/// The section that overrides a node inside an instance, made if the scene
/// has none yet.
pub const ChildSection = struct {
    /// Viewport path of the node, e.g. `/root/Main/HUD/Bar/Label`.
    path: []const u8,
    /// Its class in the instanced scene. Empty when that scene was not read.
    class: []const u8,
    created: bool,
    /// Whether the instanced scene was read, and the node found in it.
    checked: bool,
    marked_editable: bool,

    pub fn deinit(self: *const ChildSection, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.class);
    }
};

/// Why a node inside an instance was taken on trust, for the message that
/// says so. With the project given, the scene that did not read is nearly
/// always a model nobody has imported yet.
pub fn unreadNote(has_project_root: bool) []const u8 {
    return if (has_project_root)
        "the instanced scene could not be read, so the node is taken on trust (a model such as a .glb is read from the scene Godot's import makes of it: run project import, then the node is checked)"
    else
        "the instanced scene was not read, so the node is taken on trust (--project-root lets it be checked)";
}

/// Give `child`, a node inside the instance at `instance_path`, a section
/// to hold overrides, written as the editor writes one: no `type`, the node's
/// own name, its parent's path, and its place and ids from the instanced
/// scene. A section with a `type` would be a second node.
///
/// With the project in `ctx` the instanced scene is read and a `child` it
/// does not have is refused. Without it the section is the least that still
/// loads as an override, and the node is taken on trust.
pub fn ensureChildSection(
    allocator: std.mem.Allocator,
    doc: *document.Document,
    ctx: instance_tree.Context,
    instance_path: []const u8,
    child: []const u8,
    ensure_editable: bool,
) Error!ChildSection {
    if (child.len == 0 or child[0] == '/' or child[child.len - 1] == '/') return error.InvalidNodePath;
    var segments = std.mem.splitScalar(u8, child, '/');
    while (segments.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) return error.InvalidNodePath;
    }

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A section the old op left for this node is put right first, so the
    // value lands on an override and not on the stray node.
    _ = try repairRedeclared(arena, allocator, doc, ctx);

    var list = try node_tree.collectNodes(allocator, doc);
    defer list.deinit(allocator);
    const scene_root = try findSceneRoot(&list) orelse return error.NoSceneRoot;
    const instance = node_tree.findByPath(&list, instance_path) orelse return error.NodeNotFound;
    if (doc.sections.items[instance.section_index].header.getString("instance") == null) return error.NotAnInstance;

    const child_path = try allocator.print("{s}/{s}", .{ instance_path, child });
    errdefer allocator.free(child_path);

    const tree = try instance_tree.build(arena, doc, ctx) orelse return error.NoSceneRoot;
    const found = instance_tree.find(&tree, child_path);

    var result: ChildSection = .{
        .path = child_path,
        .class = "",
        .created = false,
        .checked = found == .node,
        .marked_editable = false,
    };

    if (node_tree.findByPath(&list, child_path) == null) {
        var header: tag.Tag = undefined;
        var insert_at: usize = undefined;
        switch (found) {
            .node => |node| {
                header = try instance_tree.overrideHeader(arena, allocator, &tree, node);
                insert_at = try instance_tree.sectionIndexFor(arena, &tree, node) orelse
                    (document.lastNodeSectionIndex(doc) orelse doc.sections.items.len - 1) + 1;
            },
            .unknown => {
                const slash = std.mem.lastIndexOfScalar(u8, child_path, '/').?;
                const parent_attr = try scene_edit.viewportPathToParentAttr(allocator, scene_root.name, child_path[0..slash]);
                defer allocator.free(parent_attr);
                header = tag.Tag{ .name = try allocator.dupe(u8, "node"), .fields = .{} };
                errdefer header.deinit(allocator);
                try header.setStringField(allocator, "name", child_path[slash + 1 ..]);
                try header.setStringField(allocator, "parent", parent_attr);
                insert_at = try node_section_order.insertIndexForNewChild(allocator, doc, instance_path);
            },
            .missing => |last| {
                const scene = scenePathAbove(last) orelse instance.instance_path orelse "the instanced scene";
                const names = try instance_tree.pathsUnder(arena, instanceAbove(last) orelse last, 24);
                const hint = if (names.len == 0)
                    try allocator.print("{s} has no node {s}, and no nodes under its root", .{ scene, child })
                else
                    try allocator.print("{s} has no node {s}; under its root it has: {s}", .{ scene, child, try std.mem.join(arena, ", ", names) });
                error_details.record(.{ .field = "child", .value = child, .hint = hint });
                return error.ChildNotInInstance;
            },
        }
        errdefer header.deinit(allocator);
        try document.insertSection(doc, allocator, insert_at, .{
            .line = 0,
            .leading_blank_lines = 1,
            .header = header,
            .properties = .empty,
        });
        result.created = true;
        const own_attr = try scene_edit.nodePathPrefixFromViewport(allocator, scene_root.name, child_path);
        defer allocator.free(own_attr);
        dropIdPathsUnder(allocator, doc, own_attr);
    }

    if (found == .node) result.class = try allocator.dupe(u8, found.node.class);
    errdefer allocator.free(result.class);

    if (ensure_editable) {
        // The editor shows a node only when every instance above it is
        // editable, and drops the override on save otherwise.
        var inside: std.ArrayList([]const u8) = .empty;
        if (found == .node) {
            var at: ?*instance_tree.Node = found.node.parent;
            while (at) |node| : (at = node.parent) {
                if (node == tree.root) break;
                if (node.scene_path == null) continue;
                try inside.append(arena, try std.fmt.allocPrint(arena, "/root/{s}/{s}", .{ tree.root.name, try instance_tree.attrOf(arena, &tree, node) }));
            }
            std.mem.reverse([]const u8, inside.items);
        } else if (!std.mem.eql(u8, instance_path, scene_root.path)) {
            // The root of an inherited scene is not an instance to mark.
            try inside.append(arena, instance_path);
        }
        for (inside.items) |path| {
            if (try ensureEditable(allocator, doc, path)) result.marked_editable = true;
        }
    }
    return result;
}

/// Godot names a parent by ids only when the parent has no section of its
/// own. Once `parent_attr` has one, the sections under it lose theirs.
/// Give each section whose parent is a node an instance brought, and that
/// has no section here, the `parent_id_path` the editor writes. A write
/// makes it when it adds the section, unless the instance was added by the
/// same patch: that instance has no id until the save assigns one, so this
/// runs after it has. Returns how many it set.
pub fn fillIdPaths(allocator: std.mem.Allocator, doc: *document.Document, ctx: instance_tree.Context) Error!usize {
    if (!hasInstanceSection(doc)) return 0;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tree = try instance_tree.build(arena, doc, ctx) orelse return 0;
    var filled: usize = 0;
    for (try instance_tree.flatten(arena, &tree)) |node| {
        const index = node.section_index orelse continue;
        const parent = node.parent orelse continue;
        if (parent == tree.root or parent.section_index != null) continue;
        const header = &doc.sections.items[index].header;
        if (header.getRaw("parent_id_path") != null) continue;
        const ids = try instance_tree.idPath(arena, &tree, parent) orelse continue;
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(arena, "PackedInt32Array(");
        for (ids, 0..) |id, i| {
            if (i != 0) try text.appendSlice(arena, ", ");
            try text.print(arena, "{d}", .{id});
        }
        try text.append(arena, ')');
        try header.setParentIdPathField(allocator, text.items);
        filled += 1;
    }
    return filled;
}

fn dropIdPathsUnder(allocator: std.mem.Allocator, doc: *document.Document, parent_attr: []const u8) void {
    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        const parent = section.header.getString("parent") orelse continue;
        if (std.mem.eql(u8, parent, parent_attr)) section.header.removeField(allocator, "parent_id_path");
    }
}

fn instanceAbove(start: *instance_tree.Node) ?*instance_tree.Node {
    var at: ?*instance_tree.Node = start;
    while (at) |node| : (at = node.parent) {
        if (node.scene_path != null) return node;
    }
    return null;
}

fn scenePathAbove(start: *instance_tree.Node) ?[]const u8 {
    return (instanceAbove(start) orelse return null).scene_path;
}

/// Override one property of a node inside an instance.
pub fn setInstanceChildOverride(
    allocator: std.mem.Allocator,
    doc: *document.Document,
    ctx: instance_tree.Context,
    instance_path: []const u8,
    child_name: []const u8,
    property: []const u8,
    value: []const u8,
    ensure_editable: bool,
) Error![]const u8 {
    const made = try ensureChildSection(allocator, doc, ctx, instance_path, child_name, ensure_editable);
    allocator.free(made.class);
    errdefer allocator.free(made.path);
    try scene_edit.setNodeProperty(allocator, doc, made.path, property, value);
    return made.path;
}

pub const Repaired = struct {
    /// Viewport path of the node the section now overrides.
    node: []const u8,
    /// The header name the section had.
    was: []const u8,
};

/// Turn each section that redeclares a node an instance already has into the
/// override it was written to be. `instance_override` with `child` wrote
/// these until 0.31.0, with a `type`, and Godot loaded each as a second node.
/// The result is allocated in `arena`.
pub fn repairRedeclared(
    arena: std.mem.Allocator,
    allocator: std.mem.Allocator,
    doc: *document.Document,
    ctx: instance_tree.Context,
) Error![]const Repaired {
    var out: std.ArrayList(Repaired) = .empty;
    var rounds: usize = 0;
    while (rounds < 256) : (rounds += 1) {
        const tree = try instance_tree.build(arena, doc, ctx) orelse break;
        if (tree.redeclared.len == 0) break;
        const item = tree.redeclared[0];

        var section = try document.removeSection(doc, item.section_index);
        errdefer section.deinit(allocator);
        const was = try arena.dupe(u8, section.header.getString("name") orelse "");

        var header = if (item.existing) |node|
            try instance_tree.overrideHeader(arena, allocator, &tree, node)
        else blk: {
            var made = tag.Tag{ .name = try allocator.dupe(u8, "node"), .fields = .{} };
            errdefer made.deinit(allocator);
            try made.setStringField(allocator, "name", item.name);
            try made.setStringField(allocator, "parent", item.parent);
            break :blk made;
        };
        errdefer header.deinit(allocator);
        // Whatever else the header carried stays: a write may have listed
        // a node reference there.
        if (section.header.getRaw("node_paths")) |raw| try header.setRawField(allocator, "node_paths", raw);
        if (section.header.getRaw("groups")) |raw| try header.setRawField(allocator, "groups", raw);
        section.header.deinit(allocator);
        section.header = header;

        // The section came out of the document, so the tree's indexes are
        // stale: build again to place it.
        const without = try instance_tree.build(arena, doc, ctx) orelse return error.NoSceneRoot;
        const viewport = try std.fmt.allocPrint(arena, "/root/{s}/{s}/{s}", .{ without.root.name, item.parent, item.name });
        const insert_at = switch (instance_tree.find(&without, viewport)) {
            .node => |node| try instance_tree.sectionIndexFor(arena, &without, node) orelse
                (document.lastNodeSectionIndex(doc) orelse doc.sections.items.len - 1) + 1,
            .unknown => |node| try node_section_order.insertIndexForNewChild(
                allocator,
                doc,
                try std.fmt.allocPrint(arena, "/root/{s}/{s}", .{ without.root.name, try instance_tree.attrOf(arena, &without, node) }),
            ),
            .missing => (document.lastNodeSectionIndex(doc) orelse doc.sections.items.len - 1) + 1,
        };
        try document.insertSection(doc, allocator, insert_at, section);
        dropIdPathsUnder(allocator, doc, try std.fmt.allocPrint(arena, "{s}/{s}", .{ item.parent, item.name }));
        try out.append(arena, .{ .node = viewport, .was = was });
    }
    return out.items;
}

fn hasEditableSection(doc: *const document.Document, editable_path: []const u8) bool {
    for (doc.sections.items) |section| {
        if (!std.mem.eql(u8, section.header.name, "editable")) continue;
        if (section.header.getString("path")) |path| {
            if (std.mem.eql(u8, path, editable_path)) return true;
        }
    }
    return false;
}

/// Mark an already-instanced node editable, so a connection to one of its
/// children survives a round trip through the editor. Idempotent.
pub fn ensureEditable(allocator: std.mem.Allocator, doc: *document.Document, instance_viewport_path: []const u8) Error!bool {
    var list = try node_tree.collectNodes(allocator, doc);
    defer list.deinit(allocator);
    if (list.nodes.len == 0) return false;
    const editable_path = try scene_edit.nodePathPrefixFromViewport(allocator, list.nodes[0].name, instance_viewport_path);
    defer allocator.free(editable_path);
    if (hasEditableSection(doc, editable_path)) return false;
    try addEditableInstanceSection(allocator, doc, editable_path);
    return true;
}

fn addEditableInstanceSection(allocator: std.mem.Allocator, doc: *document.Document, node_path: []const u8) Error!void {
    var header = tag.Tag{ .name = try allocator.dupe(u8, "editable"), .fields = .{} };
    errdefer header.deinit(allocator);
    try header.setStringField(allocator, "path", node_path);

    // Godot writes the editable paths as one block after everything else,
    // in the order a save walks the instances: a blank line ahead of the
    // first and none between them.
    const rank = try editableRank(allocator, doc, node_path);
    var insert_at = doc.sections.items.len;
    var first: ?usize = null;
    for (doc.sections.items, 0..) |section, index| {
        if (!std.mem.eql(u8, section.header.name, "editable")) continue;
        if (first == null) first = index;
        const other = try editableRank(allocator, doc, section.header.getString("path") orelse "");
        if (other > rank) {
            insert_at = index;
            break;
        }
    }
    const leads = first == null or insert_at == first.?;
    try document.insertSection(doc, allocator, insert_at, .{
        .line = 0,
        .leading_blank_lines = if (leads) 1 else 0,
        .header = header,
        .properties = .empty,
    });
    if (leads and insert_at + 1 < doc.sections.items.len and
        std.mem.eql(u8, doc.sections.items[insert_at + 1].header.name, "editable"))
    {
        doc.sections.items[insert_at + 1].leading_blank_lines = 0;
    }
}

/// Where an editable path falls in a save's walk: the section of the
/// instance it names, or of the nearest node above it that has one.
fn editableRank(allocator: std.mem.Allocator, doc: *const document.Document, editable_path: []const u8) Error!usize {
    var list = try node_tree.collectNodes(allocator, doc);
    defer list.deinit(allocator);
    const root = try findSceneRoot(&list) orelse return 0;
    var best: usize = 0;
    var best_len: usize = 0;
    for (list.nodes) |*node| {
        const prefix = scene_edit.nodePathPrefixFromViewport(allocator, root.name, node.path) catch continue;
        defer allocator.free(prefix);
        if (prefix.len == 0 or prefix.len < best_len) continue;
        const covers = std.mem.eql(u8, editable_path, prefix) or
            (std.mem.startsWith(u8, editable_path, prefix) and editable_path.len > prefix.len and editable_path[prefix.len] == '/');
        if (!covers) continue;
        best = node.section_index;
        best_len = prefix.len;
    }
    return best;
}

fn findSceneRoot(list: *const node_tree.NodeList) Error!?*const node_tree.NodeInfo {
    for (list.nodes) |*node| {
        if (node.parent.len == 0) return node;
    }
    return null;
}

fn hasSiblingName(list: *const node_tree.NodeList, parent_viewport_path: []const u8, name: []const u8) bool {
    for (list.nodes) |*node| {
        if (!std.mem.eql(u8, node.name, name)) continue;
        const node_parent = parentViewportPathConst(node.path, list) orelse continue;
        if (std.mem.eql(u8, node_parent, parent_viewport_path)) return true;
    }
    return false;
}

fn parentViewportPathConst(node_path: []const u8, list: *const node_tree.NodeList) ?[]const u8 {
    for (list.nodes) |*node| {
        if (!std.mem.eql(u8, node.path, node_path)) continue;
        if (node.parent.len == 0) return null;
        const last = std.mem.lastIndexOf(u8, node.path, "/") orelse return null;
        return node.path[0..last];
    }
    return null;
}

test "add packed scene instance" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Node2D"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var added = try addPackedSceneInstance(
        allocator,
        &doc,
        "res://main.tscn",
        "/root/Main",
        "MyButton",
        "res://ui/button/button.tscn",
        "uid://byhqeak2spha2",
        false,
    );
    defer added.deinit(allocator);

    try std.testing.expectEqualStrings("/root/Main/MyButton", added.path);
    try std.testing.expectEqualStrings(".", added.parent_attr);
    try std.testing.expectEqualStrings("res://ui/button/button.tscn", added.scene_path);
    try std.testing.expect(std.mem.startsWith(u8, added.ext_resource_id, "1_"));

    const ext_section = &doc.sections.items[1];
    try std.testing.expectEqualStrings("ext_resource", ext_section.header.name);
    try std.testing.expectEqualStrings("PackedScene", ext_section.header.getString("type").?);
    try std.testing.expectEqualStrings("uid://byhqeak2spha2", ext_section.header.getString("uid").?);

    const node_section = &doc.sections.items[3];
    try std.testing.expectEqualStrings("MyButton", node_section.header.getString("name").?);
    try std.testing.expectEqualStrings("ExtResource(\"", node_section.header.getString("instance").?[0..13]);
    try std.testing.expect(node_section.header.getString("type") == null);
}

test "reuse existing packed scene ext resource" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene load_steps=2 format=3]
        \\
        \\[ext_resource type="PackedScene" path="res://ui/button/button.tscn" id="1_existing"]
        \\
        \\[node name="Main" type="Node2D"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var added = try addPackedSceneInstance(
        allocator,
        &doc,
        "res://main.tscn",
        "/root/Main",
        "ButtonA",
        "res://ui/button/button.tscn",
        null,
        false,
    );
    defer added.deinit(allocator);

    try std.testing.expectEqualStrings("1_existing", added.ext_resource_id);
    try std.testing.expectEqual(@as(usize, 4), doc.sections.items.len);
}

test "instance child override writes what the editor writes" {
    const allocator = std.testing.allocator;
    var doc = try document.parseFile(allocator, std.testing.io, "test_fixtures/instance_override/main.tscn");
    defer doc.deinit(allocator);
    const ctx: instance_tree.Context = .{ .project_root = "test_fixtures/instance_override", .io = std.testing.io };

    const child_path = try setInstanceChildOverride(allocator, &doc, ctx, "/root/Main/HUD", "Bar/Label", "text", "\"Score\"", true);
    defer allocator.free(child_path);
    try std.testing.expectEqualStrings("/root/Main/HUD/Bar/Label", child_path);

    // A second override, of a node a save walks first, goes ahead of it.
    const title_path = try setInstanceChildOverride(allocator, &doc, ctx, "/root/Main/HUD", "Bar/Title", "text", "\"Top\"", true);
    defer allocator.free(title_path);
    // Inside the instance that the instanced scene holds, both are marked.
    const glyph_path = try setInstanceChildOverride(allocator, &doc, ctx, "/root/Main/HUD", "Slot/Icon/Frame/Glyph", "visible", "false", true);
    defer allocator.free(glyph_path);

    const writer = @import("text_format/writer.zig");
    const text = try writer.writeDocument(allocator, &doc);
    defer allocator.free(text);
    try std.testing.expectEqualStrings(
        \\[gd_scene format=3 uid="uid://c0mainfixture01"]
        \\
        \\[ext_resource type="PackedScene" uid="uid://c0hudfixture001" path="res://hud.tscn" id="1_hud"]
        \\
        \\[node name="Main" type="Node2D" unique_id=100]
        \\
        \\[node name="HUD" parent="." unique_id=200 instance=ExtResource("1_hud")]
        \\
        \\[node name="Title" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="0" unique_id=21]
        \\text = "Top"
        \\
        \\[node name="Label" parent="HUD/Bar" parent_id_path=PackedInt32Array(200, 20) index="1" unique_id=22]
        \\text = "Score"
        \\
        \\[node name="Glyph" parent="HUD/Slot/Icon/Frame" parent_id_path=PackedInt32Array(200, 30, 2) index="0" unique_id=3]
        \\visible = false
        \\
        \\[node name="After" type="Node2D" parent="." unique_id=300]
        \\
        \\[editable path="HUD"]
        \\[editable path="HUD/Slot/Icon"]
        \\
    , text);

    // The hint outlives the call, as it does in a command, whose allocator
    // is an arena: nothing reaches the document before the refusal.
    var hint_arena = std.heap.ArenaAllocator.init(allocator);
    defer hint_arena.deinit();
    try std.testing.expectError(error.ChildNotInInstance, setInstanceChildOverride(hint_arena.allocator(), &doc, ctx, "/root/Main/HUD", "Bar/Nope", "text", "\"x\"", true));
    error_details.clear();
}

test "a section the old override op wrote becomes an override" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    var doc = try document.parseFile(allocator, std.testing.io, "test_fixtures/instance_override/redeclared.tscn");
    defer doc.deinit(allocator);
    const ctx: instance_tree.Context = .{ .project_root = "test_fixtures/instance_override", .io = std.testing.io };

    const repaired = try repairRedeclared(arena_state.allocator(), allocator, &doc, ctx);
    try std.testing.expectEqual(@as(usize, 2), repaired.len);
    try std.testing.expectEqualStrings("/root/Main/HUD/Bar/Label", repaired[0].node);
    try std.testing.expectEqualStrings("Bar/Label", repaired[0].was);

    const bar = &doc.sections.items[4].header;
    try std.testing.expectEqualStrings("Bar", bar.getString("name").?);
    try std.testing.expectEqualStrings("HUD", bar.getString("parent").?);
    try std.testing.expect(bar.getString("type") == null);
    try std.testing.expectEqual(@as(?i64, 20), bar.getInteger("unique_id"));
    const label = &doc.sections.items[5].header;
    try std.testing.expectEqualStrings("Label", label.getString("name").?);
    try std.testing.expectEqualStrings("HUD/Bar", label.getString("parent").?);
    // Bar has a section now, so Godot names the parent by it, with no ids.
    try std.testing.expect(label.getRaw("parent_id_path") == null);
    try std.testing.expectEqualStrings("After", doc.sections.items[6].header.getString("name").?);
}

test "editable instance adds editable section" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Node2D"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var added = try addPackedSceneInstance(
        allocator,
        &doc,
        "res://main.tscn",
        "/root/Main",
        "MyButton",
        "res://ui/button/button.tscn",
        null,
        true,
    );
    defer added.deinit(allocator);

    const editable_section = &doc.sections.items[4];
    try std.testing.expectEqualStrings("editable", editable_section.header.name);
    try std.testing.expectEqualStrings("MyButton", editable_section.header.getString("path").?);
}
