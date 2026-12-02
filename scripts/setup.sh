#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

echo "==> Checking core CLI tools..."
if ! command -v just >/dev/null 2>&1; then
  echo "==> Installing just..."
  sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq just
fi

missing=()
for bin in git jq rg just node pnpm python3 uv go rustc cargo; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    missing+=("$bin")
  fi
done

if (( ${#missing[@]} > 0 )); then
  echo "ERROR: Missing required tools: ${missing[*]}" >&2
  exit 1
fi

echo "==> Toolchains ready:"
echo "    node:   $(node -v)"
echo "    pnpm:   $(pnpm -v)"
echo "    python: $(python3 --version)"
echo "    uv:     $(uv --version)"
echo "    go:     $(go version)"
echo "    rustc:  $(rustc --version)"
echo "    just:   $(just --version)"

# 1. Node / pnpm workspace
if [[ -f pnpm-lock.yaml ]] || find apps packages tools -maxdepth 2 -name package.json -print -quit 2>/dev/null | grep -q .; then
  echo "==> Installing pnpm workspace dependencies..."
  pnpm install --no-frozen-lockfile
else
  echo "==> No TypeScript/Node projects registered yet; skipping pnpm install."
fi

# 2. Python / uv workspace
py_members="$(python3 -c 'import tomllib; d=tomllib.load(open("pyproject.toml","rb")); print(len(d.get("tool",{}).get("uv",{}).get("workspace",{}).get("members",[])))')"
if [[ -f uv.lock ]] || [[ "$py_members" -gt 0 ]]; then
  echo "==> Syncing uv Python workspace..."
  uv sync --all-packages
else
  echo "==> No Python workspace members registered yet; skipping uv sync."
fi

# 3. Rust / Cargo workspace
rust_members="$(python3 -c 'import tomllib; d=tomllib.load(open("Cargo.toml","rb")); print(len(d.get("workspace",{}).get("members",[])))')"
if [[ "$rust_members" -gt 0 ]]; then
  echo "==> Fetching Cargo workspace dependencies..."
  cargo fetch
else
  echo "==> No Rust workspace members registered yet; skipping cargo fetch."
fi

# 4. Go workspace
if grep -Eq '^[[:space:]]*(use[[:space:]]|\./)' go.work 2>/dev/null; then
  echo "==> Syncing Go workspace..."
  go work sync
else
  echo "==> No Go workspace modules registered yet; skipping go work sync."
fi

echo "==> Validating project registry..."
python3 scripts/sync-registry.py --check

echo "==> Environment setup complete."
