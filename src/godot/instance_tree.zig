//! The node tree a scene has once the scenes it instances are loaded.
//!
//! A `.tscn` holds only the nodes it adds and the ones it changes. A node
//! inside an instanced scene has no section of its own unless the scene
//! overrides it, and then the section carries no `type`: Godot looks the node
//! up by name under its parent (`SceneState::instantiate`, the
//! `TYPE_INSTANTIATED` branch) and sets the properties on the one it finds.
//! A section with a `type` is always a new node, whatever it is called.
//!
//! This builds the tree the way `instantiate` does, in file order, reading
//! each instanced `.tscn` from the project, so a caller can ask what is at a
//! path, where it sits among its siblings, and which ids lead to it. An
//! instanced model (`.glb` and the like) is read from the binary scene its
//! import left under `.godot/imported/`.

const std = @import("std");
const document = @import("text_format/document.zig");
const tag = @import("text_format/tag.zig");
const id_validate = @import("id_validate.zig");
const binary_scene = @import("binary_scene.zig");

pub const Context = struct {
    project_root: ?[]const u8 = null,
    io: ?std.Io = null,
};

const max_depth = 8;

pub const Node = struct {
    name: []const u8,
    /// The engine class, or empty when the scene that makes the node was not read.
    class: []const u8 = "",
    unique_id: ?i64 = null,
    parent: ?*Node = null,
    /// The root of the scene that made the node. Null on the tree's root.
    owner: ?*Node = null,
    children: std.ArrayList(*Node) = .empty,
    /// The section of the document given to `build` that declares or
    /// overrides the node. Null for a node an instance brought and the
    /// document left alone.
    section_index: ?usize = null,
    /// An instance whose scene was not read: what is under it is not known.
    unread: bool = false,
    /// The `res://` path of the scene the node is an instance of.
    scene_path: ?[]const u8 = null,
    /// The scene and section that made the node, where its script is set.
    source_doc: ?*const document.Document = null,
    source_section: usize = 0,
    /// For a node read from a binary scene, which has no `source_doc`:
    /// whether that scene sets a script on it. Null for every other node.
    binary_script: ?bool = null,
    /// For such a node, the `transform` that scene gives it, when it gives one.
    binary_transform: ?[12]f32 = null,

    pub fn child(self: *const Node, name: []const u8) ?*Node {
        for (self.children.items) |item| {
            if (std.mem.eql(u8, item.name, name)) return item;
        }
        return null;
    }

    pub fn indexInParent(self: *const Node) ?usize {
        const parent = self.parent orelse return null;
        for (parent.children.items, 0..) |item, index| {
            if (item == self) return index;
        }
        return null;
    }
};

/// A section with a `type` that names a node an instance already has. Godot
/// adds a second node; the one the section was meant for keeps its values.
pub const Redeclared = struct {
    section_index: usize,
    /// The node the section was meant to override. Null when the instance
    /// was not read and only the `/` in the name gives the section away.
    existing: ?*Node,
    /// The header the override should have had.
    name: []const u8,
    parent: []const u8,
};

/// An override of a node the instanced scene does not have.
pub const Missing = struct {
    section_index: usize,
    name: []const u8,
    parent: []const u8,
    /// The scene the nearest instance above it comes from, when known.
    scene_path: ?[]const u8,
};

pub const Tree = struct {
    root: *Node,
    redeclared: []const Redeclared,
    missing: []const Missing,
};

const Lookup = union(enum) {
    found: *Node,
    /// The path runs into an instance that was not read.
    unknown: *Node,
    missing: *Node,
};

/// The tree of `doc`. Null when the document has no root node. Everything is
/// allocated in `arena`, and nothing in the result points into `doc`.
pub fn build(arena: std.mem.Allocator, doc: *const document.Document, ctx: Context) std.mem.Allocator.Error!?Tree {
    var builder: Builder = .{ .arena = arena, .ctx = ctx };
    const root = try builder.scene(doc, 0, true) orelse return null;
    return .{
        .root = root,
        .redeclared = try builder.redeclared.toOwnedSlice(arena),
        .missing = try builder.missing.toOwnedSlice(arena),
    };
}

