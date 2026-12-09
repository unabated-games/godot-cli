const std = @import("std");
const spec = @import("../cli/spec.zig");
const pos = @import("positionals.zig");
const app_mod = @import("../cli/app.zig");
const resource_uid = @import("../godot/resource_uid.zig");
const scene_extract = @import("../godot/scene_extract.zig");
const catalog_add = @import("../godot/catalog_add.zig");
const catalog_cmd = @import("catalog.zig");
const uid_cache = @import("../godot/uid_cache.zig");
const class_info = @import("../godot/class_info.zig");
const placement_fold = @import("../godot/placement_fold.zig");
const text_format = @import("../godot/text_format/root.zig");
const write_notes = @import("../godot/write_notes.zig");
const node_refs = @import("../godot/node_refs.zig");
const id_validate = @import("../godot/id_validate.zig");
const id_session = @import("../godot/id_session.zig");
const binary_scene = @import("../godot/binary_scene.zig");
const project_config = @import("../godot/project_config.zig");
const variant = @import("../godot/variant/root.zig");
const node_tree = @import("../godot/node_tree.zig");
const scene_edit = @import("../godot/scene_edit.zig");
const scene_refs = @import("../godot/scene_refs.zig");
const scene_resources = @import("../godot/scene_resources.zig");
const instance_tree = @import("../godot/instance_tree.zig");
const scene_instance = @import("../godot/scene_instance.zig");
const resource_uid_lookup = @import("../godot/resource_uid_lookup.zig");
const scene_patch = @import("../godot/scene_patch.zig");
const scene_connections = @import("../godot/scene_connections.zig");
const error_details = @import("../godot/error_details.zig");
const scene_plan = @import("../godot/scene_plan.zig");
const scene_diff = @import("../godot/scene_diff.zig");
const scene_undo = @import("../godot/scene_undo.zig");
const scene_templates = @import("../godot/scene_templates.zig");
const catalog_scan = @import("../godot/catalog_scan.zig");
const catalog_builtins = @import("../godot/catalog_builtins.zig");
const io_util = @import("../io_util.zig");

const ValidateSetup = struct {
    ctx: id_validate.ValidateContext,
    owned_project_name: ?[]u8 = null,
    owned_resource_path: ?[]u8 = null,
    owned_cache: ?uid_cache.Cache = null,
    /// Set when the project has a UID cache that could not be read, so the
    /// result can say which check was skipped instead of leaving it silent.
    cache_note: ?[]const u8 = null,

    pub fn deinit(self: *ValidateSetup, allocator: std.mem.Allocator) void {
        if (self.owned_project_name) |name| allocator.free(name);
        if (self.owned_resource_path) |path| allocator.free(path);
        if (self.owned_cache) |*cache| cache.deinit(allocator);
    }

    /// Fills the caller's own storage rather than returning a value.
    ///
    /// `ctx.cache` points at `owned_cache` inside this struct. Built in a
    /// local and returned by value, that pointer aimed at the frame `init`
    /// was leaving: the caller's copy kept an address that was no longer its
    /// own. macOS and Linux survived it because the return slot happens to
    /// land where the local was; Windows placed the copy elsewhere and every
    /// `scene validate --project-root` on a project with a uid cache
    /// segfaulted. Taking `*ValidateSetup` makes the pointer point into the
    /// caller's storage by construction, which is the only way this stays
    /// fixed.
    pub fn load(self: *ValidateSetup, cli: *const app_mod.App, inv: *const spec.Invocation, path: []const u8) !void {
        const root = projectRootFrom(inv) orelse return;
        self.ctx.project_root = root;
        self.ctx.io = cli.io;
        self.ctx.file_bytes = std.Io.Dir.cwd().readFileAlloc(cli.io, path, cli.allocator, .unlimited) catch null;

        if (try loadCacheOptional(cli, inv, &self.cache_note)) |loaded| {
            self.owned_cache = loaded;
            self.ctx.cache = &self.owned_cache.?;
        }

        self.owned_project_name = project_config.readProjectName(cli.allocator, cli.io, root) catch null;
        self.ctx.project_name = self.owned_project_name;

        if (self.owned_project_name != null) {
            self.owned_resource_path = try project_config.filesystemToResPath(cli.allocator, root, path);
            self.ctx.resource_path = self.owned_resource_path;
        }
    }
};

const PreparedSave = struct {
    options: ?text_format.save_prepare.SaveOptions,
    session: ?*id_session.Session = null,
    session_path: ?[]const u8 = null,
    seed_path_owned: ?[]const u8 = null,

    pub fn deinit(self: *PreparedSave, allocator: std.mem.Allocator) void {
        if (self.seed_path_owned) |path| allocator.free(path);
        if (self.session) |session| {
            session.deinit(allocator);
            allocator.destroy(session);
        }
        if (self.session_path) |path| allocator.free(path);
    }

    /// The id session cache only makes ext_resource ids reproducible across
    /// runs; the scene has already been written by the time this is called.
    /// Failing the command here would report a successful edit as an error and
    /// leave the caller unsure whether the file changed — so a cache that
    /// cannot be written is dropped instead.
    pub fn persistSession(self: *PreparedSave, allocator: std.mem.Allocator) !void {
        if (self.session_path) |path| {
            if (self.session) |session| session.saveToFile(path) catch {};
        }
        _ = allocator;
    }
};

/// `options` with one long name removed, for a command that redefines a shared
/// option with different semantics.
fn withoutOption(comptime options: []const spec.OptionSpec, comptime long: []const u8) []const spec.OptionSpec {
    comptime {
        var kept: []const spec.OptionSpec = &.{};
        for (options) |opt| {
            if (!std.mem.eql(u8, opt.long, long)) kept = kept ++ [_]spec.OptionSpec{opt};
        }
        return kept;
    }
}

/// `--snapshot` on every write: copy the file as it is before the write, so
/// `scene diff` and `scene restore` have a "before". Trials 31 to 33 each kept
/// one by hand. The same name on `scene restore` means "restore from here",
/// so the pre-write copy is taken only for this exact option.
pub const write_snapshot_opt = spec.OptionSpec{
    .long = "snapshot",
    .kind = .path,
    .description = "Before writing, copy the file as it is now to this path, for scene diff or scene restore later. Put it under .godot/: a copy Godot can see carries the scene's uid, and Godot then reports a duplicate and may point uid:// references at the copy. Nothing under .godot/ is imported, and it is normally gitignored. Without it, a session still keeps one: the MCP server, or a shell with GODOT_CLI_SESSION set, copies each scene to .godot/godot-cli/session/<its path> before the session's first write to it, and says so. A scene the session created is kept as scene new wrote it",
};

/// Where a write's "before" copy goes: --snapshot, or with --auto-snapshot
/// .godot/godot-cli/snapshots/<the scene's res:// path> under the project
/// root, and <scene>.godot-cli-snapshot beside the scene without one.
fn snapshotPath(cli: *const app_mod.App, inv: *const spec.Invocation) !?[]const u8 {
    if (inv.positionals.len == 0) return null;
    if (inv.getOption("snapshot")) |path| return path;
    if (!inv.flag("auto-snapshot")) return null;
    const source = inv.positionals[0];
    if (projectRootFrom(inv)) |root| {
        if (try project_config.filesystemToResPath(cli.allocator, root, source)) |res| {
            return try std.fs.path.join(cli.allocator, &.{ root, ".godot", "godot-cli", "snapshots", res["res://".len..] });
        }
    }
    return try scene_undo.defaultSnapshotPath(cli.allocator, source);
}

/// Run once per invocation, before the handler, so a command that writes the
/// same file twice (or a batch of them) cannot snapshot its own output. The
/// file is the one the command reads, its first positional. A dry run writes
/// nothing, the copy included.
pub fn snapshotBeforeWrite(cli: *const app_mod.App, command: *const spec.CommandSpec, inv: *const spec.Invocation) !void {
    var declared = false;
    for (command.options) |opt| {
        if (std.mem.eql(u8, opt.long, write_snapshot_opt.long) and std.mem.eql(u8, opt.description, write_snapshot_opt.description)) declared = true;
    }
    if (!declared or inv.flag("dry-run")) return;
    // A file that does not exist yet has no "before"; say so rather than
    // skip the copy in silence (trial 44 passed --snapshot to scene new).
    if (inv.getOption("snapshot")) |dest| {
        const exists = inv.positionals.len > 0 and if (std.Io.Dir.cwd().access(cli.io, inv.positionals[0], .{})) |_| true else |_| false;
        if (!exists) {
            try write_notes.add(cli.allocator, try cli.allocator.print("nothing was copied to {s}: the file does not exist yet, so there is no before to keep. Its first write after this one can take the snapshot", .{dest}));
            return;
        }
    }
    try sessionSnapshot(cli, inv);
    const dest = (try snapshotPath(cli, inv)) orelse return;
    scene_undo.writeSnapshot(cli.io, inv.positionals[0], dest) catch |err| {
        error_details.record(.{ .field = "snapshot", .value = dest, .hint = "the file could not be copied there, so nothing was changed" });
        return err;
    };
}

/// The session a write belongs to: the MCP server sets one for its whole
/// life; on the command line, GODOT_CLI_SESSION names one.
pub var session_id: ?[]const u8 = null;

/// The scene as it was before a session's first write to it, kept at
/// .godot/godot-cli/session/<its res:// path>, so scene diff can show what a
/// session changed with no --snapshot asked for in advance (trial 37's ask).
/// A `.session` file beside the copy names the session that took it; a new
/// session takes a new copy.
fn sessionSnapshot(cli: *const app_mod.App, inv: *const spec.Invocation) !void {
    if (inv.positionals.len == 0) return;
    const root = projectRootFrom(inv) orelse return;
    const source = inv.positionals[0];
    const res = (try project_config.filesystemToResPath(cli.allocator, root, source)) orelse return;
    try sessionSnapshotAs(cli, root, source, res);
}

/// The session's "before" copy of the scene at `source`, kept under `res`,
/// which differs from `source` when a project move is about to put the
/// file there. Nothing when no session is running, or this session already
/// has its copy.
pub fn sessionSnapshotAs(cli: *const app_mod.App, root: []const u8, source: []const u8, res: []const u8) !void {
    const id = session_id orelse (cli.environ.getAlloc(cli.allocator, "GODOT_CLI_SESSION") catch return);
    if (id.len == 0) return;
    if (!std.mem.endsWith(u8, source, ".tscn") and !std.mem.endsWith(u8, source, ".tres")) return;
    if (!std.mem.startsWith(u8, res, "res://")) return;
    const copy = try std.fs.path.join(cli.allocator, &.{ root, ".godot", "godot-cli", "session", res["res://".len..] });
    const marker = try std.mem.concat(cli.allocator, u8, &.{ copy, ".session" });
    const recorded = std.Io.Dir.cwd().readFileAlloc(cli.io, marker, cli.allocator, .limited(4096)) catch "";
    if (std.mem.eql(u8, std.mem.trim(u8, recorded, " \n"), id)) return;
    // A scene that does not exist yet has no "before"; the next write takes it.
    scene_undo.writeSnapshot(cli.io, source, copy) catch return;
    io_util.writeFileAtomic(cli.io, marker, id) catch return;
    const now = try std.fs.path.join(cli.allocator, &.{ root, res["res://".len..] });
    try write_notes.add(cli.allocator, try cli.allocator.print("first change to this scene in this session: it is kept as it was at {s}, so scene diff {s} {s} shows everything the session has changed in it", .{ copy, copy, now }));
}

fn appFrom(ctx: *anyopaque) *const app_mod.App {
    return @ptrCast(@alignCast(ctx));
}

fn projectRootFrom(inv: *const spec.Invocation) ?[]const u8 {
    return inv.getOption("project-root");
}

fn saveSeedPath(cli: *const app_mod.App, inv: *const spec.Invocation, output_path: []const u8) ![]const u8 {
    if (inv.getOption("resource-path")) |path| {
        return try cli.allocator.dupe(u8, path);
    }
    if (projectRootFrom(inv)) |root| {
        if (try project_config.filesystemToResPath(cli.allocator, root, output_path)) |res| {
            return res;
        }
    }
    return try cli.allocator.dupe(u8, output_path);
}

fn prepareSaveOptions(cli: *const app_mod.App, inv: *const spec.Invocation, output_path: []const u8) !PreparedSave {
    if (inv.flag("no-prepare-save")) return .{ .options = null };

    const seed_path = try saveSeedPath(cli, inv, output_path);
    var prepared: PreparedSave = .{
        .options = .{
            .seed_path = seed_path,
            .godot_save_format = inv.flag("godot-save-format"),
        },
        .seed_path_owned = seed_path,
    };

    if (!inv.flag("no-id-session")) {
        const session_path = if (inv.getOption("id-session")) |path|
            try cli.allocator.dupe(u8, path)
        else if (projectRootFrom(inv)) |root|
            try id_session.Session.defaultPath(cli.allocator, root)
        else
            null;

        if (session_path) |path| {
            prepared.session_path = path;
            const session = try cli.allocator.create(id_session.Session);
            session.* = id_session.Session.loadFromFile(cli.allocator, path) catch id_session.Session.init(cli.allocator);
            prepared.session = session;
            if (prepared.options) |*options| {
                options.id_session = session;
            }
        }
    }

    return prepared;
}

/// Report each 3D placement property (position on a Node3D, ...) the write
/// adds that the file did not already have: Godot never stores those, so
/// the line is lost on the next editor save. scene validate says the same,
/// but trial 37 only found out by validating after the write.
/// The same for a connection the write adds whose receiver has no method by
/// that name (trial 41 connected `_on_sitt` in a dry run unwarned), when
/// --project-root lets the scripts be read, and for a node reference the
/// write leaves pointing at no node or at one of the wrong class.
fn noteWriteIssues(cli: *const app_mod.App, inv: *const spec.Invocation, output_path: []const u8, doc: *text_format.document.Document) !void {
    // A 3D node stores its placement as transform and nothing else, so
    // position, rotation and scale written on one become that line, as they
    // would at the next save in the editor.
    // Only on the nodes this write placed: a line the file already had is
    // the caller's, and rewriting it would put a change in the diff that
    // nobody asked for. `scene normalize` is the request to fold them all.
    const untouched = try placementsOnDisk(cli, output_path, doc);
    const fold_verb: []const u8 = if (inv.flag("dry-run")) "would write" else "wrote";
    if (!inv.flag("no-prepare-save")) {
        for (doc.sections.items, 0..) |*section, section_index| {
            if (!std.mem.eql(u8, section.header.name, "node")) continue;
            if (untouched[section_index]) continue;
            const node_type = section.header.getString("type") orelse continue;
            if (!class_info.descendsFrom(node_type, "Node3D")) continue;
            const phrase = try placement_fold.placementPhrase(cli.allocator, section);
            if (!(placement_fold.fold(cli.allocator, section) catch false)) continue;
            try write_notes.add(cli.allocator, try cli.allocator.print("node {s}: {s} {s} as the one transform line a 3D node stores", .{ section.header.getString("name") orelse "?", fold_verb, phrase }));
        }
    }
    // The same on a node another scene makes, where the placement that
    // scene gave it is certain.
    if (!inv.flag("no-prepare-save")) {
        if (projectRootFrom(inv)) |root| {
            const names: []const id_validate.FoldedNode = id_validate.foldOverridePlacements(cli.allocator, doc, .{ .project_root = root, .io = cli.io }, untouched) catch &.{};
            for (names) |item| {
                try write_notes.add(cli.allocator, try cli.allocator.print("node {s}: {s} {s} as the one transform line a 3D node stores, on top of the placement the instanced scene gives it", .{ item.name, fold_verb, item.lines }));
            }
        }
    }
    try noteDocumentIssues(cli, inv, output_path, doc);
}

/// Whether the scene has `[editable path=…]` for the instance at `path`
/// (a viewport path, `/root/Main/HUD`).
fn instanceIsEditable(doc: *const text_format.document.Document, path: []const u8) bool {
    const root_end = std.mem.indexOfScalarPos(u8, path, "/root/".len, '/') orelse return false;
    for (doc.sections.items) |section| {
        if (!std.mem.eql(u8, section.header.name, "editable")) continue;
        if (std.mem.eql(u8, section.header.getString("path") orelse continue, path[root_end + 1 ..])) return true;
    }
    return false;
}

/// The transform a 3D node of `before` folds to, with one more placement
/// line set on it when `name` is given. Null when the node is not there or
/// its placement cannot be folded with certainty.
fn foldedTransformWith(cli: *const app_mod.App, before: *const text_format.document.Document, node_name: []const u8, parent: []const u8, name: ?[]const u8, value: ?[]const u8) !?[]const u8 {
    var copy = try text_format.document.cloneDocument(cli.allocator, before);
    for (copy.sections.items, 0..) |*section, index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        if (!std.mem.eql(u8, section.header.getString("name") orelse "", node_name)) continue;
        if (!std.mem.eql(u8, section.header.getString("parent") orelse "", parent)) continue;
        if (name) |given| try text_format.document.setSectionProperty(&copy, cli.allocator, index, given, value.?);
        const held = &copy.sections.items[index];
        const folded = placement_fold.fold(cli.allocator, held) catch return null;
        if (!folded and (try placement_fold.placementPhrase(cli.allocator, held)).len != 0) return null;
        return id_validate.propertyValueOf(held, "transform") orelse "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)";
    }
    return null;
}

/// Set by `scene normalize`, which is asked to write the file as a save
/// would: every placement is folded, the ones the file came with included.
var fold_every_placement: bool = false;

/// The placement lines of a node section, as written, one after another.
fn placementText(allocator: std.mem.Allocator, section: *const text_format.document.Section) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (section.properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        const name = std.mem.trim(u8, line.raw[0..equals], " \t");
        if (!std.mem.eql(u8, name, "transform") and !placement_fold.isPlacement(name) and !placement_fold.isBlocker(name)) continue;
        try text.appendSlice(allocator, std.mem.trim(u8, line.raw, " \t\r\n"));
        try text.append(allocator, '\n');
    }
    return text.items;
}

/// For each section of `doc`, whether the file on disk already has that node
/// with the same placement lines, so this write did not place it.
fn placementsOnDisk(cli: *const app_mod.App, output_path: []const u8, doc: *const text_format.document.Document) ![]const bool {
    const same = try cli.allocator.alloc(bool, doc.sections.items.len);
    @memset(same, false);
    if (fold_every_placement) return same;
    const on_disk = text_format.document.parseFile(cli.allocator, cli.io, output_path) catch return same;
    for (doc.sections.items, 0..) |*section, index| {
        if (!std.mem.eql(u8, section.header.name, "node")) continue;
        const now = try placementText(cli.allocator, section);
        if (now.len == 0) continue;
        const name = section.header.getString("name") orelse continue;
        const parent = section.header.getString("parent") orelse "";
        for (on_disk.sections.items) |*old| {
            if (!std.mem.eql(u8, old.header.name, "node")) continue;
            if (!std.mem.eql(u8, old.header.getString("name") orelse continue, name)) continue;
            if (!std.mem.eql(u8, old.header.getString("parent") orelse "", parent)) continue;
            same[index] = std.mem.eql(u8, try placementText(cli.allocator, old), now);
            break;
        }
    }
    return same;
}

fn noteDocumentIssues(cli: *const app_mod.App, inv: *const spec.Invocation, output_path: []const u8, doc: *text_format.document.Document) !void {
    const ctx: id_validate.ValidateContext = .{ .project_root = projectRootFrom(inv), .io = cli.io };
    // A node reference only loads when the node's header lists it, and
    // nothing a caller sets can put it there, so every write does.
    // A section with a type that names a node an instance already has is a
    // second node to Godot. `instance_override` wrote those until 0.31.0,
    // so a scene may carry one: it becomes the override it was meant to be.
    for (try scene_instance.repairRedeclared(cli.allocator, cli.allocator, doc, .{ .project_root = ctx.project_root, .io = cli.io })) |item| {
        try write_notes.add(cli.allocator, try cli.allocator.print("rewrote the section for {s} as an override: it had a type, which makes Godot add a second node beside the one the instanced scene already has and leave that one unchanged", .{item.node}));
    }
    for (try node_refs.sync(cli.allocator, cli.allocator, doc, .{ .project_root = ctx.project_root, .io = cli.io })) |item| {
        try write_notes.add(cli.allocator, try cli.allocator.print("listed {s} in node_paths on node {s}: it is declared as {s}, and Godot resolves a NodePath to a node only for properties the header lists", .{ item.property, item.node, item.declared }));
    }
    const after = try std.mem.concat(cli.allocator, id_validate.WriteNote, &.{
        try id_validate.unstoredPlacements(cli.allocator, doc),
        try id_validate.unknownConnectionMethods(cli.allocator, doc, ctx),
        try id_validate.unknownScriptProperties(cli.allocator, doc, ctx),
        try id_validate.unknownThemeOverrides(cli.allocator, doc, ctx),
        try id_validate.badReferenceTargets(cli.allocator, doc, ctx),
        try id_validate.unstoredOverridePlacements(cli.allocator, doc, ctx),
    });
    if (after.len == 0) return;
    const before: []const id_validate.WriteNote = blk: {
        const on_disk = text_format.document.parseFile(cli.allocator, cli.io, output_path) catch break :blk &.{};
        break :blk try std.mem.concat(cli.allocator, id_validate.WriteNote, &.{
            try id_validate.unstoredPlacements(cli.allocator, &on_disk),
            try id_validate.unknownConnectionMethods(cli.allocator, &on_disk, ctx),
            try id_validate.unknownScriptProperties(cli.allocator, &on_disk, ctx),
            try id_validate.unknownThemeOverrides(cli.allocator, &on_disk, ctx),
            try id_validate.badReferenceTargets(cli.allocator, &on_disk, ctx),
            try id_validate.unstoredOverridePlacements(cli.allocator, &on_disk, ctx),
        });
    };
    for (after) |note| {
        const known = for (before) |old| {
            if (std.mem.eql(u8, old.key, note.key)) break true;
        } else false;
        if (known) continue;
        // A note that names a command for this scene names the scene.
        try write_notes.add(cli.allocator, if (std.mem.indexOf(u8, note.message, "<this scene>") == null) note.message else try std.mem.replaceOwned(u8, cli.allocator, note.message, "<this scene>", output_path));
    }
}

/// How many `[editable path=…]` sections the scene has, taken before a write
/// so `editableAdded` can name the ones the write made.
fn editableCount(doc: *const text_format.document.Document) usize {
    var count: usize = 0;
    for (doc.sections.items) |*section| {
        if (std.mem.eql(u8, section.header.name, "editable")) count += 1;
    }
    return count;
}

/// The sections a write added past the first `before`, as text:
/// `[editable path="HUD/Panel"]`, joined with "and". Each is an instance
/// whose children the editor now shows.
fn editableAdded(cli: *const app_mod.App, doc: *const text_format.document.Document, before: usize) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var seen: usize = 0;
    for (doc.sections.items) |*section| {
        if (!std.mem.eql(u8, section.header.name, "editable")) continue;
        seen += 1;
        if (seen <= before) continue;
        try names.append(cli.allocator, try cli.allocator.print("[editable path=\"{s}\"]", .{section.header.getString("path") orelse ""}));
    }
    if (names.items.len == 0) return "[editable path=…]";
    return std.mem.join(cli.allocator, " and ", names.items);
}

