//! Validation helpers for Godot resource UIDs and scene-local IDs.
//! Foundation for a future `validate` / detection command (LLM or manual edit checks).

const std = @import("std");
const resource_uid = @import("resource_uid.zig");
const uid_cache = @import("uid_cache.zig");
const project_config = @import("project_config.zig");
const document = @import("text_format/document.zig");
const class_info = @import("class_info.zig");
const gdscript_scan = @import("gdscript_scan.zig");
const edit_distance = @import("edit_distance.zig");
const lex = @import("variant/lex.zig");
const node_refs = @import("node_refs.zig");
const instance_tree = @import("instance_tree.zig");
const node_section_order = @import("node_section_order.zig");
const scene_connections = @import("scene_connections.zig");
const resource_uid_lookup = @import("resource_uid_lookup.zig");
const binary_resource = @import("binary_resource.zig");
const placement_fold = @import("placement_fold.zig");

pub const ValidateContext = struct {
    cache: ?*const uid_cache.Cache = null,
    project_name: ?[]const u8 = null,
    project_root: ?[]const u8 = null,
    /// Bytes of the file being validated (for stale uid checks on gd_scene/gd_resource).
    file_bytes: ?[]const u8 = null,
    /// `res://` path of the file being validated.
    resource_path: ?[]const u8 = null,
    io: ?std.Io = null,
};

pub const Severity = enum {
    err,
    warning,
};

pub const Issue = struct {
    severity: Severity,
    kind: []const u8,
    message: []const u8,
    line: ?usize = null,
};

pub const Report = struct {
    issues: std.ArrayList(Issue),
    /// Node and resource sections whose class the table knows, and so were
    /// type-checked.
    classes_checked: usize = 0,
    /// Class names the table does not carry, in file order without repeats.
    /// Their sections were skipped -- a clean result says nothing about them,
    /// and until this was reported there was no way to tell from the outside.
    unknown_classes: std.ArrayList([]const u8) = .empty,

    pub fn init(allocator: std.mem.Allocator) Report {
        _ = allocator;
        return .{ .issues = .empty };
    }

    pub fn deinit(self: *Report, allocator: std.mem.Allocator) void {
        for (self.issues.items) |issue| {
            allocator.free(issue.kind);
            allocator.free(issue.message);
        }
        self.issues.deinit(allocator);
        for (self.unknown_classes.items) |name| allocator.free(name);
        self.unknown_classes.deinit(allocator);
    }

    fn noteClass(self: *Report, allocator: std.mem.Allocator, name: []const u8, known: bool) !void {
        if (known) {
            self.classes_checked += 1;
            return;
        }
        for (self.unknown_classes.items) |seen| {
            if (std.mem.eql(u8, seen, name)) return;
        }
        try self.unknown_classes.append(allocator, try allocator.dupe(u8, name));
    }

    pub fn add(
        self: *Report,
        allocator: std.mem.Allocator,
        severity: Severity,
        kind: []const u8,
        message: []const u8,
        line: ?usize,
    ) !void {
        try self.issues.append(allocator, .{
            .severity = severity,
            .kind = try allocator.dupe(u8, kind),
            .message = try allocator.dupe(u8, message),
            .line = line,
        });
    }
};

/// A `[node]` section that overrides a node inside an instanced scene: no
/// type and no instance of its own, under a parent. Its unique_id is the one
/// the node has in its own scene, so every copy of the instance repeats it.
pub fn isInstanceOverride(header: anytype) bool {
    return std.mem.eql(u8, header.name, "node") and
        header.getString("type") == null and
        header.fields.get("instance") == null and
        header.fields.get("parent") != null;
}

/// Godot `generate_scene_unique_id` suffix alphabet: a-y and 0-9.
pub fn isSceneIdSuffixChar(c: u8) bool {
    return (c >= 'a' and c <= 'y') or (c >= '0' and c <= '9');
}

pub fn isAsciiIdentifierChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Validate `uid://` text encoding.
pub fn validateUidText(text: []const u8) ?Issue {
    if (resource_uid.textToId(text) == resource_uid.invalid_id) {
        return .{
            .severity = .err,
            .kind = "invalid_uid_text",
            .message = "uid text is not a valid Godot Resource UID",
            .line = null,
        };
    }
    return null;
}

/// Validate scene-local resource id (`ext_resource` / `sub_resource` id= attribute).
pub fn validateSceneResourceId(id: []const u8) ?Issue {
    if (id.len == 0) {
        return .{
            .severity = .err,
            .kind = "empty_scene_id",
            .message = "scene resource id is empty",
            .line = null,
        };
    }

    for (id) |c| {
        if (!isAsciiIdentifierChar(c)) {
            return .{
                .severity = .err,
                .kind = "invalid_scene_id_char",
                .message = "scene resource id contains invalid characters",
                .line = null,
            };
        }
    }

    const underscore = std.mem.lastIndexOfScalar(u8, id, '_');
    if (underscore) |at| {
        const suffix = id[at + 1 ..];
        if (suffix.len == 5) {
            for (suffix) |c| {
                if (!isSceneIdSuffixChar(c)) {
                    return .{
                        .severity = .warning,
                        .kind = "unexpected_scene_id_suffix",
                        .message = "scene id suffix is not from Godot's generate_scene_unique_id alphabet",
                        .line = null,
                    };
                }
            }
            return null;
        }
    }

    // `Class_hint` ids come from id_hint in patches and intents, so an agent
    // can reference a resource it is about to create. Godot loads any id
    // string; only the editor's own generated ids have the 5-character suffix.
    if (underscore) |at| {
        if (at > 0 and at + 1 < id.len) return null;
    }

    // Legacy numeric-only ids still load in Godot.
    for (id) |c| {
        if (c < '0' or c > '9') {
            return .{
                .severity = .warning,
                .kind = "nonstandard_scene_id",
                .message = "scene resource id does not match editor format (expected N_suffix or Class_suffix)",
                .line = null,
            };
        }
    }
    return null;
}

/// Node `unique_id` must be a positive int32 (Godot skips 0).
pub fn validateNodeUniqueId(value: i64) ?Issue {
    if (value <= 0) {
        return .{
            .severity = .err,
            .kind = "invalid_node_unique_id",
            .message = "node unique_id must be a positive integer",
            .line = null,
        };
    }
    if (value > 0x7FFFFFFF) {
        return .{
            .severity = .err,
            .kind = "invalid_node_unique_id",
            .message = "node unique_id exceeds int32 range",
            .line = null,
        };
    }
    return null;
}

fn checkExtResourceStaleUid(
    report: *Report,
    allocator: std.mem.Allocator,
    ctx: ValidateContext,
    uid_text: []const u8,
    res_path: []const u8,
    line: usize,
) !void {
    const project_name = ctx.project_name orelse return;
    const project_root = ctx.project_root orelse return;
    const io = ctx.io orelse return;
    if (validateUidText(uid_text) != null) return;

    const fs_path = try project_config.resPathToFilesystem(allocator, project_root, res_path);
    const fs_path_owned = fs_path orelse return;
    defer allocator.free(fs_path_owned);

    const declared = resource_uid.textToId(uid_text);

    // A scene or resource carries its uid in its own header; that is the
    // value to compare, never a hash of the file. `scene new` stamps a random
    // one, as the editor does, so a hash would always disagree. A binary one
    // (`.res`, `.scn`) is no different: the uid is in its binary header, and
    // since the file's bytes contain it, a hash of them can never match.
    const text_resource = std.mem.endsWith(u8, res_path, ".tscn") or std.mem.endsWith(u8, res_path, ".tres");
    if (text_resource or binary_resource.isBinaryResourceFile(io, fs_path_owned)) {
        const recorded = if (text_resource)
            resource_uid_lookup.readSceneUidFromResPath(allocator, io, project_root, res_path) catch null
        else
            try resource_uid_lookup.readBinaryUid(allocator, io, fs_path_owned);
        const header_uid = recorded orelse return;
        defer allocator.free(header_uid);
        if (declared != resource_uid.textToId(header_uid)) {
            try report.add(
                allocator,
                .warning,
                "stale_uid_for_path",
                "ext_resource uid does not match the uid in the referenced file's header; scene normalize repairs it",
                line,
            );
        }
        return;
    }

    // A `.uid` sidecar is the UID Godot assigned and will keep; the file's
    // bytes changing afterwards does not change it. Only without a sidecar is
    // the derived value the right comparison.
    if (resource_uid_lookup.readSidecarUid(allocator, io, fs_path_owned)) |sidecar| {
        defer allocator.free(sidecar);
        if (declared != resource_uid.textToId(sidecar)) {
            try report.add(
                allocator,
                .warning,
                "stale_uid_for_path",
                "ext_resource uid does not match the .uid sidecar Godot assigned to the referenced file",
                line,
            );
        }
        return;
    }

    // An imported asset keeps its UID in its `.import` file. It was derived
    // from the bytes on first import and survives the asset being edited and
    // reimported, after which the bytes no longer hash to it.
    if (resource_uid_lookup.readImportFileUid(allocator, io, fs_path_owned)) |imported| {
        defer allocator.free(imported);
        if (declared != resource_uid.textToId(imported)) {
            try report.add(
                allocator,
                .warning,
                "stale_uid_for_path",
                "ext_resource uid does not match the uid in the referenced file's .import file",
                line,
            );
        }
        return;
    }

    const ext_bytes = std.Io.Dir.cwd().readFileAlloc(io, fs_path_owned, allocator, .unlimited) catch return;
    defer allocator.free(ext_bytes);

    const expected = try resource_uid.createIdForPath(allocator, project_name, res_path, ext_bytes);
    if (declared != expected) {
        try report.add(
            allocator,
            .warning,
            "stale_uid_for_path",
            "ext_resource uid does not match create_id_for_path for referenced file bytes",
            line,
        );
    }
}

/// An `ext_resource` whose file is not in the project. Godot refuses the whole
/// scene at run time ("referenced non-existent resource"), and until this
/// check a scene naming a deleted texture validated clean.
///
/// One `access` call per reference when the file is there, which is every
/// reference in a healthy scene; the rest of the work happens only on a miss.
fn checkExtResourceExists(
    report: *Report,
    allocator: std.mem.Allocator,
    ctx: ValidateContext,
    uid_text: ?[]const u8,
    res_path: []const u8,
    line: usize,
) !void {
    const project_root = ctx.project_root orelse return;
    const io = ctx.io orelse return;
    const fs_path = (try project_config.resPathToFilesystem(allocator, project_root, res_path)) orelse return;
    defer allocator.free(fs_path);
    if (std.Io.Dir.cwd().access(io, fs_path, .{})) |_| return else |_| {}

    // With --project-root aimed at a folder that is not a project, every
    // path would look missing. Say nothing rather than fail a good scene.
    const marker = try std.fs.path.join(allocator, &.{ project_root, "project.godot" });
    defer allocator.free(marker);
    std.Io.Dir.cwd().access(io, marker, .{}) catch return;

    // Godot loads by uid before it tries the path, so a reference whose uid
    // the cache maps to another file still loads. uid_path_mismatch reports
    // that one.
    if (ctx.cache) |c| {
        if (uid_text) |text| {
            if (validateUidText(text) == null) {
                if (c.pathForId(resource_uid.textToId(text))) |cached| {
                    if (!std.mem.eql(u8, cached, res_path)) return;
                }
            }
        }
    }

    const msg = try std.fmt.allocPrint(
        allocator,
        "{s} does not exist, so Godot fails to load this file (\"referenced non-existent resource\"); restore it, or point the reference at where it went. project move repoints every reference when it moves a file, and project validate lists every missing file in the project",
        .{res_path},
    );
    defer allocator.free(msg);
    try report.add(allocator, .err, "missing_file", msg, line);
}

pub fn hasErrors(report: *const Report) bool {
    for (report.issues.items) |issue| {
        if (issue.severity == .err) return true;
    }
    return false;
}

