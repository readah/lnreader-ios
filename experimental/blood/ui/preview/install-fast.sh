#!/bin/sh
# Compatibility for the original physical-device command. The full product is
# now the default. Run install-fixture.sh explicitly for the isolated test data.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
exec "$here/../../../../scripts/install-blood.sh" "$@"
