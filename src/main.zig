const std = @import("std");
const process = std.process;
const Allocator = std.mem.Allocator;

// ---------------------------------------------------------------------------
// Marker contract
// ---------------------------------------------------------------------------
const BEGIN_MARKER = "<!-- BEGIN:PROJECTS -->";
const END_MARKER = "<!-- END:PROJECTS -->";
const DATA_TAG = "id=\"project-data\"";

// ---------------------------------------------------------------------------
// Data model
// ---------------------------------------------------------------------------
const Project = struct {
    name: []const u8,
    kind: []const u8,
    icon: []const u8,
    status: []const u8,
    desc: []const u8,
    stack: []const []const u8,
    first: []const u8,
    last: []const u8,
    commits: i64,
    gh: []const u8,
    vis: Visibility,
};

const Overrides = struct {
    include: [][]const u8,
    exclude: [][]const u8,
    kind: std.StringHashMap([]const u8),
    icon: std.StringHashMap([]const u8),
};

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------
fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn indexOf(haystack: []const u8, needle: []const u8) ?usize {
    return std.mem.indexOf(u8, haystack, needle);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Read a small file at `path` (absolute). Returns "" on any failure.
fn readFileAllocQuiet(alloc: Allocator, io: std.Io, path: []const u8) []const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(64 * 1024 * 1024)) catch "";
}

fn pathJoin(alloc: Allocator, parts: []const []const u8) []const u8 {
    return std.fs.path.join(alloc, parts) catch "";
}

/// Return true if `path` exists and is a directory.
fn dirExists(io: std.Io, path: []const u8) bool {
    var d = std.Io.Dir.openDirAbsolute(io, path, .{}) catch return false;
    d.close(io);
    return true;
}

/// Return true if `path` exists and is readable (treated as a file).
fn fileExists(alloc: Allocator, io: std.Io, path: []const u8) bool {
    const src = readFileAllocQuiet(alloc, io, path);
    return src.len > 0;
}

// ---------------------------------------------------------------------------
// Scoped TOML scanner: only reads the `[project_meta]` section.
// This is intentionally not a general TOML parser.
// ---------------------------------------------------------------------------
const TomlMeta = struct {
    description: []const u8 = "",
    status: []const u8 = "",
    tech: []const []const u8 = &.{},
};

fn unquote(alloc: Allocator, v: []const u8) []const u8 {
    if (v.len >= 2 and v[0] == '"' and v[v.len - 1] == '"') {
        return alloc.dupe(u8, v[1 .. v.len - 1]) catch v;
    }
    return alloc.dupe(u8, v) catch v;
}

fn parseTomlMeta(alloc: Allocator, src: []const u8) TomlMeta {
    var meta: TomlMeta = .{};
    var in_section = false;
    var tech_list = std.array_list.Managed([]const u8).init(alloc);

    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw_line| {
        const line = trim(raw_line);
        if (line.len == 0) continue;

        if (line[0] == '[') {
            in_section = eql(line, "[project_meta]");
            continue;
        }
        if (!in_section) continue;

        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = trim(line[0..eq]);
        const val = trim(line[eq + 1 ..]);

        if (eql(key, "description")) {
            meta.description = unquote(alloc, val);
        } else if (eql(key, "status")) {
            meta.status = unquote(alloc, val);
        } else if (eql(key, "tech")) {
            const open = std.mem.indexOfScalar(u8, val, '[') orelse continue;
            const close = std.mem.lastIndexOfScalar(u8, val, ']') orelse continue;
            const inner = val[open + 1 .. close];
            var elems = std.mem.splitScalar(u8, inner, ',');
            while (elems.next()) |e| {
                const t = unquote(alloc, trim(e));
                if (t.len > 0) tech_list.append(t) catch {};
            }
        }
    }
    meta.tech = tech_list.toOwnedSlice() catch &.{};
    return meta;
}

// ---------------------------------------------------------------------------
// Tech label -> lowercase slug (the page's TECH keys are lowercase).
// ---------------------------------------------------------------------------
fn techSlug(alloc: Allocator, label: []const u8) []const u8 {
    const Aliases = [_]struct { from: []const u8, to: []const u8 }{
        .{ .from = "postgresql", .to = "postgres" },
        .{ .from = "postgressql", .to = "postgres" },
        .{ .from = "node.js", .to = "node" },
        .{ .from = "nodejs", .to = "node" },
    };
    var lower_buf: [64]u8 = undefined;
    const lower = std.ascii.lowerString(&lower_buf, label);
    for (Aliases) |a| {
        if (eql(lower, a.from)) return alloc.dupe(u8, a.to) catch a.to;
    }
    return alloc.dupe(u8, lower) catch lower;
}

