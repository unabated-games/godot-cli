//! Persistent ext_resource id cache keyed by referrer scene path.
//! Mirrors Godot editor `Resource::set_id_for_path` / `get_id_for_path` (TOOLS_ENABLED).

const std = @import("std");
const io_util = @import("../io_util.zig");
const document = @import("text_format/document.zig");

pub const Session = struct {
    referrers: std.StringHashMap(ExtMap),

    const ExtMap = std.StringHashMap([]const u8);

    pub fn init(allocator: std.mem.Allocator) Session {
        return .{ .referrers = std.StringHashMap(ExtMap).init(allocator) };
    }

    pub fn deinit(self: *Session, allocator: std.mem.Allocator) void {
        var ref_it = self.referrers.iterator();
        while (ref_it.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            var ext_it = entry.value_ptr.iterator();
            while (ext_it.next()) |ext| {
                allocator.free(ext.key_ptr.*);
                allocator.free(ext.value_ptr.*);
            }
            entry.value_ptr.deinit();
        }
        self.referrers.deinit();
    }

    /// Import ext_resource path → id mappings from a parsed scene (e.g. Godot-saved reference).
    pub fn importExtResourceIdsFromDocument(
        self: *Session,
        allocator: std.mem.Allocator,
        referrer_path: []const u8,
        doc: *const document.Document,
    ) !usize {
        var count: usize = 0;
        for (doc.sections.items) |section| {
            if (!std.mem.eql(u8, section.header.name, "ext_resource")) continue;
            const ext_path = section.header.getString("path") orelse continue;
            const id = section.header.getString("id") orelse continue;
            try self.setExtId(allocator, referrer_path, ext_path, id);
            count += 1;
        }
        return count;
    }

    pub fn getExtId(self: *const Session, referrer_path: []const u8, ext_path: []const u8) ?[]const u8 {
        const map = self.referrers.get(referrer_path) orelse return null;
        return map.get(ext_path);
    }

    pub fn setExtId(self: *Session, allocator: std.mem.Allocator, referrer_path: []const u8, ext_path: []const u8, id: []const u8) !void {
        const gop = try self.referrers.getOrPut(referrer_path);
        if (!gop.found_existing) {
            gop.value_ptr.* = ExtMap.init(allocator);
            const owned_referrer = try allocator.dupe(u8, referrer_path);
            gop.key_ptr.* = owned_referrer;
        }

        const map = gop.value_ptr;
        const ext_gop = try map.getOrPut(ext_path);
        const owned_ext = try allocator.dupe(u8, ext_path);
        const owned_id = try allocator.dupe(u8, id);
        if (ext_gop.found_existing) {
            allocator.free(owned_ext);
            allocator.free(ext_gop.value_ptr.*);
            ext_gop.value_ptr.* = owned_id;
        } else {
            ext_gop.key_ptr.* = owned_ext;
            ext_gop.value_ptr.* = owned_id;
        }
    }

    pub fn loadFromFile(allocator: std.mem.Allocator, path: []const u8) !Session {
        const bytes = try io_util.readFileAlloc(allocator, path);
        defer allocator.free(bytes);

        var session = init(allocator);
        errdefer session.deinit(allocator);

        var parsed = try std.json.parseFromSlice(std.json.Value, allocator, bytes, .{});
        defer parsed.deinit();

        const root = parsed.value;
        if (root != .object) return session;

        const referrers = root.object.get("referrers") orelse return session;
        if (referrers != .object) return session;

        var ref_it = referrers.object.iterator();
        while (ref_it.next()) |ref_entry| {
            if (ref_entry.value_ptr.* != .object) continue;
            var ext_it = ref_entry.value_ptr.object.iterator();
            while (ext_it.next()) |ext_entry| {
                if (ext_entry.value_ptr.* != .string) continue;
                try session.setExtId(allocator, ref_entry.key_ptr.*, ext_entry.key_ptr.*, ext_entry.value_ptr.string);
            }
        }

        return session;
    }

    pub fn saveToFile(self: *const Session, path: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(self.referrers.allocator);

        try out.appendSlice(self.referrers.allocator, "{\n  \"version\": 1,\n  \"referrers\": {\n");

        var ref_it = self.referrers.iterator();
        var first_ref = true;
        while (ref_it.next()) |ref_entry| {
            if (!first_ref) try out.appendSlice(self.referrers.allocator, ",\n");
            first_ref = false;

            try out.appendSlice(self.referrers.allocator, "    ");
            try appendJsonString(self.referrers.allocator, &out, ref_entry.key_ptr.*);
            try out.appendSlice(self.referrers.allocator, ": {\n");

            var ext_it = ref_entry.value_ptr.iterator();
            var first_ext = true;
            while (ext_it.next()) |ext_entry| {
                if (!first_ext) try out.appendSlice(self.referrers.allocator, ",\n");
                first_ext = false;
                try out.appendSlice(self.referrers.allocator, "      ");
                try appendJsonString(self.referrers.allocator, &out, ext_entry.key_ptr.*);
                try out.appendSlice(self.referrers.allocator, ": ");
                try appendJsonString(self.referrers.allocator, &out, ext_entry.value_ptr.*);
            }
            try out.appendSlice(self.referrers.allocator, "\n    }");
        }

        try out.appendSlice(self.referrers.allocator, "\n  }\n}\n");
        try io_util.writeFileCreatingParent(path, out.items);
    }

    pub fn defaultPath(allocator: std.mem.Allocator, project_root: []const u8) ![]const u8 {
        return std.fs.path.join(allocator, &.{ project_root, ".godot", "scene_id_cache.json" });
    }

    /// Give `from`'s entries to `to`, as a scene and as a file scenes name,
    /// so a moved file keeps the ids it had. Returns how many entries moved.
    pub fn renamePath(self: *Session, allocator: std.mem.Allocator, from: []const u8, to: []const u8) !usize {
        var moved: usize = 0;
        if (self.referrers.fetchRemove(from)) |old| {
            var map = old.value;
            var it = map.iterator();
            while (it.next()) |entry| {
                try self.setExtId(allocator, to, entry.key_ptr.*, entry.value_ptr.*);
                allocator.free(entry.key_ptr.*);
                allocator.free(entry.value_ptr.*);
                moved += 1;
            }
            map.deinit();
            allocator.free(old.key);
        }
        var ref_it = self.referrers.iterator();
        while (ref_it.next()) |referrer| {
            const old = referrer.value_ptr.fetchRemove(from) orelse continue;
            defer allocator.free(old.key);
            defer allocator.free(old.value);
            try self.setExtId(allocator, referrer.key_ptr.*, to, old.value);
            moved += 1;
        }
        return moved;
    }

    /// Drop every entry that names a file no longer in the project: a scene
    /// that is gone with all its ids, and a file a scene used to name. The
    /// cache is godot-cli's own and nothing else cleans it, so a search for a
    /// path long since moved kept finding it here. Returns how many went.
    pub fn prune(self: *Session, allocator: std.mem.Allocator, io: std.Io, project_root: []const u8) !usize {
        var dropped: usize = 0;
        var dead_referrers: std.ArrayList([]const u8) = .empty;
        defer dead_referrers.deinit(allocator);
        var ref_it = self.referrers.iterator();
        while (ref_it.next()) |referrer| {
            if (!exists(allocator, io, project_root, referrer.key_ptr.*)) {
                try dead_referrers.append(allocator, referrer.key_ptr.*);
                continue;
            }
            var dead: std.ArrayList([]const u8) = .empty;
            defer dead.deinit(allocator);
            var ext_it = referrer.value_ptr.iterator();
            while (ext_it.next()) |ext| {
                if (!exists(allocator, io, project_root, ext.key_ptr.*)) try dead.append(allocator, ext.key_ptr.*);
            }
            for (dead.items) |key| {
                const old = referrer.value_ptr.fetchRemove(key).?;
                allocator.free(old.key);
                allocator.free(old.value);
                dropped += 1;
            }
        }
        for (dead_referrers.items) |key| {
            const old = self.referrers.fetchRemove(key).?;
            var map = old.value;
            var it = map.iterator();
            while (it.next()) |entry| {
                allocator.free(entry.key_ptr.*);
                allocator.free(entry.value_ptr.*);
                dropped += 1;
            }
            map.deinit();
            allocator.free(old.key);
        }
        return dropped;
    }
};

