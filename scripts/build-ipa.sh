#!/bin/sh
# Compatibility entry point on the Blood branch. Creates an isolated, unsigned IPA.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
for argument in "$@"; do
    case "$argument" in
        debug|Debug|release|Release) ;;
        --checks) "$root/scripts/typecheck.sh" ;;
        -h|--help) echo "Usage: $0 [--checks]"; exit 0 ;;
        *) echo "Unknown option: $argument" >&2; exit 2 ;;
    esac
done
exec "$root/scripts/install-blood.sh" --ipa
