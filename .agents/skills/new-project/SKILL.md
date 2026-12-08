---
name: new-project
description: Scaffold and register a new project (TypeScript, Python, Rust, Go, Shell, or PowerShell) in ai-monorepo under apps/, packages/, tools/, or automation/<platform>/, keeping native workspaces, projects.json, PROJECTS.md, and per-project AGENTS.md in sync.
---
# Creating a New Project

Use this workflow whenever adding a new application, RMM automation component, shared library, or internal tool to `ai-monorepo`.

## 1. Choose Placement and Naming

- `apps/<name>`: Deployable applications, services, APIs, web apps, CLIs.
- `automation/<macos|windows|linux|cross-platform>/<slug>`: Endpoint & RMM automation components (auto-registered in `projects.json` as `<platform>-<slug>` unless already prefixed).
- `packages/<name>`: Shared libraries meant to be imported by multiple projects.
- `tools/<name>`: Internal repo automation, generators, or agent utilities.
- Project names MUST be unique across the entire monorepo and use lowercase `kebab-case` (`^[a-z][a-z0-9-]*$`).
- Supported stacks: `ts` (pnpm/Node 22), `py` (uv/Python 3.12), `rust` (Cargo), `go` (Go modules / `go.work`), `sh` (Bash), `ps1` (PowerShell).

## 2. Scaffold and Register

Run the unified scaffolding command from the repo root:

```bash
just new <apps|packages|tools|automation/macos|automation/windows|automation/linux|automation/cross-platform> <name> <ts|py|rust|go|sh|ps1> "Short one-line description"
```

This automatically:
1. Creates `<category>/<name>/` (or `automation/<platform>/<slug>/`) from `templates/<stack>/`.
2. Creates `<path>/AGENTS.md` from `templates/AGENTS.project.md`.
3. Registers the project in the native workspace (`pyproject.toml`, `Cargo.toml`, `go.work`, or auto-discovered `pnpm-workspace.yaml`).
4. Adds the entry to `projects.json` and regenerates `PROJECTS.md`.

## 3. Sync Dependencies and Verify

```bash
just setup
just project-check <name>
```

## 4. Document Local Context

Update `<category>/<name>/AGENTS.md` with:
- Public APIs, entrypoints, and boundaries.
- Required environment variables or external dependencies.
- Key invariants and gotchas future agents should respect.

If the new project depends on another monorepo project, add that project's name to `depends_on` in `projects.json`, wire the native dependency (`workspace:*`, uv workspace source, Cargo path dep, or Go module import), and run `just sync-registry`.
