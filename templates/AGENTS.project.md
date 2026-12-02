# {{PROJECT_NAME}}

> {{PROJECT_DESCRIPTION}}

- **Path**: `{{PROJECT_PATH}}`
- **Category**: `{{PROJECT_CATEGORY}}`
- **Stack**: `{{PROJECT_STACK}}`

## Overview

Describe what this project owns, its public API or runtime interface, and any key architectural boundaries.

## Key Files & Entrypoints

- Entrypoint: `{{ENTRYPOINT}}`
- Tests: `{{TESTS_PATH}}`

## Commands

Run from repository root or inside `{{PROJECT_PATH}}`:

- **Test**: `{{TEST_CMD}}`
- **Lint / Typecheck**: `{{LINT_CMD}}`
- **Build**: `{{BUILD_CMD}}`

## Dependencies & Contracts

- Upstream monorepo dependencies are declared in `/projects.json` (`depends_on`) and in the local package manifest.
- Keep public contracts backwards-compatible or update all downstream dependents in the same atomic commit (check with `just affected`).

## Invariants & Gotchas

- Document non-obvious assumptions, env vars, schema versions, or invariants here as the project evolves.