/// Anything but a `res://` path is kept: it names no file to look for.
fn exists(allocator: std.mem.Allocator, io: std.Io, project_root: []const u8, res_path: []const u8) bool {
    if (!std.mem.startsWith(u8, res_path, "res://")) return true;
    const full = std.fs.path.join(allocator, &.{ project_root, res_path["res://".len..] }) catch return true;
    defer allocator.free(full);
    std.Io.Dir.cwd().access(io, full, .{}) catch return false;
    return true;
}

pub const Moved = struct { from: []const u8, to: []const u8 };

/// Bring the project's id cache in step with its files: move the entries of
/// each renamed path, then drop those whose file is gone. Does nothing when
/// the project has no cache. Returns how many entries were dropped.
pub fn tidyProjectCache(allocator: std.mem.Allocator, io: std.Io, project_root: []const u8, moves: []const Moved) usize {
    const path = Session.defaultPath(allocator, project_root) catch return 0;
    defer allocator.free(path);
    var session = Session.loadFromFile(allocator, path) catch return 0;
    defer session.deinit(allocator);
    var changed: usize = 0;
    for (moves) |move| changed += session.renamePath(allocator, move.from, move.to) catch 0;
    const dropped = session.prune(allocator, io, project_root) catch 0;
    if (changed + dropped != 0) session.saveToFile(path) catch {};
    return dropped;
}

