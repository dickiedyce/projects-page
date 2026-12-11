# projects-page

![Projects page — public repositories](docs/screenshot.png)

A small Zig generator that refreshes the data block of a local projects
webpage from the git repos in the parent folder (`~/Documents/GitHub/`).

The page design lives in `template.html` (committed, data-free) and is
hand-editable. The generator splices the generated JSON between two marker
comments in it to produce `index.html` — so the design is versioned while your
data stays local.

> **The tool is public; your data is not.** This repository is the generator
> and its template. The file it produces — `index.html` (all your repos,
> including private ones) — and `overrides.json` (your per-repo config) are
> **local-only and gitignored**.
They describe *your* projects, so they are never committed here.

## Run

Requires [Zig 0.17.1](https://ziglang.org/download/) and `git`.

```sh
zig build run
```

This rewrites `index.html` in place. Re-running on a clean tree produces
identical output (the generator is idempotent).

## How a project is discovered

A directory in the parent folder counts as a project if it has **both**
`.git/` and `.devjournal.toml`. Everything else is skipped.

`overrides.json` can force folders in or out:

```json
{
  "include": ["some-folder-without-git"],
  "exclude": ["dotfiles", "a-folder-that-is-not-a-project"]
}
```

`overrides.json` is your local config (it names your repos) and is gitignored.
Copy `overrides.example.json` to `overrides.json` and edit it. All authored
metadata (`description`/`status`/`tech`/`kind`/`icon`/`vis`) lives in each
repo's own `.devjournal.toml`, not here.

## Where each field comes from

| Field | Source | Fallback |
|---|---|---|
| `name` | directory name | — |
| `desc` | `.devjournal.toml` → `description` | `""` |
| `status` | toml `status` | `"poc"` |
| `stack` | toml `tech`, lowercased (`"PostgreSQL"` → `"postgres"`) | inferred from `go.mod` / `Cargo.toml` / `package.json` / `Package.swift` / … |
| `first`, `last`, `commits` | `git log` / `git rev-list --count HEAD` | `""` / `""` / `0` when a repo has no commits (the page renders these as "no commits yet") |
| `gh` | `git remote get-url origin`, normalised to a GitHub URL | `""` |
| `kind` | toml `kind` | inferred from file patterns (`Package.swift`→`macos`, `package.json`→`web`, `go.mod`→`cli`, else `util`) |
| `icon` | toml `icon` (repo-relative `.png`/`.svg` path → real project icon, copied to `docs/icons/`) | generic glyph derived from `kind` |
| `vis` | toml `vis` (cached) | GitHub visibility via `gh api repos/<owner>/<repo>`; `"local"` when there is no remote or the lookup fails (fail-safe) |

### Visibility gating

By default the page contains **only proven-public GitHub repos**. Opt in to
more with flags:

| flag | adds |
|---|---|
| `--include-private` | GitHub-private repos |
| `--include-local` | local-only repos (no GitHub remote) |

```sh
zig build run -- --include-private --include-local   # everything
```

Each project carries a `vis` field (`public` / `private` / `local`); the cards
show a matching badge and the toolbar lets you filter by it.

The `.devjournal.toml` is authored in each repo and is the single source of
truth for project metadata. `--write-back` lets the generator refresh it: it
caches an inferred `tech` when the toml has none and a stale/absent `vis`, so
future runs are exact and skip the per-repo `gh api` call. Every change it
makes is also logged to the DevJournal backlog.

## The template & splice contract

`template.html` holds the whole design and must contain these two markers
**and** a JSON script tag with `id="project-data"`:

```html
<script type="application/json" id="project-data">
<!-- BEGIN:PROJECTS -->
[ ...generated... ]
<!-- END:PROJECTS -->
</script>
```

The generator replaces only the span between the two marker comments, writing
the result to `index.html`. If a marker (or the `id="project-data"` tag) is
missing it errors with a clear message rather than guessing. The render JS
strips the marker comments with a one-line regex before `JSON.parse`, since the
comments sit inside the script text.

`index.html` is fully generated — edit `template.html` to change the design,
then re-run.

## Regenerating the README screenshot

The screenshot at the top is rendered from `template.html` plus a synthetic
sample dataset (`scripts/demo-data.json`) — generic placeholder projects,
never your real data. Regenerate it whenever the design changes:

```sh
./scripts/screenshot.sh
```

This writes `docs/screenshot.png`. Run it as part of a release so the README
always matches the current design.

## Licence

MIT — see [LICENSE](LICENSE).
