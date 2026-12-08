set shell := ["bash", "-eo", "pipefail", "-c"]

# List available monorepo commands
default:
    @just --list

# Idempotently bootstrap tools, workspace dependencies, and registry checks
setup:
    bash scripts/setup.sh

# Verify local toolchains and registry health
doctor:
    @echo "Checking toolchains..."
    @for bin in git jq rg just node pnpm python3 uv go rustc cargo; do \
        command -v "$bin" >/dev/null || { echo "MISSING: $bin" >&2; exit 1; }; \
        printf "  %-8s %s\n" "$bin" "$(command -v "$bin")"; \
    done
    python3 scripts/sync-registry.py --check

# List all registered projects from projects.json
list:
    @python3 -c 'import json; ps=json.load(open("projects.json"))["projects"]; print("No projects registered yet." if not ps else "\n".join("%-22s %-28s [%-4s] %s" % ((p["category"] + "/" + p["platform"]) if p.get("platform") else p["category"], p["name"], p["stack"], p["description"]) for p in ps))'

# Scaffold and register a new project: just new <apps|packages|tools|automation/macos|automation/windows|automation/linux|automation/cross-platform> <name> <ts|py|rust|go|sh|ps1> [description]
new category name stack description="":
    python3 scripts/new-project.py "{{category}}" "{{name}}" "{{stack}}" "{{description}}"

# Validate projects.json and regenerate PROJECTS.md
sync-registry:
    python3 scripts/sync-registry.py

# Validate projects.json and check that PROJECTS.md is up to date
check-registry:
    python3 scripts/sync-registry.py --check

# Show projects affected by current git changes (including downstream dependents)
affected base="origin/main":
    python3 scripts/affected.py --base "{{base}}"

# Run lint + tests for affected projects only
check-affected base="origin/main":
    python3 scripts/sync-registry.py --check
    python3 scripts/run-project.py check --affected --base "{{base}}"

# Run tests for a single project
project-test name:
    python3 scripts/run-project.py test --project "{{name}}"

# Run linter / typecheck for a single project
project-lint name:
    python3 scripts/run-project.py lint --project "{{name}}"

# Run build for a single project
project-build name:
    python3 scripts/run-project.py build --project "{{name}}"

# Run full check (lint + test) for a single project
project-check name:
    python3 scripts/run-project.py check --project "{{name}}"

# Run tests across all registered projects
test:
    python3 scripts/run-project.py test --all

# Run linters / typechecks across all registered projects
lint:
    python3 scripts/run-project.py lint --all

# Run builds across all registered projects
build:
    python3 scripts/run-project.py build --all

# Run full repository verification (registry + all projects)
check:
    python3 scripts/sync-registry.py --check
    python3 scripts/run-project.py check --all
