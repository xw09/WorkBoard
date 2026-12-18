#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ] || ! xcrun -f swiftc >/dev/null 2>&1; then
    echo '请使用 macOS 并先运行 xcode-select --install 安装命令行工具。' >&2
    exit 1
fi
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p .build/ModuleCache
cache="$PWD/.build/ModuleCache"
d=$(mktemp -d "$PWD/.build/build.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
trap 'exit 1' HUP INT TERM
bundle="$d/WorkBoard.app"
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIconFile</key><string>Board.icns</string>
<key>CFBundleName</key><string>WorkBoard</string>
<key>CFBundleIdentifier</key><string>io.github.xw09.workboard</string>
<key>CFBundleExecutable</key><string>WorkBoard</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>CFBundleShortVersionString</key><string>1.3.0</string>
<key>CFBundleVersion</key><string>4</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
echo 'Building WorkBoard…'
xcrun swiftc -module-cache-path "$cache" -swift-version 5 \
    Store.swift Plan.swift Timeline.swift Theme.swift CompanionArt.swift CompanionProfile.swift \
    CompanionSettings.swift MascotView.swift ChatInbox.swift SystemBridge.swift TriageView.swift \
    CommandAndDigestViews.swift KanbanView.swift ScheduleAndListViews.swift InspectorView.swift \
    Float.swift TaskCodexPanel.swift Board.swift -o "$app/MacOS/WorkBoard"
install -m 644 task_codex.py feishu_import.py feishu_sync.py chat_inbox.py chat_ai.py chat_source.py "$app/Resources"
xcrun swift -module-cache-path "$cache" Icon.swift "$app/Resources/Board.icns"
codesign --force -s - "$bundle"
codesign --verify --strict "$bundle"
if [ -e .build/WorkBoard.app ]; then mv .build/WorkBoard.app "$d/previous.app"; fi
mv "$bundle" .build/WorkBoard.app
echo '已构建 .build/WorkBoard.app。运行 open .build/WorkBoard.app 即可打开。'
