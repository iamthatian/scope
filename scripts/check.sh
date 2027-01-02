#!/bin/zsh
set -eu
root="${0:A:h:h}"
cd "$root"
python3 scripts/check-native-ui.py
python3 scripts/check-localization.py
python3 scripts/check-interaction.py
cargo test --workspace --locked --offline
./scripts/build.sh
./scripts/check-canvas.sh --with-bindings
./scripts/check-architecture-gates.sh
./scripts/check-task-workflows.sh
./scripts/check-native-interaction.sh
./scripts/check-reminders.sh
./scripts/check-journal-tracking.sh
./scripts/check-capture.sh
./scripts/replicas.sh
./scripts/check-security.sh
swiftc -D HARU_BENCH -D TASKS -whole-module-optimization -num-threads 4 -parse-as-library \
  -module-cache-path build/modules -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  apple/Apps/Tasks/**/*.swift apple/Apps/Mac/**/*.swift tests/editor/Lists.swift tests/editor/StructuralClipboardTests.swift target/release/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3 -o build/testLists
(set -o pipefail; build/testLists 2>&1 | tee build/testLists.log)
if grep -Fq 'NSTextLayoutManagerBreakOnNilContentManager' build/testLists.log; then
  echo 'FAIL TextKit invalidated layout without a content manager' >&2
  exit 1
fi
swiftc -D HARU_BENCH -D TASKS -whole-module-optimization -num-threads 4 -parse-as-library \
  -module-cache-path build/modules -import-objc-header apple/Packages/HaruCoreBridge/Core.h \
  -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap \
  build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift \
  apple/Apps/Tasks/**/*.swift apple/Apps/Mac/**/*.swift tests/ux/DragLifecycleTests.swift target/release/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3 -o build/testDragLifecycle
HARU_TEST_DIR=$(mktemp -d /tmp/haru-drag-tests.XXXXXX) build/testDragLifecycle
HARU_TEST_DIR=$(mktemp -d /tmp/haru-smoke.XXXXXX)
export HARU_TEST_DIR
for product in Notes Tasks Journal; do
  swiftc -whole-module-optimization -num-threads 4 -D ${product:u} -enable-bare-slash-regex -module-cache-path build/modules -parse-as-library -import-objc-header apple/Packages/HaruCoreBridge/Core.h -I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap build/bindings/haru_ffi.swift apple/Packages/{HaruCoreBridge,HaruDocument,HaruPlatform,HaruEditor,HaruCloudKit,HaruDesign,HaruInteraction,HaruPresentation,HaruComponents,HaruRendering,HaruWorkspace}/**/*.swift apple/Apps/$product/Model.swift apple/Apps/$product/Features/**/*.swift tests/multiprocess/Smoke.swift target/release/libharu_ffi.a -framework Metal -framework QuartzCore -lsqlite3 -o build/smoke$product
done
HARU_TEST_DIR="$HARU_TEST_DIR/input" build/smokeTasks intelligentInput
HARU_TEST_DIR="$HARU_TEST_DIR/suggestions" build/smokeNotes suggestions
build/smokeNotes seed
build/smokeNotes complete
cd "$HARU_TEST_DIR"
[[ ! -e Journal && ! -e haru.sqlite ]]
[[ $(sqlite3 Tasks/tasks.sqlite 'select revision from pending') == 2 ]]
[[ $(sqlite3 Integration/entities.sqlite 'select count(*) from backlinks') == 1 ]]
sqlite3 Integration/entities.sqlite 'delete from backlinks'
cd "$root"
build/smokeTasks verify
build/smokeJournal write
build/smokeJournal reopen
build/smokeNotes reopen
cd "$HARU_TEST_DIR"
[[ $(sqlite3 Integration/entities.sqlite 'select count(*) from backlinks') == 1 ]]
if grep -a -q PRIVATE_JOURNAL_BODY Tasks/* Notes/* Integration/*; then exit 1; fi
echo "PASS domain isolation, outbox and backlink rebuild"
cd "$root"
for product in Notes Tasks Journal; do
  HARU_TEST_DIR="$HARU_TEST_DIR/paragraph-$product" build/smoke$product paragraph
  HARU_TEST_DIR="$HARU_TEST_DIR/import-$product" build/smoke$product migrateText
  HARU_TEST_DIR="$HARU_TEST_DIR/ux" build/smoke$product ux
  build/smoke$product editor
  build/smoke$product editorReopen
  build/smoke$product organize
  build/smoke$product organized
  build/smoke$product export "$HARU_TEST_DIR/$product.json"
  HARU_TEST_DIR="$HARU_TEST_DIR/restore" build/smoke$product import "$HARU_TEST_DIR/$product.json"
done
swiftc -module-cache-path build/modules -parse-as-library apple/Packages/HaruPlatform/TextRecognition.swift tests/platform/Recognition.swift -o build/testRecognition
build/testRecognition --pdf-only
swiftc -D JOURNAL -module-cache-path build/modules -parse-as-library apple/Packages/HaruPlatform/PrivateText.swift apple/Packages/HaruComponents/Settings/Privacy.swift tests/platform/PrivacyTests.swift -o build/testPrivacy
build/testPrivacy
swiftc -module-cache-path build/modules -parse-as-library apple/Packages/HaruPlatform/ShareInbox.swift tests/platform/Inbox.swift -o build/testInbox
build/testInbox
