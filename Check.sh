#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
d=$(mktemp -d "/private/tmp/workboard-check.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
trap 'exit 1' HUP INT TERM

export WORKBOARD_HOME="$d/Isolated Store"
mkdir -p .build/ModuleCache
compile() {
    cp "$1" "$d/main.swift"
    shift
    xcrun swiftc -module-cache-path "$PWD/.build/ModuleCache" -swift-version 5 "$d/main.swift" "$@"
}

compile PlanTests.swift Plan.swift -o "$d/plan"
compile TimelineTests.swift Plan.swift Store.swift Timeline.swift -o "$d/timeline"
compile StoreTests.swift Plan.swift Store.swift -o "$d/integration"
compile DayPlanner.swift Plan.swift Store.swift Timeline.swift -o "$d/planner"
compile CompanionTests.swift Plan.swift Store.swift CompanionProfile.swift -o "$d/companion"

for zone in Asia/Shanghai America/Los_Angeles; do
    TZ="$zone" "$d/plan"
    TZ="$zone" "$d/timeline"
done

test "$(echo '[]' | "$d/planner")" = '[]'
test ! -e "$WORKBOARD_HOME"
if echo '[]' | "$d/planner" --database "$d/missing.sqlite" 2>/dev/null; then
    echo "An explicit missing database should fail" >&2
    exit 1
fi
test ! -e "$d/missing.sqlite"
"$d/integration"
db="$WORKBOARD_HOME/tasks.sqlite"
cp "$db" "$d/reference.sqlite"
echo '[]' | "$d/planner" > "$d/result.json"
echo '[]' | "$d/planner" --database "$db" > "$d/explicit.json"
grep -q '"taskID":[1-9]' "$d/result.json"
grep -q '"taskID":[1-9]' "$d/explicit.json"
cmp "$d/reference.sqlite" "$db"
echo "DayPlanner read-only checks passed"
"$d/companion"
/usr/bin/python3 -I -B task_codex_test.py
/usr/bin/python3 -I -B feishu_import_test.py
/usr/bin/python3 -I -B feishu_sync_test.py
/usr/bin/python3 -I -B chat_source_test.py
/usr/bin/python3 -I -B chat_ai_test.py
/usr/bin/python3 -I -B chat_inbox_test.py
