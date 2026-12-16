#!/bin/zsh
set -eu
cd "$(dirname "$0")"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Library/Developer/CommandLineTools/SDKs ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
bundle="../DiskMate.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
clang -target arm64-apple-macosx14.0 -O2 -c Measure.c -o "$build_dir/Measure.o"
clang -target arm64-apple-macosx14.0 -O2 -c GitDiscovery.c -o "$build_dir/GitDiscovery.o"
clang++ -std=c++17 -target arm64-apple-macosx14.0 -O2 -c CheckoutSize.cpp -o "$build_dir/CheckoutSize.o"
swiftc -target arm64-apple-macosx14.0 -O -whole-module-optimization -import-objc-header Measure.h Catalog.swift Guard.swift Model.swift LargeItems.swift LargeView.swift FolderEvidence.swift FolderView.swift Views.swift Updates.swift GitDiscovery.swift WorktreeGit.swift TreeImpact.swift GitContext.swift Worktrees.swift WorktreeView.swift IdleCaches.swift IdleCacheView.swift SessionIndex.swift SessionGraph.swift SessionImpactView.swift SessionFiles.swift SessionFileView.swift SessionCleanup.swift SessionView.swift Agent.swift AgentPlan.swift AgentTransport.swift SpaceTrends.swift WatchRoots.swift SpaceMonitor.swift TrendsView.swift LarkCache.swift LarkCacheView.swift main.swift "$build_dir/Measure.o" "$build_dir/GitDiscovery.o" "$build_dir/CheckoutSize.o" -lc++ -o "$bundle/Contents/MacOS/DiskMate"
if [[ -f DiskMate.icns ]]; then cp DiskMate.icns "$bundle/Contents/Resources/"; fi
cp diskmate "$bundle/Contents/Resources/diskmate"
chmod 755 "$bundle/Contents/Resources/diskmate"
ditto --norsrc --noextattr --noacl Skills/diskmate "$bundle/Contents/Resources/diskmate-skill/diskmate"
cp install-agent.sh "$bundle/Contents/Resources/"
chmod 755 "$bundle/Contents/Resources/install-agent.sh"
codesign --force --sign - "$bundle"
