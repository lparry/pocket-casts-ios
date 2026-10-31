#!/bin/zsh
# Builds the app and runs every Ad Zapping test, to check it still works after rebasing onto trunk.
#
#   scripts/check-ad-zapping.sh [simulator name or id]
#
# The hook tests (AdZappingHookTests) say what's broken and where to fix it when trunk has moved something
# Ad Zapping relies on. A build error usually means trunk renamed something one of the hooks calls.

set -euo pipefail
cd "$(dirname "$0")/.."

destination=${1:-"iPhone 17 Pro"}
if [[ $destination == *-*-*-*-* ]]; then
    destination="platform=iOS Simulator,id=$destination"
else
    destination="platform=iOS Simulator,name=$destination,OS=latest"
fi

classes=()
for file in "PocketCastsTests/Tests/Ad Skipping"/*.swift; do
    for class in $(sed -nE 's/^final class ([A-Za-z]+): XCTestCase.*/\1/p' "$file"); do
        classes+=("-only-testing:PocketCastsTests/$class")
    done
done
echo "Running ${#classes[@]} Ad Zapping test classes on $destination"

log=$(mktemp -t ad-zapping-check)
if CI=1 xcodebuild test -project podcasts.xcodeproj -scheme "Pocket Casts Staging" -destination "$destination" "${classes[@]}" > "$log" 2>&1; then
    grep -E "Executed [0-9]+ tests" "$log" | tail -1
    echo "Ad Zapping is still wired up."
else
    echo "Ad Zapping is broken. What failed:"
    # Build errors, and each failing test's whole message, which can run over several lines
    grep -E "^.+\.swift:[0-9]+:[0-9]+: error:" "$log" | sort -u | head -20 || true
    awk '/error: -\[/ { printing = 1 } /^Test Case .* (failed|passed)/ { printing = 0 } printing' "$log" | head -60 || true
    echo "Full log: $log"
    exit 1
fi
