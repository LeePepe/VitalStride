#!/usr/bin/env bash
set -uo pipefail

QUARANTINE="${APP_TARGET_QUARANTINE:-OverviewHealthSnapshotTests/loadAllMetrics}"
PROJECT="${APP_TARGET_PROJECT:-VitalStride.xcodeproj}"
SCHEME="${APP_TARGET_SCHEME:-VitalStride}"
DERIVED_DATA="${APP_TARGET_DERIVED_DATA_PATH:-}"
LOG_PATH="${APP_TARGET_LOG_PATH:-${RUNNER_TEMP:-/tmp}/app-target-tests.log}"
SKIP_UI_TESTS="${APP_TARGET_SKIP_UI_TESTS:-0}"
XCODE_LOCK_SLOTS="${APP_TARGET_XCODE_LOCK_SLOTS:-2}"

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
import json, os, re, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
is_ci = os.environ.get("GITHUB_ACTIONS") == "true"
ci_sim_name = os.environ.get("APP_TARGET_CI_SIMULATOR_NAME") or "CI-VS-iPhone-17"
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
        # In GitHub Actions, prefer dedicated CI simulator first, then iPhone 17, then R3-VS-iPhone-16e, then any iPhone
        if is_ci and name == ci_sim_name:
            prio = 4
        elif name == "iPhone 17":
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

rebuild_xcodebuild_cmds() {
  common_args=(
    -project
    "$PROJECT"
    -scheme
    "$SCHEME"
    -destination
    "$DESTINATION"
  )

  if [ -n "$DERIVED_DATA" ]; then
    common_args+=(-derivedDataPath "$DERIVED_DATA")
  fi

  common_args+=(-skipPackagePluginValidation)

  build_cmd=(
    xcodebuild
    build-for-testing
    "${common_args[@]}"
  )

  test_cmd=(
    xcodebuild
    test-without-building
    "${common_args[@]}"
    "-skip-testing:VitalStrideTests/${QUARANTINE}"
  )

  if [ "$SKIP_UI_TESTS" = "1" ]; then
    test_cmd+=("-skip-testing:VitalStrideUITests")
  fi
}

rebuild_xcodebuild_cmds

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

is_warm_reused=0
if [ -n "$DERIVED_DATA" ] && [ -d "$DERIVED_DATA" ] && [ ! -L "$DERIVED_DATA" ]; then
  if [ "${APP_TARGET_WARM_REUSED:-0}" = "1" ] \
    || [ -d "${DERIVED_DATA}/Build" ] \
    || [ -d "${DERIVED_DATA}/ModuleCache.noindex" ] \
    || [ -d "${DERIVED_DATA}/SourcePackages" ] \
    || [ -f "${DERIVED_DATA}/info.plist" ] \
    || [ -n "$(ls -A "$DERIVED_DATA" 2>/dev/null || true)" ]; then
    is_warm_reused=1
  fi
fi

if [ "${APP_TARGET_REQUIRE_HEAVY_LOCK:-0}" = "1" ] && [ -n "${APP_TARGET_RUNNER:-}" ]; then
  echo "❌ APP_TARGET_RUNNER cannot be set when APP_TARGET_REQUIRE_HEAVY_LOCK=1" >&2
  exit 1
elif [ -n "${APP_TARGET_RUNNER:-}" ]; then
  mode="runner"
  lock_status="custom runner (${APP_TARGET_RUNNER})"
elif command -v ci-heavy-lock >/dev/null 2>&1; then
  mode="heavy-lock"
  lock_status="enabled (build: xcode/${XCODE_LOCK_SLOTS}, test: sim/1)"
elif [ "${APP_TARGET_REQUIRE_HEAVY_LOCK:-0}" = "1" ]; then
  echo "❌ APP_TARGET_REQUIRE_HEAVY_LOCK=1 but ci-heavy-lock is missing on PATH" >&2
  exit 1
else
  mode="direct"
  lock_status="unavailable (direct execution)"
fi

