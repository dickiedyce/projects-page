# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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

[0.2.0]: https://github.com/dickiedyce/projects-page/releases/tag/v0.2.0
[0.1.0]: https://github.com/dickiedyce/projects-page/releases/tag/v0.1.0