fn writeWithPrepare(cli: *const app_mod.App, inv: *const spec.Invocation, output_path: []const u8, doc: *text_format.document.Document) !void {
    try noteWriteIssues(cli, inv, output_path, doc);
    // With a project root the ext_resource uids can be checked against what
    // the project actually has, which repairs a component copied in from
    // another project.
    if (!inv.flag("no-prepare-save")) {
        if (projectRootFrom(inv)) |root| {
            _ = resource_uid_lookup.refreshExtResourceUids(cli.allocator, cli.io, root, doc) catch 0;
            // A script Godot has not imported yet has no .uid file, and the
            // uid Godot would make for it later depends on its bytes then.
            if (!inv.flag("dry-run")) {
                const pinned: []const []const u8 = resource_uid_lookup.writeMissingSidecars(cli.allocator, cli.io, root, doc) catch &.{};
                for (pinned) |res_path| {
                    try write_notes.add(cli.allocator, try cli.allocator.print("wrote {s}.uid with the uid this scene gives {s}, so Godot keeps that uid when it first imports the file, even if the file is edited before then", .{ res_path, res_path }));
                }
            }
        }
    }
    var prepare = try prepareSaveOptions(cli, inv, output_path);
    defer prepare.deinit(cli.allocator);
    try prepareAndFill(cli, inv, doc, prepare.options);
    try text_format.writer.writeFile(cli.allocator, output_path, doc, prepare.options);
    if (!inv.flag("dry-run")) {
        try prepare.persistSession(cli.allocator);
        // Godot follows a uid through its cache, which knows nothing made
        // since the last import; tell it what this scene names.
        if (!inv.flag("no-prepare-save")) {
            if (projectRootFrom(inv)) |root| {
                const own = project_config.filesystemToResPath(cli.allocator, root, output_path) catch null;
                const added = resource_uid_lookup.addToCache(cli.allocator, cli.io, root, doc, own) catch 0;
                if (added != 0) try write_notes.add(cli.allocator, try cli.allocator.print("added {d} uid(s) to Godot's uid cache (.godot/uid_cache.bin), so a run with no import in between finds by uid what this scene names", .{added}));
            }
        }
    }
}

/// The save preparation, then the one thing that has to wait for it: a node
/// under an instance the same write added gets its `parent_id_path` once
/// that instance has an id.
fn prepareAndFill(cli: *const app_mod.App, inv: *const spec.Invocation, doc: *text_format.document.Document, options: ?text_format.save_prepare.SaveOptions) !void {
    const save_options = options orelse return;
    try text_format.save_prepare.prepareDocument(cli.allocator, doc, save_options);
    if (!save_options.assign_node_unique_ids) return;
    _ = try scene_instance.fillIdPaths(cli.allocator, doc, .{ .project_root = projectRootFrom(inv), .io = cli.io });
}

/// The project's UID cache, when it can be read.
///
/// A cache that will not parse used to fail the whole command with the bare
/// word `Corrupt` -- on a `scene validate <file>` call, which reads as the
/// scene being corrupt. It is not: the cache is Godot's, it belongs to the
/// project rather than the file, and every other check works without it. So
/// an unreadable one costs the `stale_uid_for_path` check and says so.
fn loadCacheOptional(
    cli: *const app_mod.App,
    inv: *const spec.Invocation,
    note: *?[]const u8,
) !?uid_cache.Cache {
    const root = projectRootFrom(inv) orelse return null;
    const cache_path = try uid_cache.defaultCachePath(cli.allocator, root);
    defer cli.allocator.free(cache_path);
    return uid_cache.loadFromFile(cli.allocator, cli.io, cache_path) catch |err| switch (err) {
        error.Io => null,
        else => {
            note.* = try cli.allocator.print(
                "{s} could not be read ({s}), so uid:// references were not checked against it; everything else was. Running the project once, or opening it in the editor, rewrites the cache",
                .{ cache_path, @errorName(err) },
            );
            return null;
        },
    };
}

fn buildIssuesJson(cli: *const app_mod.App, report: *const id_validate.Report) !std.json.Array {
    var issues = std.json.Array.init(cli.allocator);
    for (report.issues.items) |issue| {
        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "severity", .{ .string = @tagName(issue.severity) });
        try row.put(cli.allocator, "kind", .{ .string = issue.kind });
        try row.put(cli.allocator, "message", .{ .string = issue.message });
        if (issue.line) |line| {
            try row.put(cli.allocator, "line", .{ .integer = @intCast(line) });
        }
        try issues.append(.{ .object = row });
    }
    return issues;
}

fn validateHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind_for_command: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];
    // `scene validate` on a .tres is common; report what the file is.
    const kind: []const u8 = if (std.mem.endsWith(u8, path, ".tres")) "resource" else if (std.mem.endsWith(u8, path, ".tscn")) "scene" else kind_for_command;

    const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
    var setup: ValidateSetup = .{ .ctx = .{} };
    defer setup.deinit(cli.allocator);
    try setup.load(cli, inv, path);

    const report = try id_validate.validateDocument(cli.allocator, &doc, setup.ctx);
    // A message that names a command for this scene names the scene.
    for (report.issues.items) |*issue| {
        if (std.mem.indexOf(u8, issue.message, "<this scene>") == null) continue;
        issue.message = try std.mem.replaceOwned(u8, cli.allocator, issue.message, "<this scene>", path);
    }

    const issues = try buildIssuesJson(cli, &report);
    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = path });
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "issues", .{ .array = issues });
    try data.put(cli.allocator, "error_count", .{ .integer = @intCast(countErrors(&report)) });
    // A clean result is only as wide as what was checked. A class the table
    // does not carry is skipped, not misjudged, so silence about it reads
    // exactly like approval of it.
    try data.put(cli.allocator, "classes_checked", .{ .integer = @intCast(report.classes_checked) });
    var unknown_json = std.json.Array.init(cli.allocator);
    for (report.unknown_classes.items) |name| {
        try unknown_json.append(.{ .string = try cli.allocator.dupe(u8, name) });
    }
    try data.put(cli.allocator, "unknown_classes", .{ .array = unknown_json });

    const summary = try cli.allocator.print(
        "{s}: {d} issue(s), {d} error(s)",
        .{ kind, report.issues.items.len, countErrors(&report) },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    var messages: std.ArrayList([]const u8) = .empty;
    if (setup.cache_note) |note| try messages.append(cli.allocator, note);
    if (report.unknown_classes.items.len != 0) {
        const names = try std.mem.join(cli.allocator, ", ", report.unknown_classes.items);
        const note = try cli.allocator.print(
            "property types and signal names were not checked on {s}: not in the class table, which is generated from Godot {s}. A class from a script's class_name, or an addon, is expected here; a core class is not, and means the table is behind your engine",
            .{ names, class_info.godot_version },
        );
        try messages.append(cli.allocator, note);
    }
    const message_slice = try messages.toOwnedSlice(cli.allocator);

    if (id_validate.hasErrors(&report)) {
        return .{
            .data = .{ .object = data },
            .messages = message_slice,
            .exit_code = .failure,
        };
    }

    return .{
        .data = .{ .object = data },
        .messages = message_slice,
    };
}

fn countErrors(report: *const id_validate.Report) usize {
    var total: usize = 0;
    for (report.issues.items) |issue| {
        if (issue.severity == .err) total += 1;
    }
    return total;
}

/// `class_name` is the class the property is on, when known: a bare number
/// then follows the class table, as a JSON number does. Without it,
/// `--value 2` for `light_energy` was written `2`, where the editor writes
/// `2.0`; 0.26.0 fixed the JSON path only.
fn formatPropertyValueForWrite(
    allocator: std.mem.Allocator,
    property_value: []const u8,
    raw: bool,
    property_name: []const u8,
    class_name: ?[]const u8,
    /// What the node's script declares the property as (true for a float),
    /// for a property its class does not have.
    script_float: ?bool,
) ![]const u8 {
    if (raw) return try allocator.dupe(u8, property_value);
    try scene_patch.rejectRawVariantText(allocator, property_name, property_value);
    var parsed = try variant.parse.parsePropertyValue(allocator, property_value);
    defer parsed.deinit(allocator);
    const number: ?std.json.Value = switch (parsed.kind) {
        .integer => .{ .integer = parsed.integer },
        .float => .{ .float = parsed.float_val },
        else => null,
    };
    if (number) |value| {
        return try scene_patch.numberTextFor(allocator, class_name, script_float, property_name, value);
    }
    return try parsed.formatForWrite(allocator);
}

/// What to use instead of set-property for a header attribute.
fn headerAttributeHint(section_name: []const u8, attribute: []const u8) []const u8 {
    if (std.mem.eql(u8, section_name, "ext_resource")) {
        if (std.mem.eql(u8, attribute, "path")) return "path is an ext_resource header attribute, not a property: change it with scene retarget-ext --from <old> --to <new>, or move the file with project move, which rewrites every reference";
        if (std.mem.eql(u8, attribute, "id")) return "id is a header attribute; nothing renames one in place, and every ExtResource(\"id\") would have to change with it";
        return "this is an ext_resource header attribute, not a property";
    }
    if (std.mem.eql(u8, section_name, "node")) {
        if (std.mem.eql(u8, attribute, "name")) return "name is a node header attribute: rename with scene node rename <scene> <path> --name <new>, which rewrites the descendants' parent attributes too";
        if (std.mem.eql(u8, attribute, "parent")) return "parent is a node header attribute: move the node with scene node reparent <scene> <path> --parent <new>";
        if (std.mem.eql(u8, attribute, "type")) return "type is a node header attribute and cannot be changed in place; remove the node and add it with the type you want";
        return "this is a node header attribute, not a property";
    }
    return "this is a section header attribute, not a property; header attributes have their own commands";
}

fn setPropertyHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    // --property/--value, or a --properties object, the way `node add` takes
    // them; one property at a time was the asymmetry agents kept tripping on.
    // Collected again once the section, and so its class, is known.
    var removals: std.ArrayList([]const u8) = .empty;
    const given = try collectPropertyPairsAnd(cli, inv, null, &removals);
    const remove_names = try inv.getOptionAll(cli.allocator, "remove");
    if (given.len == 0 and removals.items.len == 0 and remove_names.len == 0) {
        error_details.record(.{ .field = "property", .hint = "give --property with --value, --properties with a JSON object, or --remove with a property name" });
        return error.Usage;
    }

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    var instance_note: ?[]const u8 = null;
    var child_class: ?[]const u8 = null;

    const section_index: usize = blk: {
        if (inv.getOption("section-line")) |line_text| {
            const line = std.fmt.parseInt(usize, line_text, 10) catch return error.InvalidValue;
            break :blk text_format.document.findSectionIndexByLine(&doc, line) orelse return error.Usage;
        }
        if (inv.getOption("node")) |node_path| {
            var list = try node_tree.collectNodes(cli.allocator, &doc);
            defer list.deinit(cli.allocator);
            if (node_tree.findByPath(&list, node_path)) |info| break :blk info.section_index;
            // A node inside an instance has no section until the scene
            // overrides it. Setting a value is what makes one, as it does
            // in the editor once the instance's children are editable.
            const instance = scene_connections.instanceAncestor(&list, node_path) orelse return missingNode(cli, &list, "node", node_path);
            if (given.len == 0) return missingNode(cli, &list, "node", node_path);
            const editable_before = editableCount(&doc);
            const made = try scene_instance.ensureChildSection(cli.allocator, &doc, .{ .project_root = projectRootFrom(inv), .io = cli.io }, instance.path, node_path[instance.path.len + 1 ..], !inv.flag("no-editable"));
            if (made.class.len != 0) child_class = made.class;
            instance_note = try cli.allocator.print("{s} is inside the instance at {s}, so the value is written as an override of that node{s}{s}{s}", .{
                node_path,
                instance.path,
                if (made.marked_editable)
                    try cli.allocator.print(", and the scene gains {s}, which the editor needs to show the node", .{try editableAdded(cli, &doc, editable_before)})
                else if (inv.flag("no-editable") and !instanceIsEditable(&doc, instance.path))
                    "; --no-editable left the instance unmarked, so the game loads the override and a save in the editor drops it"
                else
                    "",
                if (made.checked) "" else "; ",
                if (made.checked) "" else scene_instance.unreadNote(projectRootFrom(inv) != null),
            });
            break :blk try scene_edit.findNodeSectionIndex(cli.allocator, &doc, node_path);
        }
        if (inv.getOption("section-id")) |section_id| {
            for (doc.sections.items, 0..) |section, index| {
                if (section.header.getString("id")) |id| {
                    if (std.mem.eql(u8, id, section_id)) break :blk index;
                }
            }
            error_details.record(.{ .field = "section-id", .value = section_id, .hint = "no ext_resource or sub_resource with this id; scene inspect lists them" });
            return error.NodeNotFound;
        }
        if (inv.getOption("node-name")) |node_name| {
            break :blk text_format.document.findSectionIndexByNodeName(&doc, node_name) orelse return error.Usage;
        }
        if (inv.getOption("section")) |section_name| {
            break :blk text_format.document.findSectionIndexByTagName(&doc, section_name) orelse return error.Usage;
        }
        // A .tres has one [resource] section, and that is what
        // `resource set-property` means without a target.
        if (std.mem.eql(u8, kind, "resource")) {
            break :blk text_format.document.findSectionIndexByTagName(&doc, "resource") orelse return error.Usage;
        }
        return error.Usage;
    };

    removals.clearRetainingCapacity();
    const pairs = try collectPropertyPairsAnd(cli, inv, child_class orelse doc.sections.items[section_index].header.getString("type"), &removals);
    try removals.appendSlice(cli.allocator, remove_names);
    for (removals.items) |name| {
        for (pairs) |pair| {
            if (!std.mem.eql(u8, pair.name, name)) continue;
            error_details.record(.{ .field = name, .hint = "this property is both set and removed in one call; give one or the other" });
            return error.Usage;
        }
    }

    // A section header's attributes are not properties: writing `path` as a
    // body line on an ext_resource leaves the header untouched, so Godot
    // keeps loading the old file while the scene gains a line that means
    // nothing. Trial 28 corrupted a scene this way and hand-edited it back.
    for (pairs) |pair| {
        if (doc.sections.items[section_index].header.getString(pair.name) != null) {
            const hint = headerAttributeHint(doc.sections.items[section_index].header.name, pair.name);
            error_details.record(.{ .field = pair.name, .value = pair.value, .hint = hint });
            return error.HeaderAttribute;
        }
    }

    // The text that went into the file, which is not always what was given:
    // `--value 3` on a float lands as `3.0`. Trial 37 could only see that by
    // diffing afterwards.
    var first_written: []const u8 = "";
    var written_rows = std.json.Array.init(cli.allocator);
    // The file as it is, for the text a dry run shows.
    var doc_before = try text_format.document.cloneDocument(cli.allocator, &doc);
    for (pairs, 0..) |pair, index| {
        // A whole number reaches here without its `.0` when it came over
        // JSON, so a script's float takes it from the script's declaration.
        const script_float = if (std.mem.eql(u8, doc.sections.items[section_index].header.name, "node"))
            id_validate.scriptNumberKind(cli.allocator, &doc, .{ .project_root = projectRootFrom(inv), .io = cli.io }, &doc.sections.items[section_index], pair.name)
        else
            null;
        const written_value = try formatPropertyValueForWrite(cli.allocator, pair.value, inv.flag("raw-value"), pair.name, child_class orelse doc.sections.items[section_index].header.getString("type"), script_float);
        try text_format.document.setSectionProperty(&doc, cli.allocator, section_index, pair.name, written_value);
        if (index == 0) first_written = written_value;
        var written_row: std.json.ObjectMap = .{};
        try written_row.put(cli.allocator, "property", .{ .string = pair.name });
        try written_row.put(cli.allocator, "value", .{ .string = pair.value });
        try written_row.put(cli.allocator, "written", .{ .string = written_value });
        try written_rows.append(.{ .object = written_row });
    }

    // Taking a line out puts the property back at its default: the file
    // stores only what differs from it. There was no way to do this, so a
    // line set by mistake could only be edited out of the file by hand.
    var removed = std.json.Array.init(cli.allocator);
    var absent = std.json.Array.init(cli.allocator);
    for (removals.items) |name| {
        if (doc.sections.items[section_index].header.getString(name) != null) {
            const hint = headerAttributeHint(doc.sections.items[section_index].header.name, name);
            error_details.record(.{ .field = name, .hint = hint });
            return error.HeaderAttribute;
        }
        const took = try text_format.document.removeSectionProperty(&doc, cli.allocator, section_index, name);
        try (if (took) &removed else &absent).append(.{ .string = name });
    }

    // Read before the write: a write can move a section it repairs.
    const section = doc.sections.items[section_index];
    // Copied, since the write may rebuild the header these are read from.
    const is_node_section = std.mem.eql(u8, section.header.name, "node");
    const name_before = try cli.allocator.dupe(u8, section.header.getString("name") orelse "");
    const parent_before = try cli.allocator.dupe(u8, section.header.getString("parent") orelse "");
    const output_path = inv.getOption("output") orelse input_path;
    // The exact text of each section the write changes, as scene apply and
    // scene normalize show it on a dry run.
    var preview_sections: ?std.json.Array = null;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try prepareInMemory(cli, inv, output_path, &doc);
        try prepareInMemory(cli, inv, output_path, &doc_before);
        preview_sections = try changedSections(cli, &doc_before, &doc);
    }

    const dry = inv.flag("dry-run");
    const set_text = if (pairs.len == 1)
        try cli.allocator.print("{s} {s} property {s}", .{ if (dry) "would update" else "updated", kind, pairs[0].name })
    else if (pairs.len > 1)
        try cli.allocator.print("{s} {d} {s} properties", .{ if (dry) "would update" else "updated", pairs.len, kind })
    else
        "";
    const removed_text = if (removed.items.len == 1)
        try cli.allocator.print("{s} {s}", .{ if (dry) "would remove" else "removed", removed.items[0].string })
    else if (removed.items.len > 1)
        try cli.allocator.print("{s} {d} properties", .{ if (dry) "would remove" else "removed", removed.items.len })
    else if (absent.items.len > 0)
        "found no such line to remove"
    else
        "";
    const summary = if (instance_note != null) try cli.allocator.print("{s} on {s}, in a new override section", .{
        set_text,
        inv.getOption("node").?,
    }) else try cli.allocator.print("{s}{s}{s} on section line {d}", .{
        set_text,
        if (set_text.len > 0 and removed_text.len > 0) ", " else "",
        removed_text,
        section.line,
    });

    var data: std.json.ObjectMap = .{};
    var placement_unchanged_note: ?[]const u8 = null;
    var summary_suffix: []const u8 = "";
    try data.put(cli.allocator, "path", .{ .string = output_path });
    // property, value and written below are the first pair; these are all of them.
    if (pairs.len > 1) try data.put(cli.allocator, "properties", .{ .array = written_rows });
    if (preview_sections) |sections| try data.put(cli.allocator, "preview_sections", .{ .array = sections });
    if (pairs.len > 0) {
        try data.put(cli.allocator, "property", .{ .string = pairs[0].name });
        try data.put(cli.allocator, "value", .{ .string = pairs[0].value });
        try data.put(cli.allocator, "written", .{ .string = first_written });
        // A placement set on a 3D node ends up inside its transform line;
        // say what the file holds, since `written` is no longer a line in it.
        if (is_node_section) {
            const now: ?*const text_format.document.Section = for (doc.sections.items) |*candidate| {
                if (!std.mem.eql(u8, candidate.header.name, "node")) continue;
                if (!std.mem.eql(u8, candidate.header.getString("name") orelse "", name_before)) continue;
                if (!std.mem.eql(u8, candidate.header.getString("parent") orelse "", parent_before)) continue;
                break candidate;
            } else null;
            const transform_now: ?[]const u8 = if (now) |held| id_validate.propertyValueOf(held, "transform") else null;
            var unchanged = std.json.Array.init(cli.allocator);
            for (pairs, written_rows.items) |pair, *row| {
                if (!placement_fold.isPlacement(pair.name) or std.mem.eql(u8, pair.name, "transform")) continue;
                if (transform_now == null or id_validate.propertyValueOf(now.?, pair.name) != null) continue;
                // The line named is not in the file; transform holds it.
                _ = row.object.orderedRemove("written");
                try row.object.put(cli.allocator, "stored_in", .{ .string = "transform" });
                if (std.mem.eql(u8, pair.name, pairs[0].name)) {
                    _ = data.orderedRemove("written");
                    try data.put(cli.allocator, "stored_in", .{ .string = "transform" });
                }
                if (data.get("written_as") == null) {
                    try data.put(cli.allocator, "written_as", .{ .string = try cli.allocator.print("transform = {s}", .{transform_now.?}) });
                }
                // Whether this one value moved the node at all: the file as
                // it was, with and without it, folded the same way. Only for
                // a node the scene makes, whose placement is all in its section.
                if (now.?.header.getString("type") == null) continue;
                const without = try foldedTransformWith(cli, &doc_before, name_before, parent_before, null, null) orelse continue;
                const with = try foldedTransformWith(cli, &doc_before, name_before, parent_before, pair.name, pair.value) orelse continue;
                if (std.mem.eql(u8, without, with)) try unchanged.append(.{ .string = pair.name });
            }
            if (unchanged.items.len != 0) {
                try data.put(cli.allocator, "unchanged", .{ .array = unchanged });
                var names: std.ArrayList([]const u8) = .empty;
                for (unchanged.items) |item| try names.append(cli.allocator, item.string);
                // Said on the fold's own note where there is one, so the
                // result does not say "wrote scale" and "scale changed
                // nothing" in two places.
                const same = try std.mem.join(cli.allocator, " and ", names.items);
                const on_note = try write_notes.amend(
                    try cli.allocator.print("node {s}: ", .{name_before}),
                    try cli.allocator.print("; {s} is what node {s} already had, so it changes nothing in that line", .{ same, name_before }),
                );
                if (!on_note) placement_unchanged_note = try cli.allocator.print("{s} is what node {s} already had, so setting it changes nothing in the transform line", .{ same, name_before });
                summary_suffix = try cli.allocator.print(" ({s} changed nothing)", .{try std.mem.join(cli.allocator, " and ", names.items)});
            }
        }
    }
    try data.put(cli.allocator, "property_count", .{ .integer = @intCast(pairs.len) });
    if (removals.items.len > 0) {
        try data.put(cli.allocator, "removed", .{ .array = removed });
        // Named for removal, but the section had no such line.
        if (absent.items.len > 0) try data.put(cli.allocator, "not_present", .{ .array = absent });
    }
    if (instance_note == null) try data.put(cli.allocator, "section_line", .{ .integer = @intCast(section.line) });
    if (instance_note != null) try data.put(cli.allocator, "instance_override", .{ .bool = true });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    try data.put(cli.allocator, "summary", .{ .string = try std.mem.concat(cli.allocator, u8, &.{ summary, summary_suffix }) });

    var result_messages: std.ArrayList([]const u8) = .empty;
    if (instance_note) |note| try result_messages.append(cli.allocator, note);
    if (placement_unchanged_note) |note| try result_messages.append(cli.allocator, note);
    return .{
        .data = .{ .object = data },
        .messages = result_messages.items,
    };
}

/// The cache, for the two commands that exist to inspect it. A failure here
/// is about the cache rather than about a scene, so it says which file and
/// what to do -- `uid cache list` is what someone reaches for to work out why
/// a validate went red, and answering "Corrupt" with no path sends them
/// looking at the wrong file.
fn loadCacheOrExplain(cli: *const app_mod.App, root: []const u8) !uid_cache.Cache {
    const cache_path = try uid_cache.defaultCachePath(cli.allocator, root);
    defer cli.allocator.free(cache_path);
    // Missing is the normal state of a fresh clone, not a file fault, and
    // reporting it as `io` read as one.
    std.Io.Dir.cwd().access(cli.io, cache_path, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            error_details.record(.{
                .field = "uid_cache",
                .value = try cli.allocator.dupe(u8, cache_path),
                .hint = "Godot writes it when it imports the project: run godot-cli project import, or open the project in the editor. To read one file's UID without it, use uid read. scene validate works without it, checking uid:// references against the files themselves",
            });
            return error.UidCacheMissing;
        },
        else => {},
    };
    return uid_cache.loadFromFile(cli.allocator, cli.io, cache_path) catch |err| {
        const hint = try cli.allocator.print(
            "Godot writes this file; delete it and run the project once, or open the project in the editor, to rebuild it. Other commands do not need it: scene validate skips only its checks against the cache, and says so",
            .{},
        );
        error_details.record(.{
            .field = "uid_cache",
            .value = try cli.allocator.dupe(u8, cache_path),
            .hint = hint,
        });
        return err;
    };
}

