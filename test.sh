#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/environment.sh
swiftc "${flags[@]}" -target "$host-apple-macosx14.0" -D TESTING -parse-as-library \
  "${app_sources[@]}" Tests/*.swift -o .build/LehandGitTests
# Ignore the invoking shell's repository and Git configuration, including its hooks.
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
env -i HOME="$home" TMPDIR="$home/" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  LANG=en_US.UTF-8 GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file \
  "$PWD/.build/LehandGitTests"