const ResourceRefKind = enum { ext, sub };

const ResourceRef = struct {
    kind: ResourceRefKind,
    id: []const u8,
};

fn collectDeclaredIds(
    allocator: std.mem.Allocator,
    doc: *const document.Document,
    ext_ids: *std.StringHashMap(void),
    sub_ids: *std.StringHashMap(void),
) !void {
    for (doc.sections.items) |section| {
        const id = section.header.getString("id") orelse continue;
        const id_copy = try allocator.dupe(u8, id);
        const target = if (std.mem.eql(u8, section.header.name, "ext_resource"))
            ext_ids
        else if (std.mem.eql(u8, section.header.name, "sub_resource"))
            sub_ids
        else
            continue;
        const gop = try target.getOrPut(id_copy);
        if (gop.found_existing) allocator.free(id_copy);
    }
}

fn scanPropertyReferences(allocator: std.mem.Allocator, raw: []const u8, refs: *std.ArrayList(ResourceRef)) !void {
    const patterns = [_]struct { prefix: []const u8, kind: ResourceRefKind }{
        .{ .prefix = "ExtResource(\"", .kind = .ext },
        .{ .prefix = "SubResource(\"", .kind = .sub },
    };

    for (patterns) |pattern| {
        var start: usize = 0;
        while (std.mem.indexOfPos(u8, raw, start, pattern.prefix)) |found| {
            const id_start = found + pattern.prefix.len;
            const id_end = std.mem.indexOfPos(u8, raw, id_start, "\"") orelse break;
            const id = try allocator.dupe(u8, raw[id_start..id_end]);
            try refs.append(allocator, .{ .kind = pattern.kind, .id = id });
            start = id_end + 1;
        }
    }
}