fn appendJsonString(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    try out.append(allocator, '"');
    for (text) |c| {
        switch (c) {
            '"', '\\' => {
                try out.append(allocator, '\\');
                try out.append(allocator, c);
            },
            else => try out.append(allocator, c),
        }
    }
    try out.append(allocator, '"');
}

test "round trip session json" {
    const allocator = std.testing.allocator;
    var session = Session.init(allocator);
    defer session.deinit(allocator);

    try session.setExtId(allocator, "res://sample.tscn", "res://id_reference.gd", "1_a7oy8");

    const path = "test_id_session.json";
    defer std.Io.Dir.cwd().deleteFile(std.Io.Threaded.global_single_threaded.io(), path) catch {};
    try session.saveToFile(path);

    var loaded = try Session.loadFromFile(allocator, path);
    defer loaded.deinit(allocator);

    try std.testing.expectEqualStrings("1_a7oy8", loaded.getExtId("res://sample.tscn", "res://id_reference.gd").?);
}

test "a moved file keeps its ids, and a file that is gone loses its entries" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "main.tscn", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "hero.gd", .data = "" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = path_buf[0..try tmp.dir.realPath(io, &path_buf)];

    var session = Session.init(allocator);
    defer session.deinit(allocator);
    try session.setExtId(allocator, "res://main.tscn", "res://player.gd", "1_abc");
    try session.setExtId(allocator, "res://main.tscn", "res://deleted.png", "2_def");
    try session.setExtId(allocator, "res://old_level.tscn", "res://player.gd", "1_xyz");

    try std.testing.expectEqual(@as(usize, 2), try session.renamePath(allocator, "res://player.gd", "res://hero.gd"));
    try std.testing.expectEqualStrings("1_abc", session.getExtId("res://main.tscn", "res://hero.gd").?);
    try std.testing.expect(session.getExtId("res://main.tscn", "res://player.gd") == null);

    try std.testing.expectEqual(@as(usize, 2), try session.prune(allocator, io, root));
    try std.testing.expect(session.getExtId("res://main.tscn", "res://deleted.png") == null);
    try std.testing.expect(session.getExtId("res://old_level.tscn", "res://hero.gd") == null);
    try std.testing.expectEqualStrings("1_abc", session.getExtId("res://main.tscn", "res://hero.gd").?);
}
