#!/bin/sh
# Prints `true` if anything changed since <base>, other than in the ignored paths;
# otherwise prints `false`. With an empty <base>, prints `true`.
#
# Usage: needs-build.sh <base> <ignored path>...
set -eu
base="$1"
shift

if [ -z "$base" ]; then
  echo true
  exit
fi

# Turn each ignored path into git's "everything but this" syntax.
for path in "$@"; do
  shift
  set -- "$@" ":(exclude,glob)$path"
done

# Exits with 0 for no changes, 1 for changes, and anything else for errors.
status=0
git diff --quiet "$base" HEAD -- . "$@" || status=$?
case "$status" in
  0) echo false ;;
  1) echo true ;;
  *) exit "$status" ;;
esac
