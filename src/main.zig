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
    tomlPath: []const u8, // absolute path to the project's .devjournal.toml
    techRaw: []const []const u8, // toml `tech` labels as authored ([] = inferred)
    visRaw: []const u8, // toml `vis` string as authored ("" = absent)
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
    iconFile: []const u8, // repo-relative source path to a real icon file, "" if none
    iconOut: []const u8, // output filename in docs/icons/ (e.g. "my-app.svg"), "" if none
};

const Overrides = struct {
    include: [][]const u8,
    exclude: [][]const u8,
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
    kind: []const u8 = "",
    icon: []const u8 = "",
    vis: []const u8 = "",
    repo: []const u8 = "",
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
        } else if (eql(key, "kind")) {
            meta.kind = unquote(alloc, val);
        } else if (eql(key, "icon")) {
            meta.icon = unquote(alloc, val);
        } else if (eql(key, "vis")) {
            meta.vis = unquote(alloc, val);
        } else if (eql(key, "tech")) {
            const open = std.mem.indexOfScalar(u8, val, '[') orelse continue;
            const close = std.mem.lastIndexOfScalar(u8, val, ']') orelse continue;
            const inner = val[open + 1 .. close];
            var elems = std.mem.splitScalar(u8, inner, ',');
            while (elems.next()) |e| {
                const t = unquote(alloc, trim(e));
                if (t.len > 0) tech_list.append(t) catch {};
            }
        } else if (eql(key, "repo")) {
            meta.repo = unquote(alloc, val);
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
    };
    const parsed = try std.json.parseFromSlice(T, alloc, src, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();

    var ov: Overrides = .{
        .include = alloc.alloc([]const u8, parsed.value.include.len) catch &.{},
        .exclude = alloc.alloc([]const u8, parsed.value.exclude.len) catch &.{},
    };
    for (parsed.value.include, 0..) |v, i| ov.include[i] = v;
    for (parsed.value.exclude, 0..) |v, i| ov.exclude[i] = v;
    return ov;
}

fn emptyOverrides(alloc: Allocator) Overrides {
    return .{
        .include = alloc.alloc([]const u8, 0) catch &.{},
        .exclude = alloc.alloc([]const u8, 0) catch &.{},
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
        try w.writeAll(",\"iconFile\":");
        try jsonString(w, p.iconOut);
        try w.writeAll("}");
        if (idx + 1 < projects.len) try w.writeAll(",");
        try w.writeAll("\n");
    }
    try w.writeAll("]");
    return try alloc.dupe(u8, aw.written());
}

// ---------------------------------------------------------------------------
// Splice generated data into the template's data block
// ---------------------------------------------------------------------------
fn splice(alloc: Allocator, html: []const u8, data: []const u8) ![]u8 {
    const begin_idx = indexOf(html, BEGIN_MARKER) orelse {
        std.debug.print("error: {s} not found in template.html\n", .{BEGIN_MARKER});
        return error.MissingBeginMarker;
    };
    const end_idx = indexOf(html, END_MARKER) orelse {
        std.debug.print("error: {s} not found in template.html\n", .{END_MARKER});
        return error.MissingEndMarker;
    };
    if (end_idx < begin_idx) {
        std.debug.print("error: markers out of order in index.html\n", .{});
        return error.MarkersOutOfOrder;
    }
    if (indexOf(html, DATA_TAG) == null) {
        std.debug.print("error: {s} not found in template.html\n", .{DATA_TAG});
        return error.MissingDataTag;
    }

    const head = html[0 .. begin_idx + BEGIN_MARKER.len];
    const tail = html[end_idx..];
    return std.fmt.allocPrint(alloc, "{s}\n{s}\n{s}", .{ head, data, tail });
}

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
    // vis: cached in the toml; fall back to a network classification.
    const vis = visFromStr(meta.vis) orelse classify(alloc, io, gh);

    // kind: toml is authoritative (hard cutover); file-pattern inference as fallback.
    const kind = if (meta.kind.len > 0) meta.kind else inferKind(alloc, io, full);
    // icon: a real repo-relative icon file wins; otherwise a glyph derived from kind.
    const iconFile = meta.icon;
    const icon = if (iconFile.len > 0) "file" else iconForKind(kind);
    const iconOut = if (iconFile.len > 0)
        std.fmt.allocPrint(alloc, "{s}{s}", .{ name, std.fs.path.extension(iconFile) }) catch ""
    else
        "";

    return Project{
        .name = name,
        .tomlPath = toml_path,
        .techRaw = meta.tech,
        .visRaw = meta.vis,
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
        .iconFile = iconFile,
        .iconOut = iconOut,
    };
}