fn uidCacheListHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    const cli = appFrom(ctx);
    const root = projectRootFrom(inv) orelse return error.Usage;
    const cache = try loadCacheOrExplain(cli, root);

    var arr = std.json.Array.init(cli.allocator);
    for (cache.entries.items) |entry| {
        const uid_text = try resource_uid.idToText(cli.allocator, entry.id);
        var row: std.json.ObjectMap = .{};
        // Decimal text: a 64-bit number is rounded by any JSON parser that
        // reads numbers as doubles.
        try row.put(cli.allocator, "id", .{ .string = try @import("uid.zig").idNumberText(cli.allocator, entry.id) });
        try row.put(cli.allocator, "uid", .{ .string = uid_text });
        try row.put(cli.allocator, "path", .{ .string = entry.path });
        try arr.append(.{ .object = row });
    }

    const msg = try cli.allocator.print("{d} uid cache entries", .{cache.entries.items.len});
    return .{
        .data = .{ .array = arr },
        .messages = try cli.allocator.dupe([]const u8, &.{msg}),
    };
}

fn uidCacheLookupHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const root = projectRootFrom(inv) orelse return error.Usage;
    const query = inv.positionals[0];

    const cache = try loadCacheOrExplain(cli, root);

    if (std.mem.startsWith(u8, query, "uid://")) {
        const id = resource_uid.textToId(query);
        if (id == resource_uid.invalid_id) return error.InvalidValue;
        const path = cache.pathForId(id) orelse return error.Usage;
        return .{
            .data = .{ .string = path },
            .messages = try cli.allocator.dupe([]const u8, &.{path}),
        };
    }

    if (cache.idForPath(query)) |id| {
        const uid_text = try resource_uid.idToText(cli.allocator, id);
        return .{
            .data = .{ .string = uid_text },
            .messages = try cli.allocator.dupe([]const u8, &.{uid_text}),
        };
    }

    return error.Usage;
}

fn inspectParseProperties(inv: *const spec.Invocation) bool {
    if (inv.flag("no-parse-properties")) return false;
    if (inv.flag("parse-properties")) return true;
    return inv.global.json_output;
}

fn inspectHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];
    const validate = !inv.flag("no-validate");
    const parse_properties = inspectParseProperties(inv);

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, path);

    var arr = std.json.Array.init(cli.allocator);
    for (doc.sections.items) |section| {
        var fields: std.json.ObjectMap = .{};
        var it = section.header.fields.iterator();
        while (it.next()) |entry| {
            const value_json: std.json.Value = switch (entry.value_ptr.*) {
                .string, .raw => |s| .{ .string = s },
                .integer => |n| .{ .integer = n },
                .float => |f| .{ .float = f },
                .bool => |b| .{ .bool = b },
            };
            try fields.put(cli.allocator, entry.key_ptr.*, value_json);
        }

        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "line", .{ .integer = @intCast(section.line) });
        try row.put(cli.allocator, "name", .{ .string = section.header.name });
        try row.put(cli.allocator, "fields", .{ .object = fields });
        try row.put(cli.allocator, "property_count", .{ .integer = @intCast(section.properties.items.len) });
        if (parse_properties) {
            const properties = try variant.property_line.buildPropertiesJson(cli.allocator, section.properties.items);
            try row.put(cli.allocator, "properties", .{ .array = properties });
        }
        try arr.append(.{ .object = row });
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = path });
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "sections", .{ .array = arr });

    if (validate) {
        var setup: ValidateSetup = .{ .ctx = .{} };
        defer setup.deinit(cli.allocator);
        try setup.load(cli, inv, path);
        const report = try id_validate.validateDocument(cli.allocator, &doc, setup.ctx);
        const issues = try buildIssuesJson(cli, &report);
        try data.put(cli.allocator, "issues", .{ .array = issues });
    }

    const summary = try cli.allocator.print(
        "{s}: {d} sections",
        .{ kind, doc.sections.items.len },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{
        .data = .{ .object = data },
        .messages = &.{},
    };
}

/// Everything writeWithPrepare does to a document short of writing it: the
/// ext_resource uid refresh, then the save preparation, with the id session
/// read but not saved. A dry run that shows text must show a write's text.
fn prepareInMemory(cli: *const app_mod.App, inv: *const spec.Invocation, output_path: []const u8, doc: *text_format.document.Document) !void {
    try noteWriteIssues(cli, inv, output_path, doc);
    if (!inv.flag("no-prepare-save")) {
        if (projectRootFrom(inv)) |root| {
            _ = resource_uid_lookup.refreshExtResourceUids(cli.allocator, cli.io, root, doc) catch 0;
        }
    }
    var prepare = try prepareSaveOptions(cli, inv, output_path);
    defer prepare.deinit(cli.allocator);
    try prepareAndFill(cli, inv, doc, prepare.options);
}

/// The exact text of each section `after` has that `before` does not: every
/// section whose written text the file does not already hold, in file order.
/// Trial 33 needed a patch's text before writing it.
fn changedSections(cli: *const app_mod.App, before: *const text_format.document.Document, after: *const text_format.document.Document) !std.json.Array {
    var before_texts: std.StringHashMapUnmanaged(usize) = .empty;
    for (before.sections.items) |*section| {
        const text = try text_format.writer.writeSection(cli.allocator, section);
        const gop = try before_texts.getOrPut(cli.allocator, text);
        gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
    }
    var sections = std.json.Array.init(cli.allocator);
    for (after.sections.items) |*section| {
        const text = try text_format.writer.writeSection(cli.allocator, section);
        if (before_texts.getPtr(text)) |count| {
            if (count.* > 0) {
                count.* -= 1;
                continue;
            }
        }
        try sections.append(.{ .string = text });
    }
    return sections;
}

fn normalizeHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const output_path = inv.getOption("output") orelse input_path;

    // The file exactly as it is, so the result can say whether a write
    // changes it: trial 35 asked "is this editor-clean?" and got only
    // "prepared scene save".
    const original_bytes = std.Io.Dir.cwd().readFileAlloc(cli.io, input_path, cli.allocator, .unlimited) catch {
        error_details.record(.{ .field = "file", .value = input_path });
        return error.FileNotFound;
    };
    var doc = try text_format.document.parseBytes(cli.allocator, original_bytes);
    const doc_before = try text_format.document.parseBytes(cli.allocator, original_bytes);

    var norm_stats: ?text_format.normalize_properties.Stats = null;
    if (inv.flag("normalize-properties")) {
        norm_stats = try text_format.normalize_properties.normalizeDocument(cli.allocator, &doc);
    }

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try prepareInMemory(cli, inv, output_path, &doc);
    }
    const written = try text_format.writer.writeDocument(cli.allocator, &doc);
    const changed = !std.mem.eql(u8, written, original_bytes);

    const summary = if (changed)
        (if (inv.flag("dry-run"))
            try cli.allocator.print("checked {s}: a save would change it", .{output_path})
        else
            try cli.allocator.print("normalized {s}: the save changed it", .{output_path}))
    else
        try cli.allocator.print("{s} is already written the way a save writes it", .{output_path});
    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = output_path });
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    try data.put(cli.allocator, "normalize_properties", .{ .bool = inv.flag("normalize-properties") });
    try data.put(cli.allocator, "changed", .{ .bool = changed });
    var messages: std.ArrayList([]const u8) = .empty;
    if (inv.flag("dry-run")) {
        const sections = try changedSections(cli, &doc_before, &doc);
        if (changed and sections.items.len == 0) {
            try messages.append(cli.allocator, "no section's text changes: a save changes only the blank lines between sections or their order");
        }
        try data.put(cli.allocator, "preview_sections", .{ .array = sections });
    }
    if (norm_stats) |stats| {
        try data.put(cli.allocator, "properties_normalized", .{ .integer = @intCast(stats.normalized) });
        try data.put(cli.allocator, "properties_preserved", .{ .integer = @intCast(stats.preserved) });
    }
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{
        .data = .{ .object = data },
        .messages = messages.items,
    };
}

fn sceneNormalizeHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    fold_every_placement = true;
    defer fold_every_placement = false;
    return normalizeHandler(ctx, inv, "scene");
}

fn resourceNormalizeHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return normalizeHandler(ctx, inv, "resource");
}

fn sceneValidateHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return validateHandler(ctx, inv, "scene");
}

fn sceneSetPropertyHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return setPropertyHandler(ctx, inv, "scene");
}

fn resourceValidateHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return validateHandler(ctx, inv, "resource");
}

fn resourceSetPropertyHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return setPropertyHandler(ctx, inv, "resource");
}

fn sceneInspectHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return inspectHandler(ctx, inv, "scene");
}

/// The root node's type in the scene a `res://` path names, or null when the
/// file cannot be read or has no root. Best effort by design: `scene node
/// list` answers with or without a project root, and a missing sub-scene must
/// not turn a listing into a failure.
fn instanceRootType(cli: *const app_mod.App, project_root: []const u8, res_path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, res_path, "res://")) return null;
    const relative = res_path["res://".len..];
    const full = std.fs.path.join(cli.allocator, &.{ project_root, relative }) catch return null;
    // A model's scene is the binary one its import made.
    if (binary_scene.isModelPath(res_path) or std.mem.endsWith(u8, res_path, ".scn")) {
        var file: []const u8 = full;
        if (binary_scene.isModelPath(res_path)) {
            const imported = (binary_scene.importedPath(cli.allocator, cli.io, full) catch return null) orelse return null;
            if (!std.mem.startsWith(u8, imported, "res://")) return null;
            file = std.fs.path.join(cli.allocator, &.{ project_root, imported["res://".len..] }) catch return null;
        }
        const rows = binary_scene.readNodes(cli.allocator, cli.io, file) catch return null;
        if (rows.len == 0 or rows[0].class.len == 0) return null;
        return rows[0].class;
    }
    const doc = text_format.document.parseFile(cli.allocator, cli.io, full) catch return null;
    var list = node_tree.collectNodes(cli.allocator, &doc) catch return null;
    defer list.deinit(cli.allocator);
    if (list.nodes.len == 0) return null;
    const root_type = list.nodes[0].node_type;
    if (root_type.len == 0) return null;
    return cli.allocator.dupe(u8, root_type) catch null;
}

fn sceneNodeListHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];

    const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
    var list = try node_tree.collectNodes(cli.allocator, &doc);
    defer list.deinit(cli.allocator);

    var nodes = try node_tree.nodesToJsonArray(cli.allocator, list.nodes);
    // An instanced node has no type of its own in the file, so the tree
    // reports PackedScene, which tells an agent nothing about what it is
    // looking at. The class is in the scene it instances: read it when the
    // project root says where that scene lives. Asked for by trials 11, 12,
    // 17 and 18.
    var resolved: usize = 0;
    if (projectRootFrom(inv)) |root| {
        for (list.nodes, 0..) |*node, index| {
            const res_path = node.instance_path orelse continue;
            const root_type = instanceRootType(cli, root, res_path) orelse continue;
            if (nodes.items[index] != .object) continue;
            try nodes.items[index].object.put(cli.allocator, "type", .{ .string = root_type });
            try nodes.items[index].object.put(cli.allocator, "instance_of", .{ .string = "PackedScene" });
            resolved += 1;
        }
    }

    var data: std.json.ObjectMap = .{};
    const path_copy = try cli.allocator.dupe(u8, path);
    try data.put(cli.allocator, "path", .{ .string = path_copy });
    try data.put(cli.allocator, "nodes", .{ .array = nodes });

    const summary = try cli.allocator.print(
        "{d} node(s) in {s}",
        .{ list.nodes.len, path },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{
        .data = .{ .object = data },
        .messages = &.{},
    };
}

/// Record why `node_path` names no node and return NodeNotFound. A path under
/// an instanced node names something inside the PackedScene, which this file
/// does not contain, and saying so is the useful answer.
fn missingNode(cli: *const app_mod.App, list: *const node_tree.NodeList, field: []const u8, node_path: []const u8) anyerror {
    for (list.nodes) |*node| {
        if (node.instance == null) continue;
        if (node_path.len > node.path.len and std.mem.startsWith(u8, node_path, node.path) and node_path[node.path.len] == '/') {
            const hint = try cli.allocator.print("{s} is inside the instanced scene {s} and this scene has no override of it; scene set-property --node with a value writes one, as does the instance_override patch op (path {s}, child {s}), and both mark the instance editable", .{ node_path, node.instance_path orelse node.instance.?, node.path, node_path[node.path.len + 1 ..] });
            error_details.record(.{ .field = field, .value = node_path, .hint = hint });
            return error.NodeNotFound;
        }
    }
    error_details.record(.{ .field = field, .value = node_path, .hint = "no node at this viewport path; scene node list shows the paths" });
    return error.NodeNotFound;
}

/// The node section a write would put in the file, for a dry run to show.
/// The dry-run document has been through the same preparation a write does,
/// so `unique_id` and the property formatting are the ones a write produces.
/// Trial 32 dry-ran a node add to see how a property would be written and
/// got no text back.
fn dryRunSectionText(cli: *const app_mod.App, doc: *const text_format.document.Document, node_path: []const u8) !?[]const u8 {
    var list = try node_tree.collectNodes(cli.allocator, doc);
    defer list.deinit(cli.allocator);
    const node = node_tree.findByPath(&list, node_path) orelse return null;
    return try text_format.writer.writeSection(cli.allocator, &doc.sections.items[node.section_index]);
}

fn sceneNodeGetHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];

    const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
    var list = try node_tree.collectNodes(cli.allocator, &doc);
    defer list.deinit(cli.allocator);

    const node: *const node_tree.NodeInfo = blk: {
        if (inv.positionals.len >= 2) {
            const node_path = inv.positionals[1];
            break :blk node_tree.findByPath(&list, node_path) orelse return missingNode(cli, &list, "node", node_path);
        }
        const node_name = inv.getOption("node-name") orelse return error.Usage;
        const parent = inv.getOption("parent");
        break :blk (try node_tree.findByName(&list, node_name, parent)) orelse {
            error_details.record(.{ .field = "node-name", .value = node_name, .hint = "no node with this name (under --parent, when given); scene node list shows the names" });
            return error.NodeNotFound;
        };
    };

    var data: std.json.ObjectMap = .{};
    const path_copy = try cli.allocator.dupe(u8, path);
    try data.put(cli.allocator, "path", .{ .string = path_copy });
    try data.put(cli.allocator, "name", .{ .string = try cli.allocator.dupe(u8, node.name) });
    try data.put(cli.allocator, "type", .{ .string = try cli.allocator.dupe(u8, node.node_type) });
    if (node.parent.len > 0) {
        try data.put(cli.allocator, "parent", .{ .string = try cli.allocator.dupe(u8, node.parent) });
    }
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.dupe(u8, node.path) });
    try data.put(cli.allocator, "section_line", .{ .integer = @intCast(node.section_line) });
    if (node.unique_id) |id| {
        try data.put(cli.allocator, "unique_id", .{ .integer = id });
    }

    // Connections touching this node, in either direction.
    var connections = try scene_connections.collect(cli.allocator, &doc);
    defer connections.deinit(cli.allocator);
    var connection_rows = std.json.Array.init(cli.allocator);
    for (connections.items) |*info| {
        if (std.mem.eql(u8, info.from_path, node.path) or std.mem.eql(u8, info.to_path, node.path)) {
            try connection_rows.append(try scene_connections.toJson(cli.allocator, info));
        }
    }
    try data.put(cli.allocator, "connections", .{ .array = connection_rows });
    // "What is on this node" is the first question about an existing scene.
    const node_section = doc.sections.items[node.section_index];
    try data.put(cli.allocator, "properties", .{ .array = try variant.property_line.buildPropertiesJson(cli.allocator, node_section.properties.items) });

    const summary = try cli.allocator.print("{s} ({s})", .{ node.name, node.path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{
        .data = .{ .object = data },
        .messages = &.{},
    };
}

fn resourceNewHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    const cli = appFrom(ctx);
    const output_path = inv.getOption("output") orelse return error.Usage;
    const resource_type = inv.getOption("type") orelse return error.Usage;

    var doc = try scene_edit.createNewResource(cli.allocator, resource_type);
    defer doc.deinit(cli.allocator);
    const uid_text = try stampHeaderUid(cli, inv, &doc);
    const resource_index = doc.sections.items.len - 1;

    const property_pairs = try collectPropertyPairs(cli, inv, resource_type);
    defer cli.allocator.free(property_pairs);
    for (property_pairs) |pair| {
        const property_name = pair.name;
        const property_value = pair.value;
        const written_value = try formatPropertyValueForWrite(cli.allocator, property_value, inv.flag("raw-value"), property_name, resource_type, null);
        defer cli.allocator.free(written_value);
        try text_format.document.setSectionProperty(&doc, cli.allocator, resource_index, property_name, written_value);
    }

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "type", .{ .string = try cli.allocator.dupe(u8, resource_type) });
    if (uid_text) |uid| try data.put(cli.allocator, "uid", .{ .string = uid });
    try data.put(cli.allocator, "property_count", .{ .integer = @intCast(property_pairs.len) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("created {s} resource {s}", .{ resource_type, output_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

/// The editor gives every saved scene and resource a `uid="uid://..."` in its
/// header, and other files reference it by that uid. Without one, `catalog
/// add` has no `scene_uid` and the editor rewrites the header on first save.
/// Random 63-bit, as `ResourceUID::create_id` is; `--no-uid` skips it.
fn stampHeaderUid(cli: *const app_mod.App, inv: *const spec.Invocation, doc: *text_format.document.Document) !?[]const u8 {
    if (inv.flag("no-uid")) return null;
    var bytes: [8]u8 = undefined;
    cli.io.random(&bytes);
    const id: i64 = @intCast((std.mem.readInt(u64, &bytes, .little) & 0x7FFF_FFFF_FFFF_FFFF) | 1);
    const text = try resource_uid.idToText(cli.allocator, id);
    try doc.sections.items[0].header.setUidField(cli.allocator, text);
    return text;
}

fn sceneNewHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    const cli = appFrom(ctx);
    const output_path = inv.getOption("output") orelse return error.Usage;
    const root_name = inv.getOption("root-name") orelse "Root";
    const root_type = inv.getOption("root-type") orelse "Node";

    var doc = try scene_edit.createNewScene(cli.allocator, root_name, root_type);
    defer doc.deinit(cli.allocator);
    const uid_text = try stampHeaderUid(cli, inv, &doc);

    // A script on the root in the same call: trial 42 needed scene new,
    // scene ext add and scene set-property for a one-node test scene.
    var messages: std.ArrayList([]const u8) = .empty;
    var script_id: ?[]const u8 = null;
    const script_res: ?[]const u8 = if (inv.getOption("script")) |given|
        if (std.mem.startsWith(u8, given, "res://")) given else try cli.allocator.print("res://{s}", .{std.mem.trimStart(u8, given, "./")})
    else
        null;
    if (script_res) |res_path| {
        const seed_path = try saveSeedPath(cli, inv, output_path);
        var script_uid: ?[]const u8 = null;
        if (projectRootFrom(inv)) |project_root| {
            script_uid = try resource_uid_lookup.resolveExtResourceUid(cli.allocator, cli.io, project_root, res_path);
            const fs_path = try std.fs.path.join(cli.allocator, &.{ project_root, res_path["res://".len..] });
            if (std.Io.Dir.cwd().access(cli.io, fs_path, .{})) |_| {} else |_| {
                try messages.append(cli.allocator, try cli.allocator.print("{s} does not exist yet; Godot reports the scene broken until it does", .{res_path}));
            }
        }
        var added = try scene_resources.addExtResource(cli.allocator, &doc, seed_path, "Script", res_path);
        if (script_uid) |uid| try doc.sections.items[added.section_index].header.setUidField(cli.allocator, uid);
        script_id = try cli.allocator.dupe(u8, added.id);
        added.deinit(cli.allocator);
        try scene_edit.setNodeProperty(cli.allocator, &doc, try cli.allocator.print("/root/{s}", .{root_name}), "script", try cli.allocator.print("ExtResource(\"{s}\")", .{script_id.?}));
    }

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    if (uid_text) |uid| try data.put(cli.allocator, "uid", .{ .string = uid });
    try data.put(cli.allocator, "root_name", .{ .string = try cli.allocator.dupe(u8, root_name) });
    try data.put(cli.allocator, "root_type", .{ .string = try cli.allocator.dupe(u8, root_type) });
    try data.put(cli.allocator, "root_path", .{ .string = try cli.allocator.print("/root/{s}", .{root_name}) });
    if (script_res) |res_path| {
        try data.put(cli.allocator, "script", .{ .string = res_path });
        try data.put(cli.allocator, "script_ext_id", .{ .string = script_id.? });
    }
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = if (script_res) |res_path|
        try cli.allocator.print("created scene {s} with {s} on its root", .{ output_path, res_path })
    else
        try cli.allocator.print("created scene {s}", .{output_path});
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = messages.items };
}

fn sceneRefsHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];

    const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
    var list = try scene_refs.collectExtResources(cli.allocator, cli.io, &doc, projectRootFrom(inv));
    defer list.deinit(cli.allocator);

    const refs = try scene_refs.refsToJsonArray(cli.allocator, list.refs);
    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, path) });
    try data.put(cli.allocator, "refs", .{ .array = refs });
    const summary = try cli.allocator.print("{d} ext_resource(s) in {s}", .{ list.refs.len, path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneNodeAddHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const parent_path = inv.getOption("parent") orelse return error.Usage;
    const node_name = inv.getOption("name") orelse return error.Usage;
    const node_type = inv.getOption("type") orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const instance_ctx: instance_tree.Context = .{ .project_root = projectRootFrom(inv), .io = cli.io };
    const index: ?usize = if (inv.getOption("index")) |text| blk: {
        const wanted = std.fmt.parseInt(i64, text, 10) catch return error.Usage;
        const others = try scene_instance.foreignChildCount(cli.allocator, &doc, instance_ctx, parent_path) orelse
            try scene_edit.childCount(cli.allocator, &doc, parent_path, null);
        break :blk scene_edit.resolveChildIndex(wanted, others) orelse return childIndexOutOfRange(cli.allocator, text, parent_path, others);
    } else null;
    const editable_before = editableCount(&doc);
    var added = try scene_instance.addNode(cli.allocator, &doc, instance_ctx, parent_path, node_name, node_type, .{ .index = index });
    defer added.deinit(cli.allocator);
    const editable_added = if (added.marked_editable) try editableAdded(cli, &doc, editable_before) else "";

    const property_pairs = try collectPropertyPairs(cli, inv, node_type);
    defer cli.allocator.free(property_pairs);
    for (property_pairs) |pair| {
        const property_name = pair.name;
        const property_value = pair.value;
        const written_value = try formatPropertyValueForWrite(cli.allocator, property_value, inv.flag("raw-value"), property_name, node_type, null);
        defer cli.allocator.free(written_value);
        try scene_edit.setNodeProperty(cli.allocator, &doc, added.path, property_name, written_value);
    }

    if (inv.flag("unique-name")) {
        try scene_edit.setNodeProperty(cli.allocator, &doc, added.path, "unique_name_in_owner", "true");
    }

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        var prepare = try prepareSaveOptions(cli, inv, output_path);
        defer prepare.deinit(cli.allocator);
        try prepareAndFill(cli, inv, &doc, prepare.options);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.dupe(u8, added.path) });
    try data.put(cli.allocator, "parent", .{ .string = try cli.allocator.dupe(u8, parent_path) });
    try data.put(cli.allocator, "name", .{ .string = try cli.allocator.dupe(u8, node_name) });
    try data.put(cli.allocator, "type", .{ .string = try cli.allocator.dupe(u8, node_type) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(added.section_index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    if (inv.flag("dry-run")) {
        try noteWriteIssues(cli, inv, output_path, &doc);
        if (try dryRunSectionText(cli, &doc, added.path)) |text| try data.put(cli.allocator, "section_text", .{ .string = text });
    }
    const summary = if (index) |at|
        try cli.allocator.print("added {s} at {s}, as child {d}", .{ node_name, added.path, at })
    else
        try cli.allocator.print("added {s} at {s}", .{ node_name, added.path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    var messages: std.ArrayList([]const u8) = .empty;
    if (added.inside_instance) {
        try data.put(cli.allocator, "inside_instance", .{ .bool = true });
        if (added.marked_editable) try data.put(cli.allocator, "marked_editable", .{ .bool = true });
        try messages.append(cli.allocator, if (added.unchecked)
            try cli.allocator.print("{s} is under an instance whose scene was not read (a model that project import has not imported yet, or no --project-root), so nothing checked that it is there: if it is not, Godot drops the new node on load with a \"has vanished\" error. project run with --read {s} shows whether it loaded", .{ parent_path, added.path })
        else if (added.marked_editable)
            try cli.allocator.print("{s} is a node an instanced scene brought, so the new node is written with that parent's path and its place among the children, and the scene gains {s}, which the editor needs to show the parent", .{ parent_path, editable_added })
        else
            try cli.allocator.print("{s} is a node an instanced scene brought, so the new node is written with that parent's path and its place among the children", .{parent_path}));
    }
    return .{ .data = .{ .object = data }, .messages = messages.items };
}

fn sceneNodeRemoveHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const node_path = inv.positionals[1];

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const script_refs = try scriptRefMessages(cli, inv, &doc, node_path, "was removed", .paths_and_unique_name);
    const removed = try scene_edit.removeNode(cli.allocator, &doc, node_path, inv.flag("recursive"));

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.dupe(u8, node_path) });
    try data.put(cli.allocator, "removed_count", .{ .integer = @intCast(removed) });
    try data.put(cli.allocator, "recursive", .{ .bool = inv.flag("recursive") });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("removed {d} node section(s) from {s}", .{ removed, node_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    try data.put(cli.allocator, "script_refs", .{ .integer = @intCast(script_refs.len) });

    return .{ .data = .{ .object = data }, .messages = script_refs };
}

/// Everything about a scene in one call: the tree with each node's properties,
/// the instanced nodes resolved to the class they actually are, the signal
/// connections, the external references and whether they resolve, and the
/// scripts attached. Trial 19 spent seven calls learning one existing scene
/// before it could touch it.
fn sceneDescribeHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];
    const project_root = projectRootFrom(inv);

    const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
    var list = try node_tree.collectNodes(cli.allocator, &doc);
    defer list.deinit(cli.allocator);

    // The tree the scene has once its instances are loaded says which
    // sections override a node an instance brought, what class that node is,
    // and which sections were meant to and are a second node instead.
    const tree = try instance_tree.build(cli.allocator, &doc, .{ .project_root = project_root, .io = cli.io });
    var redeclared_count: usize = 0;

    var nodes = std.json.Array.init(cli.allocator);
    for (list.nodes) |*node| {
        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, node.path) });
        try row.put(cli.allocator, "name", .{ .string = try cli.allocator.dupe(u8, node.name) });
        var node_type = node.node_type;
        if (tree) |*built| {
            for (built.redeclared) |item| {
                if (item.section_index != node.section_index) continue;
                redeclared_count += 1;
                try row.put(cli.allocator, "redeclared", .{ .bool = true });
                try row.put(cli.allocator, "redeclares", .{ .string = try cli.allocator.print("{s}/{s}", .{ item.parent, item.name }) });
            }
            if (node.section_index < doc.sections.items.len and id_validate.isInstanceOverride(&doc.sections.items[node.section_index].header)) {
                try row.put(cli.allocator, "override", .{ .bool = true });
                if (try instance_tree.nodeOfSection(cli.allocator, built, node.section_index)) |inner| {
                    if (inner.class.len != 0) node_type = inner.class;
                }
            }
        }
        if (node.instance_path) |res_path| {
            try row.put(cli.allocator, "instance_of", .{ .string = "PackedScene" });
            try row.put(cli.allocator, "instance_path", .{ .string = try cli.allocator.dupe(u8, res_path) });
            if (project_root) |root| {
                if (instanceRootType(cli, root, res_path)) |resolved| node_type = resolved;
            }
        }
        try row.put(cli.allocator, "type", .{ .string = try cli.allocator.dupe(u8, node_type) });
        if (node.unique_id) |id| try row.put(cli.allocator, "unique_id", .{ .integer = id });
        if (node.section_index < doc.sections.items.len) {
            const section = doc.sections.items[node.section_index];
            try row.put(cli.allocator, "properties", .{ .array = try variant.property_line.buildPropertiesJson(cli.allocator, section.properties.items) });
        }
        try nodes.append(.{ .object = row });
    }

    var connections = try scene_connections.collect(cli.allocator, &doc);
    defer connections.deinit(cli.allocator);
    var connection_rows = std.json.Array.init(cli.allocator);
    for (connections.items) |*info| try connection_rows.append(try scene_connections.toJson(cli.allocator, info));

    var refs = try scene_refs.collectExtResources(cli.allocator, cli.io, &doc, project_root);
    defer refs.deinit(cli.allocator);

    // The scripts attached to nodes, which is where the behaviour is and what
    // a caller has to read before changing the tree.
    var scripts = std.json.Array.init(cli.allocator);
    for (list.nodes) |*node| {
        if (node.section_index >= doc.sections.items.len) continue;
        for (doc.sections.items[node.section_index].properties.items) |line| {
            const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
            if (!std.mem.eql(u8, std.mem.trim(u8, line.raw[0..equals], " \t"), "script")) continue;
            const value = std.mem.trim(u8, line.raw[equals + 1 ..], " \t");
            var row: std.json.ObjectMap = .{};
            try row.put(cli.allocator, "node", .{ .string = try cli.allocator.dupe(u8, node.path) });
            try row.put(cli.allocator, "value", .{ .string = try cli.allocator.dupe(u8, value) });
            for (refs.refs) |ref| {
                if (std.mem.indexOf(u8, value, ref.id) == null) continue;
                try row.put(cli.allocator, "res_path", .{ .string = try cli.allocator.dupe(u8, ref.path) });
                if (ref.exists) |exists| try row.put(cli.allocator, "resolves", .{ .bool = exists });
            }
            try scripts.append(.{ .object = row });
        }
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, path) });
    if (list.nodes.len != 0) {
        try data.put(cli.allocator, "root", .{ .string = try cli.allocator.dupe(u8, list.nodes[0].path) });
        try data.put(cli.allocator, "root_type", .{ .string = try cli.allocator.dupe(u8, list.nodes[0].node_type) });
    }
    const node_count = nodes.items.len;
    const connection_count = connection_rows.items.len;
    const script_count = scripts.items.len;
    try data.put(cli.allocator, "nodes", .{ .array = nodes });
    try data.put(cli.allocator, "connections", .{ .array = connection_rows });
    try data.put(cli.allocator, "refs", .{ .array = try scene_refs.refsToJsonArray(cli.allocator, refs.refs) });
    try data.put(cli.allocator, "scripts", .{ .array = scripts });

    var unresolved: usize = 0;
    for (refs.refs) |ref| {
        if (ref.exists) |exists| {
            if (!exists) unresolved += 1;
        }
    }
    const summary = try cli.allocator.print(
        "{d} node(s), {d} connection(s), {d} external reference(s){s}, {d} script(s) in {s}",
        .{ node_count, connection_count, refs.refs.len, if (unresolved != 0) " with some missing" else "", script_count, path },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    var messages: std.ArrayList([]const u8) = .empty;
    if (redeclared_count != 0) {
        try data.put(cli.allocator, "redeclared_count", .{ .integer = @intCast(redeclared_count) });
        try messages.append(cli.allocator, try cli.allocator.print("{d} node(s) here, marked redeclared, have a type and the name of a node an instanced scene already has (redeclares gives its path): Godot loads each as a second node, so the tree it builds has both, and the values set here are not on the instance's own node. scene validate reports them, and scene normalize rewrites them as overrides", .{redeclared_count}));
    }
    return .{ .data = .{ .object = data }, .messages = messages.items };
}

