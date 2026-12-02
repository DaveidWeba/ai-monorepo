# ai-monorepo

A polyglot monorepo designed for AI coding agents and humans to build, evolve, and coordinate multiple projects in a single workspace with unified context, an explicit dependency graph, and atomic multi-project edits.

## Supported Stacks

- **TypeScript / Node.js** (`ts`) — Node 22 + `pnpm` workspaces
- **Python** (`py`) — Python 3.12 + `uv` workspaces (`pytest`, `ruff`)
- **Rust** (`rust`) — Cargo workspace (`cargo test`, `cargo clippy`)
- **Go** (`go`) — Go 1.24+ workspace (`go.work`, `go test`, `go vet`)

## Quickstart

```bash
# 1. Bootstrap environment & verify toolchains
just setup
just doctor

# 2. Scaffold a new project (updates native workspace, projects.json, PROJECTS.md, and local AGENTS.md)
just new packages shared-utils ts "Shared TypeScript utilities"
just new apps hello-api py "Example Python service"

# 3. Run checks on affected projects (or the full repo)
just affected
just check-affected
just check
```

## Key Files

| File | Purpose |
| --- | --- |
| [`AGENTS.md`](AGENTS.md) | Primary AI agent operating manual and repo rules (referenced by [`CLAUDE.md`](CLAUDE.md)) |
| [`PROJECTS.md`](PROJECTS.md) | Auto-generated index and Mermaid dependency graph of all projects |
| [`projects.json`](projects.json) | Machine-readable project inventory & dependency graph |
| [`justfile`](justfile) | Unified polyglot command interface |
| [`.agents/environment.json`](.agents/environment.json) | Automatic cloud environment bootstrap hook |
| [`.agents/skills/`](.agents/skills/) | Reusable agent workflow skills (`new-project`, `affected-checks`, `cross-project-change`) |
| [`docs/architecture.md`](docs/architecture.md) | Monorepo design, workspace layout, and dependency rules |