pub fn validateDocument(
    allocator: std.mem.Allocator,
    doc: *const document.Document,
    ctx: ValidateContext,
) !Report {
    var report = Report.init(allocator);
    errdefer report.deinit(allocator);

    var seen_ids = std.StringHashMap(void).init(allocator);
    defer {
        var keys = seen_ids.keyIterator();
        while (keys.next()) |key| allocator.free(key.*);
        seen_ids.deinit();
    }

    var seen_node_unique_ids = std.AutoHashMap(i64, void).init(allocator);
    defer seen_node_unique_ids.deinit();

    var seen_sub_resource = false;
    for (doc.sections.items) |section| {
        const name = section.header.name;

        if (seen_sub_resource and std.mem.eql(u8, name, "ext_resource")) {
            try report.add(
                allocator,
                .err,
                "resource_section_order",
                "ext_resource must appear before sub_resource sections (Godot parse error)",
                section.line,
            );
        }
        if (std.mem.eql(u8, name, "sub_resource")) seen_sub_resource = true;

        if (std.mem.eql(u8, name, "gd_scene") or std.mem.eql(u8, name, "gd_resource")) {
            if (section.header.getString("uid")) |uid_text| {
                if (validateUidText(uid_text)) |issue| {
                    try report.add(allocator, issue.severity, issue.kind, issue.message, section.line);
                } else {
                    // The header uid is assigned when the scene is first saved
                    // and kept through every edit, so it is checked against the
                    // project's uid cache rather than recomputed from bytes.
                    if (ctx.cache) |c| {
                        if (ctx.resource_path) |resource_path| {
                            if (c.idForPath(resource_path)) |cached| {
                                if (cached != resource_uid.textToId(uid_text)) {
                                    try report.add(allocator, .warning, "stale_uid_for_path", "scene uid does not match the project's uid_cache.bin entry for this path", section.line);
                                }
                            }
                        }
                    }

                    if (ctx.cache) |c| {
                        const id = resource_uid.textToId(uid_text);
                        if (!c.hasId(id)) {
                            try report.add(
                                allocator,
                                .warning,
                                "uid_not_in_cache",
                                "scene/resource uid is not in uid_cache.bin yet: usual for a file Godot has not imported since it was made; project import adds it, and the warning goes",
                                section.line,
                            );
                        }
                    }
                }
            }
        }

        // An override of a node inside an instance (no type, no instance of
        // its own) carries the id that node has in its own scene, so every
        // copy of the instance repeats it; Godot's demos do so throughout.
        if (std.mem.eql(u8, name, "node") and !isInstanceOverride(&section.header)) {
            if (section.header.getInteger("unique_id")) |unique_id| {
                if (validateNodeUniqueId(unique_id)) |issue| {
                    try report.add(allocator, issue.severity, issue.kind, issue.message, section.line);
                } else {
                    const gop = try seen_node_unique_ids.getOrPut(unique_id);
                    if (gop.found_existing) {
                        try report.add(
                            allocator,
                            .err,
                            "duplicate_node_unique_id",
                            "duplicate node unique_id in file",
                            section.line,
                        );
                    }
                }
            }
        }

        if (std.mem.eql(u8, name, "ext_resource") or std.mem.eql(u8, name, "sub_resource")) {
            const id = section.header.getString("id") orelse {
                try report.add(allocator, .err, "missing_scene_id", "resource section is missing id=", section.line);
                continue;
            };

            if (validateSceneResourceId(id)) |issue| {
                try report.add(allocator, issue.severity, issue.kind, issue.message, section.line);
            }

            // ExtResource("1") and SubResource("1") are different references:
            // the two kinds keep separate ids, and files Godot saved before
            // the `Type_xxxxx` ids routinely use "1" for both. One map for
            // both made 125 of the 533 scenes in Godot's demo projects fail.
            const keyed = try std.mem.concat(allocator, u8, &.{ name, ":", id });
            const gop = try seen_ids.getOrPut(keyed);
            if (gop.found_existing) {
                allocator.free(keyed);
                const msg = try allocator.print("two {s} sections have id \"{s}\"", .{ name, id });
                defer allocator.free(msg);
                try report.add(allocator, .err, "duplicate_scene_id", msg, section.line);
            }

            if (std.mem.eql(u8, name, "ext_resource")) {
                if (section.header.getString("path")) |path| {
                    try checkExtResourceExists(&report, allocator, ctx, section.header.getString("uid"), path, section.line);
                }
            }

            if (section.header.getString("uid")) |uid_text| {
                if (validateUidText(uid_text)) |issue| {
                    try report.add(allocator, issue.severity, issue.kind, issue.message, section.line);
                } else {
                    if (std.mem.eql(u8, name, "ext_resource")) {
                        if (section.header.getString("path")) |path| {
                            try checkExtResourceStaleUid(&report, allocator, ctx, uid_text, path, section.line);
                        }
                    }

                    if (ctx.cache) |c| {
                        const uid = resource_uid.textToId(uid_text);
                        if (!c.hasId(uid)) {
                            try report.add(
                                allocator,
                                .warning,
                                "uid_not_in_cache",
                                "ext_resource uid is not in uid_cache.bin yet: usual for a file Godot has not imported since it was made, such as a new script; project import adds it, and the warning goes",
                                section.line,
                            );
                        } else if (section.header.getString("path")) |path| {
                            const cached_path = c.pathForId(uid).?;
                            if (!std.mem.eql(u8, cached_path, path)) {
                                // Godot follows the uid before the path, so
                                // which of the two files is on disk decides
                                // what the mismatch means.
                                const named_there = resExists(allocator, ctx, path);
                                const cached_there = resExists(allocator, ctx, cached_path);
                                if (named_there == false and cached_there == true) {
                                    const msg = try std.fmt.allocPrint(allocator, "{s} is gone, but this reference's uid finds the file at {s}, so Godot loads it and only the path written here is stale. scene retarget-ext {s} --from {s} --to {s} rewrites it, as a save in the editor does", .{
                                        path,
                                        cached_path,
                                        if (ctx.resource_path) |own| (if (std.mem.startsWith(u8, own, "res://")) own["res://".len..] else own) else "<this scene>",
                                        path,
                                        cached_path,
                                    });
                                    defer allocator.free(msg);
                                    try report.add(allocator, .warning, "stale_reference_path", msg, section.line);
                                } else if (named_there == true and cached_there == true) {
                                    const msg = try std.fmt.allocPrint(allocator, "this reference names {s}, but its uid is the one the project's uid cache gives {s}, and both files are there: Godot follows the uid and loads {s}. Give the line the uid of the file it names (uid read prints it), or drop the uid", .{ path, cached_path, cached_path });
                                    defer allocator.free(msg);
                                    try report.add(allocator, .err, "uid_path_mismatch", msg, section.line);
                                } else {
                                    try report.add(
                                        allocator,
                                        .err,
                                        "uid_path_mismatch",
                                        "ext_resource uid maps to a different path in uid_cache.bin; after moving files the cache is stale until Godot imports again (godot-cli project import --project-root ., or project move --import)",
                                        section.line,
                                    );
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    var ext_ids = std.StringHashMap(void).init(allocator);
    defer {
        var it = ext_ids.keyIterator();
        while (it.next()) |key| allocator.free(key.*);
        ext_ids.deinit();
    }
    var sub_ids = std.StringHashMap(void).init(allocator);
    defer {
        var it = sub_ids.keyIterator();
        while (it.next()) |key| allocator.free(key.*);
        sub_ids.deinit();
    }
    try collectDeclaredIds(allocator, doc, &ext_ids, &sub_ids);

    var refs: std.ArrayList(ResourceRef) = .empty;
    defer {
        for (refs.items) |ref| allocator.free(ref.id);
        refs.deinit(allocator);
    }

    for (doc.sections.items) |section| {
        for (section.properties.items) |prop| {
            try scanPropertyReferences(allocator, prop.raw, &refs);
        }
    }

    for (refs.items) |ref| {
        const exists = switch (ref.kind) {
            .ext => ext_ids.contains(ref.id),
            .sub => sub_ids.contains(ref.id),
        };
        if (!exists) {
            const kind = switch (ref.kind) {
                .ext => "dangling_ext_reference",
                .sub => "dangling_sub_reference",
            };
            const message = switch (ref.kind) {
                .ext => "ExtResource reference does not match any ext_resource id in file",
                .sub => "SubResource reference does not match any sub_resource id in file",
            };
            try report.add(allocator, .err, kind, message, null);
        }
    }

    try node_section_order.validateNodeParentOrder(&report, allocator, doc);

    const missing = scene_connections.missingEndpoints(allocator, doc) catch &.{};
    defer if (missing.len != 0) allocator.free(missing);
    for (missing) |endpoint| {
        const msg = try allocator.print(
            "connection {s}=\"{s}\" names a node that is not in the scene",
            .{ endpoint.field, endpoint.attr },
        );
        defer allocator.free(msg);
        try report.add(allocator, .err, "connection_node_missing", msg, endpoint.section_line);
    }

    try warnControlsUnderNode2D(allocator, doc, &report);
    try checkPropertyTypes(allocator, doc, &report);
    try checkConnectionSignals(allocator, doc, ctx, &report);
    {
        // The check reads scripts into scratch memory; the report copies what
        // it keeps.
        var scratch = std.heap.ArenaAllocator.init(allocator);
        defer scratch.deinit();
        for (try unknownConnectionMethods(scratch.allocator(), doc, ctx)) |note| {
            try report.add(allocator, .warning, "unknown_method", note.message, note.line);
        }
        for (try unknownScriptProperties(scratch.allocator(), doc, ctx)) |note| {
            try report.add(allocator, .warning, "unknown_property", note.message, note.line);
        }
        for (try unknownThemeOverrides(scratch.allocator(), doc, ctx)) |note| {
            try report.add(allocator, .warning, "unknown_theme_override", note.message, note.line);
        }
        // A node-typed export set to a NodePath the header does not list:
        // Godot leaves the variable null and says nothing.
        for (try node_refs.unlisted(scratch.allocator(), doc, .{ .project_root = ctx.project_root, .io = ctx.io })) |item| {
            const msg = try std.fmt.allocPrint(allocator, "{s} on node {s} is set to a NodePath, which is declared as {s}, a node reference, but the node's header does not list it in node_paths, so Godot leaves it null when the scene loads and logs nothing. Any godot-cli write to this scene adds the entry (scene normalize does only that)", .{ item.property, item.node, item.declared });
            defer allocator.free(msg);
            try report.add(allocator, .err, "node_reference_unlisted", msg, item.line);
        }
        // A reference that is listed and still comes out wrong: no node at
        // the path, or a node the variable's type refuses.
        for (try node_refs.targetIssues(scratch.allocator(), doc, .{ .project_root = ctx.project_root, .io = ctx.io })) |item| {
            const msg = try referenceTargetMessage(allocator, item);
            defer allocator.free(msg);
            try report.add(allocator, .err, switch (item.kind) {
                .missing => "node_reference_target_missing",
                .wrong_class => "node_reference_wrong_class",
                .absolute => "node_reference_absolute_path",
            }, msg, item.line);
        }
    }
    // Sections aimed at a node inside an instance. One with a type is a new
    // node to Godot, and one for a node the instanced scene does not have
    // is dropped: both leave the scene looking as if nothing was set.
    {
        var scratch = std.heap.ArenaAllocator.init(allocator);
        defer scratch.deinit();
        const arena = scratch.allocator();
        if (try instance_tree.build(arena, doc, .{ .project_root = ctx.project_root, .io = ctx.io })) |tree| {
            // An override has no type of its own, so its values are checked
            // against the class of the node it changes. A name that class
            // lacks is unknownScriptProperties' to judge, which reads scripts.
            for (doc.sections.items, 0..) |*section, section_index| {
                if (!std.mem.eql(u8, section.header.name, "node")) continue;
                if (section.header.getString("type") != null or section.header.getString("instance") != null) continue;
                const node = (try instance_tree.nodeOfSection(arena, &tree, section_index)) orelse continue;
                if (node.class.len == 0 or class_info.findClass(node.class) == null) continue;
                try checkSectionProperties(allocator, section, node.class, true, true, &report);
            }
            for (tree.redeclared) |item| {
                const section = &doc.sections.items[item.section_index];
                const msg = try std.fmt.allocPrint(arena, "node {s} under {s} has a type, so Godot adds it as a new node, but the instanced scene already has {s}/{s}: that node keeps its own values, and the scene gains a second one beside it. An override of a node inside an instance carries no type. Any godot-cli write to this scene rewrites the section as the override (scene normalize does only that)", .{ section.header.getString("name") orelse "", section.header.getString("parent") orelse "", item.parent, item.name });
                try report.add(allocator, .err, "instance_child_redeclared", msg, section.line);
            }
            for (tree.missing) |item| {
                const section = &doc.sections.items[item.section_index];
                const msg = try std.fmt.allocPrint(arena, "node {s} under {s} overrides a node inside an instance, but {s} has no node there, so Godot drops the section and its values when the scene loads. The node was renamed, moved or removed in that scene, or the name is wrong", .{ item.name, item.parent, item.scene_path orelse "the instanced scene" });
                try report.add(allocator, .warning, "instance_child_missing", msg, section.line);
            }
        }
    }
    return report;
}

/// A Control whose parent is a Node2D has no rect to anchor to, so full-rect
/// anchors give it zero size. Trials 17 and 18 each lost a run to it. Only
/// nodes whose type is a known Control class are checked; instanced nodes
/// have no type here.
fn warnControlsUnderNode2D(allocator: std.mem.Allocator, doc: *const document.Document, report: *Report) !void {
    const node_tree = @import("node_tree.zig");
    var list = node_tree.collectNodes(allocator, doc) catch return;
    defer list.deinit(allocator);
    for (list.nodes) |*node| {
        if (!isControlClass(node.node_type)) continue;
        if (node.parent.len == 0) continue;
        const last = std.mem.lastIndexOfScalar(u8, node.path, '/') orelse continue;
        const parent = node_tree.findByPath(&list, node.path[0..last]) orelse continue;
        if (!isNode2DClass(parent.node_type)) continue;
        try report.add(allocator, .warning, "control_under_node2d", "a Control under a Node2D has no parent rect, so anchors give it no size and it may draw nothing; put UI under a CanvasLayer or another Control", node.section_line);
    }
}

fn isControlClass(name: []const u8) bool {
    return class_info.descendsFrom(name, "Control");
}

fn isNode2DClass(name: []const u8) bool {
    return class_info.descendsFrom(name, "Node2D");
}

/// A signal a node's class does not emit connects cleanly and fails only when
/// the game runs: `pressd` for `pressed` costs a whole run to find. Trial 19
/// asked for this.
///
/// A node carrying a script is left alone, because a script may declare its
/// own signals and this check cannot see the file from here; `scene
/// connection add` does read the script when it has the project root.
fn checkConnectionSignals(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext, report: *Report) !void {
    const node_tree = @import("node_tree.zig");
    var list = node_tree.collectNodes(allocator, doc) catch return;
    defer list.deinit(allocator);

    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "connection")) continue;
        const signal = section.header.getString("signal") orelse continue;
        const from = section.header.getString("from") orelse continue;

        const path = if (std.mem.eql(u8, from, "."))
            list.nodes[0].path
        else
            try allocator.print("{s}/{s}", .{ list.nodes[0].path, from });
        defer if (!std.mem.eql(u8, from, ".")) allocator.free(path);

        const node = node_tree.findByPath(&list, path) orelse continue;
        // An instanced node's class lives in the other scene.
        if (node.instance != null) continue;

        const known = class_info.hasSignal(node.node_type, signal) orelse continue;
        if (known) continue;

        // The class does not emit it, so the node's script is the remaining
        // way it could be real. Read the script when the caller gave a
        // project root; without one, a scripted node stays exempt.
        if (scriptOf(doc, node.section_index)) |script_ref| {
            switch (scriptDeclaresSignal(allocator, doc, ctx, script_ref, signal)) {
                .declares => continue,
                .unreadable => continue,
                .absent => {},
            }
        }

        const msg = try allocator.print(
            "{s} does not emit a signal named {s}, and its script does not declare one either, so this connection never fires; check the spelling, or add `signal {s}` to the script",
            .{ node.node_type, signal, signal },
        );
        defer allocator.free(msg);
        try report.add(allocator, .err, "unknown_signal", msg, section.line);
    }
}

/// Connections whose receiver has no method by that name: not in its
/// script, nor in what the script extends, nor in its class. Godot loads the
/// scene and logs "Method not found" each time the signal fires, so a typo
/// (`_on_sitt`) only shows at run time; trial 41 connected one in a dry run.
/// Anything the check cannot read (an instanced receiver, a script outside
/// the project, a class not in the table) is left alone.
pub fn unknownConnectionMethods(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext) ![]WriteNote {
    const node_tree = @import("node_tree.zig");
    var found: std.ArrayList(WriteNote) = .empty;
    var list = node_tree.collectNodes(allocator, doc) catch return found.items;
    if (list.nodes.len == 0) return found.items;

    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "connection")) continue;
        const to = section.header.getString("to") orelse continue;
        const method = section.header.getString("method") orelse continue;
        const path = if (std.mem.eql(u8, to, "."))
            list.nodes[0].path
        else
            try allocator.print("{s}/{s}", .{ list.nodes[0].path, to });
        const node = node_tree.findByPath(&list, path) orelse continue;
        if (node.instance != null) continue;

        const message = if (scriptOf(doc, node.section_index)) |script_ref| blk: {
            const res_path = extPathOf(doc, script_ref) orelse continue;
            const where = scriptChainHasMethod(allocator, ctx, res_path, method) orelse continue;
            if (where.found) continue;
            break :blk try allocator.print(
                "{s} has no method {s}: its script {s}{s} defines none by that name, and {s} has none, so the signal calls nothing and Godot logs \"Method not found\" each time it fires. Check the spelling, or add func {s}() to the script",
                .{ node.name, method, res_path, if (where.depth > 1) " and the scripts it extends" else "", where.base, method },
            );
        } else blk: {
            const has = class_info.hasMethod(node.node_type, method) orelse continue;
            if (has) continue;
            break :blk try allocator.print(
                "{s} has no method {s}: it has no script, and {s} has none by that name, so the signal calls nothing and Godot logs \"Method not found\" each time it fires. Attach a script that defines it, or connect to a method {s} has",
                .{ node.name, method, node.node_type, node.node_type },
            );
        };
        try found.append(allocator, .{
            .key = try allocator.print("{s}|{s}|{s}|{s}", .{ section.header.getString("signal") orelse "", section.header.getString("from") orelse "", to, method }),
            .message = message,
            .line = section.line,
        });
    }
    return found.items;
}

/// A GDScript the check can read: a `res://` file, or a built-in script's
/// source, which the scene carries in a GDScript sub_resource.
const ScriptStart = union(enum) {
    path: []const u8,
    source: []const u8,

    fn key(self: ScriptStart) []const u8 {
        return switch (self) {
            inline else => |text| text,
        };
    }

    fn describe(self: ScriptStart) []const u8 {
        return switch (self) {
            .path => |path| path,
            .source => "its built-in script",
        };
    }
};

/// A node's `script` line: none, a GDScript the check can read, or something
/// it cannot (C#, a missing resource).
const ScriptRef = union(enum) { none, script: ScriptStart, unreadable };

fn scriptRefOf(allocator: std.mem.Allocator, doc: *const document.Document, section: *const document.Section) ScriptRef {
    const value = propertyValueOf(section, "script") orelse return .none;
    if (std.mem.eql(u8, value, "null")) return .none;
    if (std.mem.startsWith(u8, value, "SubResource(")) {
        const id = quotedArgument(value) orelse return .unreadable;
        for (doc.sections.items) |*sub| {
            if (!std.mem.eql(u8, sub.header.name, "sub_resource")) continue;
            if (!std.mem.eql(u8, sub.header.getString("id") orelse continue, id)) continue;
            if (!std.mem.eql(u8, sub.header.getString("type") orelse "", "GDScript")) return .unreadable;
            const text = propertyValueOf(sub, "script/source") orelse return .unreadable;
            const source = lex.parseQuotedString(allocator, text) catch return .unreadable;
            return .{ .script = .{ .source = source } };
        }
        return .unreadable;
    }
    if (!std.mem.startsWith(u8, value, "ExtResource(")) return .unreadable;
    const path = extPathOf(doc, value) orelse return .unreadable;
    if (!std.mem.startsWith(u8, path, "res://") or !std.mem.endsWith(u8, path, ".gd")) return .unreadable;
    return .{ .script = .{ .path = path } };
}

pub fn propertyValueOf(section: *const document.Section, name: []const u8) ?[]const u8 {
    for (section.properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line.raw[0..equals], " \t"), name)) continue;
        return std.mem.trim(u8, line.raw[equals + 1 ..], " \t\r\n");
    }
    return null;
}

/// `x` from `SubResource("x")`.
fn quotedArgument(value: []const u8) ?[]const u8 {
    const open_quote = std.mem.indexOfScalar(u8, value, '"') orelse return null;
    const rest = value[open_quote + 1 ..];
    const close_quote = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    return rest[0..close_quote];
}

/// The class and script an instanced scene gives the node that instances
/// it: its root's, following the root's own `instance=` when that scene
/// inherits another. Null when a link cannot be read.
const InstancedRoot = struct { class: []const u8, script: ?ScriptStart };