// ---------------------------------------------------------------------------
// overrides.json
// ---------------------------------------------------------------------------
fn parseOverrides(alloc: Allocator, src: []const u8) !Overrides {
    const T = struct {
        include: []const []const u8 = &.{},
        exclude: []const []const u8 = &.{},
        kind: ?std.json.Value = null,
        icon: ?std.json.Value = null,
    };
    const parsed = try std.json.parseFromSlice(T, alloc, src, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    var ov: Overrides = .{
        .include = alloc.alloc([]const u8, parsed.value.include.len) catch &.{},
        .exclude = alloc.alloc([]const u8, parsed.value.exclude.len) catch &.{},
        .kind = std.StringHashMap([]const u8).init(alloc),
        .icon = std.StringHashMap([]const u8).init(alloc),
    };
    for (parsed.value.include, 0..) |v, i| ov.include[i] = v;
    for (parsed.value.exclude, 0..) |v, i| ov.exclude[i] = v;

    if (parsed.value.kind) |kv| {
        if (kv == .object) {
            var it = kv.object.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* == .string) try ov.kind.put(e.key_ptr.*, e.value_ptr.*.string);
            }
        }
    }
    if (parsed.value.icon) |iv| {
        if (iv == .object) {
            var it = iv.object.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* == .string) try ov.icon.put(e.key_ptr.*, e.value_ptr.*.string);
            }
        }
    }
    return ov;
}

fn emptyOverrides(alloc: Allocator) Overrides {
    return .{
        .include = alloc.alloc([]const u8, 0) catch &.{},
        .exclude = alloc.alloc([]const u8, 0) catch &.{},
        .kind = std.StringHashMap([]const u8).init(alloc),
        .icon = std.StringHashMap([]const u8).init(alloc),
    };
}

// ---------------------------------------------------------------------------
// JSON emit
// ---------------------------------------------------------------------------
fn jsonString(w: *std.Io.Writer, s: []const u8) !void {
    try std.json.Stringify.encodeJsonString(s, .{}, w);
}

fn emitProjects(alloc: Allocator, projects: []const Project) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("[\n");
    for (projects, 0..) |p, idx| {
        try w.writeAll("{\"name\":");
        try jsonString(w, p.name);
        try w.writeAll(",\"kind\":");
        try jsonString(w, p.kind);
        try w.writeAll(",\"icon\":");
        try jsonString(w, p.icon);
        try w.writeAll(",\"status\":");
        try jsonString(w, p.status);
        try w.writeAll(",\"desc\":");
        try jsonString(w, p.desc);
        try w.writeAll(",\"stack\":[");
        for (p.stack, 0..) |s, i| {
            if (i > 0) try w.writeAll(",");
            try jsonString(w, s);
        }
        try w.writeAll("],\"first\":");
        try jsonString(w, p.first);
        try w.writeAll(",\"last\":");
        try jsonString(w, p.last);
        try w.print(",\"commits\":{d}", .{p.commits});
        try w.writeAll(",\"gh\":");
        try jsonString(w, p.gh);
        try w.writeAll(",\"vis\":");
        try jsonString(w, visStr(p.vis));
        try w.writeAll("}");
        if (idx + 1 < projects.len) try w.writeAll(",");
        try w.writeAll("\n");
    }
    try w.writeAll("]");
    return try alloc.dupe(u8, aw.written());
}

// ---------------------------------------------------------------------------
// Splice into index.html
// ---------------------------------------------------------------------------
fn splice(alloc: Allocator, html: []const u8, data: []const u8) ![]u8 {
    const begin_idx = indexOf(html, BEGIN_MARKER) orelse {
        std.debug.print("error: {s} not found in index.html\n", .{BEGIN_MARKER});
        return error.MissingBeginMarker;
    };
    const end_idx = indexOf(html, END_MARKER) orelse {
        std.debug.print("error: {s} not found in index.html\n", .{END_MARKER});
        return error.MissingEndMarker;
    };
    if (end_idx < begin_idx) {
        std.debug.print("error: markers out of order in index.html\n", .{});
        return error.MarkersOutOfOrder;
    }
    if (indexOf(html, DATA_TAG) == null) {
        std.debug.print("error: {s} not found in index.html\n", .{DATA_TAG});
        return error.MissingDataTag;
    }

    const head = html[0 .. begin_idx + BEGIN_MARKER.len];
    const tail = html[end_idx..];
    return std.fmt.allocPrint(alloc, "{s}\n{s}\n{s}", .{ head, data, tail });
}

