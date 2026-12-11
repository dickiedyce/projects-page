#!/usr/bin/env python3
"""One-shot schema migration: backfill [project_meta] in each repo's
.devjournal.toml with kind / icon / tech / vis.

- kind : from overrides.json (migrating it out of that file)
- icon : best real icon file found in the repo (repo-relative), else omitted
- tech : the generator's current inference, if the toml has none
- vis  : public/private/local, from the git remote + `gh api` (or 'local')

Run from anywhere; paths are derived from the GitHub folder.
"""
import json, os, re, subprocess, sys

ROOT = os.path.expanduser("~/Documents/GitHub")
PP = os.path.join(ROOT, "projects-page")
TOML = ".devjournal.toml"

def run(cmd, cwd=None):
    try:
        return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception:
        return ""

# ---- kind map (from overrides.json) ------------------------------------
ov = json.load(open(os.path.join(PP, "overrides.json")))
KIND = ov.get("kind", {})

# ---- icon candidate ranking -------------------------------------------
ICON_RE = re.compile(r"(icon|logo|appicon)", re.I)
def find_icon(repo_dir):
    """Return (repo-relative-path, is_ambiguous) for the best icon file."""
    best = None
    best_score = -1
    for dirpath, dirnames, filenames in os.walk(repo_dir):
        dirnames[:] = [d for d in dirnames if d not in (".git", "node_modules")]
        rel_dir = os.path.relpath(dirpath, repo_dir)
        if rel_dir.count(os.sep) > 3:
            continue
        for fn in filenames:
            ext = fn.lower().rsplit(".", 1)[-1] if "." in fn else ""
            if ext not in ("png", "svg"):
                continue
            if not ICON_RE.search(fn):
                continue
            low = fn.lower()
            path = os.path.join(dirpath, fn)
            rel = os.path.relpath(path, repo_dir)
            score = 0
            # prefer explicitly app-icon-ish names and larger renderable sources
            if low.startswith("appicon") or "appicon" in low: score += 5
            if low.startswith("icon") or low == "icon." + ext: score += 4
            if low.startswith("logo"): score += 3
            if "favicon" in low: score -= 2
            if "docicon" in low or "documenticon" in low: score -= 3
            if "scratch" in low or ".private" in rel: score -= 6
            # prefer svg (crisp, scalable) then larger png names
            if ext == "svg": score += 1
            if re.search(r"(256|512|1024)", low): score += 1
            if score > best_score:
                best_score = score
                best = rel
    return best

# ---- tech inference (mirrors the generator) ---------------------------
def infer_tech(repo_dir):
    out = []
    for f, label in [("go.mod","Go"),("Cargo.toml","Rust"),("build.zig","Zig"),
                     ("package.json","JavaScript"),("Package.swift","Swift"),
                     ("requirements.txt","Python"),("pyproject.toml","Python")]:
        if os.path.exists(os.path.join(repo_dir, f)):
            out.append(label)
    return out

# ---- vis classification ----------------------------------------------
def classify_vis(repo_dir):
    remote = run(["git", "remote", "get-url", "origin"], cwd=repo_dir)
    if not remote:
        return "local"
    m = re.search(r"github\.com[:/](.+?)(\.git)?$", remote)
    if not m:
        return "local"
    slug = m.group(1)
    priv = run(["gh", "api", f"repos/{slug}", "--jq", ".private"])
    if priv == "true": return "private"
    if priv == "false": return "public"
    return "local"

# ---- toml rewrite -----------------------------------------------------
def upsert_meta(path, updates):
    """Set/replace keys in the [project_meta] section. Preserves other lines."""
    lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
    # find [project_meta] section
    try:
        start = next(i for i,l in enumerate(lines) if l.strip() == "[project_meta]")
    except StopIteration:
        return False, "no [project_meta]"
    # section ends at next [header] or EOF
    end = len(lines)
    for i in range(start+1, len(lines)):
        if re.match(r"\[.*\]", lines[i].strip()):
            end = i
            break
    # existing keys in section
    existing = {}
    for i in range(start+1, end):
        m = re.match(r"\s*([a-z_]+)\s*=", lines[i])
        if m: existing[m.group(1)] = i
    # apply updates
    for key, val in updates.items():
        rendered = f'{key} = {val}\n'
        if key in existing:
            lines[existing[key]] = rendered
        else:
            lines.insert(end, rendered); end += 1
    open(path, "w", encoding="utf-8").write("".join(lines))
    return True, "ok"

def toml_str(s): return '"' + s.replace('\\','\\\\').replace('"','\\"') + '"'

# ---- main ------------------------------------------------------------
def main():
    only = set(sys.argv[1:])
    n_kind = n_icon = n_tech = n_vis = 0
    for entry in sorted(os.listdir(ROOT)):
        repo = os.path.join(ROOT, entry)
        toml = os.path.join(repo, TOML)
        if not os.path.isdir(repo) or not os.path.isfile(toml):
            continue
        if only and entry not in only:
            continue
        updates = {}
        # kind
        if entry in KIND:
            updates["kind"] = toml_str(KIND[entry]); n_kind += 1
        # icon
        icon = find_icon(repo)
        if icon:
            updates["icon"] = toml_str(icon.replace(os.sep, "/")); n_icon += 1
        # tech (only if not already present and we can infer)
        txt = open(toml, encoding="utf-8").read()
        if "tech =" not in txt:
            tech = infer_tech(repo)
            if tech:
                updates["tech"] = "[" + ", ".join(toml_str(t) for t in tech) + "]"; n_tech += 1
        # vis
        updates["vis"] = toml_str(classify_vis(repo)); n_vis += 1

        ok, msg = upsert_meta(toml, updates)
        flag = "OK " if ok else "SKIP"
        print(f"{flag} {entry:40s} kind={updates.get('kind','-'):12s} icon={updates.get('icon','(glyph)'):40s} vis={updates['vis']}")
    print(f"\nsummary: kind={n_kind} icon={n_icon} tech={n_tech} vis={n_vis}")

if __name__ == "__main__":
    main()
