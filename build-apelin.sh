#!/bin/sh
# Source entry: inspection is separate from actual device compilation.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
command -v python3 >/dev/null 2>&1 || {
    printf '%s\n' 'error: Python 3.11+ is required for the direct device build drivers.' >&2
    exit 2
}
if [ "${1:-}" = --device-build ]; then
    shift
    exec python3 "$ROOT/tools/minis-device-build.py" "$@"
fi
exec python3 "$ROOT/tools/apelin-preflight.py" "$@"