const Builder = struct {
    arena: std.mem.Allocator,
    ctx: Context,
    redeclared: std.ArrayList(Redeclared) = .empty,
    missing: std.ArrayList(Missing) = .empty,

    fn node(self: *Builder, name: []const u8) !*Node {
        const made = try self.arena.create(Node);
        made.* = .{ .name = try self.arena.dupe(u8, name) };
        return made;
    }

    fn scene(self: *Builder, doc: *const document.Document, depth: usize, top: bool) std.mem.Allocator.Error!?*Node {
        var root: ?*Node = null;
        for (doc.sections.items, 0..) |*section, index| {
            if (!std.mem.eql(u8, section.header.name, "node")) continue;
            const name = section.header.getString("name") orelse continue;
            const class = section.header.getString("type");
            const unique_id = section.header.getInteger("unique_id");
            const instance = section.header.getString("instance");
            const placeholder = section.header.fields.get("instance_placeholder") != null;
            const parent_attr = section.header.getString("parent") orelse {
                if (root != null) continue;
                // A root with an instance is an inherited scene: the tree
                // starts as the base scene's, and this root replaces its root.
                const made = if (instance) |ref| try self.load(doc, ref, depth) else try self.node(name);
                made.name = try self.arena.dupe(u8, name);
                if (class) |c| made.class = try self.arena.dupe(u8, c);
                made.unique_id = unique_id;
                made.source_doc = doc;
                made.source_section = index;
                if (top) made.section_index = index;
                root = made;
                continue;
            };
            const scene_root = root orelse continue;

            // The op this replaces wrote a path into `name`. Godot keeps the
            // slash and adds a node called "Bar/Label" beside "Bar".
            if (std.mem.lastIndexOfScalar(u8, name, '/')) |slash| {
                if (class != null and instance == null and !placeholder) {
                    const joined = try joinAttr(self.arena, parent_attr, name[0..slash]);
                    switch (walk(scene_root, joined)) {
                        .found => |parent| if (parent.child(name[slash + 1 ..])) |existing| {
                            if (top) try self.redeclared.append(self.arena, .{
                                .section_index = index,
                                .existing = existing,
                                .name = existing.name,
                                .parent = joined,
                            });
                            continue;
                        },
                        .unknown => {
                            if (top) try self.redeclared.append(self.arena, .{
                                .section_index = index,
                                .existing = null,
                                .name = try self.arena.dupe(u8, name[slash + 1 ..]),
                                .parent = joined,
                            });
                            continue;
                        },
                        .missing => {},
                    }
                }
            }

            const parent = switch (walk(scene_root, parent_attr)) {
                .found => |found| found,
                .unknown => continue,
                .missing => |last| {
                    if (top and class == null and instance == null and !placeholder) {
                        if (nearestInstance(last)) |inst| try self.missing.append(self.arena, .{
                            .section_index = index,
                            .name = try self.arena.dupe(u8, name),
                            .parent = try self.arena.dupe(u8, parent_attr),
                            .scene_path = inst.scene_path,
                        });
                    }
                    continue;
                },
            };

            if (instance != null or placeholder) {
                const made = if (instance != null and !placeholder) try self.load(doc, instance.?, depth) else blk: {
                    const leaf = try self.node(name);
                    leaf.unread = true;
                    break :blk leaf;
                };
                made.name = try self.arena.dupe(u8, name);
                if (class) |c| made.class = try self.arena.dupe(u8, c);
                made.unique_id = unique_id;
                made.owner = scene_root;
                made.source_doc = doc;
                made.source_section = index;
                if (top) made.section_index = index;
                try self.attach(parent, made, section);
            } else if (class) |c| {
                if (parent.child(name)) |existing| {
                    // Same name as a node an instance brought: a second node.
                    if (top and existing.section_index == null and existing.owner != scene_root) {
                        try self.redeclared.append(self.arena, .{
                            .section_index = index,
                            .existing = existing,
                            .name = existing.name,
                            .parent = try self.arena.dupe(u8, parent_attr),
                        });
                        continue;
                    }
                }
                const made = try self.node(name);
                made.class = try self.arena.dupe(u8, c);
                made.unique_id = unique_id;
                made.owner = scene_root;
                made.source_doc = doc;
                made.source_section = index;
                if (top) made.section_index = index;
                try self.attach(parent, made, section);
            } else if (parent.child(name)) |existing| {
                if (top) existing.section_index = index;
            } else if (top and !parent.unread) {
                if (nearestInstance(parent)) |inst| try self.missing.append(self.arena, .{
                    .section_index = index,
                    .name = try self.arena.dupe(u8, name),
                    .parent = try self.arena.dupe(u8, parent_attr),
                    .scene_path = inst.scene_path,
                });
            }
        }
        return root;
    }

    fn attach(self: *Builder, parent: *Node, made: *Node, section: *const document.Section) !void {
        made.parent = parent;
        try parent.children.append(self.arena, made);
        // `instantiate` moves a new node to its stored index only when that
        // is not already the end.
        const wanted = indexField(&section.header) orelse return;
        const count = parent.children.items.len;
        if (wanted < 0 or wanted >= count - 1) return;
        _ = parent.children.pop();
        try parent.children.insert(self.arena, @intCast(wanted), made);
    }

    /// The tree of the scene `ref` names, or a single unread node.
    fn load(self: *Builder, doc: *const document.Document, ref: []const u8, depth: usize) std.mem.Allocator.Error!*Node {
        const scene_path = id_validate.extPathOf(doc, ref);
        if (try self.read(scene_path, depth)) |made| {
            made.scene_path = try self.arena.dupe(u8, scene_path.?);
            return made;
        }
        const leaf = try self.node("");
        leaf.unread = true;
        if (scene_path) |path| leaf.scene_path = try self.arena.dupe(u8, path);
        return leaf;
    }

    fn read(self: *Builder, scene_path: ?[]const u8, depth: usize) std.mem.Allocator.Error!?*Node {
        if (depth >= max_depth) return null;
        const project_root = self.ctx.project_root orelse return null;
        const io = self.ctx.io orelse return null;
        const path = scene_path orelse return null;
        if (!std.mem.startsWith(u8, path, "res://")) return null;
        if (binary_scene.isModelPath(path) or std.mem.endsWith(u8, path, ".scn")) return self.readBinary(project_root, io, path);
        if (!std.mem.endsWith(u8, path, ".tscn")) return null;
        const full = try std.fs.path.join(self.arena, &.{ project_root, path["res://".len..] });
        const inner = try self.arena.create(document.Document);
        inner.* = document.parseFile(self.arena, io, full) catch return null;
        return self.scene(inner, depth + 1, false);
    }

    /// The tree of a scene Godot keeps in binary: a `.scn`, or the one its
    /// import made from a model, which the `.import` file beside the model
    /// names. Null when the model has not been imported or the file will not
    /// read, and the instance is then one whose nodes are not known.
    fn readBinary(self: *Builder, project_root: []const u8, io: std.Io, path: []const u8) std.mem.Allocator.Error!?*Node {
        const asset = try std.fs.path.join(self.arena, &.{ project_root, path["res://".len..] });
        var file = asset;
        if (binary_scene.isModelPath(path)) {
            const imported = (try binary_scene.importedPath(self.arena, io, asset)) orelse return null;
            if (!std.mem.startsWith(u8, imported, "res://")) return null;
            file = try std.fs.path.join(self.arena, &.{ project_root, imported["res://".len..] });
        }
        const rows = binary_scene.readNodes(self.arena, io, file) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        if (rows.len == 0) return null;
        const made = try self.arena.alloc(*Node, rows.len);
        for (rows, 0..) |row, index| {
            const item = try self.node(row.name);
            item.class = row.class;
            item.unique_id = row.unique_id;
            item.binary_script = row.has_script;
            item.binary_transform = row.transform;
            // A row with no class is an instance of another scene, or a node
            // of one: what is under it is not in this file.
            if (row.class.len == 0 and index != 0) item.unread = true;
            made[index] = item;
            const parent_at = row.parent orelse continue;
            if (parent_at >= index) return null;
            item.owner = made[0];
            item.parent = made[parent_at];
            try made[parent_at].children.append(self.arena, item);
        }
        return made[0];
    }
};