fn instancedRoot(allocator: std.mem.Allocator, ctx: ValidateContext, res_path: []const u8, depth: usize) ?InstancedRoot {
    if (depth > 8) return null;
    const root = ctx.project_root orelse return null;
    const io = ctx.io orelse return null;
    if (!std.mem.startsWith(u8, res_path, "res://") or !std.mem.endsWith(u8, res_path, ".tscn")) return null;
    const full = std.fs.path.join(allocator, &.{ root, res_path["res://".len..] }) catch return null;
    const doc = allocator.create(document.Document) catch return null;
    doc.* = document.parseFile(allocator, io, full) catch return null;
    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        const own: ?ScriptStart = switch (scriptRefOf(allocator, doc, section)) {
            .none => null,
            .script => |script| script,
            .unreadable => return null,
        };
        if (section.header.getString("type")) |class| return .{ .class = class, .script = own };
        const inherited = extPathOf(doc, section.header.getString("instance") orelse return null) orelse return null;
        var base = instancedRoot(allocator, ctx, inherited, depth + 1) orelse return null;
        if (own) |script| base.script = script;
        return base;
    }
    return null;
}

/// Every member variable a GDScript and the scripts it extends declare. Null
/// when a link cannot be read, the chain ends in a class the table does not
/// carry, or a script answers properties itself (`_set`,
/// `_get_property_list`), since then any name may be real.
const ChainVariables = struct {
    names: []const []const u8,
    /// Parallel to `names`: whether each holds a float or an int.
    kinds: []const gdscript_scan.NumberKind,
    depth: usize,
};

fn scriptChainVariables(allocator: std.mem.Allocator, ctx: ValidateContext, start: ScriptStart) ?ChainVariables {
    const root = ctx.project_root orelse return null;
    const io = ctx.io orelse return null;
    var names: std.ArrayList([]const u8) = .empty;
    var kinds: std.ArrayList(gdscript_scan.NumberKind) = .empty;
    var next = start;
    var depth: usize = 0;
    while (depth < 16) : (depth += 1) {
        const source = switch (next) {
            .source => |text| text,
            .path => |res_path| blk: {
                if (!std.mem.startsWith(u8, res_path, "res://") or !std.mem.endsWith(u8, res_path, ".gd")) return null;
                const full = std.fs.path.join(allocator, &.{ root, res_path["res://".len..] }) catch return null;
                break :blk std.Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(4 * 1024 * 1024)) catch return null;
            },
        };
        const interface = gdscript_scan.parseScript(allocator, source) catch return null;
        if (interface.definesFunction("_set") or interface.definesFunction("_get_property_list")) return null;
        names.appendSlice(allocator, interface.variables) catch return null;
        for (interface.variables, 0..) |_, i| {
            kinds.append(allocator, if (i < interface.variable_kinds.len) interface.variable_kinds[i] else .unknown) catch return null;
        }
        if (interface.extends.len == 0) return null;
        if (std.mem.startsWith(u8, interface.extends, "res://")) {
            next = .{ .path = interface.extends };
            continue;
        }
        if (class_info.findClass(interface.extends) != null) return .{ .names = names.items, .kinds = kinds.items, .depth = depth + 1 };
        next = .{ .path = findClassNameScript(allocator, io, root, interface.extends) orelse return null };
    }
    return null;
}

/// Whether a node section's script (its own, or an instanced scene root's)
/// declares `property` as a float (true) or an int (false); null when it
/// says neither or cannot be read. Allocates without freeing: pass an arena.
pub fn scriptNumberKind(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext, section: *const document.Section, property: []const u8) ?bool {
    if (ctx.project_root == null or ctx.io == null) return null;
    const own = scriptRefOf(allocator, doc, section);
    if (own == .unreadable) return null;
    const start: ScriptStart = if (section.header.getString("type") != null)
        (if (own == .script) own.script else return null)
    else if (section.header.getString("instance")) |instance| blk: {
        if (own == .script) break :blk own.script;
        const scene_path = extPathOf(doc, instance) orelse return null;
        const base = instancedRoot(allocator, ctx, scene_path, 0) orelse return null;
        break :blk base.script orelse return null;
    } else return null;
    const chain = scriptChainVariables(allocator, ctx, start) orelse return null;
    for (chain.names, chain.kinds) |name, kind| {
        if (!std.mem.eql(u8, name, property)) continue;
        return switch (kind) {
            .float => true,
            .int => false,
            .unknown => null,
        };
    }
    return null;
}

/// Property lines on a scripted or instanced node that neither the node's
/// class nor its script declares. Godot's loader calls `set` and ignores
/// whether it took (`packed_scene.cpp`, SceneState::instantiate), so the
/// value never reaches the node, nothing is logged, and the editor's next
/// save drops the line. `max_helth = 50` on an instanced health bar used to
/// pass validate, since a script's variables were out of its sight; with
/// the project root it reads the script and what it extends, and an
/// instanced scene's root. Anything it cannot read is left alone.
pub fn unknownScriptProperties(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext) ![]WriteNote {
    var found: std.ArrayList(WriteNote) = .empty;
    if (ctx.project_root == null or ctx.io == null) return found.items;
    var chains: std.StringHashMapUnmanaged(?ChainVariables) = .empty;

    var tree: ?instance_tree.Tree = null;
    var tree_built = false;

    for (doc.sections.items, 0..) |*section, section_index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        const own = scriptRefOf(allocator, doc, section);
        if (own == .unreadable) continue;
        var class: []const u8 = undefined;
        var script: ?ScriptStart = null;
        var instanced_from: ?[]const u8 = null;
        if (section.header.getString("type")) |node_type| {
            // A plain node is checkProperty's; only a script widens it.
            if (own != .script) continue;
            class = node_type;
            script = own.script;
        } else if (section.header.getString("instance")) |instance| {
            const scene_path = extPathOf(doc, instance) orelse continue;
            const base = instancedRoot(allocator, ctx, scene_path, 0) orelse continue;
            class = base.class;
            script = if (own == .script) own.script else base.script;
            instanced_from = scene_path;
        } else {
            // An override of a node inside an instance: the scene that made
            // the node says what class it is and which script it carries.
            if (!tree_built) {
                tree = try instance_tree.build(allocator, doc, .{ .project_root = ctx.project_root, .io = ctx.io });
                tree_built = true;
            }
            const built = if (tree) |*value| value else continue;
            const node = (try instance_tree.nodeOfSection(allocator, built, section_index)) orelse continue;
            if (node.class.len == 0 or node.unread) continue;
            class = node.class;
            if (node.source_doc) |source| {
                const made = scriptRefOf(allocator, source, &source.sections.items[node.source_section]);
                if (made == .unreadable) continue;
                if (own == .script) {
                    script = own.script;
                } else if (made == .script) {
                    script = made.script;
                } else if (node.scene_path) |scene_path| {
                    script = (instancedRoot(allocator, ctx, scene_path, 0) orelse continue).script;
                }
            } else {
                // A node read from a binary scene, a model's: its table says
                // whether it carries a script. One it does carry is not
                // read, so a name the class lacks is left alone there.
                if (node.binary_script != false or node.scene_path != null) continue;
                if (own == .script) script = own.script;
            }
        }

        if (class_info.findClass(class) == null) continue;
        var variables: []const []const u8 = &.{};
        var chain_depth: usize = 0;
        if (script) |start| {
            const entry = try chains.getOrPut(allocator, start.key());
            if (!entry.found_existing) entry.value_ptr.* = scriptChainVariables(allocator, ctx, start);
            const chain = entry.value_ptr.* orelse continue;
            variables = chain.names;
            chain_depth = chain.depth;
        }

        const node_name = section.header.getString("name") orelse "";
        const parent = section.header.getString("parent") orelse "";
        for (section.properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            const name = std.mem.trim(u8, line.raw[0..equals], " \t");
            if (name.len == 0 or std.mem.eql(u8, name, "script")) continue;
            if (std.mem.indexOfScalar(u8, name, '/') != null) continue;
            if (isInternalProperty(name) or isDynamicProperty(class, name)) continue;
            if (class_info.findProperty(class, name) != null) continue;
            if (containsName(variables, name)) continue;

            var candidates: std.ArrayList([]const u8) = .empty;
            try candidates.appendSlice(allocator, variables);
            var current = class;
            var hops: usize = 0;
            while (class_info.findClass(current)) |info| : (hops += 1) {
                if (hops > 64) break;
                for (info.properties) |property| try candidates.append(allocator, property.name);
                if (info.inherits.len == 0) break;
                current = info.inherits;
            }
            const suggestion = if (edit_distance.closest(name, candidates.items)) |near|
                try allocator.print(" Did you mean {s}?", .{near})
            else
                "";

            const class_text = if (instanced_from) |scene_path|
                try allocator.print("{s} (the root of {s})", .{ class, scene_path })
            else
                class;
            const owner = if (script) |start|
                try allocator.print("neither {s} nor {s}{s} declares", .{ class_text, start.describe(), if (chain_depth > 1) " and the scripts it extends" else "" })
            else
                try allocator.print("{s} does not have and no script adds", .{class_text});
            try found.append(allocator, .{
                .key = try allocator.print("{s}|{s}|{s}", .{ parent, node_name, name }),
                .message = try allocator.print(
                    "{s} sets {s}, which {s}, so Godot sets nothing and says nothing: the value never reaches the node, and the editor's next save drops the line.{s}",
                    .{ node_name, name, owner, suggestion },
                ),
                .line = section.line,
            });
        }
    }
    return found.items;
}

/// The Variant kinds a theme override of each data type takes. Godot
/// converts a float for an int item, so a float is let through there.
const theme_override_kinds = [_]struct { prefix: []const u8, type_name: []const u8, kinds: []const []const u8 }{
    .{ .prefix = "theme_override_colors/", .type_name = "a Color", .kinds = &.{"color"} },
    .{ .prefix = "theme_override_constants/", .type_name = "an int", .kinds = &.{ "integer", "float" } },
    .{ .prefix = "theme_override_font_sizes/", .type_name = "an int", .kinds = &.{ "integer", "float" } },
    .{ .prefix = "theme_override_fonts/", .type_name = "a Font", .kinds = &.{ "ext_resource", "sub_resource", "resource", "null" } },
    .{ .prefix = "theme_override_icons/", .type_name = "a Texture2D", .kinds = &.{ "ext_resource", "sub_resource", "resource", "null" } },
    .{ .prefix = "theme_override_styles/", .type_name = "a StyleBox", .kinds = &.{ "ext_resource", "sub_resource", "resource", "null" } },
    .{ .prefix = "theme_override_sounds/", .type_name = "an AudioStream", .kinds = &.{ "ext_resource", "sub_resource", "resource", "null" } },
};

