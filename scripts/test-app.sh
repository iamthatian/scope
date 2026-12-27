#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build
if [[ "${1:-}" != "--resume" ]]; then mktemp -d /tmp/haru.XXXXXX > build/testdir; fi
export HARU_TEST_DIR=$(cat build/testdir)
./scripts/build.sh
