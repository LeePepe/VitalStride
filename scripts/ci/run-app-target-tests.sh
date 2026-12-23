#!/usr/bin/env bash
set -uo pipefail

QUARANTINE="${APP_TARGET_QUARANTINE:-OverviewHealthSnapshotTests/loadAllMetrics}"
PROJECT="${APP_TARGET_PROJECT:-VitalStride.xcodeproj}"
SCHEME="${APP_TARGET_SCHEME:-VitalStride}"
DERIVED_DATA="${APP_TARGET_DERIVED_DATA_PATH:-}"
LOG_PATH="${APP_TARGET_LOG_PATH:-${RUNNER_TEMP:-/tmp}/app-target-tests.log}"

resolve_destination() {
  if [ -n "${APP_TARGET_DESTINATION:-}" ]; then
    printf '%s\n' "$APP_TARGET_DESTINATION"
    return 0
  fi

  # When running under APP_TARGET_RUNNER (unit-test harness), keep deterministic default.
  if [ -n "${APP_TARGET_RUNNER:-}" ]; then
    printf '%s\n' "platform=iOS Simulator,name=iPhone 17"
    return 0
  fi

  if command -v xcrun >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    local resolved
    resolved="$(xcrun simctl list devices available -j 2>/dev/null | python3 -c '
import json, re, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
devices_by_runtime = data.get("devices") or {}
candidates = []
for runtime, devices in devices_by_runtime.items():
    if "SimRuntime.iOS-" not in runtime:
        continue
    m = re.search(r"SimRuntime\.iOS-(\d+(?:-\d+)*)", runtime)
    ver = tuple(int(x) for x in m.group(1).split("-")) if m else (0,)
    for dev in devices or []:
        if not dev.get("isAvailable"):
            continue
        name = dev.get("name", "")
        udid = dev.get("udid", "")
        if not udid:
            continue
        # Prefer iPhone 17 first, then R3-VS-iPhone-16e, then any iPhone
        if name == "iPhone 17":
            prio = 3
        elif name == "R3-VS-iPhone-16e":
            prio = 2
        elif "iPhone" in name:
            prio = 1
        else:
            continue
        candidates.append((prio, ver, udid))
if candidates:
    candidates.sort(reverse=True)
    print(f"platform=iOS Simulator,id={candidates[0][2]}")
' 2>/dev/null || true)"
    if [ -n "$resolved" ]; then
      printf '%s\n' "$resolved"
      return 0
    fi
  fi

  printf '%s\n' "platform=iOS Simulator,name=iPhone 17"
}

DESTINATION="$(resolve_destination)"

cmd=(
  xcodebuild
  test
  -project
  "$PROJECT"
  -scheme
  "$SCHEME"
  -destination
  "$DESTINATION"
)

if [ -n "$DERIVED_DATA" ]; then
  cmd+=(-derivedDataPath "$DERIVED_DATA")
fi

cmd+=(
  -skipPackagePluginValidation
  "-skip-testing:VitalStrideTests/${QUARANTINE}"
)

if [ "${APP_TARGET_REQUIRE_HEAVY_LOCK:-0}" = "1" ] && [ -n "${APP_TARGET_RUNNER:-}" ]; then
  echo "❌ APP_TARGET_RUNNER cannot be set when APP_TARGET_REQUIRE_HEAVY_LOCK=1" >&2
  exit 1
elif [ -n "${APP_TARGET_RUNNER:-}" ]; then
  run_cmd=("$APP_TARGET_RUNNER" "${cmd[@]}")
  lock_status="custom runner (${APP_TARGET_RUNNER})"
elif command -v ci-heavy-lock >/dev/null 2>&1; then
  run_cmd=(python3 -c 'import fcntl, os, signal, subprocess, sys
pool, cmd = sys.argv[1], sys.argv[2:]
lock_dir = os.environ.get("CI_HEAVY_LOCK_DIR", "/tmp/ci-heavy-locks")
os.makedirs(lock_dir, exist_ok=True)
fd = os.open(os.path.join(lock_dir, f"{pool}.flock"), os.O_CREAT | os.O_RDWR, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
proc = subprocess.Popen(["ci-heavy-lock", "--pool", pool, "--slots", "1", "--", *cmd], start_new_session=True)
def _fwd(sig, _f):
    if proc.poll() is None:
        try: os.killpg(proc.pid, sig)
        except OSError: proc.terminate()
    raise KeyboardInterrupt
for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP): signal.signal(s, _fwd)
try: sys.exit(proc.wait())
except KeyboardInterrupt:
    try: proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        try: os.killpg(proc.pid, signal.SIGKILL)
        except OSError: proc.kill()
    sys.exit(130)
' sim "${cmd[@]}")
  lock_status="enabled (flock + ci-heavy-lock --pool sim --slots 1)"
elif [ "${APP_TARGET_REQUIRE_HEAVY_LOCK:-0}" = "1" ]; then
  echo "❌ APP_TARGET_REQUIRE_HEAVY_LOCK=1 but ci-heavy-lock is missing on PATH" >&2
  exit 1
else
  run_cmd=("${cmd[@]}")
  lock_status="unavailable (direct execution)"
fi

echo "🚦 Starting App target tests"
echo "Lock: ${lock_status}"
echo "Running: ${cmd[*]}"
: > "$LOG_PATH"

echo "::group::App target test output"
if "${run_cmd[@]}" 2>&1 | tee "$LOG_PATH"; then
  status=0
else
  status=${PIPESTATUS[0]}
fi
echo "::endgroup::"

if [ "$status" -eq 0 ]; then
  echo "✅ App target tests passed"
  exit 0
fi

echo "❌ App target tests failed with exit status ${status}"
echo "::group::App target failure summary"
summary=$(grep -E "error:|Testing failed|actor-isolated|BUILD FAILED|Unable to find" "$LOG_PATH" | sort -u | head -60 || true)
if [ -n "$summary" ]; then
  printf '%s\n' "$summary"
else
  tail -n 60 "$LOG_PATH" 2>/dev/null || true
fi
echo "::endgroup::"
exit "$status"