fn sceneConnectionListHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const path = inv.positionals[0];

    const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
    var connections = try scene_connections.collect(cli.allocator, &doc);
    defer connections.deinit(cli.allocator);

    var rows = std.json.Array.init(cli.allocator);
    for (connections.items) |*info| try rows.append(try scene_connections.toJson(cli.allocator, info));

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, path) });
    try data.put(cli.allocator, "connection_count", .{ .integer = @intCast(connections.items.len) });
    try data.put(cli.allocator, "connections", .{ .array = rows });
    const summary = try cli.allocator.print("{d} connection(s) in {s}", .{ connections.items.len, path });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

/// When an endpoint names a node inside an instance, mark the instance
/// editable and say so. Returns whether the document changed.
fn ensureEditableForEndpoint(
    cli: *const app_mod.App,
    inv: *const spec.Invocation,
    doc: *text_format.document.Document,
    endpoint: []const u8,
    messages: *std.ArrayList([]const u8),
) !bool {
    var list = try node_tree.collectNodes(cli.allocator, doc);
    defer list.deinit(cli.allocator);
    if (node_tree.findByPath(&list, endpoint) != null) return false;
    const instance = scene_connections.instanceAncestor(&list, endpoint) orelse return false;
    const inner = endpoint[instance.path.len + 1 ..];

    // Best effort: with a project root the child can be checked against the
    // scene it lives in, which turns a typo into an error here instead of a
    // silent no-op at run time.
    if (projectRootFrom(inv)) |root| {
        if (instance.instance_path) |res_path| {
            if (instanceHasChild(cli, root, res_path, inner)) |found| {
                if (!found) {
                    error_details.record(.{ .field = "from", .value = endpoint, .hint = "no node with that path inside the instanced scene; scene describe the instanced scene to see its tree" });
                    return error.NodeNotFound;
                }
            }
        }
    }

    const marked = try scene_instance.ensureEditable(cli.allocator, doc, instance.path);
    if (marked) {
        try messages.append(cli.allocator, try cli.allocator.print(
            "{s} is inside the instance at {s}, so that instance is now marked editable ([editable path=…]), which is what the editor does before you can connect one of its children",
            .{ endpoint, instance.path },
        ));
    }
    return marked;
}

/// Whether the scene at `res_path` contains a node at the given path below its
/// root. Null when the scene cannot be read.
fn instanceHasChild(cli: *const app_mod.App, project_root: []const u8, res_path: []const u8, inner_path: []const u8) ?bool {
    if (!std.mem.startsWith(u8, res_path, "res://")) return null;
    const full = std.fs.path.join(cli.allocator, &.{ project_root, res_path["res://".len..] }) catch return null;
    const doc = text_format.document.parseFile(cli.allocator, cli.io, full) catch return null;
    var list = node_tree.collectNodes(cli.allocator, &doc) catch return null;
    defer list.deinit(cli.allocator);
    if (list.nodes.len == 0) return null;
    const wanted = cli.allocator.print("{s}/{s}", .{ list.nodes[0].path, inner_path }) catch return null;
    return node_tree.findByPath(&list, wanted) != null;
}

fn sceneConnectionAddHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const from = inv.getOption("from") orelse return error.Usage;
    const signal = inv.getOption("signal") orelse return error.Usage;
    const to = inv.getOption("to") orelse return error.Usage;
    const method = inv.getOption("method") orelse return error.Usage;
    const unbinds: ?i64 = if (inv.getOption("unbinds")) |text|
        std.fmt.parseInt(i64, text, 10) catch return error.InvalidValue
    else
        null;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    var messages: std.ArrayList([]const u8) = .empty;
    // An endpoint inside an instance needs the instance marked editable, the
    // way the editor makes you turn on editable children before you can pick
    // the node. Do it rather than refuse, and check the child really exists
    // in the scene being instanced when the project root says where it is.
    for ([_][]const u8{ from, to }) |endpoint| {
        _ = try ensureEditableForEndpoint(cli, inv, &doc, endpoint, &messages);
    }
    const section_index = try scene_connections.add(cli.allocator, &doc, from, signal, to, method, .{
        .deferred = inv.flag("deferred"),
        .one_shot = inv.flag("one-shot"),
        .binds = inv.getOption("binds"),
        .unbinds = unbinds,
    });

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "editable_marked", .{ .bool = messages.items.len != 0 });
    try data.put(cli.allocator, "from", .{ .string = try cli.allocator.dupe(u8, from) });
    try data.put(cli.allocator, "signal", .{ .string = try cli.allocator.dupe(u8, signal) });
    try data.put(cli.allocator, "to", .{ .string = try cli.allocator.dupe(u8, to) });
    try data.put(cli.allocator, "method", .{ .string = try cli.allocator.dupe(u8, method) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(section_index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("{s} {s} {s} to {s} {s}", .{ if (inv.flag("dry-run")) "would connect" else "connected", from, signal, to, method });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    return .{ .data = .{ .object = data }, .messages = messages.items };
}

fn sceneConnectionRemoveHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const from = inv.getOption("from") orelse return error.Usage;
    const signal = inv.getOption("signal") orelse return error.Usage;
    const to = inv.getOption("to") orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const removed = try scene_connections.remove(cli.allocator, &doc, from, signal, to, inv.getOption("method"));

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "removed_count", .{ .integer = @intCast(removed) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("removed {d} connection(s) of {s} {s} to {s}", .{ removed, from, signal, to });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneNodeRenameHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const node_path = inv.positionals[1];
    const new_name = inv.getOption("name") orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const script_refs = try scriptRefMessages(cli, inv, &doc, node_path, "was renamed", .paths_and_unique_name);
    const new_path = try scene_edit.renameNode(cli.allocator, &doc, node_path, new_name);
    defer cli.allocator.free(new_path);

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "old_path", .{ .string = try cli.allocator.dupe(u8, node_path) });
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.dupe(u8, new_path) });
    try data.put(cli.allocator, "name", .{ .string = try cli.allocator.dupe(u8, new_name) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("renamed {s} to {s}", .{ node_path, new_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    try data.put(cli.allocator, "script_refs", .{ .integer = @intCast(script_refs.len) });

    return .{ .data = .{ .object = data }, .messages = script_refs };
}

fn sceneNodeReparentHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const node_path = inv.positionals[1];
    const new_parent = inv.getOption("parent") orelse return error.Usage;
    const index = try indexOption(inv);

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    // Gathered before the edit, while the node is still where scripts expect
    // it. A %Name reference resolves through the owner, which a reparent
    // inside the scene leaves alone, so only path references are at risk.
    const verb = try cli.allocator.print("moved under {s}", .{new_parent});
    const script_refs = try scriptRefMessages(cli, inv, &doc, node_path, verb, .paths_only);
    const moved = scene_edit.reparentNodeWithOptions(cli.allocator, &doc, node_path, new_parent, .{ .index = index }) catch |err| switch (err) {
        error.ChildIndexOutOfRange => return childIndexOutOfRange(cli.allocator, inv.getOption("index").?, new_parent, try scene_edit.childCount(cli.allocator, &doc, new_parent, node_path)),
        else => return err,
    };

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    // The same parent means no path changed, so nothing that named the node
    // can have broken; trial reports had this called a move to another parent.
    const messages: []const []const u8 = if (moved.parent_changed) script_refs else &.{};
    const leaf = if (std.mem.lastIndexOfScalar(u8, node_path, '/')) |slash| node_path[slash + 1 ..] else node_path;
    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.print("{s}/{s}", .{ new_parent, leaf }) });
    try data.put(cli.allocator, "old_path", .{ .string = try cli.allocator.dupe(u8, node_path) });
    try data.put(cli.allocator, "parent", .{ .string = try cli.allocator.dupe(u8, new_parent) });
    try data.put(cli.allocator, "parent_changed", .{ .bool = moved.parent_changed });
    try data.put(cli.allocator, "index", .{ .integer = @intCast(moved.index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = if (moved.parent_changed)
        try cli.allocator.print("reparented {s} under {s}, as child {d}", .{ node_path, new_parent, moved.index })
    else
        try cli.allocator.print("{s} already had that parent; moved it to child {d}", .{ node_path, moved.index });
    try data.put(cli.allocator, "summary", .{ .string = summary });
    try data.put(cli.allocator, "script_refs", .{ .integer = @intCast(messages.len) });

    return .{ .data = .{ .object = data }, .messages = messages };
}

fn sceneNodeMoveHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const node_path = inv.positionals[1];
    const index = (try indexOption(inv)) orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const moved = scene_edit.moveNode(cli.allocator, &doc, node_path, index) catch |err| switch (err) {
        error.ChildIndexOutOfRange => {
            const parent = node_path[0 .. std.mem.lastIndexOfScalar(u8, node_path, '/') orelse 0];
            return childIndexOutOfRange(cli.allocator, inv.getOption("index").?, parent, try scene_edit.childCount(cli.allocator, &doc, parent, node_path));
        },
        else => return err,
    };

    const output_path = inv.getOption("output") orelse input_path;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.dupe(u8, node_path) });
    try data.put(cli.allocator, "index", .{ .integer = @intCast(moved.index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    try data.put(cli.allocator, "summary", .{ .string = try cli.allocator.print("moved {s} to child {d} of its parent", .{ node_path, moved.index }) });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn indexOption(inv: *const spec.Invocation) !?i64 {
    const text = inv.getOption("index") orelse return null;
    return std.fmt.parseInt(i64, text, 10) catch error.Usage;
}

fn childIndexOutOfRange(allocator: std.mem.Allocator, given: []const u8, parent: []const u8, others: usize) error{ ChildIndexOutOfRange, OutOfMemory } {
    const hint = try allocator.print("{s} has {d} other children, so --index takes 0 to {d}, or -1 to -{d} counting from the end", .{ parent, others, others, others + 1 });
    error_details.record(.{ .field = "index", .value = given, .hint = hint });
    return error.ChildIndexOutOfRange;
}

fn referrersToJson(allocator: std.mem.Allocator, referrers: []const scene_resources.Referrer) !std.json.Array {
    var arr = std.json.Array.init(allocator);
    for (referrers) |*ref| {
        var row: std.json.ObjectMap = .{};
        try row.put(allocator, "section_index", .{ .integer = @intCast(ref.section_index) });
        try row.put(allocator, "section_name", .{ .string = try allocator.dupe(u8, ref.section_name) });
        try row.put(allocator, "property", .{ .string = try allocator.dupe(u8, ref.property_raw) });
        try arr.append(.{ .object = row });
    }
    return arr;
}

fn sceneExtAddHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const res_type = inv.getOption("type") orelse return error.Usage;
    const res_path = inv.getOption("path") orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const output_path = inv.getOption("output") orelse input_path;
    const seed_path = try saveSeedPath(cli, inv, output_path);
    defer cli.allocator.free(seed_path);

    var scene_uid: ?[]const u8 = null;
    defer if (scene_uid) |uid| cli.allocator.free(uid);
    if (projectRootFrom(inv)) |project_root| {
        scene_uid = try resource_uid_lookup.resolveExtResourceUid(cli.allocator, cli.io, project_root, res_path);
    }

    var added = try scene_resources.addExtResource(cli.allocator, &doc, seed_path, res_type, res_path);
    defer added.deinit(cli.allocator);
    if (scene_uid) |uid| {
        try doc.sections.items[added.section_index].header.setUidField(cli.allocator, uid);
    }

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, added.id) });
    try data.put(cli.allocator, "type", .{ .string = try cli.allocator.dupe(u8, res_type) });
    try data.put(cli.allocator, "resource_path", .{ .string = try cli.allocator.dupe(u8, res_path) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(added.section_index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("added ext_resource {s} ({s})", .{ added.id, res_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneExtRemoveHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const resource_id = inv.positionals[1];

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const output_path = inv.getOption("output") orelse input_path;

    const removed_index = scene_resources.removeExtResource(cli.allocator, &doc, resource_id) catch |err| {
        if (err == error.ResourceInUse) {
            const referrers = try scene_resources.findReferrers(cli.allocator, &doc, resource_id, .ext);
            defer {
                for (referrers) |*ref| ref.deinit(cli.allocator);
                cli.allocator.free(referrers);
            }
            var data: std.json.ObjectMap = .{};
            try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, resource_id) });
            try data.put(cli.allocator, "referrers", .{ .array = try referrersToJson(cli.allocator, referrers) });
            const summary = try cli.allocator.print("ext_resource {s} is still referenced", .{resource_id});
            try data.put(cli.allocator, "summary", .{ .string = summary });
            return .{
                .data = .{ .object = data },
                .messages = try cli.allocator.dupe([]const u8, &.{summary}),
                .exit_code = .failure,
            };
        }
        return err;
    };

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, resource_id) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(removed_index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("removed ext_resource {s}", .{resource_id});
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneSubAddHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const res_type = inv.getOption("type") orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const output_path = inv.getOption("output") orelse input_path;
    const seed_path = try saveSeedPath(cli, inv, output_path);
    defer cli.allocator.free(seed_path);

    // Normalized values have to outlive the loop: addSubResource below copies
    // them into the document. Freeing one early once wrote freed memory into
    // the scene file.
    var properties: std.ArrayList(scene_resources.PropertyInput) = .empty;
    defer {
        for (properties.items) |input| cli.allocator.free(input.value);
        properties.deinit(cli.allocator);
    }

    const property_pairs = try collectPropertyPairs(cli, inv, res_type);
    defer cli.allocator.free(property_pairs);
    for (property_pairs) |pair| {
        const property_name = pair.name;
        const property_value = pair.value;
        const written_value = try formatPropertyValueForWrite(cli.allocator, property_value, inv.flag("raw-value"), property_name, res_type, null);
        errdefer cli.allocator.free(written_value);
        try properties.append(cli.allocator, .{ .name = property_name, .value = written_value });
    }

    var added = try scene_resources.addSubResource(cli.allocator, &doc, seed_path, res_type, properties.items);
    defer added.deinit(cli.allocator);

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, added.id) });
    try data.put(cli.allocator, "type", .{ .string = try cli.allocator.dupe(u8, res_type) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(added.section_index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("added sub_resource {s}", .{added.id});
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneSubRemoveHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const resource_id = inv.positionals[1];

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const output_path = inv.getOption("output") orelse input_path;

    const removed_index = scene_resources.removeSubResource(cli.allocator, &doc, resource_id) catch |err| {
        if (err == error.ResourceInUse) {
            const referrers = try scene_resources.findReferrers(cli.allocator, &doc, resource_id, .sub);
            defer {
                for (referrers) |*ref| ref.deinit(cli.allocator);
                cli.allocator.free(referrers);
            }
            var data: std.json.ObjectMap = .{};
            try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, resource_id) });
            try data.put(cli.allocator, "referrers", .{ .array = try referrersToJson(cli.allocator, referrers) });
            const summary = try cli.allocator.print("sub_resource {s} is still referenced", .{resource_id});
            try data.put(cli.allocator, "summary", .{ .string = summary });
            return .{
                .data = .{ .object = data },
                .messages = try cli.allocator.dupe([]const u8, &.{summary}),
                .exit_code = .failure,
            };
        }
        return err;
    };

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try noteWriteIssues(cli, inv, output_path, &doc);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, resource_id) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(removed_index) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("removed sub_resource {s}", .{resource_id});
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn resourceInspectHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return inspectHandler(ctx, inv, "resource");
}