// ---------------------------------------------------------------------------
// Skeleton (written only when index.html is missing)
// ---------------------------------------------------------------------------
const SKELETON =
    \\<!DOCTYPE html>
    \\<html lang="en">
    \\<head>
    \\<meta charset="utf-8">
    \\<meta name="viewport" content="width=device-width, initial-scale=1">
    \\<title>Projects</title>
    \\<style>
    \\  body { font-family: system-ui, sans-serif; margin: 2rem; }
    \\  .grid { display: grid; gap: 1rem; }
    \\</style>
    \\</head>
    \\<body>
    \\<h1>Projects</h1>
    \\<div class="grid" id="grid"></div>
    \\<script type="application/json" id="project-data">
    \\<!-- BEGIN:PROJECTS -->
    \\[]
    \\<!-- END:PROJECTS -->
    \\</script>
    \\<script>
    \\(() => {
    \\  const projects = JSON.parse(
    \\    document.getElementById("project-data").textContent
    \\      .replace(/<!-- (BEGIN|END):PROJECTS -->/g, "")
    \\  );
    \\  const grid = document.getElementById("grid");
    \\  projects.forEach(p => {
    \\    const el = document.createElement("div");
    \\    el.textContent = (p.name || "") + " — " + (p.desc || "");
    \\    grid.appendChild(el);
    \\  });
    \\})();
    \\</script>
    \\</body>
    \\</html>
    \\
;

// ---------------------------------------------------------------------------
// Project construction
// ---------------------------------------------------------------------------
fn normalizeGh(alloc: Allocator, remote: []const u8) []const u8 {
    if (remote.len == 0) return "";
    if (indexOf(remote, "github.com") == null) return "";
    var s = remote;
    if (std.mem.startsWith(u8, s, "git@github.com:")) {
        s = pathJoin(alloc, &.{ "https://github.com", s["git@github.com:".len..] });
    }
    if (std.mem.endsWith(u8, s, ".git")) s = s[0 .. s.len - 4];
    return alloc.dupe(u8, s) catch s;
}

fn inferStack(alloc: Allocator, io: std.Io, full: []const u8) []const []const u8 {
    var list = std.array_list.Managed([]const u8).init(alloc);
    const candidates = [_]struct { file: []const u8, slug: []const u8 }{
        .{ .file = "go.mod", .slug = "go" },
        .{ .file = "Cargo.toml", .slug = "rust" },
        .{ .file = "build.zig", .slug = "zig" },
        .{ .file = "package.json", .slug = "javascript" },
        .{ .file = "Package.swift", .slug = "swift" },
        .{ .file = "requirements.txt", .slug = "python" },
        .{ .file = "pyproject.toml", .slug = "python" },
    };
    for (candidates) |c| {
        const p = pathJoin(alloc, &.{ full, c.file });
        if (fileExists(alloc, io, p)) list.append(c.slug) catch {};
    }
    return list.toOwnedSlice() catch &.{};
}

fn inferKind(alloc: Allocator, io: std.Io, full: []const u8) []const u8 {
    const Mac = pathJoin(alloc, &.{ full, "Package.swift" });
    if (fileExists(alloc, io, Mac)) return alloc.dupe(u8, "macos") catch "macos";
    const Pkg = pathJoin(alloc, &.{ full, "package.json" });
    if (fileExists(alloc, io, Pkg)) return alloc.dupe(u8, "web") catch "web";
    const Go = pathJoin(alloc, &.{ full, "go.mod" });
    if (fileExists(alloc, io, Go)) return alloc.dupe(u8, "cli") catch "cli";
    return alloc.dupe(u8, "util") catch "util";
}

fn iconForKind(kind: []const u8) []const u8 {
    if (eql(kind, "macos")) return "layout";
    if (eql(kind, "web")) return "globe";
    if (eql(kind, "lib")) return "db";
    if (eql(kind, "game")) return "sparkles";
    return "gear";
}

