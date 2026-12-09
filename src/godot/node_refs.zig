//! Node references on script exports: `@export var target: Button`, or
//! `[Export] public Button Target` in C#.
//!
//! A scene stores one as a NodePath, and the node's header names the property
//! in `node_paths=PackedStringArray("target")`. Only a property named there is
//! resolved to the node when the scene loads (`resource_format_text.cpp`
//! reads the list, `SceneState::instantiate` defers those properties and
//! sets them once every node exists). Without the entry Godot assigns the
//! NodePath itself to a node-typed variable, which does not take, logs
//! nothing, and leaves the variable null.

const std = @import("std");
const document = @import("text_format/document.zig");
const gdscript_scan = @import("gdscript_scan.zig");
const csharp_scan = @import("csharp_scan.zig");
const class_info = @import("class_info.zig");
const id_validate = @import("id_validate.zig");
const instance_tree = @import("instance_tree.zig");
const lex = @import("variant/lex.zig");

pub const Context = struct {
    project_root: ?[]const u8 = null,
    io: ?std.Io = null,
};

pub const Unlisted = struct {
    section_index: usize,
    node: []const u8,
    property: []const u8,
    /// The type the script gives the property, as written there.
    declared: []const u8,
    line: ?usize,
    /// The value: `NodePath("../Button")`, or an array of them.
    value: []const u8 = "",
    listed: bool = false,
};

/// Every NodePath-valued property that its class or its script declares as a
/// node (or an array of them) and the node's header does not list. Reads
/// scripts from the project; without a project root it finds nothing. Allocates without
/// freeing: pass an arena.
pub fn unlisted(arena: std.mem.Allocator, doc: *const document.Document, ctx: Context) ![]Unlisted {
    return collect(arena, doc, ctx, false);
}

/// Every node reference in the scene, listed in its header or not.
fn collect(arena: std.mem.Allocator, doc: *const document.Document, ctx: Context, with_listed: bool) ![]Unlisted {
    var found: std.ArrayList(Unlisted) = .empty;
    if (ctx.project_root == null or ctx.io == null) return found.items;

    var tree: ?instance_tree.Tree = null;
    var tree_built = false;
    for (doc.sections.items, 0..) |*section, section_index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        var script: ?Script = null;
        var looked = false;
        // An override of a node inside an instance says nothing of what the
        // node is: its class and its script are in the instanced scene.
        var inner: ?*instance_tree.Node = null;
        if (id_validate.isInstanceOverride(&section.header) and section.properties.items.len != 0) {
            if (!tree_built) {
                tree_built = true;
                tree = try instance_tree.build(arena, doc, .{ .project_root = ctx.project_root, .io = ctx.io });
            }
            if (tree) |*built| inner = try instance_tree.nodeOfSection(arena, built, section_index);
        }
        const class_of: ?[]const u8 = section.header.getString("type") orelse
            if (inner) |node| (if (node.class.len != 0) node.class else null) else null;
        for (section.properties.items) |line| {
            const equals = std.mem.indexOf(u8, line.raw, " = ") orelse continue;
            const name = line.raw[0..equals];
            const value = std.mem.trim(u8, line.raw[equals + 3 ..], " \t\r\n");
            const shape = valueShape(value) orelse continue;
            const listed = isListed(section, name);
            if (listed and !with_listed) continue;
            // The engine has a few of its own, such as Control's
            // shortcut_context; most of its paths are plain NodePaths.
            if (class_of) |class| {
                if (class_info.findProperty(class, name)) |property| {
                    if (isNodeType(property.type_name, shape)) try found.append(arena, .{
                        .section_index = section_index,
                        .node = section.header.getString("name") orelse "",
                        .property = name,
                        .declared = property.type_name,
                        .line = if (line.line == 0) null else line.line,
                        .value = value,
                        .listed = listed,
                    });
                    continue;
                }
            }
            if (!looked) {
                looked = true;
                script = scriptOfSection(arena, doc, ctx, section, 0);
                if (script == null) if (inner) |node| if (node.source_doc) |source| {
                    script = scriptOfSection(arena, source, ctx, &source.sections.items[node.source_section], 0);
                };
            }
            const declared = exportType(arena, ctx, script orelse break, name) orelse continue;
            if (!isNodeType(declared, shape)) continue;
            try found.append(arena, .{
                .section_index = section_index,
                .node = section.header.getString("name") orelse "",
                .property = name,
                .declared = declared,
                .line = if (line.line == 0) null else line.line,
                .value = value,
                .listed = listed,
            });
        }
    }
    return found.items;
}