/// Theme overrides a node's class does not offer, and ones whose value is
/// the wrong type. Control::_set stores an override of any name, but only
/// the class's own theme items are drawn with or listed for saving
/// (`control.cpp`, Control::_get_property_list), so
/// `theme_override_colors/font_colour` changes nothing and the editor's next
/// save drops it; a class that is not a Control or a Window takes none at
/// all. The names come from the engine (tools/gen_theme_overrides.sh). An
/// instanced node is checked against its scene's root when the project root
/// lets that be read.
pub fn unknownThemeOverrides(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext) ![]WriteNote {
    const variant_parse = @import("variant/parse.zig");
    var found: std.ArrayList(WriteNote) = .empty;
    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        var has_override = false;
        for (section.properties.items) |line| {
            if (std.mem.startsWith(u8, line.raw, "theme_override_")) has_override = true;
        }
        if (!has_override) continue;

        var instanced_from: ?[]const u8 = null;
        const class = if (section.header.getString("type")) |node_type| node_type else blk: {
            const instance = section.header.getString("instance") orelse continue;
            const scene_path = extPathOf(doc, instance) orelse continue;
            instanced_from = scene_path;
            break :blk (instancedRoot(allocator, ctx, scene_path, 0) orelse continue).class;
        };
        if (class_info.findClass(class) == null) continue;
        const themed = class_info.descendsFrom(class, "Control") or class_info.descendsFrom(class, "Window");
        const offered = class_info.themeOverrides(class);
        if (themed and offered == null) continue;

        const node_name = section.header.getString("name") orelse "";
        const parent = section.header.getString("parent") orelse "";
        const class_text = if (instanced_from) |scene_path| try allocator.print("{s} (the root of {s})", .{ class, scene_path }) else class;
        for (section.properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            const name = std.mem.trim(u8, line.raw[0..equals], " \t");
            if (!std.mem.startsWith(u8, name, "theme_override_")) continue;
            const slash = std.mem.indexOfScalar(u8, name, '/') orelse continue;
            const item = name[slash + 1 ..];

            const message = if (!themed)
                try allocator.print(
                    "{s} sets {s}, but {s} is not a Control or a Window and takes no theme overrides, so Godot sets nothing and says nothing, and the editor's next save drops the line",
                    .{ node_name, name, class_text },
                )
            else if (!containsName(offered.?, name)) blk: {
                // The item under another data type is the likeliest mistake
                // (`theme_override_constants/font_color`), then a misspelling.
                var same_item: ?[]const u8 = null;
                for (offered.?) |candidate| {
                    const candidate_slash = std.mem.indexOfScalar(u8, candidate, '/') orelse continue;
                    if (std.mem.eql(u8, candidate[candidate_slash + 1 ..], item)) same_item = candidate;
                }
                const near = same_item orelse edit_distance.closest(name, offered.?);
                break :blk try allocator.print(
                    "{s} sets {s}, which {s} has no theme item for: the override is stored, nothing draws with it, and the editor's next save drops the line.{s}{s}{s}",
                    .{ node_name, name, class_text, if (near != null) " Did you mean " else "", near orelse "", if (near != null) "?" else "" },
                );
            } else blk: {
                const value_text = std.mem.trim(u8, line.raw[equals + 1 ..], " \t");
                const expected = for (theme_override_kinds) |entry| {
                    if (std.mem.startsWith(u8, name, entry.prefix)) break entry;
                } else continue;
                var value = variant_parse.parsePropertyValue(allocator, value_text) catch continue;
                const kind = @tagName(value.kind);
                value.deinit(allocator);
                if (containsName(expected.kinds, kind)) continue;
                const article = if (std.mem.indexOfScalar(u8, "aeiou", kind[0]) != null) "an" else "a";
                break :blk try allocator.print(
                    "{s} sets {s} to {s} {s}, and the override takes {s}: Godot converts what it can, so only the running frame shows the damage",
                    .{ node_name, name, article, kind, expected.type_name },
                );
            };
            try found.append(allocator, .{
                .key = try allocator.print("{s}|{s}|{s}", .{ parent, node_name, name }),
                .message = message,
                .line = section.line,
            });
        }
    }
    return found.items;
}

fn containsName(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| if (std.mem.eql(u8, candidate, name)) return true;
    return false;
}

/// The `path` of the ext_resource a value such as `ExtResource("1_abc")`
/// names.
pub fn extPathOf(doc: *const document.Document, ref: []const u8) ?[]const u8 {
    const open_quote = std.mem.indexOfScalar(u8, ref, '"') orelse return null;
    const rest = ref[open_quote + 1 ..];
    const close_quote = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    const id = rest[0..close_quote];
    for (doc.sections.items) |section| {
        if (!std.mem.eql(u8, section.header.name, "ext_resource")) continue;
        const section_id = section.header.getString("id") orelse continue;
        if (std.mem.eql(u8, section_id, id)) return section.header.getString("path");
    }
    return null;
}

const MethodLookup = struct {
    found: bool,
    /// The engine class the chain ends in.
    base: []const u8,
    /// How many scripts were read.
    depth: usize,
};

const ChainTarget = union(enum) { method: []const u8, signal: []const u8 };

fn scriptChainHasMethod(allocator: std.mem.Allocator, ctx: ValidateContext, start: []const u8, method: []const u8) ?MethodLookup {
    return scriptChainFind(allocator, ctx, start, .{ .method = method });
}

/// Follow a GDScript and what it extends, by path or by class_name, to an
/// engine class, looking for `func <method>` or `signal <name>`. Null when a
/// link cannot be read or the chain ends somewhere the class table does not
/// cover.
fn scriptChainFind(allocator: std.mem.Allocator, ctx: ValidateContext, start: []const u8, target: ChainTarget) ?MethodLookup {
    const root = ctx.project_root orelse return null;
    const io = ctx.io orelse return null;
    var res_path = start;
    var depth: usize = 0;
    while (depth < 16) : (depth += 1) {
        if (!std.mem.startsWith(u8, res_path, "res://") or !std.mem.endsWith(u8, res_path, ".gd")) return null;
        const full = std.fs.path.join(allocator, &.{ root, res_path["res://".len..] }) catch return null;
        const source = std.Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(4 * 1024 * 1024)) catch return null;
        const interface = gdscript_scan.parseScript(allocator, source) catch return null;
        const here = switch (target) {
            .method => |method| interface.definesFunction(method),
            .signal => |signal| for (interface.signals) |declared| {
                if (std.mem.eql(u8, declared.name, signal)) break true;
            } else false,
        };
        if (here) return .{ .found = true, .base = "", .depth = depth + 1 };
        // No extends is RefCounted, which no node script can be.
        if (interface.extends.len == 0) return null;
        if (std.mem.startsWith(u8, interface.extends, "res://")) {
            res_path = interface.extends;
            continue;
        }
        if (class_info.findClass(interface.extends) != null) {
            const has = switch (target) {
                .method => |method| class_info.hasMethod(interface.extends, method),
                .signal => |signal| class_info.hasSignal(interface.extends, signal),
            } orelse return null;
            return .{ .found = has, .base = interface.extends, .depth = depth + 1 };
        }
        res_path = findClassNameScript(allocator, io, root, interface.extends) orelse return null;
    }
    return null;
}

/// The script that declares `class_name <name>`, searched for under the
/// project root (not .godot/). Null when none or more than one does.
pub fn findClassNameScript(allocator: std.mem.Allocator, io: std.Io, root: []const u8, name: []const u8) ?[]const u8 {
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var walker = dir.walk(allocator) catch return null;
    defer walker.deinit();
    var match: ?[]const u8 = null;
    while (walker.next(io) catch return null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".gd")) continue;
        if (std.mem.startsWith(u8, entry.path, ".godot")) continue;
        const source = dir.readFileAlloc(io, entry.path, allocator, .limited(4 * 1024 * 1024)) catch continue;
        const interface = gdscript_scan.parseScript(allocator, source) catch continue;
        if (!std.mem.eql(u8, interface.class_name, name)) continue;
        if (match != null) return null;
        var res: std.ArrayList(u8) = .empty;
        res.appendSlice(allocator, "res://") catch return null;
        for (entry.path) |c| res.append(allocator, if (c == '\\') '/' else c) catch return null;
        match = res.items;
    }
    return match;
}

fn section_for(doc: *const document.Document, index: usize) ?*const document.Section {
    if (index >= doc.sections.items.len) return null;
    return &doc.sections.items[index];
}

/// The raw value of the node's `script` property, e.g. `ExtResource("Script_main")`.
fn scriptOf(doc: *const document.Document, section_index: usize) ?[]const u8 {
    if (section_index >= doc.sections.items.len) return null;
    for (doc.sections.items[section_index].properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line.raw[0..equals], " \t"), "script")) continue;
        return std.mem.trim(u8, line.raw[equals + 1 ..], " \t");
    }
    return null;
}

const SignalInScript = enum { declares, absent, unreadable };

/// Whether the GDScript the node carries declares the signal itself. A script
/// can add signals its class never had, which is why a scripted node used to
/// be skipped wholesale; reading the file turns that exemption into an answer.
fn scriptDeclaresSignal(
    allocator: std.mem.Allocator,
    doc: *const document.Document,
    ctx: ValidateContext,
    script_ref: []const u8,
    signal: []const u8,
) SignalInScript {
    const root = ctx.project_root orelse return .unreadable;
    const io = ctx.io orelse return .unreadable;

    // script = ExtResource("Script_main") -> the section with that id.
    const open_quote = std.mem.indexOfScalar(u8, script_ref, '"') orelse return .unreadable;
    const rest = script_ref[open_quote + 1 ..];
    const close_quote = std.mem.indexOfScalar(u8, rest, '"') orelse return .unreadable;
    const id = rest[0..close_quote];

    var res_path: ?[]const u8 = null;
    for (doc.sections.items) |section| {
        if (!std.mem.eql(u8, section.header.name, "ext_resource")) continue;
        const section_id = section.header.getString("id") orelse continue;
        if (!std.mem.eql(u8, section_id, id)) continue;
        res_path = section.header.getString("path");
        break;
    }
    const path = res_path orelse return .unreadable;
    if (!std.mem.startsWith(u8, path, "res://")) return .unreadable;

    _ = io;
    _ = root;
    // The signal may be declared by a script this one extends, as in
    // Godot's own finite_state_machine demo; follow the chain, which ends in
    // an engine class whose signals the caller has already checked.
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const found = scriptChainFind(scratch.allocator(), ctx, path, .{ .signal = signal }) orelse return .unreadable;
    return if (found.found) .declares else .absent;
}

/// A property whose value is the wrong Variant type for its class passes
/// every other check and runs: Godot coerces it, and only the frame shows the
/// damage. Trials 17, 18 and 19 each asked for this.
///
/// Conservative by construction: a class the table does not carry, a property
/// it does not declare (theme overrides, a script's exports, `metadata/*`),
/// and a value that does not parse are all left alone, because a false report
/// on a correct scene costs more than a missed one.
/// Properties Godot registers as `PROPERTY_USAGE_INTERNAL`: saved to `.tscn`
/// like any other, but left out of the class reference the table is generated
/// from, so they read as unknown while being exactly what the editor writes.
/// `layout_mode` and `anchors_preset` are on every Control the editor has
/// touched. Refresh with:
///   grep -rn 'ADD_PROPERTY(PropertyInfo' scene/ servers/ core/ \
///     | grep PROPERTY_USAGE_INTERNAL
const internal_properties = [_][]const u8{
    "__data__",   "_blend_shape_names",       "_bundled",                 "_data",
    "_ids",       "_images",                  "_limits",                  "_source",
    "_surfaces",  "_uses_packed_directional", "_versions",                "anchors_preset",
    "animations", "bones",                    "data",                     "filters",
    "image",      "indices",                  "layout_mode",              "light_textures",
    "messages",   "obstruction_outlines",     "outlines",                 "polygons",
    "probe_data", "projected_obstructions",   "resources",                "traversable_outlines",
    "triangles",  "user_data",                "uses_spherical_harmonics", "vertices",
};

fn isInternalProperty(name: []const u8) bool {
    for (internal_properties) |internal| {
        if (std.mem.eql(u8, name, internal)) return true;
    }
    return false;
}

/// Properties a class answers through `_set` and `_get` rather than
/// registering, so the class reference never lists them, though the editor
/// saves them. Found by sweeping Godot's demo projects; each is in the named
/// class's `_set` in the engine source.
const dynamic_properties = [_]struct { class: []const u8, name: []const u8 }{
    .{ .class = "PhysicalBone3D", .name = "bone_name" },
    .{ .class = "Bone2D", .name = "auto_calculate_length_and_angle" },
    .{ .class = "Bone2D", .name = "bone_angle" },
    .{ .class = "Bone2D", .name = "length" },
    .{ .class = "AudioListener3D", .name = "current" },
    .{ .class = "SoftBody3D", .name = "pinned_points" },
    .{ .class = "TileMapPattern", .name = "tile_data" },
    .{ .class = "AnimationNodeBlendTree", .name = "node_connections" },
    .{ .class = "AnimationNodeStateMachine", .name = "transitions" },
    .{ .class = "AnimationNodeStateMachine", .name = "graph_offset" },
};

fn isDynamicProperty(class_name: []const u8, name: []const u8) bool {
    for (dynamic_properties) |entry| {
        if (std.mem.eql(u8, entry.name, name) and class_info.descendsFrom(class_name, entry.class)) return true;
    }
    return false;
}