fn indexField(header: *const tag.Tag) ?i64 {
    if (header.getInteger("index")) |value| return value;
    const text = header.getString("index") orelse return null;
    return std.fmt.parseInt(i64, text, 10) catch null;
}

/// The instance `start` is in, when its scene was read.
fn nearestInstance(start: *Node) ?*Node {
    var at: ?*Node = start;
    while (at) |item| : (at = item.parent) {
        if (item.unread) return null;
        if (item.scene_path != null) return item;
    }
    return null;
}

fn joinAttr(arena: std.mem.Allocator, parent_attr: []const u8, rest: []const u8) ![]const u8 {
    if (std.mem.eql(u8, parent_attr, ".") or parent_attr.len == 0) return arena.dupe(u8, rest);
    return std.fmt.allocPrint(arena, "{s}/{s}", .{ parent_attr, rest });
}

/// Follow a `parent` attribute from the scene root.
fn walk(root: *Node, attr: []const u8) Lookup {
    var at = root;
    var parts = std.mem.splitScalar(u8, attr, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (at.child(part)) |next| {
            at = next;
        } else if (at.unread) {
            return .{ .unknown = at };
        } else {
            return .{ .missing = at };
        }
    }
    return .{ .found = at };
}

pub const Found = union(enum) {
    node: *Node,
    /// Under an instance that was not read: it may be there.
    unknown: *Node,
    /// The deepest node on the path that does exist.
    missing: *Node,
};