// Copy each project's real icon file into <page_dir>/docs/icons/<name>.<ext>
// so the generated page can reference it locally. Returns the number copied.
// Copy each project's real icon file into <page_dir>/docs/icons/<name>.<ext>
// so the generated page can reference it locally. Returns the number copied.
fn copyIcons(alloc: Allocator, io: std.Io, root: []const u8, page_dir: []const u8, projects: []const Project) !usize {
    const icons_dir = pathJoin(alloc, &.{ page_dir, "docs", "icons" });

    var cwd = std.Io.Dir.cwd();
    // create the nested docs/icons directory (ignore if it already exists)
    cwd.createDirPath(io, icons_dir) catch {};

    var out_dir = std.Io.Dir.openDirAbsolute(io, icons_dir, .{}) catch return 0;
    defer out_dir.close(io);

    var n: usize = 0;
    for (projects) |p| {
        if (p.iconFile.len == 0) continue;
        const src_path = pathJoin(alloc, &.{ root, p.name, p.iconFile });
        const bytes = readFileAllocQuiet(alloc, io, src_path);
        if (bytes.len == 0) continue;
        const ext = std.fs.path.extension(p.iconFile);
        const out_name = std.fmt.allocPrint(alloc, "{s}{s}", .{ p.name, ext }) catch continue;
        out_dir.writeFile(io, .{ .sub_path = out_name, .data = bytes }) catch continue;
        n += 1;
    }
    return n;
}

