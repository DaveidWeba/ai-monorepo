# ADR 0001: Polyglot Monorepo Structure & Orchestration

- **Status**: Accepted
- **Date**: 2026-12-02

## Context

`ai-monorepo` needs to host multiple distinct projects across TypeScript/Node, Python, Rust, and Go in a single repository optimized for AI coding agents. Heavy single-language or custom build systems (e.g., Bazel, Turborepo-only) either create friction for polyglot stacks or obscure native workflows that agents already know well.

## Decision

1. **Native workspaces per language**:
   - `pnpm` workspaces for TypeScript/Node.js (`package.json`, `pnpm-workspace.yaml`)
   - `uv` virtual workspace for Python (`pyproject.toml`)
   - Cargo workspace for Rust (`Cargo.toml`)
   - Go workspace for Go (`go.work`)
2. **Thin unified CLI via `justfile` + stdlib Python scripts**:
   - `just` provides a predictable, self-documenting entry point (`just setup`, `just new`, `just affected`, `just check-affected`, `just check`).
   - Supporting scripts in `scripts/` use only Bash and Python 3.12 stdlib so they work on fresh machines with zero bootstrap dependencies.
3. **Agent-first metadata layer**:
   - Root `AGENTS.md` (+ `CLAUDE.md` pointer) defines global rules.
   - `projects.json` stores the machine-readable project catalog and dependency DAG; `PROJECTS.md` is generated from it.
   - Every project gets its own `AGENTS.md` from `templates/AGENTS.project.md`.
   - `.agents/environment.json` automates fresh cloud environment setup via `scripts/setup.sh`, and `.agents/skills/` encodes reusable agent workflows.

## Consequences

- **Positive**: Fast setup, zero custom build-tool lock-in, native IDE/toolchain compatibility, and deterministic affected-project checks across languages.
- **Tradeoff**: Inter-project dependencies must be recorded in both the native manifest and `projects.json`. `scripts/sync-registry.py` validates consistency to catch drift early.
