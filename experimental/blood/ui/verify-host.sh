#!/bin/sh
# Requires the locked dependencies in the local Blood package cache. Generates only temp artifacts.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
cd "$here"
case "$(uname -s)" in
    Linux) ext=so ;; Darwin) ext=dylib ;;
    *) echo 'Native UI ABI smoke supports Linux or macOS hosts.' >&2; exit 1 ;;
esac
out=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-ui-check.XXXXXX")
export BLOOD_OFFLINE=1
B=${BLOOD:-blood}
"$B" --frozen check --offline
"$B" --frozen test --offline --engine native
"$B" --frozen build lnreader.preview --offline --emit cdylib --emit-header "$out/BloodApp.h" -o "$out/libpreview.$ext"
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -I"$out" preview/abi-smoke.c \
    -L"$out" -Wl,-rpath,"$out" -lpreview -o "$out/abi-smoke"
"$out/abi-smoke"
printf 'Host checks complete; temporary artifacts: %s\n' "$out"