/// A node reference that will not be the node its script expects.
pub const TargetIssue = struct {
    kind: enum {
        /// No node at the path: Godot sets the variable to null and logs nothing.
        missing,
        /// A node whose class is not the declared type, which a typed
        /// variable refuses.
        wrong_class,
        /// A path from the root of the running tree, which cannot be
        /// followed while the scene is still being built.
        absolute,
    },
    section_index: usize,
    node: []const u8,
    property: []const u8,
    declared: []const u8,
    /// The path as written, relative to the node holding it.
    path: []const u8,
    /// The class of the node found, for `wrong_class`.
    found_class: []const u8 = "",
    /// The deepest node on the path that does exist, for `missing`, as a
    /// path from the scene root (`.` for the root).
    reached: []const u8 = "",
    /// The names of the nodes under `reached`, where the path's next name
    /// was looked for, twelve at most.
    reached_children: []const []const u8 = &.{},
    /// Whether the path's first name already found nothing, which is where
    /// a path meant for a sibling stops.
    stopped_at_holder: bool = false,
    /// Those of `reached_children` whose class the declared type takes, when
    /// the type is known and it narrows the list.
    reached_fitting: []const []const u8 = &.{},
    /// The path to write when exactly one node there fits and it lies
    /// under the node holding the reference.
    suggested_path: []const u8 = "",
    line: ?usize,
};

