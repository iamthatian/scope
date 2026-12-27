#!/bin/zsh
set -eu
cd "${0:A:h:h:h:h}"
mkdir -p build/nori
if [[ -n "${JAVA_HOME:-}" ]]; then
  export PATH="$JAVA_HOME/bin:$PATH"
elif [[ -x /opt/homebrew/opt/openjdk/bin/java ]]; then
  export PATH="/opt/homebrew/opt/openjdk/bin:$PATH"
fi
for m in core analysis-common analysis-nori; do
  f=lucene-$m-9.12.1.jar
  [[ -s build/nori/$f ]] || curl -fLSs --retry 2 "https://repo.maven.apache.org/maven2/org/apache/lucene/lucene-$m/9.12.1/$f" -o "build/nori/$f"
done
(cd tests/search/nori && java -cp '../../../build/nori/*' Nori.java) >build/nori/lucene.tsv
cargo run --offline --locked --release -p haru-storage --example nori >build/nori/haru.tsv
python3 tests/search/nori/score.py