/// Whether a script is attached, whose `@export` vars the class table cannot
/// know about.
fn sectionHasScript(section: anytype) bool {
    for (section.properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        const name = std.mem.trim(u8, line.raw[0..equals], " \t");
        if (std.mem.eql(u8, name, "script")) return true;
    }
    return false;
}

/// Node3D placement properties Godot never writes. `node_3d.cpp` gives
/// position, rotation, quaternion, basis and scale PROPERTY_USAGE_EDITOR and
/// the rest PROPERTY_USAGE_NONE; only `transform` has storage, and
/// `_validate_property` only ever narrows these. No Node3D subclass in the
/// class table declares its own property by any of these names.
fn isWriteNote(name: []const u8) bool {
    const names = [_][]const u8{ "position", "rotation", "rotation_degrees", "quaternion", "basis", "scale", "global_transform", "global_position", "global_basis", "global_rotation", "global_rotation_degrees" };
    for (names) |candidate| if (std.mem.eql(u8, name, candidate)) return true;
    return false;
}

fn unstoredPlacementMessage(allocator: std.mem.Allocator, node_type: []const u8, name: []const u8) ![]u8 {
    return allocator.print(
        "{s}.{s} is never saved: a 3D node stores its placement as transform, so Godot loads this line and then writes transform in its place on the next save. scene normalize <this scene> rewrites the line as that transform; to set it by hand, Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, x, y, z) places the node at (x, y, z)",
        .{ node_type, name },
    );
}

/// Whether a `res://` path is a file in the project; null when there is no
/// project root to look under.
fn resExists(allocator: std.mem.Allocator, ctx: ValidateContext, res_path: []const u8) ?bool {
    const project_root = ctx.project_root orelse return null;
    const io = ctx.io orelse return null;
    const fs_path = (project_config.resPathToFilesystem(allocator, project_root, res_path) catch return null) orelse return null;
    defer allocator.free(fs_path);
    std.Io.Dir.cwd().access(io, fs_path, .{}) catch return false;
    return true;
}

fn referenceTargetMessage(allocator: std.mem.Allocator, item: node_refs.TargetIssue) ![]u8 {
    return switch (item.kind) {
        .absolute => std.fmt.allocPrint(allocator, "{s} on node {s} is set to {s}, a path from the root of the running tree. Godot follows a node reference while it builds the scene, before the scene is in the tree, where such a path finds nothing: the variable is null and the log says \"Can't use get_node() with absolute paths from outside the active scene tree\". Write the path from {s} itself (../Sibling), or %Name for a node with a unique name", .{ item.property, item.node, item.path, item.node }),
        .missing => if (std.mem.indexOfScalar(u8, item.path, '%') != null)
            std.fmt.allocPrint(allocator, "{s} on node {s} points at {s}, and no node the scene owns has that unique name (unique_name_in_owner = true), so Godot sets the variable to null when the scene loads and logs nothing", .{ item.property, item.node, item.path })
        else
            std.fmt.allocPrint(allocator, "{s} on node {s} points at {s}, and there is no node there: the path is followed from {s} itself and stops at {s}, so Godot sets the variable to null when the scene loads and logs nothing{s}{s}", .{
                item.property,
                item.node,
                item.path,
                item.node,
                if (std.mem.eql(u8, item.reached, ".")) "the scene root" else item.reached,
                if (item.stopped_at_holder) ". A path to a sibling starts with ../" else "",
                if (item.reached_children.len == 0) "" else try std.fmt.allocPrint(allocator, ". The nodes at the place it stops are: {s}{s}. scene set-property <this scene> --node-name {s} --property {s} --value 'NodePath(\"{s}\")' sets the path", .{
                    try std.mem.join(allocator, ", ", item.reached_children),
                    if (item.reached_fitting.len == 0) "" else try std.fmt.allocPrint(allocator, " (of those, {s} {s} the declared type {s})", .{ try std.mem.join(allocator, ", ", item.reached_fitting), if (item.reached_fitting.len == 1) "fits" else "fit", item.declared }),
                    item.node,
                    item.property,
                    if (item.suggested_path.len != 0) item.suggested_path else "<path>",
                }),
            }),
        .wrong_class => std.fmt.allocPrint(allocator, "{s} on node {s} points at {s}, which is a {s}, but the script declares {s} as {s}, so the variable does not take it and is null when the scene loads", .{ item.property, item.node, item.path, item.found_class, item.property, item.declared }),
    };
}

/// `unstoredPlacements` for overrides: a `position`, `rotation` or `scale`
/// set on a 3D node inside an instance, whose class the instanced scene
/// gives. Godot never stores those either.
pub fn unstoredOverridePlacements(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext) ![]WriteNote {
    var found: std.ArrayList(WriteNote) = .empty;
    if (ctx.project_root == null or ctx.io == null) return found.items;
    var tree: ?instance_tree.Tree = null;
    var tree_built = false;
    for (doc.sections.items, 0..) |*section, section_index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        if (section.header.getString("type") != null or section.header.getString("instance") != null) continue;
        var placed = false;
        for (section.properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            if (isWriteNote(std.mem.trim(u8, line.raw[0..equals], " \t"))) placed = true;
        }
        if (!placed) continue;
        if (!tree_built) {
            tree = try instance_tree.build(allocator, doc, .{ .project_root = ctx.project_root, .io = ctx.io });
            tree_built = true;
        }
        const built = if (tree) |*value| value else continue;
        const node = (try instance_tree.nodeOfSection(allocator, built, section_index)) orelse continue;
        if (node.class.len == 0 or class_info.findClass(node.class) == null or !class_info.descendsFrom(node.class, "Node3D")) continue;
        const node_name = section.header.getString("name") orelse "";
        const parent = section.header.getString("parent") orelse "";
        for (section.properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            const name = std.mem.trim(u8, line.raw[0..equals], " \t");
            if (!isWriteNote(name) or class_info.findProperty(node.class, name) == null) continue;
            const base = try unstoredPlacementMessage(allocator, node.class, name);
            try found.append(allocator, .{
                .key = try allocator.print("{s}|{s}|{s}", .{ parent, node_name, name }),
                .message = try allocator.print("{s}: {s}. This node is inside an instance, so its transform also carries the placement the instanced scene gave it, which a transform written here replaces", .{ node_name, base }),
            });
        }
    }
    return found.items;
}

/// The node section of `doc` at `parts`, the node's path under the scene's
/// root; the root itself for no parts.
fn sectionAtPath(allocator: std.mem.Allocator, doc: *const document.Document, parts: []const []const u8) !?*const document.Section {
    const want_parent = if (parts.len <= 1) "." else try std.mem.join(allocator, "/", parts[0 .. parts.len - 1]);
    for (doc.sections.items) |*candidate| {
        if (!std.mem.eql(u8, candidate.header.name, "node")) continue;
        const parent = candidate.header.getString("parent") orelse {
            if (parts.len == 0) return candidate;
            continue;
        };
        if (parts.len == 0) continue;
        if (std.mem.eql(u8, parent, want_parent) and std.mem.eql(u8, candidate.header.getString("name") orelse "", parts[parts.len - 1])) return candidate;
    }
    return null;
}

fn appendPlacementLines(allocator: std.mem.Allocator, out: *std.ArrayList([]const u8), section: *const document.Section) !void {
    for (section.properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        const name = std.mem.trim(u8, line.raw[0..equals], " \t");
        // One that changes how the others are read goes along, so the fold
        // sees it and leaves the node alone.
        if (std.mem.eql(u8, name, "transform") or isWriteNote(name) or placement_fold.isBlocker(name)) try out.append(allocator, line.raw);
    }
}

/// The placement lines Godot has applied to the node at `parts` of `doc` by
/// the time `doc`'s own section for it is read, oldest first: those of the
/// section that makes the node, in whichever scene that is, then those of
/// each override between. With `own`, `doc`'s section is counted too. False
/// when the chain cannot be followed to a section with a type, as through a
/// model, whose placement is in its import.
fn placementBefore(allocator: std.mem.Allocator, ctx: ValidateContext, doc: *const document.Document, parts: []const []const u8, own: bool, depth: usize, binary_made: ?[]const u8, out: *std.ArrayList([]const u8)) !bool {
    if (depth > 8) return false;
    const here = try sectionAtPath(allocator, doc, parts);
    if (here) |section| {
        if (section.header.getString("type") != null) {
            if (own) try appendPlacementLines(allocator, out, section);
            return true;
        }
    }
    // Not made here: an instance on the way up brought it.
    var cut: usize = parts.len + 1;
    while (cut > 0) {
        cut -= 1;
        const carrier = (try sectionAtPath(allocator, doc, parts[0..cut])) orelse continue;
        const instance = carrier.header.getString("instance") orelse continue;
        const scene_path = extPathOf(doc, instance) orelse return false;
        if (!std.mem.endsWith(u8, scene_path, ".tscn")) {
            // A model, or a binary scene: the node was made there, and the
            // caller read from its node table what it was given.
            try out.append(allocator, binary_made orelse return false);
        } else {
            const scene_file = (project_config.resPathToFilesystem(allocator, ctx.project_root.?, scene_path) catch return false) orelse return false;
            const made = try allocator.create(document.Document);
            made.* = document.parseFile(allocator, ctx.io.?, scene_file) catch return false;
            if (!try placementBefore(allocator, ctx, made, parts[cut..], true, depth + 1, binary_made, out)) return false;
        }
        if (own) if (here) |section| try appendPlacementLines(allocator, out, section);
        return true;
    }
    return false;
}

/// Fold `position`, `rotation` and `scale` written on a 3D node another scene
/// makes, an instance or a node inside one, into the `transform` line Godot
/// stores, starting from the placement the node has by then: what the scene
/// that makes it gave it, a model's binary scene included, and what each
/// scene between changed. A node whose maker cannot be read is left as written.
/// Returns the names of the nodes folded.
/// A node whose placement lines a fold replaced, and which lines they were.
pub const FoldedNode = struct { name: []const u8, lines: []const u8 };

pub fn foldOverridePlacements(allocator: std.mem.Allocator, doc: *document.Document, ctx: ValidateContext, skip: []const bool) ![]const FoldedNode {
    var folded: std.ArrayList(FoldedNode) = .empty;
    if (ctx.project_root == null or ctx.io == null) return folded.items;
    var tree: ?instance_tree.Tree = null;
    var tree_built = false;
    for (doc.sections.items, 0..) |*section, section_index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        if (section.header.getString("type") != null) continue;
        if (section_index < skip.len and skip[section_index]) continue;
        var placed = false;
        for (section.properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            if (isWriteNote(std.mem.trim(u8, line.raw[0..equals], " \t"))) placed = true;
        }
        if (!placed) continue;
        if (!tree_built) {
            tree = try instance_tree.build(allocator, doc, .{ .project_root = ctx.project_root, .io = ctx.io });
            tree_built = true;
        }
        const built = if (tree) |*value| value else continue;
        const node = (try instance_tree.nodeOfSection(allocator, built, section_index)) orelse continue;
        if (node.class.len == 0 or class_info.findClass(node.class) == null or !class_info.descendsFrom(node.class, "Node3D")) continue;

        var parts: std.ArrayList([]const u8) = .empty;
        if (section.header.getString("parent")) |parent| {
            if (!std.mem.eql(u8, parent, ".")) {
                var names = std.mem.splitScalar(u8, parent, '/');
                while (names.next()) |name| try parts.append(allocator, name);
            }
            try parts.append(allocator, section.header.getString("name") orelse continue);
        }
        var lines: std.ArrayList([]const u8) = .empty;
        // A node a binary scene made has no section to read; its table
        // gave the tree what the scene placed it with, or nothing, which is
        // a node left where its parent is.
        var binary_made: ?[]const u8 = null;
        if (node.binary_script != null) {
            const values = node.binary_transform orelse [12]f32{ 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 };
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(allocator, "transform = Transform3D(");
            for (values, 0..) |value, at| {
                if (at != 0) try text.appendSlice(allocator, ", ");
                try text.appendSlice(allocator, try std.fmt.allocPrint(allocator, "{d}", .{value}));
            }
            try text.append(allocator, ')');
            binary_made = text.items;
        }
        if (!try placementBefore(allocator, ctx, doc, parts.items, false, 0, binary_made, &lines)) continue;
        var base: document.Section = .{ .line = 0, .header = section.header, .properties = .empty };
        for (lines.items) |raw| try base.properties.append(allocator, .{ .line = 0, .raw = raw });
        const phrase = try placement_fold.placementPhrase(allocator, section);
        if (!(placement_fold.foldOnto(allocator, section, &base) catch false)) continue;
        try folded.append(allocator, .{ .name = try allocator.dupe(u8, section.header.getString("name") orelse "?"), .lines = phrase });
    }
    return folded.items;
}