/// The node at a viewport path such as `/root/Main/HUD/Bar`.
pub fn find(tree: *const Tree, viewport_path: []const u8) Found {
    const prefix = "/root/";
    if (!std.mem.startsWith(u8, viewport_path, prefix)) return .{ .missing = tree.root };
    const rest = viewport_path[prefix.len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse {
        return if (std.mem.eql(u8, rest, tree.root.name)) .{ .node = tree.root } else .{ .missing = tree.root };
    };
    if (!std.mem.eql(u8, rest[0..slash], tree.root.name)) return .{ .missing = tree.root };
    return switch (walk(tree.root, rest[slash + 1 ..])) {
        .found => |node| .{ .node = node },
        .unknown => |node| .{ .unknown = node },
        .missing => |node| .{ .missing = node },
    };
}

/// The `parent` attribute that names `node`: its path from the root, or `.`.
pub fn attrOf(arena: std.mem.Allocator, tree: *const Tree, node: *const Node) ![]const u8 {
    if (node == tree.root) return arena.dupe(u8, ".");
    var parts: std.ArrayList([]const u8) = .empty;
    var at: ?*const Node = node;
    while (at) |item| : (at = item.parent) {
        if (item == tree.root) break;
        try parts.append(arena, item.name);
    }
    std.mem.reverse([]const u8, parts.items);
    return std.mem.join(arena, "/", parts.items);
}

/// The ids that lead from the scene to `node`, one for each scene on the way
/// in, as `SceneState::pack` builds them. Null when a node on the way has no
/// id, which is when Godot writes no id path either.
pub fn idPath(arena: std.mem.Allocator, tree: *const Tree, node: *const Node) !?[]const i64 {
    var ids: std.ArrayList(i64) = .empty;
    var at: *const Node = node;
    while (true) {
        const id = at.unique_id orelse return null;
        if (id == 0) return null;
        try ids.append(arena, id);
        at = at.owner orelse return null;
        if (at == tree.root) break;
    }
    std.mem.reverse(i64, ids.items);
    return ids.items;
}

/// The node the section at `section_index` declares or overrides.
pub fn nodeOfSection(arena: std.mem.Allocator, tree: *const Tree, section_index: usize) !?*Node {
    for (try flatten(arena, tree)) |item| {
        if (item.section_index == section_index) return item;
    }
    return null;
}

/// Every node, parents first, in the order a save walks them.
pub fn flatten(arena: std.mem.Allocator, tree: *const Tree) ![]const *Node {
    var out: std.ArrayList(*Node) = .empty;
    try flattenInto(arena, tree.root, &out);
    return out.items;
}

fn flattenInto(arena: std.mem.Allocator, node: *Node, out: *std.ArrayList(*Node)) !void {
    try out.append(arena, node);
    for (node.children.items) |item| try flattenInto(arena, item, out);
}

/// The paths under `node`, relative to it, for an error to list.
pub fn pathsUnder(arena: std.mem.Allocator, node: *const Node, limit: usize) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try pathsInto(arena, node, "", &out, limit);
    return out.items;
}

fn pathsInto(arena: std.mem.Allocator, node: *const Node, prefix: []const u8, out: *std.ArrayList([]const u8), limit: usize) !void {
    for (node.children.items) |item| {
        if (out.items.len >= limit) return;
        const path = if (prefix.len == 0) try arena.dupe(u8, item.name) else try std.fmt.allocPrint(arena, "{s}/{s}", .{ prefix, item.name });
        try out.append(arena, path);
        try pathsInto(arena, item, path, out, limit);
    }
}