fn buildProject(
    alloc: Allocator,
    io: std.Io,
    root: []const u8,
    name: []const u8,
    overrides: *const Overrides,
) !Project {
    const full = pathJoin(alloc, &.{ root, name });

    const toml_path = pathJoin(alloc, &.{ full, ".devjournal.toml" });
    const toml_src = readFileAllocQuiet(alloc, io, toml_path);
    const meta = parseTomlMeta(alloc, toml_src);

    var stack_list = std.array_list.Managed([]const u8).init(alloc);
    if (meta.tech.len > 0) {
        for (meta.tech) |t| try stack_list.append(techSlug(alloc, t));
    } else {
        for (inferStack(alloc, io, full)) |t| try stack_list.append(t);
    }

    const first_raw = trim(try runGit(alloc, io, full, &.{ "log", "--reverse", "--format=%as", "-1" }));
    const last_raw = trim(try runGit(alloc, io, full, &.{ "log", "-1", "--format=%as" }));
    const commits_raw = trim(try runGit(alloc, io, full, &.{ "rev-list", "--count", "HEAD" }));
    const commits = std.fmt.parseInt(i64, commits_raw, 10) catch 0;

    const remote_raw = trim(try runGit(alloc, io, full, &.{ "remote", "get-url", "origin" }));
    const gh = normalizeGh(alloc, remote_raw);
    const vis = classify(alloc, io, gh);

    const kind = overrides.kind.get(name) orelse inferKind(alloc, io, full);
    const icon = overrides.icon.get(name) orelse iconForKind(kind);

    return Project{
        .name = name,
        .kind = kind,
        .icon = icon,
        .status = if (meta.status.len > 0) meta.status else "poc",
        .desc = meta.description,
        .stack = try stack_list.toOwnedSlice(),
        .first = first_raw,
        .last = last_raw,
        .commits = commits,
        .gh = gh,
        .vis = vis,
    };
}

// ---------------------------------------------------------------------------
// git
// ---------------------------------------------------------------------------
fn runGit(alloc: Allocator, io: std.Io, cwd: []const u8, argv: []const []const u8) ![]const u8 {
    var full_argv = std.array_list.Managed([]const u8).init(alloc);
    defer full_argv.deinit();
    try full_argv.append("git");
    try full_argv.append("-C");
    try full_argv.append(cwd);
    for (argv) |a| try full_argv.append(a);

    const result = process.run(alloc, io, .{
        .argv = full_argv.items,
        .stdout_limit = .limited(1024 * 1024),
    }) catch return alloc.dupe(u8, "") catch "";
    defer alloc.free(result.stderr);
    defer alloc.free(result.stdout);
    return alloc.dupe(u8, result.stdout) catch "";
}

/// Run an arbitrary command, return trimmed stdout ("" on failure).
fn runCmd(alloc: Allocator, io: std.Io, argv: []const []const u8) ![]const u8 {
    const result = process.run(alloc, io, .{
        .argv = argv,
        .stdout_limit = .limited(1024 * 1024),
    }) catch return alloc.dupe(u8, "") catch "";
    defer alloc.free(result.stderr);
    defer alloc.free(result.stdout);
    return alloc.dupe(u8, trim(result.stdout)) catch "";
}

// ---------------------------------------------------------------------------
// Visibility classification
// ---------------------------------------------------------------------------
/// A repo's visibility with respect to a public page.
///   .public  – GitHub repo, visibility=public  → safe to publish
///   .private – GitHub repo, visibility=private → unsafe
///   .local   – no GitHub remote (or lookup impossible) → unsafe unless opted in
const Visibility = enum { pub_, private_, local_ };

/// String form emitted into the JSON ("public" | "private" | "local").
fn visStr(v: Visibility) []const u8 {
    return switch (v) {
        .pub_ => "public",
        .private_ => "private",
        .local_ => "local",
    };
}