/// Where each node reference in the scene points, checked against the tree
/// the scene has once its instances are loaded. A path that leaves the scene
/// (above its root) and one that runs into an instance whose scene was not
/// read are not judged. A `%Name` is looked up as Godot does, and a path that
/// starts with `/` is reported, since Godot cannot follow it at load.
pub fn targetIssues(arena: std.mem.Allocator, doc: *const document.Document, ctx: Context) ![]TargetIssue {
    var issues: std.ArrayList(TargetIssue) = .empty;
    if (ctx.project_root == null or ctx.io == null) return issues.items;
    const refs = try collect(arena, doc, ctx, true);
    if (refs.len == 0) return issues.items;
    const tree = try instance_tree.build(arena, doc, .{ .project_root = ctx.project_root, .io = ctx.io }) orelse return issues.items;

    for (refs) |ref| {
        const holder = try instance_tree.nodeOfSection(arena, &tree, ref.section_index) orelse continue;
        const element = elementType(ref.declared);
        var rest = ref.value;
        while (std.mem.indexOf(u8, rest, "NodePath(\"")) |open| {
            const after = rest[open + "NodePath(\"".len ..];
            const close = std.mem.indexOfScalar(u8, after, '"') orelse break;
            const path = after[0..close];
            rest = after[close + 1 ..];
            if (path.len == 0) continue;
            switch (try resolve(arena, &tree, doc, holder, path)) {
                .unjudged => {},
                .absolute => try issues.append(arena, .{
                    .kind = .absolute,
                    .section_index = ref.section_index,
                    .node = ref.node,
                    .property = ref.property,
                    .declared = ref.declared,
                    .path = path,
                    .line = ref.line,
                }),
                .missing => |reached| {
                    try issues.append(arena, .{
                        .kind = .missing,
                        .section_index = ref.section_index,
                        .node = ref.node,
                        .property = ref.property,
                        .declared = ref.declared,
                        .path = path,
                        .reached = try instance_tree.attrOf(arena, &tree, reached),
                        .reached_children = blk: {
                            var names: std.ArrayList([]const u8) = .empty;
                            for (reached.children.items) |child| {
                                if (names.items.len == 12) break;
                                try names.append(arena, child.name);
                            }
                            break :blk names.items;
                        },
                        .stopped_at_holder = reached == holder,
                        .reached_fitting = blk: {
                            var names: std.ArrayList([]const u8) = .empty;
                            if (element.len == 0) break :blk names.items;
                            var seen: usize = 0;
                            for (reached.children.items) |child| {
                                if (seen == 12) break;
                                seen += 1;
                                if (child.class.len == 0 or class_info.findClass(child.class) == null) continue;
                                if (fits(arena, ctx, doc, child, element)) try names.append(arena, child.name);
                            }
                            // All of them fitting says nothing about which was meant.
                            if (names.items.len == seen) break :blk &.{};
                            break :blk names.items;
                        },
                        .line = ref.line,
                    });
                    const added = &issues.items[issues.items.len - 1];
                    if (added.reached_fitting.len != 1) continue;
                    const holder_attr = try instance_tree.attrOf(arena, &tree, holder);
                    const under = if (std.mem.eql(u8, added.reached, "."))
                        ""
                    else if (std.mem.eql(u8, holder_attr, "."))
                        added.reached
                    else if (std.mem.eql(u8, added.reached, holder_attr))
                        ""
                    else if (std.mem.startsWith(u8, added.reached, holder_attr) and added.reached.len > holder_attr.len and added.reached[holder_attr.len] == '/')
                        added.reached[holder_attr.len + 1 ..]
                    else
                        continue;
                    // The scene root reached from a node below it is "..", not "".
                    if (std.mem.eql(u8, added.reached, ".") and !std.mem.eql(u8, holder_attr, ".")) continue;
                    added.suggested_path = if (under.len == 0) added.reached_fitting[0] else try std.fmt.allocPrint(arena, "{s}/{s}", .{ under, added.reached_fitting[0] });
                },
                .found => |target| {
                    if (target.class.len == 0 or element.len == 0) continue;
                    if (fits(arena, ctx, doc, target, element)) continue;
                    try issues.append(arena, .{
                        .kind = .wrong_class,
                        .section_index = ref.section_index,
                        .node = ref.node,
                        .property = ref.property,
                        .declared = ref.declared,
                        .path = path,
                        .found_class = target.class,
                        .line = ref.line,
                    });
                },
            }
        }
    }
    return issues.items;
}

const Resolved = union(enum) {
    found: *instance_tree.Node,
    missing: *instance_tree.Node,
    absolute,
    unjudged,
};

fn resolve(arena: std.mem.Allocator, tree: *const instance_tree.Tree, doc: *const document.Document, from: *instance_tree.Node, path_in: []const u8) !Resolved {
    // `Button:text` names a property of the node; the node is what counts.
    const path = path_in[0 .. std.mem.indexOfScalar(u8, path_in, ':') orelse path_in.len];
    if (path.len == 0) return .unjudged;
    // Godot follows a node reference while it builds the scene, before the
    // scene is in the tree, and a path from the tree's root finds nothing there.
    if (path[0] == '/') return .absolute;
    var at = from;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (at == tree.root) return .unjudged;
            at = at.parent orelse return .unjudged;
            continue;
        }
        if (part[0] == '%') {
            // A unique name is looked for among the nodes `at` owns, then
            // among those its owner owns (Node::get_node_or_null).
            var unknown = false;
            var found: ?*instance_tree.Node = null;
            for ([_]?*instance_tree.Node{ at, at.owner }) |scope| {
                const owner = scope orelse continue;
                switch (try uniqueUnder(arena, tree, doc, owner, part[1..])) {
                    .found => |node| {
                        found = node;
                        break;
                    },
                    .unknown => unknown = true,
                    .none => {},
                }
            }
            at = found orelse return if (unknown) .unjudged else .{ .missing = at };
            continue;
        }
        if (at.child(part)) |next| {
            at = next;
        } else if (at.unread) {
            return .unjudged;
        } else {
            return .{ .missing = at };
        }
    }
    return .{ .found = at };
}

