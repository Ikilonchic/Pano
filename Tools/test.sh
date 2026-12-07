#!/bin/bash
# Runs the tests (PanoTests) on the first iPhone simulator that fits the app and prints one line per test.
# The full xcodebuild log is kept in $TMPDIR/pano-tests.log. The same tests run with ⌘U in Xcode.
set -uo pipefail
cd "$(dirname "$0")/.."

destination=""
for _ in 1 2 3; do   # the list sometimes comes back empty while Xcode is still looking for devices
    destination=$(xcodebuild -showdestinations -project Pano.xcodeproj -scheme Pano 2>/dev/null \
        | grep "platform:iOS Simulator" | grep "name:iPhone" | grep -v "error:" | head -1 | sed -E 's/.*id:([^,]+),.*/\1/')
    [ -n "$destination" ] && break
    sleep 5
done
if [ -z "$destination" ]; then
    echo "No iPhone simulator fits the app's deployment target; add one in Xcode → Settings → Components."
    exit 1
fi

log="${TMPDIR:-/tmp}/pano-tests.log"
xcodebuild test -project Pano.xcodeproj -scheme Pano -destination "id=$destination" > "$log" 2>&1
status=$?
grep -E '(✔|✘|➜|━) (Test|Suite)|Expectation failed|error:|\*\* TEST' "$log"
[ $status -eq 0 ] || echo "Full log: $log"
exit $status
