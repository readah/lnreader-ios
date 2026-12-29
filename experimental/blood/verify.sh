#!/bin/sh
# Offline headless verification. All generated objects and the compiler database live outside Git.
set -eu
platform=$(uname -s)
case "$platform" in Linux|Darwin) ;; *) printf '%s\n' "Run on Linux or macOS (for an iOS build, use the Apple runbook)." >&2; exit 2 ;; esac
compiler=$(command -v "${BLOOD:-blood}") || { echo "Install Blood v0.0.26 and set BLOOD to its executable." >&2; exit 2; }
case "$compiler" in /*) ;; *) compiler="$(pwd)/$compiler";; esac
case "$("$compiler" --version)" in 'blood 0.0.26 '*) ;; *) echo "This experiment requires Blood v0.0.26." >&2; exit 2;; esac
repo=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-blood.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$repo"
export BLOOD_OFFLINE=1
"$compiler" --db "$work/db" check --offline
"$compiler" --db "$work/db" lint
"$compiler" --db "$work/db" test --offline --engine vm
"$compiler" --db "$work/db" test --offline --engine native
"$compiler" --db "$work/db" build lnreader --offline --emit staticlib --emit-header "$work/LNReaderBlood.h" -o "$work/libLNReaderBlood.a"
case "$platform" in
  Linux) set -- -lpthread -ldl -lm ;;
  Darwin) set -- -lpthread -lm ;;
esac
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -I"$work" core/tests/abi.c "$work/libLNReaderBlood.a" "$@" -o "$work/abi-check"
"$work/abi-check"