/// The node references `scene validate` would report as pointing at nothing
/// or at a node of the wrong class, so a write that sets one can say so at
/// once: Godot loads such a scene and logs nothing.
pub fn badReferenceTargets(allocator: std.mem.Allocator, doc: *const document.Document, ctx: ValidateContext) ![]WriteNote {
    var found: std.ArrayList(WriteNote) = .empty;
    for (try node_refs.targetIssues(allocator, doc, .{ .project_root = ctx.project_root, .io = ctx.io })) |item| {
        try found.append(allocator, .{
            .key = try std.fmt.allocPrint(allocator, "{s}|{s}|{s}", .{ item.node, item.property, item.path }),
            .message = try referenceTargetMessage(allocator, item),
            .line = item.line,
        });
    }
    return found.items;
}

/// A warning keyed so a write can tell the ones it introduced from ones the
/// file already had.
pub const WriteNote = struct {
    /// `parent|name|property` for a placement, the connection's header for a
    /// method; stable across a write.
    key: []const u8,
    message: []const u8,
    line: ?usize = null,
};

/// The property_not_stored warnings `scene validate` would give, one per
/// node and property, so a write can report the ones it just introduced.
pub fn unstoredPlacements(allocator: std.mem.Allocator, doc: *const document.Document) ![]WriteNote {
    var found: std.ArrayList(WriteNote) = .empty;
    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        const node_type = section.header.getString("type") orelse continue;
        if (class_info.findClass(node_type) == null or !class_info.descendsFrom(node_type, "Node3D")) continue;
        const node_name = section.header.getString("name") orelse "";
        const parent = section.header.getString("parent") orelse "";
        for (section.properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            const name = std.mem.trim(u8, line.raw[0..equals], " \t");
            if (!isWriteNote(name) or class_info.findProperty(node_type, name) == null) continue;
            const base = try unstoredPlacementMessage(allocator, node_type, name);
            try found.append(allocator, .{
                .key = try allocator.print("{s}|{s}|{s}", .{ parent, node_name, name }),
                .message = try allocator.print("{s}: {s}", .{ node_name, base }),
            });
        }
    }
    return found.items;
}

fn checkPropertyTypes(allocator: std.mem.Allocator, doc: *const document.Document, report: *Report) !void {
    for (doc.sections.items) |*section| {
        // Nodes, and the resources beside them: a sub_resource's bg_color is
        // as wrong as a node's, and both carry their class in `type`.
        const is_node = std.mem.eql(u8, section.header.name, "node");
        const is_resource = std.mem.eql(u8, section.header.name, "sub_resource") or
            std.mem.eql(u8, section.header.name, "resource");
        if (!is_node and !is_resource) continue;
        const node_type = section.header.getString("type") orelse continue;
        const known = class_info.findClass(node_type) != null;
        try report.noteClass(allocator, node_type, known);
        if (!known) continue;

        // A name the class does not declare is only wrong when nothing else
        // could have declared it. A script adds its @export vars, an instanced
        // scene brings its own root's script, and Godot's own namespaced names
        // (theme_override_constants/..., metadata/...) are not class
        // properties at all -- the table cannot see any of those, so a
        // property is left alone whenever one of them is in play.
        const unknown_ok = section.header.getString("instance") != null or
            sectionHasScript(section);
        try checkSectionProperties(allocator, section, node_type, is_node, unknown_ok, report);
    }
}

/// The property lines of one section against `node_type`: a value of the
/// wrong type, a 3D placement Godot never stores and, unless `unknown_ok`, a
/// name the class does not have.
fn checkSectionProperties(allocator: std.mem.Allocator, section: *const document.Section, node_type: []const u8, is_node: bool, unknown_ok: bool, report: *Report) !void {
    const variant_parse = @import("variant/parse.zig");
    for (section.properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        const name = std.mem.trim(u8, line.raw[0..equals], " \t");
        const value_text = std.mem.trim(u8, line.raw[equals + 1 ..], " \t");
        if (name.len == 0 or value_text.len == 0) continue;

        const property = class_info.findProperty(node_type, name) orelse {
            if (unknown_ok) continue;
            if (std.mem.indexOfScalar(u8, name, '/') != null) continue;
            if (isInternalProperty(name)) continue;
            if (isDynamicProperty(node_type, name)) continue;
            const msg = try allocator.print(
                "{s} has no property {s}, so Godot keeps the line and ignores it: the setting does nothing and nothing reports it. If a script on this node declares it, attach the script and this goes away",
                .{ node_type, name },
            );
            defer allocator.free(msg);
            try report.add(allocator, .warning, "unknown_property", msg, section.line);
            continue;
        };
        if (is_node and isWriteNote(name) and class_info.descendsFrom(node_type, "Node3D")) {
            const msg = try unstoredPlacementMessage(allocator, node_type, name);
            defer allocator.free(msg);
            try report.add(allocator, .warning, "property_not_stored", msg, section.line);
            continue;
        }
        if (property.kinds.len == 0) continue;

        var value = variant_parse.parsePropertyValue(allocator, value_text) catch continue;
        defer value.deinit(allocator);
        const kind = @tagName(value.kind);
        if (class_info.kindFits(property, kind)) continue;

        const msg = try allocator.print(
            "{s}.{s} is {s}, and this value is {s}: Godot coerces it and the file still loads, so only the running frame shows the damage",
            .{ node_type, name, property.type_name, kind },
        );
        defer allocator.free(msg);
        try report.add(allocator, .err, "property_type_mismatch", msg, section.line);
    }
}

test "detect duplicate scene ids" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\[ext_resource type="Script" path="res://a.gd" id="1_abcde"]
        \\[ext_resource type="Script" path="res://b.gd" id="1_abcde"]
        \\
    ;

    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    try std.testing.expect(report.issues.items.len >= 1);
}

test "an edited scene keeps its uid: no stale warning without a cache entry" {
    // The header uid is assigned once by Godot and survives edits. Recomputing
    // it from the current bytes, as this check once did, flagged every edited
    // scene as stale.
    const allocator = std.testing.allocator;
    const file_bytes =
        \\[gd_scene format=3 uid="uid://a"]
        \\
        \\[node name="Root" type="Node"]
        \\
    ;
    var doc = try document.parseBytes(allocator, file_bytes);
    defer doc.deinit(allocator);

    const ctx: ValidateContext = .{
        .project_name = "TestProject",
        .file_bytes = file_bytes,
        .resource_path = "res://test.tscn",
    };
    var report = try validateDocument(allocator, &doc, ctx);
    defer report.deinit(allocator);

    for (report.issues.items) |issue| {
        try std.testing.expect(!std.mem.eql(u8, issue.kind, "stale_uid_for_path"));
    }
}

test "a binary resource reference is checked against its header, not a hash" {
    // A `.res` keeps its UID inside the file, so a hash of the file can never
    // equal it; comparing against one called every correct reference stale.
    const allocator = std.testing.allocator;
    const ctx: ValidateContext = .{
        .project_name = "TestProject",
        .project_root = "test_fixtures/project",
        .io = std.testing.io,
    };
    const cases = [_]struct { uid: []const u8, path: []const u8, stale: bool }{
        .{ .uid = "uid://bc628hhe4x5yp", .path = "res://resources/mesh_godot_saved.res", .stale = false },
        .{ .uid = "uid://ci8fbl838ce7m", .path = "res://resources/mesh_compressed_godot_saved.res", .stale = false },
        .{ .uid = "uid://byggqned6p7ih", .path = "res://resources/mesh_godot_saved.res", .stale = true },
        // The header records none, so there is nothing to call it stale against.
        .{ .uid = "uid://byggqned6p7ih", .path = "res://resources/mesh_no_uid_godot_saved.res", .stale = false },
    };
    for (cases) |case| {
        const source = try allocator.print(
            \\[gd_scene format=3]
            \\
            \\[ext_resource type="Mesh" uid="{s}" path="{s}" id="1_mesh"]
            \\
            \\[node name="Root" type="MeshInstance3D"]
            \\mesh = ExtResource("1_mesh")
            \\
        , .{ case.uid, case.path });
        defer allocator.free(source);
        var doc = try document.parseBytes(allocator, source);
        defer doc.deinit(allocator);
        var report = try validateDocument(allocator, &doc, ctx);
        defer report.deinit(allocator);

        var stale = false;
        for (report.issues.items) |issue| {
            if (std.mem.eql(u8, issue.kind, "stale_uid_for_path")) stale = true;
        }
        try std.testing.expectEqual(case.stale, stale);
    }
}

test "a 3D node's position is flagged as never stored; transform and 2D position are not" {
    // Godot 4.8 saved 111 moved, rotated and scaled Node3D classes as
    // transform alone, and 47 Node2D classes with position, rotation and
    // scale: the check found nothing in either before it shipped.
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Root" type="Node3D"]
        \\position = Vector3(1, 2, 3)
        \\
        \\[node name="Mesh" type="MeshInstance3D" parent="."]
        \\rotation = Vector3(0, 1, 0)
        \\
        \\[node name="Placed" type="Node3D" parent="."]
        \\transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 6, 0, 0)
        \\
        \\[node name="Flat" type="Node2D" parent="."]
        \\position = Vector2(4, 5)
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    var lines: [2]usize = undefined;
    var found: usize = 0;
    for (report.issues.items) |issue| {
        if (!std.mem.eql(u8, issue.kind, "property_not_stored")) continue;
        try std.testing.expect(found < 2);
        lines[found] = issue.line.?;
        found += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), found);
    try std.testing.expectEqual(@as(usize, 3), lines[0]);
    try std.testing.expectEqual(@as(usize, 6), lines[1]);
}

test "detect duplicate node unique_id" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\[node name="A" type="Node" unique_id=42]
        \\[node name="B" type="Node" unique_id=42]
        \\
    ;

    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    try std.testing.expect(hasErrors(&report));
}

test "detect dangling ext resource reference" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\[node name="Root" type="Node"]
        \\script = ExtResource("missing_id")
        \\
    ;

    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    try std.testing.expect(hasErrors(&report));
}

test "a property whose value is the wrong type for its class is an error" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Control"]
        \\visible = Vector2(1, 2)
        \\anchor_right = 1.0
        \\anchor_bottom = 1
        \\
        \\[node name="Score" type="Label" parent="."]
        \\text = 5
        \\theme_override_font_sizes/font_size = 32
        \\metadata/level = "one"
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    var mismatches: usize = 0;
    for (report.issues.items) |issue| {
        if (std.mem.eql(u8, issue.kind, "property_type_mismatch")) mismatches += 1;
    }
    // visible (bool <- Vector2) and text (String <- int). A whole float
    // written as an integer is how Godot writes it, a theme override is not a
    // class property, and metadata is free-form: none of those is a mismatch.
    try std.testing.expectEqual(@as(usize, 2), mismatches);
}

