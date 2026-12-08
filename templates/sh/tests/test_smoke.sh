#!/bin/bash
# Smoke test for {{PROJECT_NAME}}

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="$(bash "${SCRIPT_DIR}/src/main.sh")"
if [[ "$output" != *"{{PROJECT_NAME}}"* ]]; then
    echo "FAIL: unexpected output: $output" >&2
    exit 1
fi
echo "PASS: {{PROJECT_NAME}} smoke test"
