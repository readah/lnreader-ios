#!/bin/sh
# The experimental branch must not publish a package to the regular LNReader feed.
echo "Release is disabled on the Blood branch. Use scripts/install-blood.sh --ipa or install on your device." >&2
exit 2