// ---------------------------------------------------------------------------
// git
// ---------------------------------------------------------------------------
fn runGit(alloc: Allocator, io: std.Io, cwd: []const u8, argv: []const []const u8) ![]const u8 {
    var full_argv = std.array_list.Managed([]const u8).init(alloc);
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

/// Parse a cached `vis` string from the toml. Returns null if absent/unrecognised.
fn visFromStr(s: []const u8) ?Visibility {
    if (eql(s, "public")) return .pub_;
    if (eql(s, "private")) return .private_;
    if (eql(s, "local")) return .local_;
    return null;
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
// .devjournal.toml write-back (authoritative schema edits + backlog logging)
// ---------------------------------------------------------------------------
const KEY_ORDER = [_][]const u8{ "description", "repo", "tech", "status", "kind", "icon", "vis" };

fn tomlStr(alloc: Allocator, v: []const u8) []const u8 {
    return std.fmt.allocPrint(alloc, "\"{s}\"", .{v}) catch "\"\"";
}

fn renderTech(alloc: Allocator, tech: []const []const u8) []const u8 {
    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    const w = &aw.writer;
    w.writeAll("[") catch return "[]";
    for (tech, 0..) |t, i| {
        if (i > 0) w.writeAll(", ") catch return "[]";
        w.print("\"{s}\"", .{t}) catch return "[]";
    }
    w.writeAll("]") catch return "[]";
    return alloc.dupe(u8, aw.written()) catch "[]";
}

/// Render the canonical `[project_meta]` section from key→value pairs.
/// Fixed key order keeps the file tidy and diffs stable.
fn renderMetaSection(alloc: Allocator, map: *std.StringHashMapUnmanaged([]const u8)) []const u8 {
    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    const w = &aw.writer;
    w.writeAll("[project_meta]\n") catch return "[project_meta]\n";
    for (KEY_ORDER) |k| {
        const v = map.get(k) orelse continue;
        w.print("{s} = {s}\n", .{ k, v }) catch continue;
    }
    return alloc.dupe(u8, aw.written()) catch "[project_meta]\n";
}

/// Set/replace `key = value` in a toml's `[project_meta]` section, preserving
/// everything outside it. Returns the full new toml text.
fn upsertMetaKey(alloc: Allocator, src: []const u8, key: []const u8, value: []const u8) []const u8 {
    var map = std.StringHashMapUnmanaged([]const u8).empty;
    parseTomlMetaInto(alloc, src, &map);
    map.put(alloc, key, value) catch return src;
    const section = renderMetaSection(alloc, &map);

    // Find the existing [project_meta] section span.
    var section_start: ?usize = null;
    var section_end: usize = src.len;
    var pos: usize = 0;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw_line| {
        const line = trim(raw_line);
        if (line.len > 0 and line[0] == '[') {
            if (section_start != null and !eql(line, "[project_meta]")) {
                section_end = pos;
                break;
            }
            if (eql(line, "[project_meta]")) section_start = pos;
        }
        pos += raw_line.len + 1; // +1 for the newline
    }

    if (section_start) |s| {
        return std.fmt.allocPrint(alloc, "{s}{s}{s}", .{ src[0..s], section, src[section_end..] }) catch src;
    }
    // No section yet: append one.
    const sep: []const u8 = if (src.len > 0 and src[src.len - 1] == '\n') "\n" else "\n\n";
    return std.fmt.allocPrint(alloc, "{s}{s}{s}", .{ src, sep, section }) catch src;
}

/// Parse `[project_meta]` into a key→rendered-value map (values keep their
/// toml syntax: quoted strings, inline arrays).
fn parseTomlMetaInto(alloc: Allocator, src: []const u8, map: *std.StringHashMapUnmanaged([]const u8)) void {
    var in_section = false;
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
        const key = alloc.dupe(u8, trim(line[0..eq])) catch continue;
        const val = alloc.dupe(u8, trim(line[eq + 1 ..])) catch continue;
        map.put(alloc, key, val) catch {};
    }
}

/// Write a fresh `vis` value into the toml (so future runs skip the gh API),
/// then log the change to the DevJournal backlog as the schema policy requires.
fn writeBackVis(alloc: Allocator, io: std.Io, p: Project, new_vis: Visibility) void {
    const vis = visStr(new_vis);
    const old_src = readFileAllocQuiet(alloc, io, p.tomlPath);
    if (old_src.len == 0) return;
    const new_src = upsertMetaKey(alloc, old_src, "vis", tomlStr(alloc, vis));
    if (eql(new_src, old_src)) return;

    writeFileAbsolute(io, p.tomlPath, new_src);

    std.debug.print("write-back: {s} vis -> {s}\n", .{ p.name, vis });
    logBacklogItem(alloc, io, std.fmt.allocPrint(
        alloc,
        "projects-page --write-back: cached vis=\"{s}\" in {s}/.devjournal.toml (was stale/absent)",
        .{ vis, p.name },
    ) catch return);
}

/// Append an item to the DevJournal backlog in the cwd project's journal
/// (same as `devjournal backlog add`), so schema edits stay visible there.
fn logBacklogItem(alloc: Allocator, io: std.Io, text: []const u8) void {
    const cfg_src = readFileAllocQuiet(alloc, io, ".devjournal.toml");
    const meta = parseTomlMeta(alloc, cfg_src);
    _ = meta;
    const journal = journalPathFromToml(alloc, cfg_src);
    const path = pathJoin(alloc, &.{ journal, "backlog.md" });
    const old = readFileAllocQuiet(alloc, io, path);
    if (old.len == 0) return; // no backlog to append to

    const stamp = dateStamp(alloc, io);
    const line = std.fmt.allocPrint(alloc, "- [ ] [{s}] {s}", .{ stamp, text }) catch return;
    const new = std.fmt.allocPrint(alloc, "{s}{s}\n", .{ old, line }) catch return;

    writeFileAbsolute(io, path, new);
}

/// Write `data` to an absolute `path` (silently ignores failures).
fn writeFileAbsolute(io: std.Io, path: []const u8, data: []const u8) void {
    const dir_path = std.fs.path.dirname(path) orelse ".";
    var dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch std.Io.Dir.cwd();
    defer dir.close(io);
    const base = std.fs.path.basename(path);
    dir.writeFile(io, .{ .sub_path = base, .data = data }) catch {};
}

/// Read the `journal = "..."` value from a devjournal toml (cwd-relative or absolute).
fn journalPathFromToml(alloc: Allocator, src: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw_line| {
        const line = trim(raw_line);
        if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (eql(trim(line[0..eq]), "journal")) return unquote(alloc, trim(line[eq + 1 ..]));
    }
    return "";
}

/// Today's date as YYYYMMDD-local (matches devjournal's backlog item IDs).
fn dateStamp(alloc: Allocator, io: std.Io) []const u8 {
    const epoch: u64 = @intCast(@max(std.Io.Timestamp.now(io, .real).toSeconds(), 0));
    const epoch_day = epoch / 86400;
    // Civil-from-days (Howard Hinnant's algorithm). The stamp is only an
    // item ID, so the UTC day is fine — devjournal accepts it.
    var z: i64 = @as(i64, @intCast(epoch_day)) + 719468;
    const era = @divFloor(z, 146097);
    z -= era * 146097;
    const doy = @divFloor((z - @divFloor(z, 1460) + @divFloor(z, 36524) - @divFloor(z, 146096)), 365);
    const y = doy + era * 400;
    const doy2 = z - (365 * doy + @divFloor(doy, 4) - @divFloor(doy, 100));
    const mp = @divFloor(5 * doy2 + 2, 153);
    const d = doy2 - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const yy = if (m <= 2) y + 1 else y;
    return std.fmt.allocPrint(alloc, "{d:0>4}{d:0>2}{d:0>2}", .{ yy, m, d }) catch "00000000";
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

        const p = try buildProject(alloc, io, root, name);

        // --write-back: make the toml authoritative for `tech` (cache the
        // inferred stack when the toml has none) and `vis` (cache a stale or
        // absent visibility so future runs skip the gh API). Each edit is
        // logged to the DevJournal backlog.
        if (write_back) {
            if (p.stack.len > 0 and p.techRaw.len == 0) {
                const rendered = renderTech(alloc, p.stack);
                writeBackKey(alloc, io, p, "tech", rendered);
            }
            if (visFromStr(p.visRaw) == null and p.vis != .local_) {
                writeBackVis(alloc, io, p, p.vis);
            }
        }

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

    // ---- build index.html from template.html + generated data ----
    const page_dir = pathJoin(alloc, &.{ cwd });
    const template_path = pathJoin(alloc, &.{ page_dir, "template.html" });
    const template = readFileAllocQuiet(alloc, io, template_path);
    if (template.len == 0) {
        std.debug.print("error: template.html not found or empty at {s}\n", .{template_path});
        return error.MissingTemplate;
    }

    const out = try splice(alloc, template, data);

    var out_dir = std.Io.Dir.openDirAbsolute(io, page_dir, .{}) catch |err| {
        std.debug.print("error: could not open {s}: {t}\n", .{ page_dir, err });
        return err;
    };
    defer out_dir.close(io);
    try out_dir.writeFile(io, .{ .sub_path = "index.html", .data = out });

    const n_icons = try copyIcons(alloc, io, root, page_dir, projects.items);

    std.debug.print("projects-page: wrote {d} projects to index.html", .{projects.items.len});
    if (n_icons > 0) std.debug.print(" ({d} icons)", .{n_icons});
    if (!include_private or !include_local) {
        std.debug.print(" (hidden: private={s} local={s})", .{
            if (include_private) "shown" else "hidden",
            if (include_local) "shown" else "hidden",
        });
    }
    std.debug.print("\n", .{});
}

/// Generic toml key write-back (same edit + backlog log as writeBackVis).
fn writeBackKey(alloc: Allocator, io: std.Io, p: Project, key: []const u8, value: []const u8) void {
    const old_src = readFileAllocQuiet(alloc, io, p.tomlPath);
    if (old_src.len == 0) return;
    const new_src = upsertMetaKey(alloc, old_src, key, value);
    if (eql(new_src, old_src)) return;

    writeFileAbsolute(io, p.tomlPath, new_src);

    std.debug.print("write-back: {s} {s} -> {s}\n", .{ p.name, key, value });
    logBacklogItem(alloc, io, std.fmt.allocPrint(
        alloc,
        "projects-page --write-back: cached {s}={s} in {s}/.devjournal.toml (was stale/absent)",
        .{ key, value, p.name },
    ) catch return);
}
