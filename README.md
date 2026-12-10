# projects-page

A small Zig generator that refreshes the data block of a local projects
webpage from the git repos in the parent folder (`~/Documents/GitHub/`).

The page design lives in `index.html` and is hand-editable. The generator
**only** rewrites the JSON between two marker comments — it never touches the
CSS or the rendering JS.

> **The tool is public; your data is not.** This repository is the generator.
The files it produces — `index.html` (all your repos, including private ones)
and `overrides.json` (your per-repo config) — are **local-only and gitignored**.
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
  "exclude": ["dotfiles", "a-folder-that-is-not-a-project"],
  "kind": { "my-cli-tool": "cli" },
  "icon": { "my-mac-app": "layout" }
}
```

`overrides.json` is your local config (it names your repos) and is gitignored.
Copy `overrides.example.json` to `overrides.json` and edit it. Note that a
project's authored `description`/`status`/`tech` live in that repo's own
`.devjournal.toml`, not here.

## Where each field comes from

| Field | Source | Fallback |
|---|---|---|
| `name` | directory name | — |
| `desc` | `.devjournal.toml` → `description` | `""` |
| `status` | toml `status` | `"poc"` |
| `stack` | toml `tech`, lowercased (`"PostgreSQL"` → `"postgres"`) | inferred from `go.mod` / `Cargo.toml` / `package.json` / `Package.swift` / … |
| `first`, `last`, `commits` | `git log` / `git rev-list --count HEAD` | `""` / `""` / `0` when a repo has no commits (the page renders these as "no commits yet") |
| `gh` | `git remote get-url origin`, normalised to a GitHub URL | `""` |
| `kind` | `overrides.json` | inferred from file patterns (`Package.swift`→`macos`, `package.json`→`web`, `go.mod`→`cli`, else `util`) |
| `icon` | `overrides.json` | derived from `kind` |

The `.devjournal.toml` is **read-only** to the generator. A `--write-back`
flag is reserved for updating the toml in future; when it does, every change
it makes will also be logged to the DevJournal backlog so new projects stay
compliant.

## The splice contract

`index.html` must contain these two markers **and** a JSON script tag with
`id="project-data"`:

```html
<script type="application/json" id="project-data">
<!-- BEGIN:PROJECTS -->
[ ...generated... ]
<!-- END:PROJECTS -->
</script>
```

The generator replaces only the span between the two marker comments. If a
marker (or the `id="project-data"` tag) is missing it errors with a clear
message rather than guessing. The render JS strips the marker comments with a
one-line regex before `JSON.parse`, since the comments sit inside the script
text.

If `index.html` is missing, the generator writes a minimal working skeleton
(markers + a tiny render script) so the repo is usable from day zero.

## Licence

MIT — see [LICENSE](LICENSE).