/// The header Godot writes for an override of `node`: its own name, its
/// parent's path, the ids to the parent when the parent has no section here,
/// its place among its siblings, and the id it has in its own scene.
pub fn overrideHeader(arena: std.mem.Allocator, allocator: std.mem.Allocator, tree: *const Tree, node: *const Node) !tag.Tag {
    var header = tag.Tag{ .name = try allocator.dupe(u8, "node"), .fields = .{} };
    errdefer header.deinit(allocator);
    try header.setStringField(allocator, "name", node.name);
    const parent = node.parent orelse return header;
    try header.setStringField(allocator, "parent", try attrOf(arena, tree, parent));
    if (parent.section_index == null) {
        if (try idPath(arena, tree, parent)) |ids| {
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(arena, "PackedInt32Array(");
            for (ids, 0..) |id, index| {
                if (index != 0) try text.appendSlice(arena, ", ");
                try text.print(arena, "{d}", .{id});
            }
            try text.append(arena, ')');
            try header.setRawField(allocator, "parent_id_path", text.items);
        }
    }
    if (node.indexInParent()) |index| {
        try header.setStringField(allocator, "index", try std.fmt.allocPrint(arena, "{d}", .{index}));
    }
    if (node.unique_id) |id| {
        if (id != 0) try header.setIntegerField(allocator, "unique_id", id);
    }
    return header;
}

/// Where in `doc` a new section for `node` goes: ahead of the first section
/// whose node a save walks later. Null when no section comes later.
pub fn sectionIndexFor(arena: std.mem.Allocator, tree: *const Tree, node: *const Node) !?usize {
    var seen = false;
    var best: ?usize = null;
    for (try flatten(arena, tree)) |item| {
        if (item == node) {
            seen = true;
            continue;
        }
        if (!seen) continue;
        const index = item.section_index orelse continue;
        if (best == null or index < best.?) best = index;
    }
    return best;
}

test "an instance's nodes, the ids to one, and where its override goes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ctx: Context = .{ .project_root = "test_fixtures/instance_override", .io = std.testing.io };

    const doc = try document.parseFile(arena, std.testing.io, "test_fixtures/instance_override/main.tscn");
    const tree = (try build(arena, &doc, ctx)).?;
    try std.testing.expectEqual(@as(usize, 0), tree.redeclared.len);
    try std.testing.expectEqual(@as(usize, 0), tree.missing.len);

    const label = find(&tree, "/root/Main/HUD/Bar/Label").node;
    try std.testing.expectEqualStrings("Label", label.class);
    try std.testing.expectEqual(@as(?usize, 1), label.indexInParent());
    try std.testing.expect(find(&tree, "/root/Main/HUD/Bar/Nope") == .missing);

    var header = try overrideHeader(arena, std.testing.allocator, &tree, label);
    defer header.deinit(std.testing.allocator);
    const line = try tag.formatLine(std.testing.allocator, &header);
    defer std.testing.allocator.free(line);
    try std.testing.expectEqualStrings(
        "[node name=\"Label\" parent=\"HUD/Bar\" parent_id_path=PackedInt32Array(200, 20) index=\"1\" unique_id=22]",
        line,
    );

    // Through a second instance, the path gains that instance's id.
    const deep = find(&tree, "/root/Main/HUD/Slot/Icon/Frame/Glyph").node;
    const ids = (try idPath(arena, &tree, deep.parent.?)).?;
    try std.testing.expectEqualSlices(i64, &.{ 200, 30, 2 }, ids);
}

test "sections the old override op wrote are found" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const ctx: Context = .{ .project_root = "test_fixtures/instance_override", .io = std.testing.io };

    const doc = try document.parseFile(arena, std.testing.io, "test_fixtures/instance_override/redeclared.tscn");
    const tree = (try build(arena, &doc, ctx)).?;
    try std.testing.expectEqual(@as(usize, 2), tree.redeclared.len);
    try std.testing.expectEqualStrings("HUD/Bar", tree.redeclared[0].parent);
    try std.testing.expectEqualStrings("Label", tree.redeclared[0].name);
    try std.testing.expectEqualStrings("HUD", tree.redeclared[1].parent);
    try std.testing.expectEqualStrings("Bar", tree.redeclared[1].name);
    try std.testing.expectEqual(@as(usize, 1), tree.missing.len);
    try std.testing.expectEqualStrings("Gone", tree.missing[0].name);

    // Without the project the instance is not read, and only the slash in
    // a name gives a section away.
    const blind = (try build(arena, &doc, .{})).?;
    try std.testing.expectEqual(@as(usize, 1), blind.redeclared.len);
    try std.testing.expect(blind.redeclared[0].existing == null);
    try std.testing.expectEqual(@as(usize, 0), blind.missing.len);
}
