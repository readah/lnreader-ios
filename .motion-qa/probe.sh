set -euo pipefail
SRC="$GITHUB_WORKSPACE/controller/.motion-qa"
PRODUCT="$GITHUB_WORKSPACE/product"
EVIDENCE="$GITHUB_WORKSPACE/evidence"
mkdir -p "$EVIDENCE"
cd "$PRODUCT"
test "$(git rev-parse HEAD)" = "$PRODUCT_SHA"
test "$(git rev-parse HEAD^{tree})" = "$PRODUCT_TREE"
printf 'Product %s tree %s; separate synthetic simulator composition only\n' "$PRODUCT_SHA" "$PRODUCT_TREE" | tee "$EVIDENCE/product.txt"
xcodebuild -version | tee "$EVIDENCE/xcode.txt"
xcrun simctl list runtimes --json > "$EVIDENCE/runtimes.json"
xcrun simctl list devices available --json > "$EVIDENCE/devices.json"
read -r UDID RUNTIME < <(python3 - "$EVIDENCE" <<'PY'
import json,sys,pathlib
p=pathlib.Path(sys.argv[1]);devices=json.loads((p/"devices.json").read_text())["devices"];runtimes=json.loads((p/"runtimes.json").read_text())["runtimes"]
choices=[]
for r in runtimes:
    if not r.get("isAvailable") or not r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):continue
    version=tuple(int(x) for x in r["version"].split(".") if x.isdigit())
    if not version or version[0]<26:continue
    for d in devices.get(r["identifier"],[]):
        if d.get("isAvailable") and d["name"].startswith("iPhone"):
            choices.append((version,"Pro" in d["name"],d["name"],d["udid"],r["version"]))
if choices:
    picked=sorted(choices)[-1]
    print(picked[-2],picked[-1])
else: print("NO_RUNTIME none")
PY
)
if [[ "$UDID" == NO_RUNTIME ]]; then
    RUNTIME_ID=$(python3 - "$EVIDENCE/runtimes.json" <<'PY'
import json,sys
r=[(tuple(map(int,x["version"].split("."))),x["identifier"]) for x in json.load(open(sys.argv[1]))["runtimes"] if x.get("isAvailable") and x["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-") and int(x["version"].split(".")[0])>=26]
print(max(r)[1] if r else "")
PY
)
    if [[ -z "$RUNTIME_ID" ]]; then echo "::warning::No usable iOS 26+ iPhone runtime. No interaction validation executed."; exit 2; fi
    TYPE=$(xcrun simctl list devicetypes -j | python3 -c 'import sys,json; xs=[x for x in json.load(sys.stdin)["devicetypes"] if x["name"].startswith("iPhone")]; print(next((x["identifier"] for x in xs if x["name"]=="iPhone 17 Pro"),xs[0]["identifier"]))')
    UDID=$(xcrun simctl create "LNReader disposable motion iPhone" "$TYPE" "$RUNTIME_ID")
    RUNTIME="$RUNTIME_ID"
fi
echo "iOS $RUNTIME simulator: $UDID" | tee -a "$EVIDENCE/product.txt"
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
# Distinct from the real application traversal: a focused SwiftUI/UIScrollView lifecycle fixture.
set +e
./scripts/check-library-motion-simulator.sh "$UDID" 2>&1 | tee "$EVIDENCE/scroll-lifecycle.txt"
SCROLL=${PIPESTATUS[0]}
set -e
# Add the test bootstrap/UITest target only in this disposable checkout.
python3 "$SRC/prepare.py" "$SRC" "$PRODUCT"
plutil -lint LNReader.xcodeproj/project.pbxproj
DEST="platform=iOS Simulator,id=$UDID"
X=(xcodebuild -project LNReader.xcodeproj -scheme MotionQA -configuration Debug -destination "$DEST" -derivedDataPath "$RUNNER_TEMP/MotionDerived" -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1)
"${X[@]}" build-for-testing 2>&1 > "$RUNNER_TEMP/build-motion.log" || { tail -160 "$RUNNER_TEMP/build-motion.log"; exit 1; }
xcrun simctl io "$UDID" recordVideo --codec=h264 "$EVIDENCE/interaction.mp4" > "$RUNNER_TEMP/capture.log" 2>&1 &
VIDEO_PID=$!
finish_video() { kill -INT "$VIDEO_PID" 2>/dev/null || true; wait "$VIDEO_PID" 2>/dev/null || true; }
trap finish_video EXIT
set +e
"${X[@]}" test-without-building -resultBundlePath "$RUNNER_TEMP/Motion.xcresult" 2>&1 | tee "$EVIDENCE/test-result.log"
TEST=${PIPESTATUS[0]}
set -e
finish_video; trap - EXIT
if [[ -d "$RUNNER_TEMP/Motion.xcresult" ]]; then
    xcrun xcresulttool export attachments --path "$RUNNER_TEMP/Motion.xcresult" --output-path "$EVIDENCE/screenshots" || true
    xcrun xcresulttool get test-results summary --path "$RUNNER_TEMP/Motion.xcresult" > "$EVIDENCE/test-summary.json" || true
fi
echo "Library lifecycle exit $SCROLL; application UI test exit $TEST"
test "$SCROLL" = 0 && test "$TEST" = 0