const Unique = union(enum) { found: *instance_tree.Node, none, unknown };

/// The node `owner` owns that carries `name` as its unique name. `unknown`
/// when some node it owns was read from a scene that does not say.
fn uniqueUnder(arena: std.mem.Allocator, tree: *const instance_tree.Tree, doc: *const document.Document, owner: *instance_tree.Node, name: []const u8) !Unique {
    var unknown = false;
    for (try instance_tree.flatten(arena, tree)) |node| {
        if (node.owner != owner) continue;
        const own: ?*const document.Section = if (node.section_index) |index| &doc.sections.items[index] else null;
        const made: ?*const document.Section = if (node.source_doc) |source| &source.sections.items[node.source_section] else null;
        if (node.unread or (own == null and made == null)) unknown = true;
        if (!std.mem.eql(u8, node.name, name)) continue;
        for ([_]?*const document.Section{ own, made }) |section| {
            const value = id_validate.propertyValueOf(section orelse continue, "unique_name_in_owner") orelse continue;
            if (std.mem.eql(u8, value, "true")) return .{ .found = node };
        }
    }
    return if (unknown) .unknown else .none;
}

/// The node type a declared type asks for: `Button` from `Button`,
/// `Array[Button]`, `Button[]` or `Godot.Collections.Array<Button>`.
fn elementType(declared_in: []const u8) []const u8 {
    var declared = std.mem.trim(u8, declared_in, " \t");
    if (std.mem.endsWith(u8, declared, "?")) declared = declared[0 .. declared.len - 1];
    if (std.mem.endsWith(u8, declared, "[]")) {
        declared = declared[0 .. declared.len - 2];
    } else if (std.mem.indexOfAny(u8, declared, "[<")) |open| {
        if (declared.len < open + 2) return "";
        declared = declared[open + 1 .. declared.len - 1];
    }
    return lastSegment(std.mem.trim(u8, declared, " \t?"));
}

/// Whether `target` can be held by a variable typed `wanted`. An engine class
/// is settled by the class table. A script's class is looked for by its
/// `class_name` up the target's script chain; when that chain cannot be read
/// to its end the answer is yes, since nothing shows otherwise.
fn fits(arena: std.mem.Allocator, ctx: Context, doc: *const document.Document, target: *const instance_tree.Node, wanted: []const u8) bool {
    if (class_info.findClass(wanted) != null) {
        if (class_info.findClass(target.class) == null) return true;
        return class_info.descendsFrom(target.class, wanted);
    }
    // A section of this scene may set the script on a node an instance made.
    var script: ?Script = null;
    if (target.section_index) |index| script = scriptOfSection(arena, doc, ctx, &doc.sections.items[index], 0);
    if (script == null) if (target.source_doc) |source| {
        script = scriptOfSection(arena, source, ctx, &source.sections.items[target.source_section], 0);
    };
    var next = script orelse return false;
    const root = ctx.project_root.?;
    const io = ctx.io.?;
    var depth: usize = 0;
    while (depth < 16) : (depth += 1) {
        const source = switch (next) {
            .source => |text| text,
            .path => |res_path| blk: {
                // C# names its classes by file and namespace; not read here.
                if (!std.mem.startsWith(u8, res_path, "res://") or !std.mem.endsWith(u8, res_path, ".gd")) return true;
                const full = std.fs.path.join(arena, &.{ root, res_path["res://".len..] }) catch return true;
                break :blk std.Io.Dir.cwd().readFileAlloc(io, full, arena, .limited(4 * 1024 * 1024)) catch return true;
            },
        };
        const interface = gdscript_scan.parseScript(arena, source) catch return true;
        if (std.mem.eql(u8, interface.class_name, wanted)) return true;
        if (interface.extends.len == 0) return false;
        if (std.mem.startsWith(u8, interface.extends, "res://")) {
            next = .{ .path = interface.extends };
            continue;
        }
        if (class_info.findClass(interface.extends) != null) return false;
        next = .{ .path = id_validate.findClassNameScript(arena, io, root, interface.extends) orelse return true };
    }
    return true;
}

