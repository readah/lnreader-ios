#!/bin/sh
# Compatibility entry point on the Blood branch. Always installs the isolated app.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
if [ "${1:-}" = debug ] || [ "${1:-}" = --debug ]; then shift; fi
exec "$root/scripts/install-blood.sh" "$@"
