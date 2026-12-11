# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - 2026-12-11

### Added
- **Schema-driven project metadata.** `kind`, `icon`, `tech`, and `vis` now live
  in each repo's `.devjournal.toml` `[project_meta]` block (authoritative),
  replacing the per-repo `overrides.json` maps.
- **Real project icons.** `icon = "<repo-relative .png/.svg path>"` renders the
  project's actual icon (copied to `docs/icons/` at generate time), falling
  back to the generic glyph derived from `kind` when absent.
- **Cached `vis`** (`public`/`private`/`local`) in the toml avoids a `gh api`
  call per repo per run.
- `scripts/migrate-schema.py` one-shot backfills the schema across all repos.

### Changed
- Generator reads `kind`/`icon`/`tech`/`vis` from the toml (hard cutover);
  `overrides.json` now holds only `include`/`exclude`.
- `docs/icons/` (real project icons) is generated and gitignored — never
  committed, since it carries private-project branding.
- `.devjournal.toml` is gitignored (it holds machine-local vault paths) —
  matching the convention in most other projects; the generator reads it at
  runtime but it is not committed.

## [0.2.2] - 2026-12-11

### Added
- README screenshot of the projects page (public-only mode), rendered from the
  template plus a synthetic sample dataset (`scripts/demo-data.json`) so no
  real project data appears.
- `scripts/screenshot.sh` regenerates the screenshot; wired into the release
  flow (step 5b) so it refreshes every release.

### Changed
- Template subtitle is now generic and shows a live generated date instead of
  a hardcoded username and date.

## [0.2.1] - 2026-12-10

### Added
- **Template/data split.** The page design now lives in a committed
  `template.html` (data-free); the generator splices data into it to produce
  the gitignored `index.html`. Design is versioned; generated data stays local.
- Template carries the card **visibility badges** (lock / unlock / local glyph,
  with private tinted red) and the **visibility filter** in the toolbar
  (public / private / local chips).

### Changed
- Generator builds `index.html` from `template.html` instead of splicing into
  the previous output; removed the embedded skeleton fallback in favour of the
  committed template.

## [0.2.0] - 2026-12-10

### Added
- Visibility gating so private repos are never published by accident. The
  default run now emits **only proven-public GitHub repos**.
- `--include-private` — also include GitHub-private repos.
- `--include-local` — also include local-only repos (no GitHub remote).
- Each project now carries a `vis` field (`public` / `private` / `local`), read
  from GitHub's own visibility flag via `gh api` (fail-safe: unknown ⇒ local).
- Card headers show a visibility badge next to the status chip — unlock glyph
  for public, lock glyph for private, a local-drive glyph for local-only.

## [0.1.0] - 2026-12-10

### Added
- Initial release: a Zig 0.17.1 generator that refreshes the data block of a
  local projects webpage from the git repos in the parent folder.
- Splices a JSON array between `<!-- BEGIN:PROJECTS -->` markers in `index.html`,
  leaving the CSS and rendering JS untouched.
- Field truth hierarchy: `.devjournal.toml` (desc/status/tech) + git facts
  (dates/commits/remote) + `overrides.json` (kind/icon/include/exclude).
- Falls back to a minimal working skeleton when `index.html` is missing; clear
  errors when the splice markers or `id="project-data"` are absent.
- Idempotent output: re-running on a clean tree produces byte-identical results.
- Emits empty `first`/`last` for repos with no commits (rendered as
  "no commits yet" / "unborn" rather than a fake epoch date).

[0.3.0]: https://github.com/dickiedyce/projects-page/releases/tag/v0.3.0
[0.2.2]: https://github.com/dickiedyce/projects-page/releases/tag/v0.2.2
[0.2.1]: https://github.com/dickiedyce/projects-page/releases/tag/v0.2.1
[0.2.0]: https://github.com/dickiedyce/projects-page/releases/tag/v0.2.0
[0.1.0]: https://github.com/dickiedyce/projects-page/releases/tag/v0.1.0