/// List each property `unlisted` finds in its node's header, and drop names
/// whose property line is gone. Returns what it added.
pub fn sync(arena: std.mem.Allocator, doc_allocator: std.mem.Allocator, doc: *document.Document, ctx: Context) ![]Unlisted {
    const missing = try unlisted(arena, doc, ctx);
    for (doc.sections.items, 0..) |*section, section_index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        var names: std.ArrayList([]const u8) = .empty;
        var changed = false;
        if (section.header.getRaw("node_paths")) |raw| {
            for (try listedNames(arena, raw)) |name| {
                if (hasProperty(section, name)) try names.append(arena, name) else changed = true;
            }
        }
        for (missing) |item| {
            if (item.section_index != section_index) continue;
            try names.append(arena, item.property);
            changed = true;
        }
        if (!changed) continue;
        if (names.items.len == 0) {
            section.header.removeField(doc_allocator, "node_paths");
            continue;
        }
        // Godot writes them in the order the node stores its properties,
        // which is the order of the lines.
        var ordered: std.ArrayList(u8) = .empty;
        try ordered.appendSlice(arena, "PackedStringArray(");
        var written: usize = 0;
        for (section.properties.items) |line| {
            const equals = std.mem.indexOf(u8, line.raw, " = ") orelse continue;
            for (names.items) |name| {
                if (!std.mem.eql(u8, name, line.raw[0..equals])) continue;
                if (written > 0) try ordered.appendSlice(arena, ", ");
                try ordered.append(arena, '"');
                try ordered.appendSlice(arena, name);
                try ordered.append(arena, '"');
                written += 1;
                break;
            }
        }
        try ordered.append(arena, ')');
        try section.header.setNodePathsField(doc_allocator, ordered.items);
    }
    return missing;
}

const Shape = enum { single, array };

/// Whether a property's value is a NodePath or an array holding them.
fn valueShape(value: []const u8) ?Shape {
    if (std.mem.startsWith(u8, value, "NodePath(")) return .single;
    if (value.len == 0) return null;
    if (value[0] != '[' and !std.mem.startsWith(u8, value, "Array[")) return null;
    return if (std.mem.indexOf(u8, value, "NodePath(") != null) .array else null;
}

fn hasProperty(section: *const document.Section, name: []const u8) bool {
    for (section.properties.items) |line| {
        const equals = std.mem.indexOf(u8, line.raw, " = ") orelse continue;
        if (std.mem.eql(u8, line.raw[0..equals], name)) return true;
    }
    return false;
}

fn isListed(section: *const document.Section, name: []const u8) bool {
    const raw = section.header.getRaw("node_paths") orelse return false;
    var rest = raw;
    while (std.mem.indexOfScalar(u8, rest, '"')) |open| {
        const after = rest[open + 1 ..];
        const close = std.mem.indexOfScalar(u8, after, '"') orelse return false;
        if (std.mem.eql(u8, after[0..close], name)) return true;
        rest = after[close + 1 ..];
    }
    return false;
}

fn listedNames(arena: std.mem.Allocator, raw: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var rest = raw;
    while (std.mem.indexOfScalar(u8, rest, '"')) |open| {
        const after = rest[open + 1 ..];
        const close = std.mem.indexOfScalar(u8, after, '"') orelse break;
        try out.append(arena, after[0..close]);
        rest = after[close + 1 ..];
    }
    return out.items;
}

