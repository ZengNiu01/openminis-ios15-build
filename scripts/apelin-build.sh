#!/bin/sh
# Apelin Build: no output until app+engine source builds and signing succeed.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
exec sh "$ROOT/build-apelin.sh" --device-build --external "$@"