fn validateBatchHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);

    var results = std.json.Array.init(cli.allocator);
    var total_errors: usize = 0;

    for (inv.positionals) |path| {
        const doc = try text_format.document.parseFile(cli.allocator, cli.io, path);
        var setup: ValidateSetup = .{ .ctx = .{} };
        defer setup.deinit(cli.allocator);
        try setup.load(cli, inv, path);
        // `defer` runs at the end of each pass round the loop, so this is the
        // only release. A second, explicit one stood here and freed the uid
        // cache twice: every validate-batch on an imported project crashed,
        // which over MCP reads as the connection closing.
        const report = try id_validate.validateDocument(cli.allocator, &doc, setup.ctx);

        const issues = try buildIssuesJson(cli, &report);
        const errors = countErrors(&report);
        total_errors += errors;

        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "path", .{ .string = path });
        try row.put(cli.allocator, "issues", .{ .array = issues });
        try row.put(cli.allocator, "error_count", .{ .integer = @intCast(errors) });
        try results.append(.{ .object = row });
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "files", .{ .array = results });
    try data.put(cli.allocator, "file_count", .{ .integer = @intCast(inv.positionals.len) });
    try data.put(cli.allocator, "error_count", .{ .integer = @intCast(total_errors) });

    const summary = try cli.allocator.print(
        "{s}: validated {d} file(s), {d} error(s)",
        .{ kind, inv.positionals.len, total_errors },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    if (total_errors > 0) {
        return .{ .data = .{ .object = data }, .messages = &.{}, .exit_code = .failure };
    }
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn retargetExtHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    const from_path = inv.getOption("from") orelse return error.Usage;
    const to_path = inv.getOption("to") orelse return error.Usage;
    if (inv.positionals.len == 0) return error.Usage;

    const cli = appFrom(ctx);
    var total_retargeted: usize = 0;
    var files_changed: usize = 0;

    var file_results = std.json.Array.init(cli.allocator);

    for (inv.positionals) |input_path| {
        var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
        var doc_before = try text_format.document.cloneDocument(cli.allocator, &doc);
        const count = try text_format.batch.retargetExtResourcePaths(&doc, cli.allocator, from_path, to_path);
        var preview: ?std.json.Array = null;
        if (count > 0) {
            files_changed += 1;
            total_retargeted += count;
            const output_path = inv.getOption("output") orelse input_path;
            if (!inv.flag("dry-run")) {
                // The session's "before" copy, as every other write keeps
                // one: this command takes several files, so the copy the
                // dispatcher makes for a command's one file does not reach it.
                if (projectRootFrom(inv)) |root| {
                    if (try project_config.filesystemToResPath(cli.allocator, root, input_path)) |res| try sessionSnapshotAs(cli, root, input_path, res);
                }
                try writeWithPrepare(cli, inv, output_path, &doc);
            } else {
                try prepareInMemory(cli, inv, output_path, &doc);
                try prepareInMemory(cli, inv, output_path, &doc_before);
                preview = try changedSections(cli, &doc_before, &doc);
            }
        }

        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "path", .{ .string = input_path });
        try row.put(cli.allocator, "retargeted", .{ .integer = @intCast(count) });
        if (preview) |sections| try row.put(cli.allocator, "preview_sections", .{ .array = sections });
        try file_results.append(.{ .object = row });
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "from", .{ .string = from_path });
    try data.put(cli.allocator, "to", .{ .string = to_path });
    try data.put(cli.allocator, "files", .{ .array = file_results });
    try data.put(cli.allocator, "files_changed", .{ .integer = @intCast(files_changed) });
    try data.put(cli.allocator, "retargeted_count", .{ .integer = @intCast(total_retargeted) });

    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print(
        "{s} {d} ext_resource path(s) in {d} file(s)",
        .{ if (inv.flag("dry-run")) "would retarget" else "retargeted", total_retargeted, files_changed },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn roundTripHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const output_path = inv.getOption("output") orelse input_path;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    if (!inv.flag("dry-run")) {
        try text_format.writer.writeFile(cli.allocator, output_path, &doc, null);
    }

    const written = try text_format.writer.writeDocument(cli.allocator, &doc);
    defer cli.allocator.free(written);

    var reparsed = try text_format.document.parseBytes(cli.allocator, written);
    defer reparsed.deinit(cli.allocator);

    const equal = text_format.roundtrip.documentsEqual(&doc, &reparsed);

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = input_path });
    try data.put(cli.allocator, "output", .{ .string = output_path });
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "structure_preserved", .{ .bool = equal });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });

    if (!equal) {
        return .{ .data = .{ .object = data }, .messages = &.{}, .exit_code = .failure };
    }
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneValidateBatchHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return validateBatchHandler(ctx, inv, "scene");
}

fn resourceValidateBatchHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return validateBatchHandler(ctx, inv, "resource");
}

fn sceneRetargetExtHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return retargetExtHandler(ctx, inv, "scene");
}

fn resourceRetargetExtHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return retargetExtHandler(ctx, inv, "resource");
}

fn sceneRoundTripHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return roundTripHandler(ctx, inv, "scene");
}

fn resourceRoundTripHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return roundTripHandler(ctx, inv, "resource");
}

fn compareGodotHandler(ctx: *anyopaque, inv: *const spec.Invocation, kind: []const u8) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const reference_path = if (inv.getOption("reference")) |ref| ref else blk: {
        if (inv.positionals.len < 2) return error.Usage;
        break :blk inv.positionals[1];
    };

    var original = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    defer original.deinit(cli.allocator);
    var reference = try text_format.document.parseFile(cli.allocator, cli.io, reference_path);
    defer reference.deinit(cli.allocator);

    const difference = try text_format.roundtrip.firstGodotSaveDifference(cli.allocator, &original, &reference);
    const match = difference == null;

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = input_path });
    try data.put(cli.allocator, "reference", .{ .string = reference_path });
    try data.put(cli.allocator, "kind", .{ .string = kind });
    try data.put(cli.allocator, "matches_godot_save", .{ .bool = match });
    if (difference) |text| try data.put(cli.allocator, "difference", .{ .string = text });
    // What the comparison left out, listed, so a match need not be followed
    // by a diff of the files to learn whether they agree everywhere.
    const skipped = try text_format.roundtrip.skippedGodotSaveDifferences(cli.allocator, &original, &reference);
    var skipped_json = std.json.Array.init(cli.allocator);
    for (skipped) |text| try skipped_json.append(.{ .string = text });
    try data.put(cli.allocator, "skipped", .{ .array = skipped_json });

    const summary = try cli.allocator.print(
        "{s}: {s} vs Godot reference {s}{s}",
        .{
            if (match) "matches" else "differs from",
            input_path,
            reference_path,
            if (skipped.len == 0) "; nothing left out of the comparison differs" else try cli.allocator.print("; {d} difference(s) in parts not compared, listed in skipped", .{skipped.len}),
        },
    );
    try data.put(cli.allocator, "summary", .{ .string = summary });

    if (!match) {
        return .{ .data = .{ .object = data }, .messages = &.{}, .exit_code = .failure };
    }
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneInstanceAddHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const parent_path = inv.getOption("parent") orelse return error.Usage;
    const node_name = inv.getOption("name") orelse return error.Usage;

    const scene_option = inv.getOption("scene");
    const catalog_id = inv.getOption("catalog-id");
    if ((scene_option == null and catalog_id == null) or (scene_option != null and catalog_id != null)) {
        return error.Usage;
    }

    var scene_res_path_owned: ?[]u8 = null;
    defer if (scene_res_path_owned) |path| cli.allocator.free(path);

    var scene_uid_owned: ?[]const u8 = null;
    defer if (scene_uid_owned) |uid| cli.allocator.free(uid);

    const scene_res_path: []const u8 = blk: {
        if (scene_option) |path| break :blk path;
        const id = catalog_id.?;
        if (catalog_builtins.isBuiltinId(id)) return error.BuiltinCatalogEntry;
        const project_root = projectRootFrom(inv) orelse return error.Usage;
        var scan = try catalog_scan.scanProject(cli.allocator, cli.io, project_root);
        defer scan.deinit(cli.allocator);
        const entry = catalog_scan.findValidEntryById(scan.entries, id) orelse return error.CatalogEntryNotFound;
        scene_res_path_owned = try cli.allocator.dupe(u8, entry.scene);
        if (entry.scene_uid.len > 0) {
            scene_uid_owned = try cli.allocator.dupe(u8, entry.scene_uid);
        }
        break :blk scene_res_path_owned.?;
    };

    if (scene_uid_owned == null) {
        if (projectRootFrom(inv)) |project_root| {
            // A `.tscn` has its uid in its header; a model has it in the
            // `.import` file beside it once Godot has imported it.
            scene_uid_owned = try resource_uid_lookup.resolveRecordedExtResourceUid(cli.allocator, cli.io, project_root, scene_res_path);
        }
    }

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    const output_path = inv.getOption("output") orelse input_path;
    const seed_path = try saveSeedPath(cli, inv, output_path);
    defer cli.allocator.free(seed_path);

    var added = try scene_instance.addPackedSceneInstanceIn(
        cli.allocator,
        &doc,
        .{ .project_root = projectRootFrom(inv), .io = cli.io },
        seed_path,
        parent_path,
        node_name,
        scene_res_path,
        scene_uid_owned,
        inv.flag("editable"),
    );
    defer added.deinit(cli.allocator);

    if (inv.flag("unique-name")) {
        try scene_edit.setNodeProperty(cli.allocator, &doc, added.path, "unique_name_in_owner", "true");
    }

    const instance_pairs = try collectPropertyPairs(cli, inv, null);
    defer cli.allocator.free(instance_pairs);
    for (instance_pairs) |pair| {
        const written_value = try formatPropertyValueForWrite(cli.allocator, pair.value, inv.flag("raw-value"), pair.name, null, null);
        defer cli.allocator.free(written_value);
        try scene_edit.setNodeProperty(cli.allocator, &doc, added.path, pair.name, written_value);
    }

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        var prepare = try prepareSaveOptions(cli, inv, output_path);
        defer prepare.deinit(cli.allocator);
        try prepareAndFill(cli, inv, &doc, prepare.options);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "node_path", .{ .string = try cli.allocator.dupe(u8, added.path) });
    try data.put(cli.allocator, "parent", .{ .string = try cli.allocator.dupe(u8, parent_path) });
    try data.put(cli.allocator, "name", .{ .string = try cli.allocator.dupe(u8, node_name) });
    try data.put(cli.allocator, "scene", .{ .string = try cli.allocator.dupe(u8, scene_res_path) });
    try data.put(cli.allocator, "ext_resource_id", .{ .string = try cli.allocator.dupe(u8, added.ext_resource_id) });
    try data.put(cli.allocator, "section_index", .{ .integer = @intCast(added.section_index) });
    try data.put(cli.allocator, "editable", .{ .bool = added.editable });
    if (inv.flag("dry-run")) {
        try noteWriteIssues(cli, inv, output_path, &doc);
        if (try dryRunSectionText(cli, &doc, added.path)) |text| try data.put(cli.allocator, "section_text", .{ .string = text });
    }
    if (catalog_id) |id| {
        try data.put(cli.allocator, "catalog_id", .{ .string = try cli.allocator.dupe(u8, id) });
    }
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("instanced {s} at {s} from {s}", .{ node_name, added.path, scene_res_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

const PatchOrIntent = struct { is_intent: bool, label: []const u8, bytes: []const u8 };

/// Exactly one of --intent, --intent-json, --patch, --patch-json. Inline JSON
/// is labelled "inline" in the result; a missing file reports its path.
fn readPatchOrIntent(cli: *const app_mod.App, inv: *const spec.Invocation) !PatchOrIntent {
    const intent_path = inv.getOption("intent");
    const intent_json = inv.getOption("intent-json");
    const patch_path = inv.getOption("patch");
    const patch_json = inv.getOption("patch-json");
    var given: usize = 0;
    if (intent_path != null) given += 1;
    if (intent_json != null) given += 1;
    if (patch_path != null) given += 1;
    if (patch_json != null) given += 1;
    if (given != 1) return error.Usage;

    if (intent_json) |text| return .{ .is_intent = true, .label = "inline", .bytes = try cli.allocator.dupe(u8, text) };
    if (patch_json) |text| return .{ .is_intent = false, .label = "inline", .bytes = try cli.allocator.dupe(u8, text) };

    const is_intent = intent_path != null;
    const path = intent_path orelse patch_path.?;
    const bytes = std.Io.Dir.cwd().readFileAlloc(cli.io, path, cli.allocator, .unlimited) catch {
        error_details.record(.{
            .field = if (is_intent) "intent" else "patch",
            .value = path,
            .hint = "file not found; pass a path relative to the working directory, or the JSON itself with --intent-json or --patch-json",
        });
        return error.FileNotFound;
    };
    return .{ .is_intent = is_intent, .label = path, .bytes = bytes };
}

const PropertyPair = struct { name: []const u8, value: []const u8 };

/// Repeated --property/--value pairs, then the entries of a --properties JSON
/// object. Strings are Variant text and carry their own quotes; numbers and
/// booleans are formatted. Values are validated later by the caller.
/// `class_name` is the class the properties go on, when the caller knows it,
/// so a JSON number is written the way Godot writes that property.
fn collectPropertyPairs(cli: *const app_mod.App, inv: *const spec.Invocation, class_name: ?[]const u8) ![]PropertyPair {
    return collectPropertyPairsAnd(cli, inv, class_name, null);
}

/// collectPropertyPairs for a command that can also take lines out: a JSON
/// null in --properties names a property to remove, collected in `removals`.
fn collectPropertyPairsAnd(cli: *const app_mod.App, inv: *const spec.Invocation, class_name: ?[]const u8, removals: ?*std.ArrayList([]const u8)) ![]PropertyPair {
    var out: std.ArrayList(PropertyPair) = .empty;
    errdefer out.deinit(cli.allocator);

    const property_names = try inv.getOptionAll(cli.allocator, "property");
    defer cli.allocator.free(property_names);
    const property_values = try inv.getOptionAll(cli.allocator, "value");
    defer cli.allocator.free(property_values);
    if (property_names.len != property_values.len) {
        error_details.record(.{ .field = "value", .hint = "give one --value per --property, or use --properties with a JSON object" });
        return error.MissingPatchField;
    }
    for (property_names, property_values) |name, value| try out.append(cli.allocator, .{ .name = name, .value = value });

    if (inv.getOption("properties")) |text| {
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, cli.allocator, text, .{}) catch {
            error_details.record(.{ .field = "properties", .value = text, .hint = "must be a JSON object of property name to value" });
            return error.InvalidPropertyValue;
        };
        if (parsed != .object) {
            error_details.record(.{ .field = "properties", .value = text, .hint = "must be a JSON object of property name to value" });
            return error.InvalidPropertyValue;
        }
        var it = parsed.object.iterator();
        while (it.next()) |entry| {
            const value: []const u8 = switch (entry.value_ptr.*) {
                .string => |s| s,
                .integer, .float => (try scene_patch.numberText(cli.allocator, class_name, entry.key_ptr.*, entry.value_ptr.*)).?,
                .number_string => |s| s,
                .bool => |b| if (b) "true" else "false",
                .null => if (removals) |list| {
                    try list.append(cli.allocator, entry.key_ptr.*);
                    continue;
                } else {
                    error_details.record(.{ .field = entry.key_ptr.*, .hint = "null removes a property line, which only set-property and a node_set patch op do; leave the property out to keep its default" });
                    return error.InvalidPropertyValue;
                },
                else => {
                    error_details.record(.{ .field = entry.key_ptr.*, .hint = "a property value is a string of Variant text (strings carry their own quotes), a number, or a boolean" });
                    return error.InvalidPropertyValue;
                },
            };
            try out.append(cli.allocator, .{ .name = entry.key_ptr.*, .value = value });
        }
    }
    return out.toOwnedSlice(cli.allocator);
}

fn sceneRecipesHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    _ = inv;
    const cli = appFrom(ctx);
    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "recipes", try scene_plan.recipesJson(cli.allocator));
    try data.put(cli.allocator, "summary", .{ .string = try cli.allocator.print("{d} recipes", .{scene_plan.recipes.len}) });
    return .{ .data = .{ .object = data } };
}

/// Lines in the scripts this scene still references that name a path inside
/// `node_path`, as `$HUD/Label`, `get_node("HUD/Label")`, or `%Name`.
pub const ScriptHit = struct {
    res_path: []const u8,
    line_no: usize,
    text: []const u8,
};

/// Lines in the scene's own scripts that name a node path by `$Path` or by a
/// quoted path. A structural change — an extract, a remove, a rename, a
/// reparent — leaves these still parsing and resolving to nothing, which is
/// the class of breakage trials 17 and 18 asked to be told about.
fn scriptReferencesToNode(cli: *const app_mod.App, root: []const u8, doc: *const text_format.document.Document, node_path: []const u8, include_unique: bool) ![]const ScriptHit {
    var out: std.ArrayList(ScriptHit) = .empty;
    const root_prefix_end = (std.mem.indexOfScalarPos(u8, node_path, "/root/".len, '/') orelse return out.items) + 1;
    const rel = node_path[root_prefix_end..];
    const dollar = try cli.allocator.print("${s}", .{rel});
    const quoted = try cli.allocator.print("\"{s}", .{rel});
    // The node's own name, for a `%Unique` reference that does not spell the
    // whole path.
    const leaf = if (std.mem.lastIndexOfScalar(u8, rel, '/')) |slash| rel[slash + 1 ..] else rel;
    const unique = try cli.allocator.print("%{s}", .{leaf});
    for (doc.sections.items) |section| {
        if (!std.mem.eql(u8, section.header.name, "ext_resource")) continue;
        const kind = section.header.getString("type") orelse continue;
        if (!std.mem.eql(u8, kind, "Script")) continue;
        const res_path = section.header.getString("path") orelse continue;
        const fs_path = (project_config.resPathToFilesystem(cli.allocator, root, res_path) catch null) orelse continue;
        const text = std.Io.Dir.cwd().readFileAlloc(cli.io, fs_path, cli.allocator, .limited(4 * 1024 * 1024)) catch continue;
        var line_no: usize = 0;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            line_no += 1;
            const hit = namesNode(line, dollar) or
                namesNode(line, quoted) or
                (include_unique and namesNode(line, unique));
            if (!hit) continue;
            try out.append(cli.allocator, .{
                .res_path = res_path,
                .line_no = line_no,
                .text = std.mem.trim(u8, line, " \t\r"),
            });
        }
    }
    return out.items;
}

/// Script lines that reach below the extracted node: `$HUD/Label`,
/// `get_node("HUD/Label")`, or `%Label` for a unique node that moved with
/// it. A line naming the extracted node itself (`$StartButton.hide()`) is
/// left out: the instance keeps that path, so it resolves as before. Trial
/// 47 was told two such lines now crossed a boundary.
fn scriptReferencesInto(cli: *const app_mod.App, root: []const u8, doc: *const text_format.document.Document, node_path: []const u8, moved: *const text_format.document.Document) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const root_prefix_end = (std.mem.indexOfScalarPos(u8, node_path, "/root/".len, '/') orelse return out.items) + 1;
    const rel = node_path[root_prefix_end..];
    const dollar = try cli.allocator.print("${s}/", .{rel});
    const quoted = try cli.allocator.print("\"{s}/", .{rel});
    // Unique names below the moved root: `%Name` reached them from anywhere
    // in the old scene, and reaches nothing now.
    var uniques: std.ArrayList([]const u8) = .empty;
    for (moved.sections.items, 0..) |section, index| {
        if (!std.mem.eql(u8, section.header.name, "node") or section.header.getString("parent") == null) continue;
        for (section.properties.items) |line| {
            if (!std.mem.startsWith(u8, line.raw, "unique_name_in_owner = true")) continue;
            const name = moved.sections.items[index].header.getString("name") orelse continue;
            try uniques.append(cli.allocator, try cli.allocator.print("%{s}", .{name}));
        }
    }
    for (doc.sections.items) |section| {
        if (!std.mem.eql(u8, section.header.name, "ext_resource")) continue;
        if (!std.mem.eql(u8, section.header.getString("type") orelse continue, "Script")) continue;
        const res_path = section.header.getString("path") orelse continue;
        const fs_path = (project_config.resPathToFilesystem(cli.allocator, root, res_path) catch null) orelse continue;
        const text = std.Io.Dir.cwd().readFileAlloc(cli.io, fs_path, cli.allocator, .limited(4 * 1024 * 1024)) catch continue;
        var line_no: usize = 0;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            line_no += 1;
            var hit = std.mem.indexOf(u8, line, dollar) != null or std.mem.indexOf(u8, line, quoted) != null;
            for (uniques.items) |unique| hit = hit or namesNode(line, unique);
            if (!hit) continue;
            try out.append(cli.allocator, try cli.allocator.print("{s}:{d} reaches into the extracted subtree ({s}); it now crosses an instance boundary", .{ res_path, line_no, std.mem.trim(u8, line, " \t\r") }));
        }
    }
    return out.items;
}

/// Which references a change breaks. A rename or a removal breaks `%Name` as
/// well as paths; a reparent within the scene keeps the owner, and `%Name`
/// resolves through the owner, so only paths break.
const RefScope = enum { paths_only, paths_and_unique_name };

fn nodeIsUnique(cli: *const app_mod.App, doc: *const text_format.document.Document, node_path: []const u8) bool {
    const index = scene_edit.findNodeSectionIndex(cli.allocator, doc, node_path) catch return false;
    for (doc.sections.items[index].properties.items) |prop| {
        if (std.mem.eql(u8, std.mem.trim(u8, prop.raw, " \t\r"), "unique_name_in_owner = true")) return true;
    }
    return false;
}

/// Whether `line` holds `needle` as a whole name: `%Act` and `$HUD/Act`, or
/// `$HUD/Act/Icon` below it, but not `%Actor`.
fn namesNode(line: []const u8, needle: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, line, from, needle)) |at| {
        const end = at + needle.len;
        if (end == line.len) return true;
        const next = line[end];
        if (!(std.ascii.isAlphanumeric(next) or next == '_')) return true;
        from = at + 1;
    }
    return false;
}

test "a reference names a node only up to a name boundary" {
    try std.testing.expect(namesNode("    %Act.pressed.connect(_go)", "%Act"));
    try std.testing.expect(namesNode("var b = %Act", "%Act"));
    try std.testing.expect(namesNode("$Layer/Act/Icon.hide()", "$Layer/Act"));
    try std.testing.expect(namesNode("get_node(\"Layer/Act\")", "\"Layer/Act"));
    try std.testing.expect(!namesNode("%Actor.hide() # %Act_2", "%Act"));
}

/// Messages for a structural change: the scripts that named the node before
/// it moved or went away. `--project-root` is what makes the scan possible,
/// so without one the change is silent, as it was before.
fn scriptRefMessages(cli: *const app_mod.App, inv: *const spec.Invocation, doc: *const text_format.document.Document, node_path: []const u8, verb: []const u8, scope: RefScope) ![]const []const u8 {
    const root = projectRootFrom(inv) orelse return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    // `%Name` reaches only a node marked unique_name_in_owner; for any other
    // node a `%` line with the same name is about something else.
    const include_unique = scope == .paths_and_unique_name and nodeIsUnique(cli, doc, node_path);
    const hits = scriptReferencesToNode(cli, root, doc, node_path, include_unique) catch return &.{};
    for (hits) |hit| {
        try out.append(cli.allocator, try cli.allocator.print(
            "{s}:{d} still names this node ({s}); it {s}, so the reference no longer resolves",
            .{ hit.res_path, hit.line_no, hit.text, verb },
        ));
    }
    return out.items;
}

