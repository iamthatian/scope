#!/bin/zsh
# Materialize the upstream embedded assets once for all Apple targets.
set -eu
cd "${0:A:h:h}"
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src" .haru-dictionaries
touch "$work/src/lib.rs"
cat >"$work/Cargo.toml" <<'TOML'
[package]
name = "haru-search-assets"
version = "0.1.0"
edition = "2021"
[dependencies]
lindera-ipadic = {version = "=7.4.3", features = ["embed-ipadic"]}
lindera-ko-dic = {version = "=7.4.3", features = ["embed-ko-dic"]}
TOML
export CARGO_TARGET_DIR="$root/target/search-assets"
export LINDERA_BUILD_DICTIONARY_CACHE_DIR="$root/target/lindera-cache"
cargo build --manifest-path "$work/Cargo.toml"
for name in lindera-ipadic lindera-ko-dic; do
  src="$LINDERA_BUILD_DICTIONARY_CACHE_DIR/7.4.3-fmt3/$name"
  test -s "$src/dict.trie"
  test -s "$src/NOTICE.txt"
  mkdir -p ".haru-dictionaries/$name"
  cp "$src"/{*.bin,*.mtx,*.trie,*.vals,*.valsidx,*.words,*.wordsidx,metadata.json,NOTICE.txt} ".haru-dictionaries/$name/"
done
