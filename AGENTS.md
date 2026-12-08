# AGENTS.md — ai-monorepo Operating Manual

This repository (`ai-monorepo`) is a polyglot monorepo designed so AI coding agents can work across multiple independent and interconnected projects with shared context, an explicit dependency graph, and atomic multi-project edits.

## Quick Orientation (Read First)

1. Read [`PROJECTS.md`](PROJECTS.md) or [`projects.json`](projects.json) to see every registered project, its stack, and its `depends_on` edges.
2. Before modifying any project, read that project's local `<category>/<name>/AGENTS.md`.
3. Reusable workflows live in `.agents/skills/`:
   - `.agents/skills/new-project/SKILL.md` — creating and registering a new project.
   - `.agents/skills/affected-checks/SKILL.md` — checking modified projects and downstream consumers.
   - `.agents/skills/cross-project-change/SKILL.md` — coordinating atomic multi-project edits.

## Repository Layout

```text
apps/       Deployable apps, services, web frontends, and CLIs
automation/ Endpoint & RMM automation scripts grouped by OS (macos/, windows/, linux/, cross-platform/)
packages/   Shared libraries reusable across multiple projects
tools/      Internal repo scripts, code generators, and agent utilities
templates/  Starter templates for ts, py, rust, go, sh, ps1, and per-project AGENTS.md
scripts/    Monorepo bootstrap, scaffolding, registry sync, and affected checks
docs/       Architecture notes, schemas, and ADRs (docs/decisions/)
.agents/    Cloud environment bootstrap (environment.json) and reusable skills
```

## Supported Stacks & Native Workspaces

| Stack | Key | Toolchain | Root Workspace Manifest | Registration Mode |
| --- | --- | --- | --- | --- |
| TypeScript / Node.js | `ts` | Node 22 + `pnpm` | `package.json`, `pnpm-workspace.yaml` | Auto-discovered (`apps/*`, `packages/*`, `tools/*`, `automation/*/*`) |
| Python | `py` | Python 3.12 + `uv` | `pyproject.toml` | Explicit list in `[tool.uv.workspace].members` |
| Rust | `rust` | `cargo` / `rustc` | `Cargo.toml` | Explicit list in `[workspace].members` |
| Go | `go` | `go` 1.24+ | `go.work` | Explicit `use` entries via `go work use` |
| Shell / Bash | `sh` | `bash` (`bash -n`, `shellcheck`, `bats`) | None (registry-managed) | Explicit entry in `projects.json` |
| PowerShell | `ps1` | PowerShell 5.1/7+ (`pwsh`, Pester) | None (registry-managed) | Explicit entry in `projects.json` |

> **Important**: `pyproject.toml` and `Cargo.toml` list members explicitly so non-matching polyglot directories never break `uv` or `cargo`. Always use `just new` to create projects so workspace registration and `projects.json` stay in sync.

## Unified Commands (`just`)

Run from repository root:

- `just` — list all available commands
- `just setup` — idempotently bootstrap tools, workspace dependencies, and registry checks
- `just doctor` — verify all toolchains and registry consistency
- `just list` — list registered projects
- `just new <apps|packages|tools|automation/macos|automation/windows|automation/linux|automation/cross-platform> <name> <ts|py|rust|go|sh|ps1> "Description"` — scaffold and register a new project
- `just sync-registry` — validate `projects.json` and regenerate `PROJECTS.md`
- `just affected [base]` — list changed projects and transitive downstream dependents
- `just check-affected [base]` — run registry check + lint + tests for affected projects
- `just project-check <name>` — run lint + tests for a single project
- `just check` — run registry check + lint + tests across the entire monorepo

## Non-Negotiable Conventions

1. **Every project must be registered** in `projects.json` and have a local `AGENTS.md`. Keep `PROJECTS.md` synced via `just sync-registry` (never edit `PROJECTS.md` by hand).
2. **Keep `depends_on` accurate**: Whenever project A imports project B from this monorepo, declare B in A's `depends_on` list in `projects.json` AND in A's native package manifest. Dependency graphs must remain acyclic (enforced by `scripts/sync-registry.py`).
3. **Atomic cross-project edits**: If you change a shared package's public interface, update all downstream consumers in the same branch/commit.
4. **Verify before finishing**: Run `just check-affected` (or `just check` if root configs changed) before committing or opening a PR.
5. **No secrets in git**: Never commit `.env` files, tokens, API keys, or credentials. Document required env vars in `.env.example` and the project's `AGENTS.md`.
6. **Respect boundaries**: Avoid adding cross-project relative file imports (`../../apps/...`) that bypass native package manifests. Shared code belongs in `packages/`.