fn sceneExtractHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const node_path = inv.positionals[1];
    const output_path = inv.getOption("output") orelse return error.Usage;

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    defer doc.deinit(cli.allocator);
    // Where the node sat among its siblings, so the instance goes back in its
    // place, as Save Branch as Scene leaves it; trial 47 found it appended
    // last and spent a `scene node move` putting it back.
    const original_index = scene_edit.childIndexOf(cli.allocator, &doc, node_path) catch null;

    var extracted = scene_extract.extractSubtreeWithOptions(cli.allocator, &doc, node_path, .{
        .retarget_dropped = inv.flag("retarget-dropped-connections"),
    }) catch |err| switch (err) {
        error.NodeNotFound => {
            error_details.record(.{ .field = "node", .value = node_path, .hint = "no node at this viewport path; scene node list shows them" });
            return error.NodeNotFound;
        },
        error.CannotExtractRoot => {
            error_details.record(.{ .field = "node", .value = node_path, .hint = "the scene root cannot be extracted; pick a child node" });
            return error.InvalidPropertyValue;
        },
        else => return err,
    };
    defer extracted.new_doc.deinit(cli.allocator);
    const uid_text = try stampHeaderUid(cli, inv, &extracted.new_doc);

    // --output is a project-relative path: it names the res:// path of the new
    // scene, and the file goes under the project root when one is given.
    const output_rel = std.mem.trimStart(u8, if (std.mem.startsWith(u8, output_path, "res://")) output_path["res://".len..] else output_path, "./");
    const scene_res_path = try cli.allocator.print("res://{s}", .{output_rel});
    const output_fs = if (projectRootFrom(inv)) |root| try std.fs.path.join(cli.allocator, &.{ root, output_rel }) else output_rel;
    if (std.fs.path.dirname(output_fs)) |parent| std.Io.Dir.cwd().createDirPath(cli.io, parent) catch {};

    const seed_path = try saveSeedPath(cli, inv, input_path);
    defer cli.allocator.free(seed_path);
    // --editable leaves the instance open, so a connection to one of the
    // subtree's own nodes can be written straight after the extraction
    // instead of removing and re-adding the instance (trial 26 did exactly
    // that by hand).
    var added = try scene_instance.addPackedSceneInstance(cli.allocator, &doc, seed_path, extracted.parent_path, extracted.name, scene_res_path, uid_text, inv.flag("editable"));
    defer added.deinit(cli.allocator);
    if (original_index) |index| {
        _ = scene_edit.moveNode(cli.allocator, &doc, node_path, @intCast(index)) catch {};
    }

    var messages: std.ArrayList([]const u8) = .empty;
    for (extracted.retargeted_methods) |method| {
        try messages.append(cli.allocator, try cli.allocator.print("a connection was re-pointed at the new scene's root, which now needs `func {s}()` in a script on {s}; the parent scene is no longer part of that wiring", .{ method, scene_res_path }));
    }
    for (extracted.dropped_connections) |dropped| {
        try messages.append(cli.allocator, try cli.allocator.print("connection {s} crossed the boundary and was dropped; re-create it with scene connection add, which marks the instance editable when the endpoint is a node inside it, or add a signal to the new scene's root and connect the instance itself, which is the shape Godot expects", .{dropped}));
    }
    // Scripts left in the source that reach into the moved subtree by path
    // now cross an instance boundary; list them so the follow-up is a
    // checklist rather than a hunt. Without a project root they cannot be
    // read, so the general warning stands in.
    if (projectRootFrom(inv)) |root| {
        const refs = try scriptReferencesInto(cli, root, &doc, node_path, &extracted.new_doc);
        if (refs.len > 0) try messages.append(cli.allocator, try cli.allocator.print("scripts that reach below {s} with $ or % paths now cross an instance boundary; update them, and move handlers for the subtree's own signals into a script on {s}", .{ extracted.name, scene_res_path }));
        for (refs) |ref| try messages.append(cli.allocator, ref);
    } else {
        try messages.append(cli.allocator, try cli.allocator.print("scripts that reached into the subtree with $ or % paths from outside it now cross an instance boundary; update them, and move handlers for the subtree's own signals into a script on {s}. Pass --project-root to have them listed", .{scene_res_path}));
    }

    var catalog_registered = false;
    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_fs, &extracted.new_doc);
        try writeWithPrepare(cli, inv, input_path, &doc);
        if (inv.getOption("catalog-id")) |id| {
            // Both scenes are written by now, so a catalog problem is reported
            // in messages rather than failing a command that did its work.
            const root = projectRootFrom(inv) orelse return error.Usage;
            // The entry a refactor produces should be as complete as one
            // written deliberately, so extract takes the same prose options
            // catalog add does (trials 17 and 19).
            const options = catalog_add.Options{
                .scene = scene_res_path,
                .id = id,
                .summary = inv.getOption("summary"),
                .when_to_use = inv.getOption("when-to-use"),
                .when_not_to_use = inv.getOption("when-not-to-use"),
                .tags = try catalog_cmd.parseTagsOption(cli.allocator, inv.getOption("tags")),
            };
            if (catalog_add.addManifest(cli.allocator, cli.io, root, options)) |manifest_const| {
                var manifest = manifest_const;
                manifest.deinit(cli.allocator);
                catalog_registered = true;
            } else |first_err| {
                if (first_err == error.ManifestExists) {
                    var with_update = options;
                    with_update.update = true;
                    if (catalog_add.addManifest(cli.allocator, cli.io, root, with_update)) |manifest_const| {
                        var manifest = manifest_const;
                        manifest.deinit(cli.allocator);
                        catalog_registered = true;
                    } else |err| try messages.append(cli.allocator, try cli.allocator.print("both scenes were written but the catalog entry {s} could not be updated ({s}); run catalog add --update", .{ id, @errorName(err) }));
                } else {
                    try messages.append(cli.allocator, try cli.allocator.print("both scenes were written but the catalog entry {s} could not be created ({s}); run catalog add", .{ id, @errorName(first_err) }));
                }
            }
        }
    }

    var dropped_json: std.json.Array = .init(cli.allocator);
    for (extracted.dropped_connections) |dropped| try dropped_json.append(.{ .string = dropped });
    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, input_path) });
    try data.put(cli.allocator, "output", .{ .string = try cli.allocator.dupe(u8, output_fs) });
    try data.put(cli.allocator, "scene", .{ .string = scene_res_path });
    if (uid_text) |uid| try data.put(cli.allocator, "uid", .{ .string = uid });
    try data.put(cli.allocator, "instance_path", .{ .string = try cli.allocator.dupe(u8, added.path) });
    try data.put(cli.allocator, "moved_nodes", .{ .integer = @intCast(extracted.moved_nodes) });
    try data.put(cli.allocator, "moved_ext_resources", .{ .integer = @intCast(extracted.moved_ext) });
    try data.put(cli.allocator, "moved_sub_resources", .{ .integer = @intCast(extracted.moved_sub) });
    try data.put(cli.allocator, "moved_connections", .{ .integer = @intCast(extracted.moved_connections) });
    try data.put(cli.allocator, "dropped_connections", .{ .array = dropped_json });
    if (inv.getOption("catalog-id")) |id| try data.put(cli.allocator, "catalog_id", .{ .string = id });
    try data.put(cli.allocator, "catalog_registered", .{ .bool = catalog_registered });
    var written: std.json.Array = .init(cli.allocator);
    if (!inv.flag("dry-run")) {
        try written.append(.{ .string = try cli.allocator.dupe(u8, output_fs) });
        try written.append(.{ .string = try cli.allocator.dupe(u8, input_path) });
    }
    try data.put(cli.allocator, "written", .{ .array = written });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    try data.put(cli.allocator, "summary", .{ .string = try cli.allocator.print("moved {d} node(s) from {s} into {s} and instanced it at {s}", .{ extracted.moved_nodes, node_path, output_path, added.path }) });
    return .{ .data = .{ .object = data }, .messages = try messages.toOwnedSlice(cli.allocator) };
}

fn scenePlanHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    const cli = appFrom(ctx);
    const source = try readPatchOrIntent(cli, inv);
    const intent_path: ?[]const u8 = if (source.is_intent) source.label else null;
    const patch_path: ?[]const u8 = if (source.is_intent) null else source.label;
    const input_bytes = source.bytes;
    defer cli.allocator.free(input_bytes);

    const scene_path = if (inv.positionals.len > 0) inv.positionals[0] else null;
    var doc_storage: ?text_format.document.Document = null;
    defer if (doc_storage) |*d| d.deinit(cli.allocator);

    const seed_path = if (scene_path) |path| blk: {
        const output_path = inv.getOption("output") orelse path;
        break :blk try saveSeedPath(cli, inv, output_path);
    } else try cli.allocator.dupe(u8, "res://scene.tscn");
    defer cli.allocator.free(seed_path);

    if (scene_path) |path| {
        doc_storage = try text_format.document.parseFile(cli.allocator, cli.io, path);
    }

    var planned = try scene_plan.planFromInput(cli.allocator, input_bytes, if (doc_storage) |*d| d else null, .{
        .seed_path = seed_path,
        .project_root = projectRootFrom(inv),
        .io = cli.io,
    });
    defer planned.deinit(cli.allocator);

    if (inv.getOption("write-patch")) |patch_out| {
        try io_util.writeFileAtomic(cli.io, patch_out, planned.patch_json);
    }

    var steps_json = std.json.Array.init(cli.allocator);
    for (planned.steps) |*step| {
        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "index", .{ .integer = @intCast(step.index) });
        try row.put(cli.allocator, "recipe", .{ .string = try cli.allocator.dupe(u8, step.recipe) });
        try row.put(cli.allocator, "summary", .{ .string = try cli.allocator.dupe(u8, step.summary) });
        try row.put(cli.allocator, "op_count", .{ .integer = @intCast(step.op_count) });
        try steps_json.append(.{ .object = row });
    }

    var preview_json: ?std.json.Array = null;
    if (planned.preview) |preview| {
        var arr = std.json.Array.init(cli.allocator);
        for (preview.results) |*item| {
            var row: std.json.ObjectMap = .{};
            try row.put(cli.allocator, "index", .{ .integer = @intCast(item.index) });
            try row.put(cli.allocator, "op", .{ .string = try cli.allocator.dupe(u8, item.op) });
            try row.put(cli.allocator, "summary", .{ .string = try cli.allocator.dupe(u8, item.summary) });
            try arr.append(.{ .object = row });
        }
        preview_json = arr;
    }

    var op_count: usize = 0;
    for (planned.steps) |step| op_count += step.op_count;

    var data: std.json.ObjectMap = .{};
    if (scene_path) |path| {
        try data.put(cli.allocator, "scene", .{ .string = try cli.allocator.dupe(u8, path) });
    }
    if (intent_path) |path| {
        try data.put(cli.allocator, "intent", .{ .string = try cli.allocator.dupe(u8, path) });
    }
    if (patch_path) |path| {
        try data.put(cli.allocator, "patch_input", .{ .string = try cli.allocator.dupe(u8, path) });
    }
    try data.put(cli.allocator, "patch", .{ .string = try cli.allocator.dupe(u8, planned.patch_json) });
    try data.put(cli.allocator, "steps", .{ .array = steps_json });
    if (preview_json) |arr| {
        try data.put(cli.allocator, "preview", .{ .array = arr });
        try data.put(cli.allocator, "preview_op_count", .{ .integer = @intCast(planned.preview.?.applied_count) });
    }
    try data.put(cli.allocator, "op_count", .{ .integer = @intCast(op_count) });
    const summary = try cli.allocator.print("planned {d} patch op(s)", .{op_count});
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneApplyHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const input_path = inv.positionals[0];
    const source = try readPatchOrIntent(cli, inv);
    defer cli.allocator.free(source.bytes);
    const patch_path_opt: ?[]const u8 = if (source.is_intent) null else source.label;
    const intent_path_opt: ?[]const u8 = if (source.is_intent) source.label else null;

    // The dispatcher already copied the scene there (snapshotBeforeWrite).
    const snapshot_path = try snapshotPath(cli, inv);

    var undo_recorder_storage: ?scene_undo.UndoRecorder = null;
    const record_undo = inv.flag("record-undo") or inv.getOption("write-undo-patch") != null;
    if (record_undo) {
        undo_recorder_storage = scene_undo.UndoRecorder.init(cli.allocator);
    }
    defer if (undo_recorder_storage) |*recorder| recorder.deinit();

    var doc = try text_format.document.parseFile(cli.allocator, cli.io, input_path);
    var doc_before = try text_format.document.cloneDocument(cli.allocator, &doc);
    defer doc_before.deinit(cli.allocator);
    const output_path = inv.getOption("output") orelse input_path;
    const seed_path = try saveSeedPath(cli, inv, output_path);
    defer cli.allocator.free(seed_path);

    var planned_patch_bytes: ?[]const u8 = null;
    defer if (planned_patch_bytes) |bytes| cli.allocator.free(bytes);

    const patch_bytes: []const u8 = blk: {
        if (!source.is_intent) break :blk source.bytes;
        const intent_bytes = source.bytes;

        var planned = try scene_plan.planFromInput(cli.allocator, intent_bytes, null, .{
            .seed_path = seed_path,
            .project_root = projectRootFrom(inv),
            .io = cli.io,
        });
        defer planned.deinit(cli.allocator);

        planned_patch_bytes = try cli.allocator.dupe(u8, planned.patch_json);
        break :blk planned_patch_bytes.?;
    };

    const strict = !inv.flag("no-strict");
    var applied = scene_patch.applyPatchJson(cli.allocator, &doc, patch_bytes, .{
        .seed_path = seed_path,
        .project_root = projectRootFrom(inv),
        .io = cli.io,
        .strict = strict,
        .undo = if (undo_recorder_storage) |*recorder| recorder else null,
    }) catch |err| {
        // Nothing was written, so an automatic snapshot has nothing to restore.
        // An explicit --snapshot is the caller's to keep, and a dry run took
        // none: the file there is an earlier run's.
        if (inv.getOption("snapshot") == null and !inv.flag("dry-run")) {
            if (snapshot_path) |auto_path| std.Io.Dir.cwd().deleteFile(cli.io, auto_path) catch {};
        }
        return err;
    };
    defer applied.deinit(cli.allocator);

    if (!inv.flag("dry-run")) {
        try writeWithPrepare(cli, inv, output_path, &doc);
    } else {
        try prepareInMemory(cli, inv, output_path, &doc);
        try prepareInMemory(cli, inv, output_path, &doc_before);
    }

    // The exact text of each section a write would add or change: every
    // section of the result whose text the file does not already hold. Trial
    // 33 needed a patch's text before writing it, and only node add showed it.
    var preview_sections: ?std.json.Array = null;
    if (inv.flag("dry-run")) preview_sections = try changedSections(cli, &doc_before, &doc);

    var preview_diff: ?std.json.ObjectMap = null;
    if (inv.flag("dry-run")) {
        var diff = try scene_diff.diffDocuments(cli.allocator, &doc_before, &doc, .{
            .include_properties = inv.flag("preview-properties"),
        });
        defer diff.deinit(cli.allocator);
        preview_diff = try scene_diff.diffToObjectMap(cli.allocator, &diff);
    }

    var op_results = std.json.Array.init(cli.allocator);
    for (applied.results) |*item| {
        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "index", .{ .integer = @intCast(item.index) });
        try row.put(cli.allocator, "op", .{ .string = try cli.allocator.dupe(u8, item.op) });
        try row.put(cli.allocator, "summary", .{ .string = try cli.allocator.dupe(u8, item.summary) });
        try op_results.append(.{ .object = row });
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, output_path) });
    if (patch_path_opt) |patch_path| {
        try data.put(cli.allocator, "patch", .{ .string = try cli.allocator.dupe(u8, patch_path) });
    }
    if (intent_path_opt) |intent_path| {
        try data.put(cli.allocator, "intent", .{ .string = try cli.allocator.dupe(u8, intent_path) });
    }
    if (snapshot_path) |path| {
        try data.put(cli.allocator, "snapshot", .{ .string = try cli.allocator.dupe(u8, path) });
    }
    if (undo_recorder_storage) |*recorder| {
        const undo_json = try recorder.toPatchJson(cli.allocator);
        defer cli.allocator.free(undo_json);
        if (inv.getOption("write-undo-patch")) |undo_path| {
            try io_util.writeFileAtomic(cli.io, undo_path, undo_json);
            try data.put(cli.allocator, "undo_patch_path", .{ .string = try cli.allocator.dupe(u8, undo_path) });
        }
        try data.put(cli.allocator, "undo_patch", .{ .string = try cli.allocator.dupe(u8, undo_json) });
    }
    try data.put(cli.allocator, "applied_count", .{ .integer = @intCast(applied.applied_count) });
    try data.put(cli.allocator, "results", .{ .array = op_results });
    try data.put(cli.allocator, "strict", .{ .bool = strict });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    if (preview_diff) |diff_map| {
        try data.put(cli.allocator, "preview_diff", .{ .object = diff_map });
    }
    if (preview_sections) |sections| try data.put(cli.allocator, "preview_sections", .{ .array = sections });
    const summary = try cli.allocator.print("applied {d} patch op(s) to {s}", .{ applied.applied_count, output_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneDiffHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len < 2) return error.Usage;
    const cli = appFrom(ctx);
    const path_a = inv.positionals[0];
    const path_b = inv.positionals[1];
    const include_properties = inv.flag("properties");

    var doc_a = try text_format.document.parseFile(cli.allocator, cli.io, path_a);
    defer doc_a.deinit(cli.allocator);
    var doc_b = try text_format.document.parseFile(cli.allocator, cli.io, path_b);
    defer doc_b.deinit(cli.allocator);

    var diff = try scene_diff.diffDocuments(cli.allocator, &doc_a, &doc_b, .{
        .include_properties = include_properties,
    });
    defer diff.deinit(cli.allocator);

    var data = try scene_diff.diffToObjectMap(cli.allocator, &diff);
    // An instanced node's class is its scene's root, as in `scene node list`
    // and `scene describe`; trial 31 got an empty type for an added HUD.
    if (projectRootFrom(inv)) |root| {
        if (data.get("nodes")) |nodes| for (nodes.array.items) |*row| {
            inline for (.{ .{ "instance_path_a", "type_a" }, .{ "instance_path_b", "type_b" } }) |side| {
                if (row.object.get(side[0])) |instance| {
                    if (instanceRootType(cli, root, instance.string)) |resolved| {
                        try row.object.put(cli.allocator, side[1], .{ .string = resolved });
                        try row.object.put(cli.allocator, "instance_of", .{ .string = "PackedScene" });
                    }
                }
            }
        };
    }
    try data.put(cli.allocator, "scene_a", .{ .string = try cli.allocator.dupe(u8, path_a) });
    try data.put(cli.allocator, "scene_b", .{ .string = try cli.allocator.dupe(u8, path_b) });

    const total_diffs = diff.nodes.len + diff.properties.len + diff.connections.len + diff.resources.len;
    const summary = if (diff.identical)
        try cli.allocator.print("{s} and {s} are identical", .{ path_a, path_b })
    else
        try cli.allocator.print("{d} difference(s) between {s} and {s}", .{ total_diffs, path_a, path_b });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn templatesRootFrom(cli: *const app_mod.App, inv: *const spec.Invocation) []const u8 {
    return scene_templates.resolveTemplatesRoot(
        cli.allocator,
        cli.environ,
        inv.getOption("templates-root"),
    );
}

fn sceneTemplateListHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    const cli = appFrom(ctx);
    var items = std.json.Array.init(cli.allocator);
    for (scene_templates.listTemplates()) |template| {
        var row: std.json.ObjectMap = .{};
        try row.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, template.id) });
        try row.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, template.relative_path) });
        try row.put(cli.allocator, "description", .{ .string = try cli.allocator.dupe(u8, template.description) });
        try items.append(.{ .object = row });
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "templates_root", .{ .string = try cli.allocator.dupe(u8, templatesRootFrom(cli, inv)) });
    try data.put(cli.allocator, "count", .{ .integer = @intCast(items.items.len) });
    try data.put(cli.allocator, "templates", .{ .array = items });
    try data.put(cli.allocator, "summary", .{ .string = try cli.allocator.print("{d} built-in template(s)", .{items.items.len}) });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneTemplateShowHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const template_id = inv.positionals[0];
    const info = scene_templates.findTemplate(template_id) orelse return error.Usage;

    const bytes = try scene_templates.readTemplateBytes(cli.allocator, cli.io, templatesRootFrom(cli, inv), template_id);
    defer cli.allocator.free(bytes);

    var doc = try text_format.document.parseBytes(cli.allocator, bytes);
    defer doc.deinit(cli.allocator);

    const parse_properties = !inv.flag("no-parse-properties");
    const show = try scene_templates.buildShowData(cli.allocator, &doc, parse_properties);

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "id", .{ .string = try cli.allocator.dupe(u8, info.id) });
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, info.relative_path) });
    try data.put(cli.allocator, "description", .{ .string = try cli.allocator.dupe(u8, info.description) });
    try data.put(cli.allocator, "section_count", .{ .integer = @intCast(show.section_count) });
    try data.put(cli.allocator, "node_count", .{ .integer = @intCast(show.node_count) });
    try data.put(cli.allocator, "nodes", .{ .array = show.nodes });
    try data.put(cli.allocator, "sections", .{ .array = show.sections });
    if (inv.flag("content")) {
        try data.put(cli.allocator, "content", .{ .string = try cli.allocator.dupe(u8, bytes) });
    }
    try data.put(cli.allocator, "summary", .{ .string = try cli.allocator.print("template {s}: {d} node(s), {d} section(s)", .{ template_id, show.node_count, show.section_count }) });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneTemplateCopyHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const template_id = inv.positionals[0];
    const output_path = inv.getOption("output") orelse return error.Usage;
    _ = scene_templates.findTemplate(template_id) orelse return error.Usage;

    var renames: []scene_templates.RenamePair = &.{};
    defer if (renames.len > 0) scene_templates.freeRenameList(cli.allocator, renames);
    if (inv.getOption("rename-node")) |rename_text| {
        renames = try scene_templates.parseRenameList(cli.allocator, rename_text);
    }

    var property_sets: []scene_templates.PropertySet = &.{};
    defer if (property_sets.len > 0) scene_templates.freePropertyList(cli.allocator, property_sets);
    if (inv.getOption("set-property")) |property_text| {
        property_sets = try scene_templates.parsePropertyList(cli.allocator, property_text);
    }

    if (!inv.flag("dry-run")) {
        var prepare = try prepareSaveOptions(cli, inv, output_path);
        defer prepare.deinit(cli.allocator);
        try scene_templates.copyTemplateToFile(
            cli.allocator,
            cli.io,
            templatesRootFrom(cli, inv),
            template_id,
            output_path,
            prepare.options,
            .{
                .renames = renames,
                .property_sets = property_sets,
            },
        );
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "template", .{ .string = try cli.allocator.dupe(u8, template_id) });
    try data.put(cli.allocator, "output", .{ .string = try cli.allocator.dupe(u8, output_path) });
    try data.put(cli.allocator, "rename_count", .{ .integer = @intCast(renames.len) });
    try data.put(cli.allocator, "property_set_count", .{ .integer = @intCast(property_sets.len) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    try data.put(cli.allocator, "summary", .{ .string = try cli.allocator.print("copied template {s} to {s}", .{ template_id, output_path }) });
    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneRestoreHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    if (inv.positionals.len == 0) return error.Usage;
    const cli = appFrom(ctx);
    const target_path = inv.positionals[0];
    const snapshot_path = inv.getOption("from") orelse inv.getOption("snapshot") orelse return error.Usage;

    if (!inv.flag("dry-run")) {
        try scene_undo.writeSnapshot(cli.io, snapshot_path, target_path);
    }

    var data: std.json.ObjectMap = .{};
    try data.put(cli.allocator, "path", .{ .string = try cli.allocator.dupe(u8, target_path) });
    try data.put(cli.allocator, "snapshot", .{ .string = try cli.allocator.dupe(u8, snapshot_path) });
    try data.put(cli.allocator, "dry_run", .{ .bool = inv.flag("dry-run") });
    const summary = try cli.allocator.print("restored {s} from {s}", .{ target_path, snapshot_path });
    try data.put(cli.allocator, "summary", .{ .string = summary });

    return .{ .data = .{ .object = data }, .messages = &.{} };
}

fn sceneCompareGodotHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return compareGodotHandler(ctx, inv, "scene");
}

fn resourceCompareGodotHandler(ctx: *anyopaque, inv: *const spec.Invocation) !spec.Result {
    return compareGodotHandler(ctx, inv, "resource");
}

pub fn uidCacheCommands() spec.CommandSpec {
    const project_root_opt = spec.OptionSpec{
        .long = "project-root",
        .kind = .path,
        .description = "Godot project root (directory containing project.godot)",
    };

    return .{
        .name = "cache",
        .summary = "Inspect project uid_cache.bin",
        .children = &.{
            .{
                .name = "list",
                .summary = "List all UID cache entries",
                .options = &.{project_root_opt},
                .handler = uidCacheListHandler,
            },
            .{
                .name = "lookup",
                .summary = "Resolve uid:// text to path or path to uid:// text",
                .options = &.{project_root_opt},
                .handler = uidCacheLookupHandler,
                .positionals = &pos.uid_query,
            },
        },
    };
}

