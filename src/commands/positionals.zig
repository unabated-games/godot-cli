//! Positional argument tables shared by the command specs. Handlers read
//! `inv.positionals` by index; these describe the same slots for help, docs,
//! and the MCP tool schemas.

const spec = @import("../cli/spec.zig");

pub const file = [_]spec.PositionalSpec{
    .{ .name = "file", .kind = .path, .description = "Scene or resource file (.tscn or .tres)" },
};

pub const uid_file = [_]spec.PositionalSpec{
    .{ .name = "file", .kind = .path, .description = "Project file: a scene or resource (.tscn, .tres, .scn, .res), a script, or an imported asset" },
};
pub const file_optional = [_]spec.PositionalSpec{
    .{ .name = "file", .kind = .path, .required = false, .description = "Scene file to dry-run the expanded patch against" },
};
pub const files = [_]spec.PositionalSpec{
    .{ .name = "files", .kind = .path, .variadic = true, .description = "One or more scene or resource files" },
};
pub const file_and_node = [_]spec.PositionalSpec{
    file[0],
    .{ .name = "node", .description = "Node by viewport path, e.g. /root/Main/Player" },
};
pub const file_and_node_optional = [_]spec.PositionalSpec{
    file[0],
    .{ .name = "node", .required = false, .description = "Node by viewport path; omit when using --node-name" },
};
pub const file_and_resource_id = [_]spec.PositionalSpec{
    file[0],
    .{ .name = "id", .description = "Resource id as written in the file, e.g. CapsuleShape2D_abc12" },
};
/// Named for what each file is: a diff runs from `before` to `after`, so
/// "added" means in after and not in before. They were `a` and `b`, which MCP
/// still accepts; the result keeps its `_a`/`_b` keys (a is before).
pub const two_files = [_]spec.PositionalSpec{
    .{ .name = "before", .kind = .path, .description = "The scene as it was; an added node is one in after and not here", .aliases = &.{"a"} },
    .{ .name = "after", .kind = .path, .description = "The scene as it is now", .aliases = &.{"b"} },
};
/// The reference is the second positional or --reference, the same thing;
/// over MCP only the option appears, so there is one name for it. The
/// positional was called `saved`, which MCP still accepts.
pub const file_and_reference = [_]spec.PositionalSpec{
    file[0],
    .{ .name = "reference", .kind = .path, .required = false, .description = "Godot-saved file to compare against (project resave makes one); or pass --reference", .aliases = &.{"saved"}, .mcp_hidden = true },
};
pub const template = [_]spec.PositionalSpec{
    .{ .name = "template", .description = "Template id, e.g. 2d/top_down_player" },
};
pub const uid_query = [_]spec.PositionalSpec{
    .{ .name = "query", .description = "res:// path or uid:// text to look up" },
};
pub const uid_id = [_]spec.PositionalSpec{
    .{ .name = "id", .description = "Numeric UID to encode" },
};
pub const uid_text = [_]spec.PositionalSpec{
    .{ .name = "uid", .description = "uid:// text to decode" },
};
pub const autoload_names = [_]spec.PositionalSpec{
    .{ .name = "names", .variadic = true, .description = "One or more autoload names, as project autoload list gives them" },
};
pub const catalog_id = [_]spec.PositionalSpec{
    .{ .name = "id", .description = "Catalog entry id, e.g. ui/button" },
};
pub const scene_file = [_]spec.PositionalSpec{
    .{ .name = "file", .kind = .path, .description = "Scene file (.tscn)" },
};
