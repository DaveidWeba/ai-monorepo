---
name: cross-project-change
description: Plan and execute atomic multi-project changes across shared packages and downstream applications in ai-monorepo while preserving dependency graph integrity.
---

# Atomic Cross-Project Changes

One of the core advantages of `ai-monorepo` is updating shared libraries and all their consumers in a single atomic commit/PR.

## 1. Map the Blast Radius First

1. Read `PROJECTS.md` and `projects.json` to inspect the full dependency graph.
2. Read the local `AGENTS.md` for both the upstream project being modified and every downstream project that lists it in `depends_on`.
3. Check actual code references across the workspace with `rg`.

## 2. Keep the Dependency Graph Accurate

When adding or removing an inter-project dependency:
- **TypeScript (`ts`)**: Add `"@repo/<pkg>": "workspace:*"` in `package.json`, then run `pnpm install`.
- **Python (`py`)**: Add `"<pkg>"` to `dependencies` and `[tool.uv.sources] <pkg> = { workspace = true }` in the consumer's `pyproject.toml`, then run `uv sync`.
- **Rust (`rust`)**: Add `<pkg> = { path = "../../packages/<pkg>" }` in the consumer's `Cargo.toml`.
- **Go (`go`)**: Import `github.com/DaveidWeba/ai-monorepo/packages/<pkg>` (resolved locally via root `go.work`).
- **Registry**: Update `depends_on` in `projects.json` and run `just sync-registry` so `PROJECTS.md` and `affected.py` stay accurate.

## 3. Edit Atomically and Verify

1. Implement the upstream change and update all downstream consumers in the same branch/commit so `main` is never left half-migrated.
2. Run `just check-affected` to verify the upstream project and every transitive dependent pass lint, typecheck, and tests.
3. Update the relevant local `AGENTS.md` files if public contracts or invariants changed.
