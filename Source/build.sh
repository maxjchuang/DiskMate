#!/bin/zsh
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
bundle="../余量.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
clang -mmacosx-version-min=14.0 -O2 -c Measure.c -o "$build_dir/Measure.o"
clang -mmacosx-version-min=14.0 -O2 -c GitDiscovery.c -o "$build_dir/GitDiscovery.o"
swiftc -target arm64-apple-macosx14.0 -O -whole-module-optimization -import-objc-header Measure.h Catalog.swift Guard.swift Model.swift LargeItems.swift LargeView.swift Views.swift Updates.swift GitDiscovery.swift WorktreeGit.swift Worktrees.swift WorktreeView.swift SessionIndex.swift SessionCleanup.swift SessionView.swift main.swift "$build_dir/Measure.o" "$build_dir/GitDiscovery.o" -o "$bundle/Contents/MacOS/YuLiang"
if [[ -f YuLiang.icns ]]; then cp YuLiang.icns "$bundle/Contents/Resources/"; fi
codesign --force --sign - "$bundle"
