#!/bin/zsh
# Merge compiler output across platforms without deleting keys from unbuilt targets.
set -eu
if (( ! $# )); then
  echo "Usage: $0 <Haru build intermediates directory> [...]" >&2
  exit 2
fi
catalog="${0:A:h:h}/apple/Localization/Localizable.xcstrings"
files=()
for directory in "$@"; do
  [[ -d "$directory" ]] || { echo "Missing directory: $directory" >&2; exit 1; }
  files+=("$directory"/**/*.stringsdata(N))
done
(( ${#files} )) || { echo "Build Haru with string extraction enabled first." >&2; exit 1; }
xcrun xcstringstool sync "$catalog" --stringsdata "${files[@]}" --skip-marking-strings-stale
