# Monorepo Architecture

## Goals

1. **Single-workspace context for AI agents**: Agents can discover every project, its local conventions, and its dependencies without guessing.
2. **Low-ceremony polyglot support**: Use each ecosystem's native workspace manager (`pnpm`, `uv`, `Cargo`, `go.work`) behind a thin, uniform `justfile` interface.
3. **Safe multi-project evolution**: Track inter-project dependencies explicitly in `projects.json` so affected checks catch downstream regressions automatically.

## Directory Taxonomy

- **`apps/`**: Independently runnable applications (web apps, backend APIs, workers, CLIs). Apps should not be imported by other apps or packages.
- **`packages/`**: Reusable libraries shared by two or more projects (or designed to be shared). Packages may depend on other packages (acyclic DAG).
- **`tools/`**: Internal repository tooling, code generators, benchmarks, and agent utilities.

## Polyglot Workspace Coexistence

Because projects from different languages live side by side under `apps/`, `packages/`, and `tools/`:

- `pnpm-workspace.yaml` uses globs (`apps/*`, `packages/*`, `tools/*`) because `pnpm` ignores directories without a `package.json`.
- `pyproject.toml` (`[tool.uv.workspace].members`), `Cargo.toml` (`[workspace].members`), and `go.work` (`use ...`) list members **explicitly** so non-matching directories never trigger manifest errors.
- `scripts/new-project.py` updates these manifests automatically, and `scripts/sync-registry.py` validates that `projects.json` and the native workspace manifests never drift apart.

## Project Registry & Affected Graph

`projects.json` is the single source of truth for:
- Project discovery (`just list`, `PROJECTS.md`)
- Dependency graph visualization (Mermaid diagram in `PROJECTS.md`)
- Affected-project detection (`scripts/affected.py`)
- Uniform task execution (`scripts/run-project.py`)

When any file inside a project changes, `scripts/affected.py` marks that project and all of its transitive dependents as affected. When shared root workspace files or `scripts/*` change, all projects are marked affected.
