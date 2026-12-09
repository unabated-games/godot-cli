//! Where git says a file went.
//!
//! A script names a file by path and nothing else, so when the file is
//! renamed and nothing in the project still ties the old path to a uid, the
//! project itself cannot say where it went. Version control can: a commit
//! that renamed it, a rename staged or left in the working tree, or a file
//! git does not track yet whose bytes are those of one it finds deleted.

const std = @import("std");
const godot_run = @import("godot_run.zig");

/// Old path to new path, both relative to the project root with `/`.
pub const Renames = struct {
    map: std.StringHashMapUnmanaged([]const u8) = .empty,

    /// Where `path` ended up, following one rename after another. Null when
    /// git knows of none.
    pub fn follow(self: *const Renames, path: []const u8) ?[]const u8 {
        var at = self.map.get(path) orelse return null;
        var hops: usize = 0;
        while (hops < 8) : (hops += 1) {
            at = self.map.get(at) orelse break;
        }
        return at;
    }
};

fn git(arena: std.mem.Allocator, environ: std.process.Environ, root: []const u8, args: []const []const u8) ?[]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(arena, &.{ "git", "-c", "core.quotepath=off" }) catch return null;
    argv.appendSlice(arena, args) catch return null;
    const result = godot_run.runProcess(arena, environ, root, argv.items) catch return null;
    switch (result.term) {
        .exited => |code| if (code != 0) return null,
        else => return null,
    }
    return result.stdout;
}

/// Add the `R<score>\told\tnew` lines of a `--name-status` listing. A path
/// already known keeps what it has when `keep` is set: a log lists the
/// newest commit first, and the newest rename of a path is the one to follow.
fn addStatusLines(arena: std.mem.Allocator, renames: *Renames, text: []const u8, keep: bool) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0 or line[0] != 'R') continue;
        var fields = std.mem.splitScalar(u8, line, '\t');
        _ = fields.next();
        const old = fields.next() orelse continue;
        const new = fields.next() orelse continue;
        // git quotes a name it cannot print as it is; those are left.
        if (old.len == 0 or new.len == 0 or old[0] == '"' or new[0] == '"') continue;
        if (keep and renames.map.contains(old)) continue;
        try renames.map.put(arena, try arena.dupe(u8, old), try arena.dupe(u8, new));
    }
}

/// The renames git knows of under `root`: empty when `root` is not in a git
/// work tree, or git is not installed. Everything is allocated in `arena`.
pub fn collect(arena: std.mem.Allocator, environ: std.process.Environ, root: []const u8) !Renames {
    var renames: Renames = .{};
    const log = git(arena, environ, root, &.{ "log", "-M", "--diff-filter=R", "--name-status", "--relative", "--pretty=format:", "-n", "400" }) orelse return renames;
    try addStatusLines(arena, &renames, log, true);
    // What is staged or changed since the last commit is newer than any commit.
    if (git(arena, environ, root, &.{ "diff", "-M", "--diff-filter=R", "--name-status", "--relative", "HEAD" })) |diff| {
        try addStatusLines(arena, &renames, diff, false);
    }

    // A file moved by hand and not yet added: git sees one file deleted and
    // one it does not track. The same bytes make them the same file.
    const deleted_text = git(arena, environ, root, &.{ "ls-files", "--deleted" }) orelse return renames;
    const others_text = git(arena, environ, root, &.{ "ls-files", "--others", "--exclude-standard" }) orelse return renames;
    var deleted: std.ArrayList([]const u8) = .empty;
    var others: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, deleted_text, "\r\n");
    while (lines.next()) |line| if (line[0] != '"') try deleted.append(arena, line);
    lines = std.mem.tokenizeAny(u8, others_text, "\r\n");
    while (lines.next()) |line| if (line[0] != '"') try others.append(arena, line);
    if (deleted.items.len == 0 or others.items.len == 0 or deleted.items.len > 500 or others.items.len > 2000) return renames;

    var staged_args: std.ArrayList([]const u8) = .empty;
    try staged_args.appendSlice(arena, &.{ "ls-files", "-s", "--" });
    try staged_args.appendSlice(arena, deleted.items);
    const staged = git(arena, environ, root, staged_args.items) orelse return renames;
    var hash_args: std.ArrayList([]const u8) = .empty;
    try hash_args.appendSlice(arena, &.{ "hash-object", "--" });
    try hash_args.appendSlice(arena, others.items);
    const hashes_text = git(arena, environ, root, hash_args.items) orelse return renames;

    // Blob id to the untracked file that has it; a second file with the same
    // bytes makes the id no answer.
    var by_blob: std.StringHashMapUnmanaged([]const u8) = .empty;
    var hashes = std.mem.tokenizeAny(u8, hashes_text, "\r\n");
    for (others.items) |path| {
        const blob = hashes.next() orelse break;
        const entry = try by_blob.getOrPut(arena, blob);
        entry.value_ptr.* = if (entry.found_existing) "" else path;
    }
    // `<mode> <blob> <stage>\t<path>`
    var rows = std.mem.tokenizeAny(u8, staged, "\r\n");
    while (rows.next()) |row| {
        const tab = std.mem.indexOfScalar(u8, row, '\t') orelse continue;
        var fields = std.mem.tokenizeScalar(u8, row[0..tab], ' ');
        _ = fields.next();
        const blob = fields.next() orelse continue;
        const new = by_blob.get(blob) orelse continue;
        if (new.len == 0) continue;
        try renames.map.put(arena, try arena.dupe(u8, row[tab + 1 ..]), new);
    }
    return renames;
}

test "rename lines are read, and a chain is followed to its end" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var renames: Renames = .{};
    // Newest first, as a log lists them.
    try addStatusLines(arena, &renames, "R100\tui/menu.tscn\tscreens/menu.tscn\n\nM\tmain.tscn\nR087\tmenu.tscn\tui/menu.tscn\nR100\t\"odd name.tscn\"\tx.tscn\n", true);
    try std.testing.expectEqualStrings("screens/menu.tscn", renames.follow("menu.tscn").?);
    try std.testing.expectEqualStrings("screens/menu.tscn", renames.follow("ui/menu.tscn").?);
    try std.testing.expect(renames.follow("main.tscn") == null);
    try std.testing.expect(renames.follow("\"odd name.tscn\"") == null);
    // An older rename of the same path does not replace the newer one.
    try addStatusLines(arena, &renames, "R100\tui/menu.tscn\told/menu.tscn\n", true);
    try std.testing.expectEqualStrings("screens/menu.tscn", renames.follow("ui/menu.tscn").?);
    try addStatusLines(arena, &renames, "R100\tui/menu.tscn\tnew/menu.tscn\n", false);
    try std.testing.expectEqualStrings("new/menu.tscn", renames.follow("ui/menu.tscn").?);
}