/// Classify a project by its `gh` URL (empty string ⇒ local).
/// Uses `gh api repos/<owner>/<repo> --jq .private` to read GitHub's own
/// visibility flag. Network call; returns .local_ if `gh` is missing/unauthed
/// or the lookup fails (fail-safe: not proven public).
fn classify(alloc: Allocator, io: std.Io, gh: []const u8) Visibility {
    if (gh.len == 0) return .local_;
    // gh URL is https://github.com/<owner>/<repo>
    const prefix = "https://github.com/";
    if (!std.mem.startsWith(u8, gh, prefix)) return .local_;
    const slug = gh[prefix.len..];
    if (slug.len == 0 or std.mem.indexOfScalar(u8, slug, '/') == null) return .local_;

    const api_path = std.fmt.allocPrint(alloc, "repos/{s}", .{slug}) catch return .local_;
    const out = runCmd(alloc, io, &.{ "gh", "api", api_path, "--jq", ".private" }) catch return .local_;
    if (eql(out, "true")) return .private_;
    if (eql(out, "false")) return .pub_;
    return .local_; // unknown → fail-safe
}

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------
pub fn main(init: process.Init) !void {
    const arena = init.arena;
    const alloc = arena.allocator();
    const io = init.io;

    var args_it = init.minimal.args.iterate();
    _ = args_it.skip(); // argv[0]

    var write_back = false;
    var include_private = false;
    var include_local = false;
    while (args_it.next()) |arg| {
        if (eql(arg, "--write-back")) write_back = true;
        if (eql(arg, "--include-private")) include_private = true;
        if (eql(arg, "--include-local")) include_local = true;
    }

    const cwd = process.currentPathAlloc(io, alloc) catch |err| {
        std.debug.print("error: could not determine current path: {t}\n", .{err});
        return err;
    };
    const root = std.fs.path.dirname(cwd) orelse cwd;

    // ---- overrides.json sits next to this program (i.e. in projects-page/) ----
    const overrides_path = pathJoin(alloc, &.{ cwd, "overrides.json" });
    const overrides_src = readFileAllocQuiet(alloc, io, overrides_path);
    const overrides = if (overrides_src.len > 0)
        parseOverrides(alloc, overrides_src) catch |err| blk: {
            std.debug.print("warn: could not parse overrides.json: {t}\n", .{err});
            break :blk emptyOverrides(alloc);
        }
    else
        emptyOverrides(alloc);

    // ---- discover projects in the parent folder ----
    var projects = std.array_list.Managed(Project).init(alloc);

    var parent = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch |err| {
        std.debug.print("error: could not open {s}: {t}\n", .{ root, err });
        return err;
    };
    defer parent.close(io);

    var dir_it = parent.iterate();
    while (dir_it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        const name = alloc.dupe(u8, entry.name) catch continue;

        var excluded = false;
        for (overrides.exclude) |e| {
            if (eql(e, name)) excluded = true;
        }
        if (excluded) continue;

        var included = false;
        for (overrides.include) |e| {
            if (eql(e, name)) included = true;
        }

        const full = pathJoin(alloc, &.{ root, name });
        const has_git = dirExists(io, pathJoin(alloc, &.{ full, ".git" }));
        const has_meta = blk: {
            const p = pathJoin(alloc, &.{ full, ".devjournal.toml" });
            const s = readFileAllocQuiet(alloc, io, p);
            break :blk s.len > 0;
        };
        if (!included and !(has_git and has_meta)) continue;

        const p = try buildProject(alloc, io, root, name, &overrides);

        // Visibility gate: by default only proven-public GitHub repos are
        // published. .private needs --include-private; .local (no remote)
        // needs --include-local.
        const vis = p.vis;
        const show = switch (vis) {
            .pub_ => true,
            .private_ => include_private,
            .local_ => include_local,
        };
        if (!show) continue;

        try projects.append(p);
    }

    std.mem.sort(Project, projects.items, {}, struct {
        fn lessThan(_: void, a: Project, b: Project) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);

    const data = try emitProjects(alloc, projects.items);

    // ---- splice or scaffold index.html ----
    const page_dir = pathJoin(alloc, &.{ cwd });
    const html_path = pathJoin(alloc, &.{ page_dir, "index.html" });
    const existing = readFileAllocQuiet(alloc, io, html_path);

    const out = if (existing.len == 0) blk: {
        std.debug.print("index.html missing — writing skeleton\n", .{});
        break :blk alloc.dupe(u8, SKELETON) catch unreachable;
    } else
        try splice(alloc, existing, data);

    var out_dir = std.Io.Dir.openDirAbsolute(io, page_dir, .{}) catch |err| {
        std.debug.print("error: could not open {s}: {t}\n", .{ page_dir, err });
        return err;
    };
    defer out_dir.close(io);
    try out_dir.writeFile(io, .{ .sub_path = "index.html", .data = out });

    std.debug.print("projects-page: wrote {d} projects to index.html", .{projects.items.len});
    if (!include_private or !include_local) {
        std.debug.print(" (hidden: private={s} local={s})", .{
            if (include_private) "shown" else "hidden",
            if (include_local) "shown" else "hidden",
        });
    }
    std.debug.print("\n", .{});
    if (write_back) std.debug.print("note: --write-back is not implemented yet; skipping toml edits\n", .{});
}