test "a connection to a signal the class does not emit is an error" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Control"]
        \\
        \\[node name="Play" type="Button" parent="."]
        \\
        \\[connection signal="pressed" from="Play" to="." method="_on_play_pressed"]
        \\[connection signal="mouse_entered" from="Play" to="." method="_on_hover"]
        \\[connection signal="pressd" from="Play" to="." method="_on_typo"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    var unknown: usize = 0;
    for (report.issues.items) |issue| {
        if (std.mem.eql(u8, issue.kind, "unknown_signal")) unknown += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), unknown);
}

test "a scripted node's connection is left alone, since a script declares signals" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[ext_resource type="Script" path="res://main.gd" id="Script_main"]
        \\
        \\[node name="Main" type="Control"]
        \\
        \\[node name="Spawner" type="Node2D" parent="."]
        \\script = ExtResource("Script_main")
        \\
        \\[connection signal="wave_finished" from="Spawner" to="." method="_on_wave"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    for (report.issues.items) |issue| {
        try std.testing.expect(!std.mem.eql(u8, issue.kind, "unknown_signal"));
    }
}

test "a property the class does not have is reported, unless something else could declare it" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[ext_resource type="Script" path="res://thing.gd" id="Script_thing"]
        \\[ext_resource type="PackedScene" path="res://hud.tscn" id="Scene_hud"]
        \\
        \\[node name="Row" type="HBoxContainer"]
        \\totally_made_up = 8
        \\layout_mode = 2
        \\anchors_preset = 0
        \\theme_override_constants/margin_left = 8
        \\metadata/note = "free-form"
        \\
        \\[node name="Scripted" type="Node2D" parent="."]
        \\script = ExtResource("Script_thing")
        \\custom_thing = 9
        \\
        \\[node name="HUD" parent="." instance=ExtResource("Scene_hud")]
        \\whatever_the_instance_declares = 1
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    var unknown: usize = 0;
    for (report.issues.items) |issue| {
        if (std.mem.eql(u8, issue.kind, "unknown_property")) unknown += 1;
    }
    // Only totally_made_up. layout_mode and anchors_preset are
    // PROPERTY_USAGE_INTERNAL -- saved by the editor, absent from the class
    // reference the table is built from, and flagging them would have called
    // every editor-saved scene broken. A theme override and metadata are not
    // class properties, a script brings its own @export vars, and an
    // instanced node carries the instanced scene's.
    try std.testing.expectEqual(@as(usize, 1), unknown);
}

test "a clean report says how wide it was" {
    const allocator = std.testing.allocator;
    // A class the table does not carry is skipped rather than misjudged, so
    // "0 issues" reads exactly like approval of it. Another session had to
    // enumerate its node types by hand to know whether "all scenes validate"
    // meant anything.
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Control"]
        \\
        \\[node name="Box" type="VBoxContainer" parent="."]
        \\
        \\[node name="One" type="TotallyNotAGodotClass" parent="Box"]
        \\
        \\[node name="Two" type="TotallyNotAGodotClass" parent="Box"]
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 2), report.classes_checked);
    // Named once however many sections use it.
    try std.testing.expectEqual(@as(usize, 1), report.unknown_classes.items.len);
    try std.testing.expectEqualStrings("TotallyNotAGodotClass", report.unknown_classes.items[0]);
}

test "a Packed array value is not a missing resource reference" {
    const allocator = std.testing.allocator;
    // Every Packed*Array is documented as a class, so the generated table gave
    // them the kinds of a resource reference and validate called
    // `points = PackedVector2Array(0, 0, 10, 10)` a type mismatch -- on files
    // the editor itself wrote. A corpus sweep found it on a Godot-saved
    // fixture committed to this repo.
    const source =
        \\[gd_scene format=3]
        \\
        \\[node name="Main" type="Node2D"]
        \\
        \\[node name="Line" type="Line2D" parent="."]
        \\points = PackedVector2Array(0, 0, 10, 10)
        \\
        \\[sub_resource type="Gradient" id="Gradient_a"]
        \\offsets = PackedFloat32Array(0, 1)
        \\colors = PackedColorArray(1, 1, 1, 1, 0, 0, 0, 1)
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);
    var report = try validateDocument(allocator, &doc, .{});
    defer report.deinit(allocator);

    for (report.issues.items) |issue| {
        try std.testing.expect(!std.mem.eql(u8, issue.kind, "property_type_mismatch"));
    }

    // And the classes carrying them are known, so this is a real check
    // passing rather than a skipped one.
    try std.testing.expectEqual(@as(usize, 0), report.unknown_classes.items.len);
    try std.testing.expect(report.classes_checked >= 3);
}

test "classes that live in engine modules are in the table" {
    // doc/classes is not the whole class reference: modules and platforms
    // carry their own, and the generator scanned only the first. TileMapLayer
    // moved into modules/tilemap in 4.8, so regenerating would have dropped
    // it along with 270-odd others that had never been there.
    try std.testing.expect(class_info.findClass("TileMapLayer") != null);
    try std.testing.expect(class_info.findClass("GridMap") != null);
    try std.testing.expect(class_info.findClass("CSGBox3D") != null);
}

test "a scripted or instanced node's properties are checked against its script" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try document.parseFile(a, std.testing.io, "test_fixtures/script_properties/main.tscn");
    const ctx: ValidateContext = .{ .project_root = "test_fixtures/script_properties", .io = std.testing.io };

    const notes = try unknownScriptProperties(a, &doc, ctx);
    var keys: std.ArrayList([]const u8) = .empty;
    for (notes) |note| try keys.append(a, note.key);
    // max_helth on the player, whose script extends another by path (a
    // static var is settable too, so `shared` passes); max_helht on an
    // instance whose root's script declares max_health; colour on an
    // instance with no script; levle against a built-in script's level.
    // Everything a class, a script in the chain
    // (by path or by class_name) or a `_set` could answer is left alone.
    const expected = [_][]const u8{ ".|Player|max_helth", ".|HUD|max_helht", ".|Panel|colour", ".|Builtin|levle" };
    try std.testing.expectEqual(expected.len, keys.items.len);
    for (expected, keys.items) |want, got| try std.testing.expectEqualStrings(want, got);

    try std.testing.expect(std.mem.indexOf(u8, notes[0].message, "neither CharacterBody2D nor res://player.gd and the scripts it extends declares") != null);
    try std.testing.expect(std.mem.indexOf(u8, notes[0].message, "Did you mean max_health?") != null);
    try std.testing.expect(std.mem.indexOf(u8, notes[1].message, "neither ProgressBar (the root of res://ui/health_bar.tscn) nor res://ui/bar.gd declares") != null);
    try std.testing.expect(std.mem.indexOf(u8, notes[2].message, "Panel (the root of res://ui/plain_panel.tscn) does not have and no script adds") != null);
    try std.testing.expect(std.mem.indexOf(u8, notes[3].message, "neither Node2D nor its built-in script declares") != null);
    try std.testing.expect(std.mem.indexOf(u8, notes[3].message, "Did you mean level?") != null);

    // Without the project root nothing can be read, so nothing is said.
    try std.testing.expectEqual(@as(usize, 0), (try unknownScriptProperties(a, &doc, .{})).len);

    // And validate reports them as unknown_property warnings.
    var report = try validateDocument(allocator, &doc, ctx);
    defer report.deinit(allocator);
    var unknown: usize = 0;
    for (report.issues.items) |issue| {
        if (std.mem.eql(u8, issue.kind, "unknown_property")) unknown += 1;
    }
    try std.testing.expectEqual(@as(usize, 4), unknown);
}

test "a script says whether its variable is a float or an int" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try document.parseFile(a, std.testing.io, "test_fixtures/script_properties/main.tscn");
    const ctx: ValidateContext = .{ .project_root = "test_fixtures/script_properties", .io = std.testing.io };
    var player: ?*const document.Section = null;
    var hud: ?*const document.Section = null;
    for (doc.sections.items) |*section| {
        const name = section.header.getString("name") orelse continue;
        if (std.mem.eql(u8, name, "Player")) player = section;
        if (std.mem.eql(u8, name, "HUD")) hud = section;
    }
    // speed := 100.0 comes from the script the player's extends; max_health
    // := 3 from its own; an instance answers from its scene root's script.
    try std.testing.expectEqual(@as(?bool, true), scriptNumberKind(a, &doc, ctx, player.?, "speed"));
    try std.testing.expectEqual(@as(?bool, false), scriptNumberKind(a, &doc, ctx, player.?, "max_health"));
    try std.testing.expectEqual(@as(?bool, false), scriptNumberKind(a, &doc, ctx, hud.?, "max_health"));
    try std.testing.expectEqual(@as(?bool, null), scriptNumberKind(a, &doc, ctx, player.?, "nothing"));
    try std.testing.expectEqual(@as(?bool, null), scriptNumberKind(a, &doc, .{}, player.?, "speed"));
}

test "theme overrides are checked against the items the class offers" {
    const allocator = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try document.parseFile(a, std.testing.io, "test_fixtures/script_properties/theme.tscn");
    const ctx: ValidateContext = .{ .project_root = "test_fixtures/script_properties", .io = std.testing.io };

    const notes = try unknownThemeOverrides(a, &doc, ctx);
    const expected = [_]struct { key: []const u8, says: []const u8 }{
        .{ .key = ".|Title|theme_override_colors/font_colour", .says = "Did you mean theme_override_colors/font_color?" },
        // The item exists, under another data type.
        .{ .key = ".|Title|theme_override_constants/font_shadow_color", .says = "Did you mean theme_override_colors/font_shadow_color?" },
        .{ .key = ".|Title|theme_override_colors/font_outline_color", .says = "to an integer, and the override takes a Color" },
        .{ .key = ".|Sprite|theme_override_colors/font_color", .says = "Node2D is not a Control or a Window" },
        .{ .key = ".|Card|theme_override_styles/panle", .says = "Panel (the root of res://ui/plain_panel.tscn) has no theme item" },
    };
    try std.testing.expectEqual(expected.len, notes.len);
    for (expected, notes) |want, got| {
        try std.testing.expectEqualStrings(want.key, got.key);
        try std.testing.expect(std.mem.indexOf(u8, got.message, want.says) != null);
    }

    // Without the project root the instance cannot be read; the rest stands.
    try std.testing.expectEqual(@as(usize, 4), (try unknownThemeOverrides(a, &doc, .{})).len);
}

test "an ext_resource whose file is gone is an error, and one that is there is not" {
    const allocator = std.testing.allocator;
    const source =
        \\[gd_scene format=3]
        \\
        \\[ext_resource type="Script" path="res://scripts/here.gd" id="1_a"]
        \\[ext_resource type="Texture2D" path="res://art/gone.png" id="2_b"]
        \\
        \\[node name="Main" type="Sprite2D"]
        \\script = ExtResource("1_a")
        \\texture = ExtResource("2_b")
        \\
    ;
    var doc = try document.parseBytes(allocator, source);
    defer doc.deinit(allocator);

    var report = try validateDocument(allocator, &doc, .{ .project_root = "test_fixtures/missing_files", .io = std.testing.io });
    defer report.deinit(allocator);
    var missing: usize = 0;
    for (report.issues.items) |issue| {
        if (!std.mem.eql(u8, issue.kind, "missing_file")) continue;
        missing += 1;
        try std.testing.expectEqual(Severity.err, issue.severity);
        try std.testing.expectEqual(@as(?usize, 4), issue.line);
        try std.testing.expect(std.mem.indexOf(u8, issue.message, "res://art/gone.png") != null);
    }
    try std.testing.expectEqual(@as(usize, 1), missing);

    // A folder that is not a project cannot say what is missing from it.
    var elsewhere = try validateDocument(allocator, &doc, .{ .project_root = "test_fixtures/batch", .io = std.testing.io });
    defer elsewhere.deinit(allocator);
    for (elsewhere.issues.items) |issue| {
        try std.testing.expect(!std.mem.eql(u8, issue.kind, "missing_file"));
    }
}
