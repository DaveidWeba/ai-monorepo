#!/bin/bash
# {{PROJECT_NAME}} — {{PROJECT_DESCRIPTION}}
# Strict Bash 3.2-compatible entrypoint (macOS & Linux safe).

set -uo pipefail

export BASH_SILENCE_DEPRECATION_WARNING=1
export LC_ALL=C

main() {
    echo "{{PROJECT_NAME}}: ready"
    return 0
}

if [[ "${RMM_SOURCE_ONLY:-0}" != "1" ]]; then
    main "$@"
    exit $?
fi