const Script = union(enum) {
    /// A `res://` path to a .gd or .cs file.
    path: []const u8,
    /// A GDScript built into the scene.
    source: []const u8,
};

/// The script on a node: its own `script` line, else the root script of the
/// scene it instances.
fn scriptOfSection(arena: std.mem.Allocator, doc: *const document.Document, ctx: Context, section: *const document.Section, depth: usize) ?Script {
    if (id_validate.propertyValueOf(section, "script")) |value| {
        if (std.mem.startsWith(u8, value, "ExtResource(")) {
            return .{ .path = id_validate.extPathOf(doc, value) orelse return null };
        }
        if (std.mem.startsWith(u8, value, "SubResource(")) {
            const open = std.mem.indexOfScalar(u8, value, '"') orelse return null;
            const close = std.mem.indexOfScalarPos(u8, value, open + 1, '"') orelse return null;
            const id = value[open + 1 .. close];
            for (doc.sections.items) |*sub| {
                if (!std.mem.eql(u8, sub.header.name, "sub_resource")) continue;
                if (!std.mem.eql(u8, sub.header.getString("id") orelse continue, id)) continue;
                const text = id_validate.propertyValueOf(sub, "script/source") orelse return null;
                return .{ .source = lex.parseQuotedString(arena, text) catch return null };
            }
        }
        return null;
    }
    if (depth > 8) return null;
    const instance = section.header.getString("instance") orelse return null;
    const scene_path = id_validate.extPathOf(doc, instance) orelse return null;
    if (!std.mem.startsWith(u8, scene_path, "res://") or !std.mem.endsWith(u8, scene_path, ".tscn")) return null;
    const full = std.fs.path.join(arena, &.{ ctx.project_root.?, scene_path["res://".len..] }) catch return null;
    const inner = arena.create(document.Document) catch return null;
    inner.* = document.parseFile(arena, ctx.io.?, full) catch return null;
    for (inner.sections.items) |*root| {
        if (!std.mem.eql(u8, root.header.name, "node")) continue;
        return scriptOfSection(arena, inner, ctx, root, depth + 1);
    }
    return null;
}

/// The type a script, or one it extends, gives an exported property. Null
/// when no script in reach exports it with a type.
fn exportType(arena: std.mem.Allocator, ctx: Context, start: Script, property: []const u8) ?[]const u8 {
    const root = ctx.project_root.?;
    const io = ctx.io.?;
    var next = start;
    var depth: usize = 0;
    while (depth < 16) : (depth += 1) {
        const is_csharp = next == .path and std.mem.endsWith(u8, next.path, ".cs");
        const source = switch (next) {
            .source => |text| text,
            .path => |res_path| blk: {
                if (!std.mem.startsWith(u8, res_path, "res://")) return null;
                if (!is_csharp and !std.mem.endsWith(u8, res_path, ".gd")) return null;
                const full = std.fs.path.join(arena, &.{ root, res_path["res://".len..] }) catch return null;
                break :blk std.Io.Dir.cwd().readFileAlloc(io, full, arena, .limited(4 * 1024 * 1024)) catch return null;
            },
        };
        if (is_csharp) {
            if (csharp_scan.exportType(source, property)) |found| return found;
            const base = csharp_scan.baseClass(source) orelse return null;
            if (class_info.findClass(base) != null) return null;
            next = .{ .path = csharp_scan.findClassFile(arena, io, root, base) orelse return null };
            continue;
        }
        const interface = gdscript_scan.parseScript(arena, source) catch return null;
        for (interface.exports) |item| {
            if (!std.mem.eql(u8, item.name, property)) continue;
            return if (item.type_hint.len == 0) null else item.type_hint;
        }
        if (interface.extends.len == 0) return null;
        if (std.mem.startsWith(u8, interface.extends, "res://")) {
            next = .{ .path = interface.extends };
            continue;
        }
        if (class_info.findClass(interface.extends) != null) return null;
        next = .{ .path = id_validate.findClassNameScript(arena, io, root, interface.extends) orelse return null };
    }
    return null;
}

