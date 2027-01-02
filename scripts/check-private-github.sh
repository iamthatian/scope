#!/bin/zsh
set -euo pipefail
setopt extendedglob
cd "${0:A:h:h}"
[[ "$#" == 3 && "$1" == [a-zA-Z0-9._-]##/[a-zA-Z0-9._-]## && "$2" == <-> && "$3" == <-> ]] || exit 2
[[ $(gh api --hostname github.com "repos/$1" --jq '.private') == true ]] || exit 2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Compile the exact networking type without the surrounding SwiftUI app.
sed '/^  struct GitHubLinkEditor:/,$d' apple/Apps/Tasks/Features/GitHub/TaskGitHub.swift >"$work/Reference.swift"
echo '#endif' >>"$work/Reference.swift"
swiftc -module-cache-path "$PWD/build/modules" -parse-as-library -D TASKS "$work/Reference.swift" apple/Apps/Tasks/Features/GitHub/GitHubAccess.swift tests/platform/PrivateGitHub.swift -o "$work/probe"
"$work/probe" "$@" gh
gh auth token --hostname github.com | "$work/probe" "$@" direct
