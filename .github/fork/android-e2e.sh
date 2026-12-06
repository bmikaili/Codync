#!/usr/bin/env bash
# Fork-only (bmikaili/Codync): pair the Android Dev app on the emulator with an isolated host (no account, direct),
# then run the approval-wait Maestro flow, light then dark. Runs inside reactivecircus/android-emulator-runner.
set -euo pipefail
BIN="$GITHUB_WORKSPACE/host/target/debug/codync-host"
PORT=19450
export CODYNC_HOME="$RUNNER_TEMP/codync-home" CODYNC_CLOUD=off CODYNC_AGENT_CHECKS=off CODYNC_VAULT=folder CODYNC_AGENT_SHIMS=off
OUT="$GITHUB_WORKSPACE/android-e2e-out"
mkdir -p "$OUT" "$CODYNC_HOME"
"$BIN" serve --bind 0.0.0.0 --port $PORT > "$OUT/host.log" 2>&1 &
for _ in $(seq 1 60); do curl -sf "http://127.0.0.1:$PORT/health" >/dev/null && break; sleep 1; done
curl -s "http://127.0.0.1:$PORT/health"; echo
# The emulator can drop offline right after boot: wait until it settles.
adb wait-for-device
until [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 2; done
sleep 15
adb install -r "$GITHUB_WORKSPACE"/apps/android/app/build/outputs/apk/debug/*.apk
adb shell pm grant com.pokai.Codync.android.dev android.permission.POST_NOTIFICATIONS || true
adb reverse tcp:$PORT tcp:$PORT || true
PAIR=$("$BIN" pair --port $PORT --json 2>/dev/null)
echo "$PAIR" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("urls:", d.get("urls"))'
URL=$(echo "$PAIR" | python3 -c 'import json,sys; print(json.load(sys.stdin)["pairingUrl"])')
# Approve the phone's pairing request (phone only, no account) as soon as it shows its code.
( for _ in $(seq 1 150); do
    "$BIN" access --port $PORT list 2>/dev/null | awk '/code [0-9]/ {print $1}' | while read -r id; do
      sleep 5; "$BIN" access --port $PORT approve "$id" --phone-only && echo "approved $id"; done
    sleep 1; done ) > "$OUT/approver.log" 2>&1 &
export PATH="$HOME/.maestro/bin:$PATH"
cd "$GITHUB_WORKSPACE"
shot() { adb exec-out screencap -p > "$OUT/$1.png" || true; }
pair() { maestro --device emulator-5554 test --test-output-dir "$OUT/pairing" -e PAIRING_URL="$URL" .github/fork/android-pairing.yaml; }
pair || { adb reconnect offline || true; adb wait-for-device; sleep 10; pair; } \
  || { shot pairing-fail; adb exec-out uiautomator dump /dev/tty > "$OUT/pairing-fail.xml" || true; exit 1; }
flow() {
  maestro --device emulator-5554 test --test-output-dir "$OUT/approval-wait-$1" -e HOST_PORT=$PORT \
    -e HOST_TOKEN="$(cat "$CODYNC_HOME/token")" -e FAKE_AGENT="$GITHUB_WORKSPACE/host/tests/fake_agent.py" \
    apps/maestro/approval-wait.yaml || { shot "approval-wait-$1-fail"; return 1; }
  # takeScreenshot writes into the run's output dir (approval-wait-<mode>/<time>/approval-wait/takeScreenshot/).
}
flow light
adb shell cmd uimode night yes
flow dark