/// Types that hold a value, never a node. A NodePath on one of these is a
/// plain value whatever the scene says.
const value_types = [_][]const u8{
    "Variant",     "bool",        "int",      "float",      "String",   "StringName",
    "string",      "double",      "long",     "uint",       "ulong",    "short",
    "ushort",      "byte",        "sbyte",    "char",       "object",   "Object",
    "Vector2",     "Vector2I",    "Vector2i", "Vector3",    "Vector3I", "Vector3i",
    "Vector4",     "Vector4I",    "Vector4i", "Rect2",      "Rect2I",   "Rect2i",
    "Transform2D", "Transform3D", "Basis",    "Quaternion", "Aabb",     "AABB",
    "Plane",       "Projection",  "Color",    "Rid",        "RID",      "Callable",
    "Signal",      "Dictionary",  "Array",    "Resource",
};

/// Whether a declared type names a node (for `.single`) or an array of
/// nodes (for `.array`). A class the engine table knows has to descend from
/// Node; any other name is a script's own class, which a NodePath in a scene
/// can only mean as a node.
fn isNodeType(declared_in: []const u8, shape: Shape) bool {
    var declared = std.mem.trim(u8, declared_in, " \t");
    if (std.mem.indexOf(u8, declared, "NodePath") != null) return false;
    if (std.mem.endsWith(u8, declared, "?")) declared = declared[0 .. declared.len - 1];

    var element: ?[]const u8 = null;
    if (std.mem.endsWith(u8, declared, "[]")) {
        element = declared[0 .. declared.len - 2];
    } else if (std.mem.indexOfAny(u8, declared, "[<")) |open| {
        const head = lastSegment(declared[0..open]);
        if (!std.mem.eql(u8, head, "Array")) return false;
        if (declared.len < open + 2) return false;
        element = declared[open + 1 .. declared.len - 1];
    }
    const name = switch (shape) {
        .single => if (element != null) return false else declared,
        .array => element orelse return false,
    };
    const base = lastSegment(std.mem.trim(u8, name, " \t?"));
    if (base.len == 0) return false;
    for (base) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    for (value_types) |value_type| if (std.mem.eql(u8, base, value_type)) return false;
    if (std.mem.startsWith(u8, base, "Packed")) return false;
    if (class_info.findClass(base) != null) return class_info.descendsFrom(base, "Node");
    return true;
}

fn lastSegment(name: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
    return name[dot + 1 ..];
}

test "which declared types take a node" {
    try std.testing.expect(isNodeType("Button", .single));
    try std.testing.expect(isNodeType("Godot.Control?", .single));
    try std.testing.expect(isNodeType("MyHud", .single));
    try std.testing.expect(isNodeType("Array[Node2D]", .array));
    try std.testing.expect(isNodeType("Godot.Collections.Array<Button>", .array));
    try std.testing.expect(isNodeType("Button[]", .array));
    try std.testing.expect(!isNodeType("NodePath", .single));
    try std.testing.expect(!isNodeType("Array[NodePath]", .array));
    try std.testing.expect(!isNodeType("String", .single));
    try std.testing.expect(!isNodeType("Texture2D", .single));
    try std.testing.expect(!isNodeType("Variant", .single));
    try std.testing.expect(!isNodeType("Array[Node2D]", .single));
    try std.testing.expect(!isNodeType("Button", .array));
    try std.testing.expect(!isNodeType("Dictionary[String, Node]", .array));
}

