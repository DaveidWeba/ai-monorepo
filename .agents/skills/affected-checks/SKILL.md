---
name: affected-checks
description: Identify which projects in ai-monorepo are directly or transitively affected by current git changes and run targeted lint, typecheck, and test suites before committing or opening a PR.
---

# Running Affected Checks

Use this workflow before finishing any code change or opening a pull request so verification is both fast and complete across dependent projects.

## 1. Inspect Affected Scope

```bash
just affected
```

To inspect machine-readable output (including changed files and transitive dependents):

```bash
python3 scripts/affected.py --json
```

If comparing against a branch other than `origin/main`, pass `base=<ref>`:

```bash
just affected HEAD~1
```

## 2. Run Targeted Verification

```bash
just check-affected
```

This validates `projects.json` / `PROJECTS.md` consistency and executes lint, typecheck, and test commands for every directly modified project AND every transitive downstream dependent declared in `projects.json`.

## 3. When Root Configs Changed

If shared root manifests (`package.json`, `pnpm-workspace.yaml`, `pyproject.toml`, `Cargo.toml`, `go.work`, `justfile`, `projects.json`, or `scripts/*`) were modified, `affected.py` marks all projects as affected. Run `just check` to verify the full monorepo.