run_phase1() {
  case "$mode" in
    runner)
      "$APP_TARGET_RUNNER" "${build_cmd[@]}"
      ;;
    heavy-lock)
      # Route Phase 1 through run-with-heavy-lock.py xcode <slots> for per-slot
      # PGID drain and xcode.inflight.json tracking while deferring caller cleanup
      # paths until Phase 2 completes (or cleaning on Phase 1 failure below).
      CI_HEAVY_LOCK_CLEANUP_PATHS="" python3 "${SCRIPT_DIR}/run-with-heavy-lock.py" xcode "$XCODE_LOCK_SLOTS" "${build_cmd[@]}"
      ;;
    direct)
      "${build_cmd[@]}"
      ;;
  esac
}

run_phase2() {
  case "$mode" in
    runner)
      "$APP_TARGET_RUNNER" "${test_cmd[@]}"
      ;;
    heavy-lock)
      python3 "${SCRIPT_DIR}/run-with-heavy-lock.py" sim 1 "${test_cmd[@]}"
      ;;
    direct)
      "${test_cmd[@]}"
      ;;
  esac
}

echo "🚦 Starting App target tests"
echo "Lock: ${lock_status}"
echo "Running (phase 1/2): ${build_cmd[*]}"
echo "Running (phase 2/2): ${test_cmd[*]}"
: > "$LOG_PATH"

echo "::group::App target build-for-testing output"
if run_phase1 2>&1 | tee -a "$LOG_PATH"; then
  status=0
else
  status=${PIPESTATUS[0]}
fi
echo "::endgroup::"

if [ "$status" -ne 0 ] && [ "$is_warm_reused" = "1" ]; then
  echo "⚠️ Warm DerivedData Phase 1 build failed (exit ${status}); invalidating poisoned cache and retrying once with a clean DerivedData directory..."
  retry_derived_data=""
  if [ -n "${APP_TARGET_WARM_LOCK_DIR:-}" ] \
    && [ -n "${APP_TARGET_WARM_SCRATCH_ROOT:-}" ] \
    && [ -n "${APP_TARGET_WARM_RUN_TAG:-}" ]; then
    retry_derived_data="$(python3 "${SCRIPT_DIR}/select-ci-scope.py" --warm-invalidate-for-retry \
      "$APP_TARGET_WARM_LOCK_DIR" "$APP_TARGET_WARM_SCRATCH_ROOT" "$DERIVED_DATA" "$APP_TARGET_WARM_RUN_TAG" || true)"
  else
    retry_derived_data="${RUNNER_TEMP:-/tmp}/DerivedData-clean-retry-$$"
    rm -rf "$retry_derived_data"
    mkdir -p -m 700 "$retry_derived_data"
    cleanup_ephemeral_retry_dd="$retry_derived_data"
  fi
  if [ -n "$retry_derived_data" ]; then
    DERIVED_DATA="$retry_derived_data"
    rebuild_xcodebuild_cmds
    echo "Running (phase 1/2 clean retry): ${build_cmd[*]}"
    : > "$LOG_PATH"
    echo "::group::App target build-for-testing clean retry output"
    if run_phase1 2>&1 | tee -a "$LOG_PATH"; then
      status=0
    else
      status=${PIPESTATUS[0]}
    fi
    echo "::endgroup::"
  fi
fi

if [ "$status" -eq 0 ]; then
  echo "::group::App target test-without-building output"
  if run_phase2 2>&1 | tee -a "$LOG_PATH"; then
    status=0
  else
    status=${PIPESTATUS[0]}
  fi
  echo "::endgroup::"
elif [ "$mode" = "heavy-lock" ] && [ -n "${CI_HEAVY_LOCK_CLEANUP_PATHS:-}" ]; then
  python3 "${SCRIPT_DIR}/run-with-heavy-lock.py" sim 1 /usr/bin/true >/dev/null 2>&1 || true
fi

if [ "$status" -eq 0 ]; then
  if [ -n "${cleanup_ephemeral_retry_dd:-}" ]; then
    rm -rf "$cleanup_ephemeral_retry_dd"
  fi
  echo "✅ App target tests passed"
  exit 0
fi

if [ -n "${cleanup_ephemeral_retry_dd:-}" ]; then
  rm -rf "$cleanup_ephemeral_retry_dd"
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
