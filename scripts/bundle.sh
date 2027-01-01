#!/bin/bash
# アプリの束（build/Capture Player for Mac.app）を組む。Xcode は要らない（Command Line Tools の swift と codesign だけ）。
#
#   scripts/bundle.sh
#
# 入る物: 実行 file・Info.plist・ビューア（Viewer/）・LICENSE・NOTICE.md。
# 署名は ad-hoc（この Mac で使うための物。人に配るには、Developer ID の署名と公証が要る）。
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
name="Capture Player for Mac"
app="build/$name.app"

scripts/check-viewer.sh
swift build -c release --product CapturePlayerMac

# バージョンは、いちばん近い tag（v を外す）。tag が無ければ 0.0.0
version=$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)
version=${version:-0.0.0}

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/CapturePlayerMac" "$app/Contents/MacOS/CapturePlayerMac"
sed "s/__VERSION__/$version/g" Resources/Info.plist > "$app/Contents/Info.plist"
cp -R Viewer "$app/Contents/Resources/Viewer"
cp LICENSE NOTICE.md "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist" > /dev/null
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "組んだ: $root/$app (version $version)"