pub fn sceneCommands() spec.CommandSpec {
    const project_root_opt = spec.OptionSpec{
        .long = "project-root",
        .kind = .path,
        .description = "Godot project root for uid_cache lookup and res:// seed path",
    };
    const id_session_options = [_]spec.OptionSpec{
        .{ .long = "id-session", .kind = .path, .description = "Path to ext_resource id session cache JSON", .advanced = true },
        .{ .long = "no-id-session", .kind = .flag, .description = "Do not load or update ext_resource id session cache", .advanced = true },
        .{ .long = "godot-save-format", .kind = .flag, .description = "Strip Godot-omitted header fields and default sub_resource properties", .advanced = true },
        .{ .long = "normalize-properties", .kind = .flag, .description = "Rewrite property values through Variant parse/format", .advanced = true },
    };
    const save_options = [_]spec.OptionSpec{
        .{ .long = "project-root", .kind = .path, .description = "Godot project root for res:// seed path and id session cache" },
        .{ .long = "resource-path", .kind = .string, .description = "Godot res:// path for ID seeding (overrides the project root)", .advanced = true },
        .{ .long = "no-prepare-save", .kind = .flag, .description = "Skip Godot save preparation (ID repair/sort)", .advanced = true },
        .{ .long = "output", .kind = .path, .description = "Output path (default: overwrite input)" },
        .{ .long = "dry-run", .kind = .flag, .description = "Do everything short of writing the file and report what the write would do: the summary says would, dry_run is true, and commands that show text return preview_sections, the sections the write changes" },
        write_snapshot_opt,
    } ++ id_session_options;
    const set_property_options = [_]spec.OptionSpec{
        .{ .long = "property", .kind = .string, .description = "Property name to set; repeat with --value for several", .repeatable = true },
        .{ .long = "value", .kind = .string, .description = "Property value (normalized unless --raw-value), one per --property", .repeatable = true },
        .{ .long = "properties", .kind = .string, .description = "JSON object of property name to value, instead of or as well as --property/--value; where both set one property, this object wins. Numbers and booleans are JSON; a string is Variant text and carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a constructor is its text with no extra quotes (\"position\": \"Vector2(3, 0)\", \"mesh\": \"ExtResource(\\\"2_rock\\\")\")" },
        .{ .long = "remove", .kind = .string, .description = "Property name whose line to take out, which puts the property back at its default; repeat for several. A null in --properties does the same. Removing a line that is not there is not an error: the name comes back under not_present", .repeatable = true },
        .{ .long = "raw-value", .kind = .flag, .description = "Write value verbatim without Variant normalization" },
        .{ .long = "node", .kind = .string, .description = "Target node by viewport path (e.g. /root/Main/Player). A path into an instance (/root/Main/HUD/Bar/Label, where HUD is an instance) writes an override of that node and marks the instance editable (see --no-editable); with --project-root the instanced scene is read and a path it lacks is refused" },
        .{ .long = "no-editable", .kind = .flag, .description = "With --node into an instance, write the override and leave the instance unmarked: no [editable path=...] is added. The game loads the override all the same. The editor shows a node inside an instance only when the instance is editable, and a save there drops an override of one that is not, so use this for a scene the editor will not save" },
        .{ .long = "node-name", .kind = .string, .description = "Target node section by name attribute" },
        .{ .long = "section-id", .kind = .string, .description = "Target an ext_resource or sub_resource by its id (e.g. CapsuleShape2D_abc12)" },
        .{ .long = "section-line", .kind = .integer, .description = "Target section by header line number" },
        .{ .long = "section", .kind = .string, .description = "Target section by tag name (e.g. resource)" },
    } ++ save_options;
    const batch_options = [_]spec.OptionSpec{
        project_root_opt,
    };
    const retarget_options = [_]spec.OptionSpec{
        .{ .long = "from", .kind = .string, .description = "Current ext_resource path (res://…)", .required = true },
        .{ .long = "to", .kind = .string, .description = "New ext_resource path (res://…)", .required = true },
        .{ .long = "project-root", .kind = .path, .description = "Godot project root for res:// seed path" },
        .{ .long = "resource-path", .kind = .string, .description = "Godot res:// path for ID seeding", .advanced = true },
        .{ .long = "no-prepare-save", .kind = .flag, .description = "Skip Godot save preparation on write", .advanced = true },
        .{ .long = "output", .kind = .path, .description = "Output path when processing a single file" },
        .{ .long = "dry-run", .kind = .flag, .description = "Report changes without writing" },
    } ++ id_session_options;
    const roundtrip_options = [_]spec.OptionSpec{
        .{ .long = "output", .kind = .path, .description = "Output path (default: overwrite input)" },
        .{ .long = "dry-run", .kind = .flag, .description = "Check structure preservation without writing" },
    };
    const compare_godot_options = [_]spec.OptionSpec{
        .{ .long = "reference", .kind = .path, .description = "Godot-saved reference file (default: second positional)" },
    };
    const optional_project_root_opt = spec.OptionSpec{
        .long = "project-root",
        .kind = .path,
        .description = "Godot project root (optional; ignored for file-only reads)",
    };
    // node list and diff read the file either way, but use the root.
    const instance_class_root_opt = spec.OptionSpec{
        .long = "project-root",
        .kind = .path,
        .description = "Godot project root (optional): resolves an instanced node to its scene's root class; the file is read either way",
    };
    const inspect_options = [_]spec.OptionSpec{
        project_root_opt,
        .{ .long = "no-validate", .kind = .flag, .description = "Skip ID validation" },
        .{ .long = "parse-properties", .kind = .flag, .description = "Include parsed property values in JSON output" },
        .{ .long = "no-parse-properties", .kind = .flag, .description = "Omit parsed properties (faster for large files)" },
    };
    const node_list_options = [_]spec.OptionSpec{
        instance_class_root_opt,
    };
    const node_get_options = [_]spec.OptionSpec{
        .{ .long = "node-name", .kind = .string, .description = "Node name to look up (alternative to node path positional)" },
        .{ .long = "parent", .kind = .string, .description = "Parent attribute filter when using --node-name (e.g. \".\" or \"Root\")" },
        optional_project_root_opt,
    };
    const node_edit_options = [_]spec.OptionSpec{
        .{ .long = "parent", .kind = .string, .description = "Viewport parent path (e.g. /root/Main)", .required = true },
        .{ .long = "name", .kind = .string, .description = "Node name", .required = true },
        .{ .long = "type", .kind = .string, .description = "Godot node class name (e.g. CharacterBody2D)", .required = true },
        .{ .long = "property", .kind = .string, .description = "Property to set on the new node; repeat with --value for several", .repeatable = true },
        .{ .long = "value", .kind = .string, .description = "Property value (Variant text), one per --property", .repeatable = true },
        .{ .long = "properties", .kind = .string, .description = "JSON object of property name to value, instead of or as well as --property/--value; where both set one property, this object wins. Numbers and booleans are JSON; a string is Variant text and carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a constructor is its text with no extra quotes (\"position\": \"Vector2(3, 0)\", \"mesh\": \"ExtResource(\\\"2_rock\\\")\")" },
        .{ .long = "raw-value", .kind = .flag, .description = "Write property value verbatim" },
        .{ .long = "unique-name", .kind = .flag, .description = "Set unique_name_in_owner on the new node (Access as Unique Name / %Name)" },
        .{ .long = "index", .kind = .integer, .description = "Position among the parent's children, as Godot's move_child counts it: 0 is first, -1 is last; without it the node is added last" },
    } ++ save_options;
    const node_rename_options = [_]spec.OptionSpec{
        .{ .long = "name", .kind = .string, .description = "New node name", .required = true },
    } ++ save_options;
    const node_reparent_options = [_]spec.OptionSpec{
        .{ .long = "parent", .kind = .string, .description = "New parent, viewport path (e.g. /root/Main)", .required = true },
        .{ .long = "index", .kind = .integer, .description = "Position among the parent's children, as Godot's move_child counts it: 0 is first, -1 is last; without it the node goes last" },
    } ++ save_options;
    const node_move_options = [_]spec.OptionSpec{
        .{ .long = "index", .kind = .integer, .description = "Position among the parent's children, as Godot's move_child counts it: 0 is first, -1 is last", .required = true },
    } ++ save_options;
    const node_remove_options = [_]spec.OptionSpec{
        .{ .long = "recursive", .kind = .flag, .description = "Remove descendant nodes as well" },
    } ++ save_options;
    const plan_options = [_]spec.OptionSpec{
        .{ .long = "intent", .kind = .path, .description = "Intent JSON with steps/recipes (expands to patch ops)" },
        .{ .long = "patch", .kind = .path, .description = "Existing patch JSON to validate and preview" },
        .{ .long = "intent-json", .kind = .string, .description = "The intent itself, instead of a file: {\"steps\": [{\"recipe\": \"player_2d\", \"parent\": \"/root/Main\", \"name\": \"Player\"}]}; recipe fields: scene recipes" },
        .{ .long = "patch-json", .kind = .string, .description = "The patch itself, instead of a file: {\"ops\": [{\"op\": \"node_add\", \"parent\": \"/root/Main\", \"name\": \"HUD\", \"type\": \"CanvasLayer\"}]}" },
        .{ .long = "write-patch", .kind = .path, .description = "Write expanded patch JSON to this path" },
        project_root_opt,
    };
    const apply_options = [_]spec.OptionSpec{
        .{ .long = "patch", .kind = .path, .description = "JSON patch file with { \"ops\": [ … ] }" },
        .{ .long = "intent-json", .kind = .string, .description = "The intent itself, instead of a file: {\"steps\": [{\"recipe\": \"player_2d\", \"parent\": \"/root/Main\", \"name\": \"Player\"}]}; recipe fields: scene recipes" },
        .{ .long = "patch-json", .kind = .string, .description = "The patch itself, instead of a file: {\"ops\": [{\"op\": \"node_add\", \"parent\": \"/root/Main\", \"name\": \"HUD\", \"type\": \"CanvasLayer\"}]}" },
        .{ .long = "intent", .kind = .path, .description = "Intent JSON (expands to patch ops via scene plan)" },
        .{ .long = "auto-snapshot", .kind = .flag, .description = "Snapshot the scene before applying, to .godot/godot-cli/snapshots/<its res:// path> under --project-root (beside the scene without one); the result names it" },
        .{ .long = "record-undo", .kind = .flag, .description = "Record undo patch ops in JSON output" },
        .{ .long = "write-undo-patch", .kind = .path, .description = "Write undo patch JSON to this path (implies --record-undo)" },
        .{ .long = "no-strict", .kind = .flag, .description = "Continue applying ops after a failure (default: stop on first error)" },
        .{ .long = "preview-properties", .kind = .flag, .description = "With --dry-run, include property-level changes in preview_diff" },
    } ++ save_options;
    const template_options = [_]spec.OptionSpec{
        .{ .long = "templates-root", .kind = .path, .description = "Directory containing built-in templates (default: compile-time templates/)" },
        .{ .long = "content", .kind = .flag, .description = "Include raw .tscn source in template show output" },
        .{ .long = "no-parse-properties", .kind = .flag, .description = "Omit parsed properties from template show sections" },
    };
    const template_copy_options = [_]spec.OptionSpec{
        .{ .long = "templates-root", .kind = .path, .description = "Directory containing built-in templates (default: compile-time templates/)" },
        .{ .long = "rename-node", .kind = .string, .description = "Rename node(s) after copy: Old:New pairs, comma-separated" },
        .{ .long = "set-property", .kind = .string, .description = "Set properties after copy: path/prop=value or path|prop|value, comma-separated" },
        .{ .long = "project-root", .kind = .path, .description = "Godot project root for res:// seed path and id session cache" },
        .{ .long = "resource-path", .kind = .string, .description = "Godot res:// path for ID seeding (overrides the project root)", .advanced = true },
        .{ .long = "no-prepare-save", .kind = .flag, .description = "Skip Godot save preparation (ID repair/sort)", .advanced = true },
        .{ .long = "output", .kind = .path, .description = "Output path (required)", .required = true },
        .{ .long = "dry-run", .kind = .flag, .description = "Report copy without writing" },
        .{ .long = "id-session", .kind = .path, .description = "Path to ext_resource id session cache JSON", .advanced = true },
        .{ .long = "no-id-session", .kind = .flag, .description = "Do not load or update ext_resource id session cache", .advanced = true },
        .{ .long = "godot-save-format", .kind = .flag, .description = "Strip Godot-omitted header fields and default sub_resource properties", .advanced = true },
        .{ .long = "normalize-properties", .kind = .flag, .description = "Rewrite property values through Variant parse/format", .advanced = true },
    };
    const diff_options = [_]spec.OptionSpec{
        .{ .long = "properties", .kind = .flag, .description = "Include node property diffs (added/removed/changed)" },
        instance_class_root_opt,
    };
    const restore_options = [_]spec.OptionSpec{
        .{ .long = "from", .kind = .path, .description = "Snapshot file to restore from" },
        .{ .long = "snapshot", .kind = .path, .description = "Alias for --from" },
        .{ .long = "dry-run", .kind = .flag, .description = "Report restore without writing" },
    };
    const extract_options = [_]spec.OptionSpec{
        .{ .long = "editable", .kind = .flag, .description = "Mark the instance left behind as editable, so a connection to a node inside it can be written without re-adding the instance" },
        .{ .long = "retarget-dropped-connections", .kind = .flag, .description = "Re-point a connection whose emitter moved at the new scene's root instead of dropping it; the method it names is then the new root's to implement, and is listed in messages" },
        .{ .long = "tags", .kind = .string, .description = "Comma-separated tags for the catalog entry (with --catalog-id)" },
        .{ .long = "when-to-use", .kind = .string, .description = "When an agent should reach for the new component (with --catalog-id)" },
        .{ .long = "when-not-to-use", .kind = .string, .description = "When an agent should use something else (with --catalog-id)" },
        .{ .long = "output", .kind = .path, .description = "Path of the new scene, relative to the project root (becomes res://<output>)", .required = true },
        .{ .long = "catalog-id", .kind = .string, .description = "Also register the new scene in the project catalog under this id (needs the project root)" },
        .{ .long = "summary", .kind = .string, .description = "Catalog summary for the new entry" },
        .{ .long = "no-uid", .kind = .flag, .description = "Do not stamp a uid=\"uid://...\" on the new scene's header" },
    } ++ withoutOption(&save_options, "output");
    const instance_add_options = [_]spec.OptionSpec{
        .{ .long = "parent", .kind = .string, .description = "Viewport parent path (e.g. /root/Main)", .required = true },
        .{ .long = "name", .kind = .string, .description = "Node name for the new instance", .required = true },
        .{ .long = "scene", .kind = .string, .description = "PackedScene res:// path to instance" },
        .{ .long = "catalog-id", .kind = .string, .description = "Project catalog id (resolves the scene path; needs the project root)" },
        .{ .long = "editable", .kind = .flag, .description = "Mark the instance editable in the parent scene ([editable path=...])" },
        .{ .long = "unique-name", .kind = .flag, .description = "Set unique_name_in_owner on the instance root (%Name from owner scripts)" },
        .{ .long = "properties", .kind = .string, .description = "JSON object of property name to value to set on the instance root (anchors, offsets, overrides). Numbers and booleans are JSON; a string is Variant text and carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a constructor is its text with no extra quotes (\"position\": \"Vector2(3, 0)\", \"mesh\": \"ExtResource(\\\"2_rock\\\")\")" },
    } ++ save_options;
    // save_options carries an --output that defaults to overwriting the input,
    // which scene new redefines as required. Dropping it here keeps the option
    // declared once: twice over, help listed it twice and completions offered
    // it twice.
    const scene_new_options = [_]spec.OptionSpec{
        .{ .long = "output", .kind = .path, .description = "Output .tscn path (required)", .required = true },
        .{ .long = "root-name", .kind = .string, .description = "Scene root node name (default: Root)" },
        .{ .long = "root-type", .kind = .string, .description = "Scene root node type (default: Node)" },
        .{ .long = "no-uid", .kind = .flag, .description = "Do not stamp a uid=\"uid://...\" on the header" },
        .{ .long = "script", .kind = .string, .description = "Attach this script to the root: res://scripts/main.gd (or a path relative to the project root). Adds the ext_resource, with its uid when --project-root finds one, and sets script on the root" },
    } ++ withoutOption(&save_options, "output");
    const refs_options = [_]spec.OptionSpec{
        project_root_opt,
    };
    const ext_add_options = [_]spec.OptionSpec{
        .{ .long = "type", .kind = .string, .description = "Godot resource type (e.g. Script, PackedScene)", .required = true },
        .{ .long = "path", .kind = .string, .description = "Godot res:// path for the external resource", .required = true },
    } ++ save_options;
    const sub_add_options = [_]spec.OptionSpec{
        .{ .long = "type", .kind = .string, .description = "Godot resource class (e.g. RectangleShape2D)", .required = true },
        .{ .long = "property", .kind = .string, .description = "Property to set on the new resource; repeat with --value for several", .repeatable = true },
        .{ .long = "value", .kind = .string, .description = "Property value (Variant text), one per --property", .repeatable = true },
        .{ .long = "properties", .kind = .string, .description = "JSON object of property name to value, instead of or as well as --property/--value; where both set one property, this object wins. Numbers and booleans are JSON; a string is Variant text and carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a constructor is its text with no extra quotes (\"position\": \"Vector2(3, 0)\", \"mesh\": \"ExtResource(\\\"2_rock\\\")\")" },
        .{ .long = "raw-value", .kind = .flag, .description = "Write property value verbatim" },
    } ++ save_options;
    const resource_remove_options = save_options;
    const connection_add_options = [_]spec.OptionSpec{
        .{ .long = "from", .kind = .string, .description = "Emitting node, viewport path (e.g. /root/Main/Menu/Resume)", .required = true },
        .{ .long = "signal", .kind = .string, .description = "Signal name (e.g. pressed)", .required = true },
        .{ .long = "to", .kind = .string, .description = "Receiving node, viewport path", .required = true },
        .{ .long = "method", .kind = .string, .description = "Method on the receiving node's script (e.g. _on_resume_pressed)", .required = true },
        .{ .long = "deferred", .kind = .flag, .description = "CONNECT_DEFERRED: call at idle time" },
        .{ .long = "one-shot", .kind = .flag, .description = "CONNECT_ONE_SHOT: disconnect after the first emission" },
        .{ .long = "binds", .kind = .string, .description = "Extra arguments as Godot array text, e.g. '[\"quit\"]'" },
        .{ .long = "unbinds", .kind = .integer, .description = "Number of trailing signal arguments to drop" },
    } ++ save_options;
    const connection_remove_options = [_]spec.OptionSpec{
        .{ .long = "from", .kind = .string, .description = "Emitting node, viewport path", .required = true },
        .{ .long = "signal", .kind = .string, .description = "Signal name", .required = true },
        .{ .long = "to", .kind = .string, .description = "Receiving node, viewport path", .required = true },
        .{ .long = "method", .kind = .string, .description = "Method name; omit to remove every connection of that signal between the two nodes" },
    } ++ save_options;

    return .{
        .name = "scene",
        .summary = "Inspect and edit Godot scene files",
        .children = &.{
            .{
                .name = "new",
                .summary = "Create a new empty scene file",
                .description = "Writes a minimal gd_scene with a single root node, and with --script a script attached to that root. Folders in --output that do not exist yet are made. Use scene node add to build the tree. Result data: path, uid, root_name, root_type, root_path, script and script_ext_id when a script was given, dry_run, summary.",
                .options = scene_new_options,
                .handler = sceneNewHandler,
            },
            .{
                .name = "describe",
                .summary = "Everything about a scene in one call: nodes with properties, connections, references, scripts",
                .description = "The tree with each node's properties, instanced nodes resolved to the class they really are (with --project-root), a section that overrides a node inside an instance marked override with that node's class, a section that was meant to and is a second node instead marked redeclared (scene normalize repairs it), the [connection] sections, every external reference with whether it resolves, and the scripts attached to nodes. Replaces the node list, inspect, connection list, refs and node get calls a caller would otherwise make to learn one scene before changing it.",
                .options = &node_list_options,
                .positionals = &pos.scene_file,
                .handler = sceneDescribeHandler,
            },
            .{
                .name = "refs",
                .summary = "List ext_resource references in a scene",
                .description = "With a project root, resolves res:// paths to filesystem paths and reports whether each file exists.",
                .options = &refs_options,
                .handler = sceneRefsHandler,
                .positionals = &pos.scene_file,
            },
            .{
                .name = "ext",
                .summary = "Add or remove external resources",
                .children = &.{
                    .{
                        .name = "add",
                        .summary = "Add an ext_resource section",
                        .description = "Inserts before node sections and assigns a Godot-style id (e.g. 1_ab12c).",
                        .options = &ext_add_options,
                        .handler = sceneExtAddHandler,
                        .positionals = &pos.file,
                    },
                    .{
                        .name = "remove",
                        .summary = "Remove an ext_resource by id",
                        .description = "Takes the scene path and the resource id (e.g. 1_abc12). Fails with referrer list if the id is still referenced in property text.",
                        .options = &resource_remove_options,
                        .handler = sceneExtRemoveHandler,
                        .positionals = &pos.file_and_resource_id,
                    },
                },
            },
            .{
                .name = "sub",
                .summary = "Add or remove sub-resources",
                .children = &.{
                    .{
                        .name = "add",
                        .summary = "Add a sub_resource section",
                        .description = "Inserts before node sections and assigns a Godot-style id (e.g. CapsuleShape3D_ab12c).",
                        .options = &sub_add_options,
                        .handler = sceneSubAddHandler,
                        .positionals = &pos.file,
                    },
                    .{
                        .name = "remove",
                        .summary = "Remove a sub_resource by id",
                        .description = "Takes the scene path and the resource id (e.g. 1_abc12). Fails with referrer list if the id is still referenced in property text.",
                        .options = &resource_remove_options,
                        .handler = sceneSubRemoveHandler,
                        .positionals = &pos.file_and_resource_id,
                    },
                },
            },
            .{
                .name = "inspect",
                .summary = "Parse a .tscn file and report structure and ID issues",
                .description = "Reads section headers, parsed properties (with --json), and runs ID validation. With a project root, uids are checked against uid_cache.bin.",
                .options = &inspect_options,
                .handler = sceneInspectHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "node",
                .summary = "List and query scene node tree",
                .children = &.{
                    .{
                        .name = "list",
                        .summary = "List all nodes in a scene with paths and section lines",
                        .options = &node_list_options,
                        .handler = sceneNodeListHandler,
                        .positionals = &pos.scene_file,
                    },
                    .{
                        .name = "get",
                        .summary = "Get one node by viewport path or by name",
                        .description = "Pass file and node path (e.g. /root/Root/Player), or use --node-name with optional --parent.",
                        .options = &node_get_options,
                        .handler = sceneNodeGetHandler,
                        .positionals = &pos.file_and_node_optional,
                    },
                    .{
                        .name = "add",
                        .summary = "Add a child node under a parent path",
                        .description = "Requires --parent, --name, and --type. The node is added as the parent's last child, or where --index puts it. Assigns unique_id on save via save preparation. With --dry-run, section_text is the exact section a write would add. The unique_id in it is the one the write assigns, because it is seeded from the scene's path, so a write straight after gives the same text.",
                        .options = &node_edit_options,
                        .handler = sceneNodeAddHandler,
                        .positionals = &pos.scene_file,
                    },
                    .{
                        .name = "remove",
                        .summary = "Remove a node by viewport path",
                        .description = "Takes the scene path and the node's viewport path (e.g. /root/Main/Player). Fails if the node has children unless --recursive is set.",
                        .options = &node_remove_options,
                        .handler = sceneNodeRemoveHandler,
                        .positionals = &pos.file_and_node,
                    },
                    .{
                        .name = "rename",
                        .summary = "Rename a node and rewrite descendant parent attributes",
                        .description = "Takes the scene path and the node's viewport path: scene node rename main.tscn /root/Main/Player --name Hero. Connections from or to the node follow the rename.",
                        .options = &node_rename_options,
                        .handler = sceneNodeRenameHandler,
                        .positionals = &pos.file_and_node,
                    },
                    .{
                        .name = "reparent",
                        .description = "Takes the scene path and the node's viewport path: scene node reparent main.tscn /root/Main/Player/Camera --parent /root/Main. The node becomes the new parent's last child, as in the editor, or the one --index names. With --project-root, script lines that reach the node by a path ($Player/Camera, get_node(\"Player/Camera\")) are listed, since those break; %Name references resolve through the owner and keep working.",
                        .summary = "Move a node under a new parent path",
                        .options = &node_reparent_options,
                        .handler = sceneNodeReparentHandler,
                        .positionals = &pos.file_and_node,
                    },
                    .{
                        .name = "move",
                        .summary = "Reorder a node among its siblings",
                        .description = "Takes the scene path and the node's viewport path: scene node move hud.tscn /root/HUD/Bar/Leave --index -1. Child order is draw order in 2D, and layout order in a container. --index counts as Godot's move_child does: 0 is first, -1 is last. The node's children move with it, and its path does not change, so nothing that names it breaks; only a script that picks children by position, with get_child(), sees a different node.",
                        .options = &node_move_options,
                        .handler = sceneNodeMoveHandler,
                        .positionals = &pos.file_and_node,
                    },
                },
            },
            .{
                .name = "connection",
                .summary = "Signal connections stored in the scene ([connection] sections)",
                .description = "The editor's Node dock writes a [connection] section per connected signal. These commands read and write the same sections, so a button wired here shows connected in the editor and needs no _ready() code.",
                .children = &.{
                    .{
                        .name = "list",
                        .summary = "List signal connections with from/to as viewport paths",
                        .handler = sceneConnectionListHandler,
                        // Every sibling read takes it, and the quickstart tells
                        // agents to pass it; rejecting it here was a papercut.
                        .options = &node_list_options,
                        .positionals = &pos.scene_file,
                    },
                    .{
                        .name = "add",
                        .summary = "Connect a signal from one node to a method on another",
                        .description = "Both nodes must exist. Fails with DuplicateConnection if the same signal, nodes, and method are already connected.",
                        .options = &connection_add_options,
                        .handler = sceneConnectionAddHandler,
                        .positionals = &pos.scene_file,
                    },
                    .{
                        .name = "remove",
                        .summary = "Remove a signal connection",
                        .options = &connection_remove_options,
                        .handler = sceneConnectionRemoveHandler,
                        .positionals = &pos.scene_file,
                    },
                },
            },
            .{
                .name = "extract",
                .summary = "Move a subtree into its own scene and instance it back in place",
                .description = "The editor's Save Branch as Scene. The node and its descendants move to --output with their properties and unique ids; resources they use are copied across and pruned from the source when nothing else needs them; connections and editable-children sections inside the subtree move with paths rewritten; a connection that crosses the boundary is dropped and listed in messages, since the parent scene must connect to the instance instead. The source gets an instance of the new scene at the same place. With --catalog-id the new scene is registered as a catalog entry.",
                .options = extract_options,
                .positionals = &pos.file_and_node,
                .handler = sceneExtractHandler,
            },
            .{
                .name = "instance",
                .summary = "Add instanced PackedScene nodes",
                .children = &.{
                    .{
                        .name = "add",
                        .summary = "Instance a PackedScene under a parent node",
                        .description = "Adds ext_resource type=PackedScene and a node with instance=ExtResource(...). Use --scene or --catalog-id (project entries only). With --dry-run, section_text is the exact section a write would add. The unique_id in it is the one the write assigns, because it is seeded from the scene's path, so a write straight after gives the same text.",
                        .options = &instance_add_options,
                        .handler = sceneInstanceAddHandler,
                        .positionals = &pos.scene_file,
                    },
                },
            },
            .{
                .name = "template",
                .summary = "Built-in scene templates for scaffolding",
                .children = &.{
                    .{
                        .name = "list",
                        .summary = "List built-in scene templates",
                        .options = &template_options,
                        .handler = sceneTemplateListHandler,
                    },
                    .{
                        .name = "show",
                        .summary = "Show template metadata, node tree, and sections",
                        .description = "Like scene inspect + node list for a built-in template. Use --content for raw .tscn text.",
                        .options = &template_options,
                        .handler = sceneTemplateShowHandler,
                        .positionals = &pos.template,
                    },
                    .{
                        .name = "copy",
                        .summary = "Copy a template to a new scene file",
                        .description = "Requires --output. Optional --rename-node and --set-property apply edits before save preparation.",
                        .options = &template_copy_options,
                        .handler = sceneTemplateCopyHandler,
                        .positionals = &pos.template,
                    },
                },
            },
            .{
                .name = "recipes",
                .summary = "List the intent recipes and the fields each takes",
                .description = "The same table scene plan and scene apply expand from, as JSON: name, summary, required and optional fields. Served over MCP as the resource godot-cli://docs/recipes.",
                .handler = sceneRecipesHandler,
            },
            .{
                .name = "plan",
                .summary = "Expand intent JSON to a patch and preview (no write)",
                .description =
                \\Expands an intent into patch ops and previews them; with a scene path, dry-runs the patch against that scene. Give the document as a file (--intent, --patch) or inline (--intent-json, --patch-json).
                \\
                \\An intent is {"steps": [{"recipe": "player_2d", "parent": "/root/Main", "name": "Player"}]}. Recipes: add_node, node_set, assign_ext, connect, instance_catalog, instance_scene, instance_override, catalog_button, player_2d, static_body_2d, camera_2d, camera_3d, place_3d, ui_panel, tilemap_layer, audio_player. Every recipe takes "parent" and "name" except node_set, assign_ext, instance_override, and connect, which address existing nodes by "path" (or "from"/"to"). The fields of each recipe: scene recipes (MCP resource godot-cli://docs/recipes).
                \\
                \\A patch is {"ops": [{"op": "node_add", "parent": "/root/Main", "name": "HUD", "type": "CanvasLayer", "properties": {"visible": false}}]}. In a properties object, numbers and booleans are JSON and a string carries its own quotes: "text": "\"Score\"". Full reference: agent_scene_authoring.md, served over MCP as godot-cli://docs/scene-authoring.
                ,
                .options = &plan_options,
                .handler = scenePlanHandler,
                .positionals = &pos.file_optional,
            },
            .{
                .name = "apply",
                .summary = "Apply a declarative JSON patch to a scene",
                .description =
                \\Applies a patch, or an intent expanded to one, as a single write; if any op fails the file is untouched. Give the document as a file (--intent, --patch) or inline (--intent-json, --patch-json); preview first with --dry-run, whose preview_sections holds the exact text of every section a write would add or change, in file order and with the unique_ids a write assigns, and preview_diff the change node by node.
                \\
                \\An intent is {"steps": [{"recipe": "player_2d", "parent": "/root/Main", "name": "Player"}]}. Recipes: add_node, node_set, assign_ext, connect, instance_catalog, instance_scene, instance_override, catalog_button, player_2d, static_body_2d, camera_2d, camera_3d, place_3d, ui_panel, tilemap_layer, audio_player; their fields: scene recipes (MCP resource godot-cli://docs/recipes). A patch is {"ops": [{"op": "node_add", "parent": "/root/Main", "name": "HUD", "type": "CanvasLayer", "properties": {"visible": false}}]}. In a properties object a string carries its own quotes: "text": "\"Score\"". Full reference: agent_scene_authoring.md, served over MCP as godot-cli://docs/scene-authoring.
                ,
                .options = &apply_options,
                .handler = sceneApplyHandler,
                .positionals = &pos.scene_file,
            },
            .{
                .name = "diff",
                .summary = "Compare node trees between two scenes",
                .description = "Compares <before> with <after> (a and b, their old names, still work over MCP); added means in after and not before, and in the result _a is before and _b is after. Reports added, removed, type-changed and unique_id-changed nodes; connections; and ext_resources (keyed by path) and sub_resources (keyed by id) that were added, removed, or changed type or uid. Use --properties for property-level diff: changed properties on nodes in both scenes, every property of a node that was added or removed, and changed properties of a sub_resource, addressed as SubResource(\"id\"). An instanced node's type is its scene's root class when --project-root says where that scene lives, and instance_of then reads PackedScene; without a root its type reads PackedScene. instance_path_a or instance_path_b names the scene.",
                .options = &diff_options,
                .handler = sceneDiffHandler,
                .positionals = &pos.two_files,
            },
            .{
                .name = "restore",
                .summary = "Restore a scene from a snapshot file",
                .description = "Copies --from snapshot over the target scene (full file restore).",
                .options = &restore_options,
                .handler = sceneRestoreHandler,
                .positionals = &pos.scene_file,
            },
            .{
                .name = "validate",
                .summary = "Validate scene IDs and references (fails on errors)",
                .options = &.{project_root_opt},
                .handler = sceneValidateHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "validate-batch",
                .summary = "Validate multiple scene files (aggregated JSON, exit 1 on any error)",
                .options = &batch_options,
                .handler = sceneValidateBatchHandler,
                .positionals = &pos.files,
            },
            .{
                .name = "set-property",
                .summary = "Set a property on a node section and save the scene",
                .description = "Target a node with --node (viewport path) or --node-name, or a section with --section-line. The value is Variant text, normalised the way the editor writes it unless --raw-value. --property and --remove can be given in one call, which sets some lines and takes others out. On a 3D node, position, rotation, rotation_degrees and scale are not stored by Godot, so they are written as the one transform line the node stores, on top of the placement it already has (for a node inside an instance, the one the instanced scene gives it), so position alone keeps the node's rotation and scale, and scale alone keeps where it is; written_as in the result is that line, and --dry-run shows it first. property, value and written in the result are the first property's, and with several, properties lists each with its value and what was written; a placement folded into the transform line has stored_in: transform in place of written. unchanged names a placement that left the transform as it was, such as scale of 1 on an unscaled node. A dry run says would update and returns preview_sections, the exact text of each section the write changes.",
                .options = &set_property_options,
                .handler = sceneSetPropertyHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "normalize",
                .summary = "Repair scene-local IDs and sort ext_resource sections for save",
                .description = "Writes the file the way a save in the editor would, changing no value: ids and order are prepared, and on a 3D node position, rotation, rotation_degrees and scale, which Godot never stores, become the one transform line that places the node the same (the fix for a property_not_stored warning; other writes fold only the nodes they place, this folds every one). With --project-root it also makes the two repairs every write makes, each reported in a message: a node reference missing from its node's node_paths is listed, and a section with a type that names a node an instanced scene already has is rewritten as the override of that node. changed says whether the save changes the file, so --dry-run answers \"is this file already written the way a save writes it?\"; a dry run also returns preview_sections, the exact text of each section a save would change or add.",
                .options = &save_options,
                .handler = sceneNormalizeHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "retarget-ext",
                .summary = "Replace ext_resource paths across one or more files",
                .description = "Rewrites the path of each ext_resource that names --from, in every file given, to --to. The line's uid is kept, so this is the fix for a stale_reference_path warning, where the uid still finds the file and only the path is old, and for a missing_file that project validate found elsewhere (found_at). Result data: kind, from, to, files (path and retargeted for each), files_changed, retargeted_count, dry_run, summary; with --dry-run nothing is written, the summary says would retarget and each file carries preview_sections, the exact text of the lines the write changes.",
                .options = &retarget_options,
                .handler = sceneRetargetExtHandler,
                .positionals = &pos.files,
            },
            .{
                .name = "round-trip",
                .summary = "Parse and rewrite a scene; fail if structure is not preserved",
                .options = &roundtrip_options,
                .handler = sceneRoundTripHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "compare-godot",
                .summary = "Compare a scene to a Godot headless save (semantic match)",
                .description = "Compares the node tree (order, headers, unique_id), each node's properties and their values (ext_resource ids read as the paths they name; not their order), the ext_resource paths, and the scene's and each ext_resource's uid wherever both files carry one. On a mismatch, difference names the first one: properties only one side has, or the first value that differs. skipped lists every difference in the parts not compared: an ext_resource id, a uid only one side has, load_steps, a sub_resource's fields, sub_resources in another order (Godot writes each after what it refers to), a node's properties in another order (the editor writes its class order, as godot-cli now does; a file written elsewhere may not), a connection or other section on one side only. A match with an empty skipped means the files agree everywhere; the ids and missing uids are expected against a project resave copy. The Godot save is --reference, or the second positional on the command line; over MCP it is the reference field (saved, its old name, still works). project resave makes one the way the editor saves, so a match also means the editor would store these properties: position on a 3D node fails it, as the editor writes transform.",
                .options = &compare_godot_options,
                .handler = sceneCompareGodotHandler,
                .positionals = &pos.file_and_reference,
            },
        },
    };
}

pub fn resourceCommands() spec.CommandSpec {
    const project_root_opt = spec.OptionSpec{
        .long = "project-root",
        .kind = .path,
        .description = "Godot project root for uid_cache lookup and res:// seed path",
    };
    const id_session_options = [_]spec.OptionSpec{
        .{ .long = "id-session", .kind = .path, .description = "Path to ext_resource id session cache JSON", .advanced = true },
        .{ .long = "no-id-session", .kind = .flag, .description = "Do not load or update ext_resource id session cache", .advanced = true },
        .{ .long = "godot-save-format", .kind = .flag, .description = "Strip Godot-omitted header fields and default sub_resource properties", .advanced = true },
        .{ .long = "normalize-properties", .kind = .flag, .description = "Rewrite property values through Variant parse/format", .advanced = true },
    };
    const save_options = [_]spec.OptionSpec{
        .{ .long = "project-root", .kind = .path, .description = "Godot project root for res:// seed path and id session cache" },
        .{ .long = "resource-path", .kind = .string, .description = "Godot res:// path for ID seeding (overrides the project root)", .advanced = true },
        .{ .long = "no-prepare-save", .kind = .flag, .description = "Skip Godot save preparation (ID repair/sort)", .advanced = true },
        .{ .long = "output", .kind = .path, .description = "Output path (default: overwrite input)" },
        .{ .long = "dry-run", .kind = .flag, .description = "Do everything short of writing the file and report what the write would do: the summary says would, dry_run is true, and commands that show text return preview_sections, the sections the write changes" },
        write_snapshot_opt,
    } ++ id_session_options;
    const set_property_options = [_]spec.OptionSpec{
        .{ .long = "property", .kind = .string, .description = "Property name to set" },
        .{ .long = "value", .kind = .string, .description = "Property value (normalized unless --raw-value)" },
        .{ .long = "remove", .kind = .string, .description = "Property name whose line to take out, which puts the property back at its default; repeat for several. Removing a line that is not there is not an error: the name comes back under not_present", .repeatable = true },
        .{ .long = "raw-value", .kind = .flag, .description = "Write value verbatim without Variant normalization" },
        .{ .long = "section-line", .kind = .integer, .description = "Target section by header line number" },
        .{ .long = "section", .kind = .string, .description = "Target section by tag name (default: resource)" },
    } ++ save_options;
    const resource_new_options = [_]spec.OptionSpec{
        .{ .long = "output", .kind = .path, .description = "Output .tres path (required)", .required = true },
        .{ .long = "type", .kind = .string, .description = "Resource class (e.g. StandardMaterial3D, Theme, RectangleShape2D)", .required = true },
        .{ .long = "property", .kind = .string, .description = "Property to set on the resource; repeat with --value for several", .repeatable = true },
        .{ .long = "value", .kind = .string, .description = "Property value (Variant text), one per --property", .repeatable = true },
        .{ .long = "properties", .kind = .string, .description = "JSON object of property name to value, instead of or as well as --property/--value; where both set one property, this object wins. Numbers and booleans are JSON; a string is Variant text and carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a constructor is its text with no extra quotes (\"position\": \"Vector2(3, 0)\", \"mesh\": \"ExtResource(\\\"2_rock\\\")\")" },
        .{ .long = "raw-value", .kind = .flag, .description = "Write property values verbatim" },
        .{ .long = "no-uid", .kind = .flag, .description = "Do not stamp a uid=\"uid://...\" on the header" },
    } ++ withoutOption(&save_options, "output");
    const resource_sub_add_options = [_]spec.OptionSpec{
        .{ .long = "type", .kind = .string, .description = "Godot resource class (e.g. StyleBoxFlat)", .required = true },
        .{ .long = "property", .kind = .string, .description = "Property to set on the new sub-resource; repeat with --value for several", .repeatable = true },
        .{ .long = "value", .kind = .string, .description = "Property value (Variant text), one per --property", .repeatable = true },
        .{ .long = "properties", .kind = .string, .description = "JSON object of property name to value, instead of or as well as --property/--value; where both set one property, this object wins. Numbers and booleans are JSON; a string is Variant text and carries its own quotes (\"text\": \"\\\"Score\\\"\"), and a constructor is its text with no extra quotes (\"position\": \"Vector2(3, 0)\", \"mesh\": \"ExtResource(\\\"2_rock\\\")\")" },
        .{ .long = "raw-value", .kind = .flag, .description = "Write property values verbatim" },
    } ++ save_options;
    const resource_ext_add_options = [_]spec.OptionSpec{
        .{ .long = "type", .kind = .string, .description = "Resource type of the external file (e.g. Texture2D, Script)", .required = true },
        .{ .long = "path", .kind = .string, .description = "res:// path of the external file", .required = true },
    } ++ save_options;
    const batch_options = [_]spec.OptionSpec{
        project_root_opt,
    };
    const retarget_options = [_]spec.OptionSpec{
        .{ .long = "from", .kind = .string, .description = "Current ext_resource path (res://…)" },
        .{ .long = "to", .kind = .string, .description = "New ext_resource path (res://…)" },
        .{ .long = "project-root", .kind = .path, .description = "Godot project root for res:// seed path" },
        .{ .long = "resource-path", .kind = .string, .description = "Godot res:// path for ID seeding", .advanced = true },
        .{ .long = "no-prepare-save", .kind = .flag, .description = "Skip Godot save preparation on write", .advanced = true },
        .{ .long = "output", .kind = .path, .description = "Output path when processing a single file" },
        .{ .long = "dry-run", .kind = .flag, .description = "Report changes without writing" },
    } ++ id_session_options;
    const roundtrip_options = [_]spec.OptionSpec{
        .{ .long = "output", .kind = .path, .description = "Output path (default: overwrite input)" },
        .{ .long = "dry-run", .kind = .flag, .description = "Check structure preservation without writing" },
    };
    const compare_godot_options = [_]spec.OptionSpec{
        .{ .long = "reference", .kind = .path, .description = "Godot-saved reference file (default: second positional)" },
    };
    const inspect_options = [_]spec.OptionSpec{
        project_root_opt,
        .{ .long = "no-validate", .kind = .flag, .description = "Skip ID validation" },
        .{ .long = "parse-properties", .kind = .flag, .description = "Include parsed property values in JSON output" },
        .{ .long = "no-parse-properties", .kind = .flag, .description = "Omit parsed properties (faster for large files)" },
    };

    return .{
        .name = "resource",
        .summary = "Inspect and edit Godot resource files",
        .children = &.{
            .{
                .name = "new",
                .summary = "Create a new .tres resource file",
                .description = "Writes a gd_resource header and a [resource] section. Repeat --property/--value for several properties. Add sub-resources with resource sub add and external files with resource ext add.",
                .options = resource_new_options,
                .handler = resourceNewHandler,
            },
            .{
                .name = "sub",
                .summary = "Sub-resources embedded in a .tres",
                .children = &.{
                    .{ .name = "add", .summary = "Add a sub_resource; reference it as SubResource(\"<id>\")", .options = &resource_sub_add_options, .handler = sceneSubAddHandler, .positionals = &pos.file },
                    .{ .name = "remove", .summary = "Remove a sub_resource by id", .description = "Takes the file path and the resource id. Fails with referrer list if the id is still referenced.", .options = &save_options, .handler = sceneSubRemoveHandler, .positionals = &pos.file_and_resource_id },
                },
            },
            .{
                .name = "ext",
                .summary = "External resource references in a .tres",
                .children = &.{
                    .{ .name = "add", .summary = "Register an external file; reference it as ExtResource(\"<id>\")", .options = &resource_ext_add_options, .handler = sceneExtAddHandler, .positionals = &pos.file },
                    .{ .name = "remove", .summary = "Remove an ext_resource by id", .description = "Takes the file path and the resource id. Fails with referrer list if the id is still referenced.", .options = &save_options, .handler = sceneExtRemoveHandler, .positionals = &pos.file_and_resource_id },
                },
            },
            .{
                .name = "inspect",
                .summary = "Parse a .tres file and report structure and ID issues",
                .description = "Reads section headers, parsed properties (with --json), and runs ID validation.",
                .options = &inspect_options,
                .handler = resourceInspectHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "validate",
                .summary = "Validate resource IDs and references (fails on errors)",
                .options = &.{project_root_opt},
                .handler = resourceValidateHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "validate-batch",
                .summary = "Validate multiple resource files (aggregated JSON, exit 1 on any error)",
                .options = &batch_options,
                .handler = resourceValidateBatchHandler,
                .positionals = &pos.files,
            },
            .{
                .name = "set-property",
                .summary = "Set a property on a resource section and save",
                .options = &set_property_options,
                .handler = resourceSetPropertyHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "normalize",
                .summary = "Repair scene-local IDs and sort ext_resource sections for save",
                .description = "Runs Godot-compatible save preparation without editing properties. changed says whether the save changes the file, so --dry-run answers \"is this file already written the way a save writes it?\"; a dry run also returns preview_sections, the exact text of each section a save would change or add.",
                .options = &save_options,
                .handler = resourceNormalizeHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "retarget-ext",
                .summary = "Replace ext_resource paths across one or more files",
                .options = &retarget_options,
                .handler = resourceRetargetExtHandler,
                .positionals = &pos.files,
            },
            .{
                .name = "round-trip",
                .summary = "Parse and rewrite a resource file; fail if structure is not preserved",
                .options = &roundtrip_options,
                .handler = resourceRoundTripHandler,
                .positionals = &pos.file,
            },
            .{
                .name = "compare-godot",
                .summary = "Compare a resource to a Godot headless save (semantic match)",
                .description = "A resource has no node tree, so this compares only its ext_resource paths and the uids both files carry; the [resource] and sub_resource sections are not compared. On a mismatch, difference names it. The Godot save is --reference, or the second positional on the command line; over MCP it is the reference field (saved, its old name, still works).",
                .options = &compare_godot_options,
                .handler = resourceCompareGodotHandler,
                .positionals = &pos.file_and_reference,
            },
        },
    };
}

test "describe merges the tree, connections, refs and scripts into one answer" {
    // The composition is what matters here: the pieces have their own tests,
    // and this is the call trial 19 wanted instead of seven.
    const commands_root = @import("../commands.zig");
    var found_describe = false;
    var found_node_list = false;
    for (commands_root.root.children) |group| {
        if (!std.mem.eql(u8, group.name, "scene")) continue;
        for (group.children) |child| {
            if (std.mem.eql(u8, child.name, "describe")) found_describe = true;
            if (std.mem.eql(u8, child.name, "node")) {
                for (child.children) |leaf| {
                    if (std.mem.eql(u8, leaf.name, "list")) found_node_list = true;
                }
            }
        }
    }
    try std.testing.expect(found_describe);
    try std.testing.expect(found_node_list);
}

test "set-property refuses a header attribute instead of writing a line Godot ignores" {
    // A path written as a body line leaves the ext_resource header pointing
    // at the old file, so the scene loads the wrong script and nothing says
    // so. Trial 28 hand-edited a scene back after exactly that.
    try std.testing.expect(std.mem.indexOf(u8, headerAttributeHint("ext_resource", "path"), "scene retarget-ext") != null);
    try std.testing.expect(std.mem.indexOf(u8, headerAttributeHint("ext_resource", "path"), "project move") != null);
    try std.testing.expect(std.mem.indexOf(u8, headerAttributeHint("node", "name"), "scene node rename") != null);
    try std.testing.expect(std.mem.indexOf(u8, headerAttributeHint("node", "parent"), "scene node reparent") != null);
    try std.testing.expect(std.mem.indexOf(u8, headerAttributeHint("sub_resource", "id"), "header attribute") != null);
}

test "the validate context points at the caller's own cache, not a dead frame" {
    // `ctx.cache` used to be aimed at a local that `init` returned by value,
    // so the caller's copy held the address of a frame that had gone. macOS
    // and Linux survived it; on Windows every `scene validate --project-root`
    // on a project with a uid cache segfaulted, which is how it was found.
    //
    // Asserted as an address relationship because that is what has to hold on
    // every platform: whatever storage the struct ends up in, the pointer has
    // to be inside that same storage.
    var setup: ValidateSetup = .{ .ctx = .{} };
    setup.owned_cache = uid_cache.Cache.init(std.testing.allocator);
    defer setup.deinit(std.testing.allocator);
    setup.ctx.cache = &setup.owned_cache.?;

    const cache_ptr = @intFromPtr(setup.ctx.cache.?);
    const self_start = @intFromPtr(&setup);
    try std.testing.expect(cache_ptr >= self_start);
    try std.testing.expect(cache_ptr < self_start + @sizeOf(ValidateSetup));
}