test "node references are found and listed" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ctx: Context = .{ .project_root = "test_fixtures/node_refs", .io = std.testing.io };

    var doc = try document.parseFile(a, std.testing.io, "test_fixtures/node_refs/unlisted.tscn");
    const before = try unlisted(a, &doc, ctx);
    try std.testing.expectEqual(@as(usize, 6), before.len);
    try std.testing.expectEqualStrings("shortcut_context", before[5].property);
    try std.testing.expectEqualStrings("target", before[0].property);
    try std.testing.expectEqualStrings("Button", before[0].declared);
    try std.testing.expectEqualStrings("others", before[1].property);
    try std.testing.expectEqualStrings("from_base", before[2].property);
    try std.testing.expectEqualStrings("Panel", before[3].property);
    try std.testing.expectEqualStrings("Items", before[4].property);

    _ = try sync(a, a, &doc, ctx);
    try std.testing.expectEqual(@as(usize, 0), (try unlisted(a, &doc, ctx)).len);
    var gd: ?*const document.Section = null;
    var cs: ?*const document.Section = null;
    var stale: ?*const document.Section = null;
    for (doc.sections.items) |*section| {
        const name = section.header.getString("name") orelse continue;
        if (std.mem.eql(u8, name, "Holder")) gd = section;
        if (std.mem.eql(u8, name, "Sharp")) cs = section;
        if (std.mem.eql(u8, name, "Stale")) stale = section;
    }
    try std.testing.expectEqualStrings("PackedStringArray(\"target\", \"others\", \"from_base\")", gd.?.header.getRaw("node_paths").?);
    try std.testing.expectEqualStrings("PackedStringArray(\"Panel\", \"Items\")", cs.?.header.getRaw("node_paths").?);
    // `gone` has no line any more; `kept` does.
    try std.testing.expectEqualStrings("PackedStringArray(\"kept\")", stale.?.header.getRaw("node_paths").?);

    // The same scene as Godot saves it needs nothing.
    var listed = try document.parseFile(a, std.testing.io, "test_fixtures/node_refs/listed.tscn");
    try std.testing.expectEqual(@as(usize, 0), (try unlisted(a, &listed, ctx)).len);
    // No project root, nothing read, nothing found.
    try std.testing.expectEqual(@as(usize, 0), (try unlisted(a, &doc, .{})).len);
}

test "a reference to no node, and to a node of the wrong class, are found" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ctx: Context = .{ .project_root = "test_fixtures/node_refs", .io = std.testing.io };

    const doc = try document.parseFile(a, std.testing.io, "test_fixtures/node_refs/targets.tscn");
    const issues = try targetIssues(a, &doc, ctx);
    try std.testing.expectEqual(@as(usize, 5), issues.len);
    try std.testing.expectEqualStrings("gone", issues[0].property);
    try std.testing.expect(issues[0].kind == .missing);
    try std.testing.expectEqualStrings(".", issues[0].reached);
    try std.testing.expectEqualStrings("wrong", issues[1].property);
    try std.testing.expect(issues[1].kind == .wrong_class);
    try std.testing.expectEqualStrings("Label", issues[1].found_class);
    // A Label is not a RefHud; the Control with hud.gd on it is.
    try std.testing.expectEqualStrings("not_hud", issues[2].property);
    try std.testing.expect(issues[2].kind == .wrong_class);
    // An array is checked entry by entry.
    try std.testing.expectEqualStrings("../Missing", issues[3].path);
    try std.testing.expect(issues[3].kind == .missing);
    try std.testing.expectEqualStrings("../Panel", issues[4].path);
    try std.testing.expect(issues[4].kind == .wrong_class);

    // What Godot saved, and a scene read without its project, raise nothing.
    const listed = try document.parseFile(a, std.testing.io, "test_fixtures/node_refs/listed.tscn");
    try std.testing.expectEqual(@as(usize, 0), (try targetIssues(a, &listed, ctx)).len);
    try std.testing.expectEqual(@as(usize, 0), (try targetIssues(a, &doc, .{})).len);
}
