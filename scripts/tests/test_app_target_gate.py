import fcntl
import os
import pathlib
import re
import select
import signal
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ci" / "run-app-target-tests.sh"
WORKFLOW = ROOT / ".github" / "workflows" / "ci.yml"
EXPECTED_BUILD_ARGV = [
    "xcodebuild",
    "build-for-testing",
    "-project",
    "VitalStride.xcodeproj",
    "-scheme",
    "VitalStride",
    "-destination",
    "platform=iOS Simulator,name=iPhone 17",
    "-skipPackagePluginValidation",
]
EXPECTED_TEST_ARGV = [
    "xcodebuild",
    "test-without-building",
    "-project",
    "VitalStride.xcodeproj",
    "-scheme",
    "VitalStride",
    "-destination",
    "platform=iOS Simulator,name=iPhone 17",
    "-skipPackagePluginValidation",
    "-skip-testing:VitalStrideTests/OverviewHealthSnapshotTests/loadAllMetrics",
]


class AppTargetGateRunnerTests(unittest.TestCase):
    def _wait_for_output(self, proc, marker, release_path, timeout=5.0):
        streamed = []
        deadline = time.monotonic() + timeout
        try:
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                ready, _, _ = select.select([proc.stdout], [], [], remaining)
                if not ready:
                    break
                line = proc.stdout.readline()
                if not line:
                    if proc.poll() is not None:
                        break
                    continue
                streamed.append(line)
                if marker in line:
                    self.assertIsNone(proc.poll())
                    return "".join(streamed)
            release_path.touch(exist_ok=True)
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=3)
            raise AssertionError(f"Timed out waiting for output marker {marker!r}. Collected output:\n{''.join(streamed)}")
        finally:
            release_path.touch(exist_ok=True)

    def test_controlled_failure_is_single_invocation_and_propagates_exit(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            count = tmp / "count.txt"
            args = tmp / "args.txt"
            release = tmp / "release.txt"
            fake = tmp / "fake-command.sh"
            fake.write_text(
                "#!/usr/bin/env bash\n"
                "count_file=\"${APP_TARGET_COUNT_FILE}\"\n"
                "args_file=\"${APP_TARGET_ARGS_FILE}\"\n"
                "release_file=\"${APP_TARGET_RELEASE_FILE}\"\n"
                "if [ -f \"$count_file\" ]; then\n"
                "  current=$(cat \"$count_file\")\n"
                "else\n"
                "  current=0\n"
                "fi\n"
                "next=$((current + 1))\n"
                "printf '%s\\n' \"$next\" > \"$count_file\"\n"
                "printf '%s\\n' \"$@\" > \"$args_file\"\n"
                "echo 'fake failure progress'\n"
                "while [ ! -f \"$release_file\" ]; do sleep 0.05; done\n"
                "exit 42\n",
                encoding="utf-8",
            )
            fake.chmod(0o755)

            env = os.environ.copy()
            env["APP_TARGET_RUNNER"] = str(fake)
            env["APP_TARGET_COUNT_FILE"] = str(count)
            env["APP_TARGET_ARGS_FILE"] = str(args)
            env["APP_TARGET_RELEASE_FILE"] = str(release)

            proc = subprocess.Popen(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
                env=env,
            )
            try:
                output = self._wait_for_output(proc, "fake failure progress", release)
                release.touch(exist_ok=True)
                remaining, _ = proc.communicate(timeout=10)
                output += remaining
                self.assertIn("Starting App target tests", output)
                self.assertIn("fake failure progress", output)
                self.assertIn("App target tests failed with exit status 42", output)
                self.assertIn("::group::App target build-for-testing output", output)
                self.assertNotIn("::group::App target test-without-building output", output)
                self.assertIn("::group::App target failure summary", output)
                self.assertEqual(output.count("::group::"), 2)
                self.assertEqual(output.count("::endgroup::"), 2)
                self.assertEqual(42, proc.returncode)
                self.assertEqual("1\n", count.read_text(encoding="utf-8"))
                recorded = args.read_text(encoding="utf-8").splitlines()
                self.assertEqual(EXPECTED_BUILD_ARGV, recorded)
            finally:
                release.touch(exist_ok=True)
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait(timeout=3)

    def test_controlled_success_is_single_invocation_and_returns_zero(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            count = tmp / "count.txt"
            args = tmp / "args.txt"
            release = tmp / "release.txt"
            fake = tmp / "fake-command.sh"
            fake.write_text(
                "#!/usr/bin/env bash\n"
                "count_file=\"${APP_TARGET_COUNT_FILE}\"\n"
                "args_file=\"${APP_TARGET_ARGS_FILE}\"\n"
                "release_file=\"${APP_TARGET_RELEASE_FILE}\"\n"
                "if [ -f \"$count_file\" ]; then\n"
                "  current=$(cat \"$count_file\")\n"
                "else\n"
                "  current=0\n"
                "fi\n"
                "next=$((current + 1))\n"
                "printf '%s\\n' \"$next\" > \"$count_file\"\n"
                "printf '===CALL %s===\\n' \"$next\" >> \"$args_file\"\n"
                "printf '%s\\n' \"$@\" >> \"$args_file\"\n"
                "if [ \"$next\" -eq 1 ]; then echo 'fake build progress'; exit 0; fi\n"
                "echo 'fake success progress'\n"
                "while [ ! -f \"$release_file\" ]; do sleep 0.05; done\n"
                "exit 0\n",
                encoding="utf-8",
            )
            fake.chmod(0o755)

            env = os.environ.copy()
            env["APP_TARGET_RUNNER"] = str(fake)
            env["APP_TARGET_COUNT_FILE"] = str(count)
            env["APP_TARGET_ARGS_FILE"] = str(args)
            env["APP_TARGET_RELEASE_FILE"] = str(release)

            proc = subprocess.Popen(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
                env=env,
            )
            try:
                output = self._wait_for_output(proc, "fake success progress", release)
                release.touch(exist_ok=True)
                remaining, _ = proc.communicate(timeout=10)
                output += remaining
                self.assertEqual(0, proc.returncode)
                self.assertEqual("2\n", count.read_text(encoding="utf-8"))
                self.assertIn("Starting App target tests", output)
                self.assertIn("App target tests passed", output)
                self.assertIn("fake build progress", output)
                self.assertIn("fake success progress", output)
                self.assertIn("::group::App target build-for-testing output", output)
                self.assertIn("::group::App target test-without-building output", output)
                self.assertEqual(output.count("::group::"), 2)
                self.assertEqual(output.count("::endgroup::"), 2)
                recorded = args.read_text(encoding="utf-8").splitlines()
                self.assertEqual(
                    ["===CALL 1===", *EXPECTED_BUILD_ARGV, "===CALL 2===", *EXPECTED_TEST_ARGV],
                    recorded,
                )
            finally:
                release.touch(exist_ok=True)
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait(timeout=3)

    def test_workflow_uses_single_fail_closed_runner(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        marker = "\n  app:\n"
        self.assertIn(marker, text)
        start = text.index(marker)
        end = text.index("\n  # ---- Job C (REQUIRED): lint + policy gates", start)
        app_block = text[start + len(marker):end]
        self.assertIn("name: App target", app_block)
        self.assertIn("runs-on: [self-hosted, xcode-heavy, sim-heavy]", app_block)
        self.assertIn(
            "github.event.pull_request == null || github.event.pull_request.head.repo.full_name == github.repository",
            app_block,
        )
        self.assertNotIn("sudo xcode-select", app_block)
        self.assertIn("scripts/ci/select-ci-scope.py --warm-acquire", app_block)
        self.assertIn("scripts/ci/select-ci-scope.py --warm-release-and-prune", app_block)
        self.assertIn("--warm-release-and-prune --invalidate", app_block)
        self.assertIn("id: app_tests", app_block)
        self.assertIn("APP_TARGET_WARM_LOCK_DIR=", app_block)
        self.assertIn("APP_TARGET_WARM_SCRATCH_ROOT=", app_block)
        self.assertIn("APP_TARGET_WARM_RUN_TAG:", app_block)
        self.assertIn("APP_TARGET_DERIVED_DATA_PATH=", app_block)
        self.assertIn("APP_TARGET_REQUIRE_HEAVY_LOCK: \"1\"", app_block)
        self.assertIn("APP_TARGET_SKIP_UI_TESTS:", app_block)
        self.assertNotIn("CI_HEAVY_LOCK_CLEANUP_PATHS=", app_block)
        self.assertIn("${RUNNER_TEMP}/DerivedData", app_block)
        self.assertEqual(1, app_block.count("bash scripts/ci/run-app-target-tests.sh"))
        self.assertNotIn("continue-on-error", app_block)
        self.assertNotIn("until [ \"$attempt\" -gt \"$max\" ]; do", app_block)
        self.assertNotIn("attempt=1", app_block)

    def test_derived_data_path_and_simctl_destination_resolution(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            args = tmp / "args.txt"
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            (fake_bin / "python3").symlink_to(sys.executable)

            fake_xcrun = fake_bin / "xcrun"
            fake_xcrun.write_text(
                "#!/usr/bin/env bash\n"
                "cat <<'EOF'\n"
                "{\n"
                '  "devices": {\n'
                '    "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [\n'
                '      {"name": "iPhone 16", "udid": "UDID-26-16", "isAvailable": true}\n'
                "    ],\n"
                '    "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [\n'
                '      {"name": "R3-VS-iPhone-16e", "udid": "UDID-27-16E", "isAvailable": true},\n'
                '      {"name": "iPhone 17", "udid": "UDID-27-17", "isAvailable": true}\n'
                "    ]\n"
                "  }\n"
                "}\n"
                "EOF\n",
                encoding="utf-8",
            )
            fake_xcrun.chmod(0o755)

            fake_xcodebuild = fake_bin / "xcodebuild"
            fake_xcodebuild.write_text(
                "#!/usr/bin/env bash\n"
                "printf '===PHASE===\\n' >> \"${APP_TARGET_ARGS_FILE}\"\n"
                "printf '%s\\n' \"$@\" >> \"${APP_TARGET_ARGS_FILE}\"\n"
                "exit 0\n",
                encoding="utf-8",
            )
            fake_xcodebuild.chmod(0o755)

            derived = tmp / "DerivedData"
            log_file = tmp / "app-target.log"
            env = os.environ.copy()
            env.pop("APP_TARGET_RUNNER", None)
            env.pop("APP_TARGET_DESTINATION", None)
            env.pop("GITHUB_ACTIONS", None)
            env.pop("APP_TARGET_SKIP_UI_TESTS", None)
            env["PATH"] = f"{fake_bin}:/usr/bin:/bin"
            env["APP_TARGET_ARGS_FILE"] = str(args)
            env["APP_TARGET_DERIVED_DATA_PATH"] = str(derived)
            env["APP_TARGET_LOG_PATH"] = str(log_file)

            res = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=env,
                timeout=10,
            )
            self.assertEqual(0, res.returncode, res.stdout + res.stderr)
            recorded = args.read_text(encoding="utf-8").splitlines()
            self.assertEqual(
                [
                    "===PHASE===",
                    "build-for-testing",
                    "-project",
                    "VitalStride.xcodeproj",
                    "-scheme",
                    "VitalStride",
                    "-destination",
                    "platform=iOS Simulator,id=UDID-27-17",
                    "-derivedDataPath",
                    str(derived),
                    "-skipPackagePluginValidation",
                    "===PHASE===",
                    "test-without-building",
                    "-project",
                    "VitalStride.xcodeproj",
                    "-scheme",
                    "VitalStride",
                    "-destination",
                    "platform=iOS Simulator,id=UDID-27-17",
                    "-derivedDataPath",
                    str(derived),
                    "-skipPackagePluginValidation",
                    "-skip-testing:VitalStrideTests/OverviewHealthSnapshotTests/loadAllMetrics",
                ],
                recorded,
            )

            # Dedicated CI simulator preference + APP_TARGET_SKIP_UI_TESTS=1
            fake_xcrun.write_text(
                "#!/usr/bin/env bash\n"
                "cat <<'EOF'\n"
                "{\n"
                '  "devices": {\n'
                '    "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [\n'
                '      {"name": "iPhone 17", "udid": "UDID-27-17", "isAvailable": true},\n'
                '      {"name": "CI-VS-iPhone-17", "udid": "UDID-CI-17", "isAvailable": true}\n'
                "    ]\n"
                "  }\n"
                "}\n"
                "EOF\n",
                encoding="utf-8",
            )
            args.unlink()
            ci_env = dict(env, GITHUB_ACTIONS="true", APP_TARGET_SKIP_UI_TESTS="1")
            res_ci = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=ci_env,
                timeout=10,
            )
            self.assertEqual(0, res_ci.returncode, res_ci.stdout + res_ci.stderr)
            recorded_ci = args.read_text(encoding="utf-8").splitlines()
            self.assertIn("platform=iOS Simulator,id=UDID-CI-17", recorded_ci)
            self.assertEqual(1, recorded_ci.count("-skip-testing:VitalStrideUITests"))

    def test_ci_heavy_lock_wrapping_and_direct_fallback(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            (fake_bin / "python3").symlink_to(sys.executable)

            fake_xcrun = fake_bin / "xcrun"
            fake_xcrun.write_text(
                "#!/usr/bin/env bash\n"
                "printf '%s\\n' '{\"devices\": {\"com.apple.CoreSimulator.SimRuntime.iOS-27-0\": "
                "[{\"name\": \"iPhone 17\", \"udid\": \"UDID-LOCK-17\", \"isAvailable\": true}]}}'\n",
                encoding="utf-8",
            )
            fake_xcrun.chmod(0o755)

            xcodebuild_args = tmp / "xcodebuild-args.txt"
            xcodebuild_count = tmp / "xcodebuild-count.txt"
            fake_xcodebuild = fake_bin / "xcodebuild"
            fake_xcodebuild.write_text(
                "#!/usr/bin/env bash\n"
                "count_file=\"${APP_TARGET_XCODEBUILD_COUNT_FILE}\"\n"
                "if [ -f \"$count_file\" ]; then current=$(cat \"$count_file\"); else current=0; fi\n"
                "next=$((current + 1))\n"
                "printf '%s\\n' \"$next\" > \"$count_file\"\n"
                "printf '===XCODEBUILD %s===\\n' \"$next\" >> \"${APP_TARGET_XCODEBUILD_ARGS_FILE}\"\n"
                "printf '%s\\n' \"$@\" >> \"${APP_TARGET_XCODEBUILD_ARGS_FILE}\"\n"
                "if [ \"$1\" = \"test-without-building\" ] && [ \"${APP_TARGET_XCODEBUILD_EXIT:-0}\" != \"0\" ]; then\n"
                "  echo 'Testing failed: synthetic lock failure'\n"
                "  exit \"${APP_TARGET_XCODEBUILD_EXIT:-0}\"\n"
                "fi\n"
                "if [ \"$1\" = \"build-for-testing\" ] && [ \"${APP_TARGET_BUILD_EXIT:-0}\" != \"0\" ]; then\n"
                "  echo 'BUILD FAILED: synthetic build lock failure'\n"
                "  exit \"${APP_TARGET_BUILD_EXIT:-0}\"\n"
                "fi\n"
                "exit 0\n",
                encoding="utf-8",
            )
            fake_xcodebuild.chmod(0o755)

            lock_args = tmp / "lock-args.txt"
            fake_lock = fake_bin / "ci-heavy-lock"
            fake_lock.write_text(
                "#!/usr/bin/env bash\n"
                "printf '===LOCK===\\n' >> \"${APP_TARGET_LOCK_ARGS_FILE}\"\n"
                "printf '%s\\n' \"$@\" >> \"${APP_TARGET_LOCK_ARGS_FILE}\"\n"
                "while [ $# -gt 0 ]; do\n"
                "  if [ \"$1\" = \"--\" ]; then shift; break; fi\n"
                "  shift\n"
                "done\n"
                "exec \"$@\"\n",
                encoding="utf-8",
            )
            fake_lock.chmod(0o755)

            base_env = os.environ.copy()
            base_env.pop("APP_TARGET_RUNNER", None)
            base_env.pop("APP_TARGET_DESTINATION", None)
            base_env.pop("APP_TARGET_DERIVED_DATA_PATH", None)
            base_env.pop("APP_TARGET_REQUIRE_HEAVY_LOCK", None)
            base_env.pop("GITHUB_ACTIONS", None)
            base_env.pop("APP_TARGET_SKIP_UI_TESTS", None)
            base_env["CI_HEAVY_LOCK_DIR"] = str(tmp / "locks")
            base_env["PATH"] = f"{fake_bin}:/usr/bin:/bin"
            base_env["APP_TARGET_LOCK_ARGS_FILE"] = str(lock_args)
            base_env["APP_TARGET_XCODEBUILD_ARGS_FILE"] = str(xcodebuild_args)
            base_env["APP_TARGET_XCODEBUILD_COUNT_FILE"] = str(xcodebuild_count)
            base_env["APP_TARGET_LOG_PATH"] = str(tmp / "with-lock.log")

            expected_build = [
                "xcodebuild",
                "build-for-testing",
                "-project",
                "VitalStride.xcodeproj",
                "-scheme",
                "VitalStride",
                "-destination",
                "platform=iOS Simulator,id=UDID-LOCK-17",
                "-skipPackagePluginValidation",
            ]
            expected_test = [
                "xcodebuild",
                "test-without-building",
                "-project",
                "VitalStride.xcodeproj",
                "-scheme",
                "VitalStride",
                "-destination",
                "platform=iOS Simulator,id=UDID-LOCK-17",
                "-skipPackagePluginValidation",
                "-skip-testing:VitalStrideTests/OverviewHealthSnapshotTests/loadAllMetrics",
            ]

            # (a) Fake ci-heavy-lock splits phase 1 (xcode 2) and phase 2 (sim 1)
            res_locked = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=base_env,
                timeout=10,
            )
            self.assertEqual(0, res_locked.returncode, res_locked.stdout + res_locked.stderr)
            self.assertIn("Lock: enabled (build: xcode/2, test: sim/1)", res_locked.stdout)
            self.assertEqual(
                [
                    "===LOCK===",
                    "--pool",
                    "xcode",
                    "--slots",
                    "2",
                    "--",
                    *expected_build,
                    "===LOCK===",
                    "--pool",
                    "sim",
                    "--slots",
                    "1",
                    "--",
                    *expected_test,
                ],
                lock_args.read_text(encoding="utf-8").splitlines(),
            )
            self.assertEqual("2\n", xcodebuild_count.read_text(encoding="utf-8"))
            self.assertEqual(
                [
                    "===XCODEBUILD 1===",
                    *expected_build[1:],
                    "===XCODEBUILD 2===",
                    *expected_test[1:],
                ],
                xcodebuild_args.read_text(encoding="utf-8").splitlines(),
            )
            # Phase 1 MUST route through run-with-heavy-lock.py xcode 2 (creating per-slot flock
            # and draining xcode.inflight.json / xcode.slot-*.inflight.json), NOT raw ci-heavy-lock!
            self.assertTrue((tmp / "locks" / "xcode.slot-1.flock").exists())
            self.assertTrue((tmp / "locks" / "xcode.slot-2.flock").exists())
            self.assertFalse((tmp / "locks" / "xcode.inflight.json").exists())
            self.assertFalse((tmp / "locks" / "xcode.slot-1.inflight.json").exists())
            self.assertTrue((tmp / "locks" / "sim.flock").exists())
            self.assertFalse((tmp / "locks" / "sim.inflight.json").exists())

            # Verify 2 concurrent xcode/2 builds run in parallel without blocking on a single flock,
            # while writing xcode.inflight.json + slot inflight state during execution
            slow_ready_1 = tmp / "slow1.ready"
            slow_ready_2 = tmp / "slow2.ready"
            slow_release = tmp / "slow.release"
            lock_helper = ROOT / "scripts" / "ci" / "run-with-heavy-lock.py"
            p1 = subprocess.Popen(
                [
                    sys.executable,
                    str(lock_helper),
                    "xcode",
                    "2",
                    "/bin/sh",
                    "-c",
                    f"touch {slow_ready_1}; while [ ! -f {slow_release} ]; do sleep 0.02; done",
                ],
                cwd=ROOT,
                env=base_env,
            )
            p2 = subprocess.Popen(
                [
                    sys.executable,
                    str(lock_helper),
                    "xcode",
                    "2",
                    "/bin/sh",
                    "-c",
                    f"touch {slow_ready_2}; while [ ! -f {slow_release} ]; do sleep 0.02; done",
                ],
                cwd=ROOT,
                env=base_env,
            )
            try:
                deadline = time.monotonic() + 5.0
                while not (slow_ready_1.exists() and slow_ready_2.exists()) and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(slow_ready_1.exists() and slow_ready_2.exists(), "2 concurrent xcode/2 slots must run in parallel")
                self.assertTrue((tmp / "locks" / "xcode.inflight.json").exists())
                self.assertTrue((tmp / "locks" / "xcode.slot-1.inflight.json").exists())
                self.assertTrue((tmp / "locks" / "xcode.slot-2.inflight.json").exists())
            finally:
                slow_release.touch(exist_ok=True)
                p1.wait(timeout=5)
                p2.wait(timeout=5)
            self.assertFalse((tmp / "locks" / "xcode.inflight.json").exists())
            self.assertFalse((tmp / "locks" / "xcode.slot-1.inflight.json").exists())
            self.assertFalse((tmp / "locks" / "xcode.slot-2.inflight.json").exists())

            # (b) Nonzero test exit under ci-heavy-lock preserves DerivedData during phase 1, cleans up after phase 2, and preserves failure summary
            xcodebuild_count.unlink()
            xcodebuild_args.unlink()
            lock_args.unlink()
            scratch_root = tmp / "managed-scratch"
            scratch_root.mkdir(mode=0o700)
            derived_cleanup_dir = scratch_root / "DerivedData-cleanup"
            derived_cleanup_dir.mkdir()
            (derived_cleanup_dir / "marker").write_text("x", encoding="utf-8")
            fail_env = dict(base_env)
            fail_env["APP_TARGET_XCODEBUILD_EXIT"] = "37"
            fail_env["APP_TARGET_LOG_PATH"] = str(tmp / "with-lock-fail.log")
            fail_env["CI_LOCK_MANAGED_SCRATCH_DIR"] = str(scratch_root)
            fail_env["CI_HEAVY_LOCK_CLEANUP_PATHS"] = str(derived_cleanup_dir)
            res_locked_fail = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=fail_env,
                timeout=10,
            )
            self.assertEqual(37, res_locked_fail.returncode)
            self.assertEqual("2\n", xcodebuild_count.read_text(encoding="utf-8"))
            self.assertFalse(derived_cleanup_dir.exists())
            self.assertIn("Testing failed: synthetic lock failure", res_locked_fail.stdout)

            # (c) APP_TARGET_REQUIRE_HEAVY_LOCK=1 rejects APP_TARGET_RUNNER override even when ci-heavy-lock exists
            xcodebuild_count.unlink()
            xcodebuild_args.unlink()
            conflict_env = dict(base_env)
            conflict_env["APP_TARGET_REQUIRE_HEAVY_LOCK"] = "1"
            conflict_env["APP_TARGET_RUNNER"] = "/usr/bin/true"
            conflict_env["APP_TARGET_LOG_PATH"] = str(tmp / "conflict-runner-lock.log")
            res_conflict = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=conflict_env,
                timeout=10,
            )
            self.assertEqual(1, res_conflict.returncode)
            self.assertIn("APP_TARGET_RUNNER cannot be set when APP_TARGET_REQUIRE_HEAVY_LOCK=1", res_conflict.stderr)
            self.assertFalse(xcodebuild_count.exists())

            # (d) ci-heavy-lock absent + APP_TARGET_REQUIRE_HEAVY_LOCK=1 fails closed
            fake_lock.unlink()
            req_env = dict(base_env)
            req_env["APP_TARGET_REQUIRE_HEAVY_LOCK"] = "1"
            req_env["APP_TARGET_LOG_PATH"] = str(tmp / "missing-required-lock.log")
            res_missing_req = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=req_env,
                timeout=10,
            )
            self.assertEqual(1, res_missing_req.returncode)
            self.assertIn("APP_TARGET_REQUIRE_HEAVY_LOCK=1", res_missing_req.stderr)
            self.assertFalse(xcodebuild_count.exists())

            # (e) ci-heavy-lock absent + portable invocation -> clean fallback to direct 2-phase xcodebuild
            base_env["APP_TARGET_LOG_PATH"] = str(tmp / "without-lock.log")
            res_direct = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=base_env,
                timeout=10,
            )
            self.assertEqual(0, res_direct.returncode, res_direct.stdout + res_direct.stderr)
            self.assertIn("Lock: unavailable (direct execution)", res_direct.stdout)
            self.assertEqual("2\n", xcodebuild_count.read_text(encoding="utf-8"))
            self.assertEqual(
                [
                    "===XCODEBUILD 1===",
                    *expected_build[1:],
                    "===XCODEBUILD 2===",
                    *expected_test[1:],
                ],
                xcodebuild_args.read_text(encoding="utf-8").splitlines(),
            )

    def test_ephemeral_keychain_helper_acquires_flock_and_restores_state(self):
        helper = ROOT / "scripts" / "ci" / "run-with-ephemeral-keychain.py"
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            orig_kc = tmp / "orig-login.keychain-db"
            orig_kc.write_text("orig", encoding="utf-8")
            sec_log = tmp / "security-calls.log"

            fake_security = fake_bin / "security"
            fake_security.write_text(
                "#!/usr/bin/env bash\n"
                "printf '%s\\n' \"$*\" >> \"${FAKE_SECURITY_LOG}\"\n"
                "case \"$1\" in\n"
                "  default-keychain)\n"
                "    if [ \"${FAKE_FAIL_SNAPSHOT:-0}\" = \"1\" ] && [ \"${4:-}\" != \"-s\" ]; then exit 1; fi\n"
                "    if [ \"${4:-}\" = \"-s\" ]; then\n"
                "      if [ \"${FAKE_FAIL_RESTORE:-0}\" = \"1\" ] && [ \"${5:-}\" = \"${FAKE_ORIG_KC}\" ]; then exit 1; fi\n"
                "      exit 0\n"
                "    fi\n"
                "    printf '    \"%s\"\\n' \"${FAKE_ORIG_KC}\"\n"
                "    ;;\n"
                "  list-keychains)\n"
                "    if [ \"${FAKE_FAIL_SNAPSHOT:-0}\" = \"1\" ] && [ \"${4:-}\" != \"-s\" ]; then exit 1; fi\n"
                "    if [ \"${4:-}\" = \"-s\" ]; then\n"
                "      if [ \"${FAKE_FAIL_RESTORE:-0}\" = \"1\" ] && [ \"${5:-}\" = \"${FAKE_ORIG_KC}\" ]; then exit 1; fi\n"
                "      exit 0\n"
                "    fi\n"
                "    printf '    \"%s\"\\n' \"${FAKE_ORIG_KC}\"\n"
                "    ;;\n"
                "  create-keychain)\n"
                "    touch \"$4\"\n"
                "    ;;\n"
                "  delete-keychain)\n"
                "    rm -f \"$2\"\n"
                "    ;;\n"
                "esac\n"
                "exit 0\n",
                encoding="utf-8",
            )
            fake_security.chmod(0o755)

            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:/usr/bin:/bin"
            env["CI_HEAVY_LOCK_DIR"] = str(tmp / "locks")
            env["FAKE_SECURITY_LOG"] = str(sec_log)
            env["FAKE_ORIG_KC"] = str(orig_kc)

            runner_temp = tmp / "runner-temp"
            res = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 7"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=env,
                timeout=10,
            )
            self.assertEqual(7, res.returncode)
            self.assertTrue((tmp / "locks" / "user-keychain.flock").exists())
            self.assertEqual([], list(runner_temp.glob("*.keychain-db")))
            calls = sec_log.read_text(encoding="utf-8").splitlines()
            self.assertTrue(any(c.startswith(f"list-keychains -d user -s {orig_kc}") for c in calls[-3:]))
            self.assertTrue(any(c == f"default-keychain -d user -s {orig_kc}" for c in calls[-3:]))

            # Snapshot failure refuses to mutate and exits non-zero
            sec_log.write_text("", encoding="utf-8")
            snap_env = dict(env, FAKE_FAIL_SNAPSHOT="1")
            res_snap = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=snap_env,
                timeout=10,
            )
            self.assertEqual(1, res_snap.returncode)
            self.assertNotIn("create-keychain", sec_log.read_text(encoding="utf-8"))

            # Restoration failure fails closed even when child command exits 0
            restore_env = dict(env, FAKE_FAIL_RESTORE="1")
            res_restore = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=restore_env,
                timeout=10,
            )
            self.assertEqual(1, res_restore.returncode)

            # Repeated SIGTERM cancellation kills grandchild process group and still restores keychain
            sec_log.write_text("", encoding="utf-8")
            grandchild_pid_file = tmp / "grandchild.pid"
            child_script = tmp / "spawn-grandchild.py"
            child_script.write_text(
                "import os, pathlib, signal, subprocess, sys, time\n"
                "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                "gc = subprocess.Popen([sys.executable, '-c', 'import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)'])\n"
                f"pathlib.Path({str(grandchild_pid_file)!r}).write_text(str(gc.pid), encoding='utf-8')\n"
                "time.sleep(60)\n",
                encoding="utf-8",
            )
            proc = subprocess.Popen(
                [sys.executable, str(helper), str(runner_temp), sys.executable, str(child_script)],
                cwd=ROOT,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=env,
            )
            deadline = time.monotonic() + 5.0
            while not grandchild_pid_file.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(grandchild_pid_file.exists())
            gc_pid = int(grandchild_pid_file.read_text(encoding="utf-8").strip())
            proc.send_signal(signal.SIGTERM)
            time.sleep(0.2)
            proc.send_signal(signal.SIGTERM)
            _, stderr_out = proc.communicate(timeout=15)
            self.assertNotEqual(0, proc.returncode, stderr_out)
            with self.assertRaises(ProcessLookupError):
                os.kill(gc_pid, 0)
            calls_cancel = sec_log.read_text(encoding="utf-8").splitlines()
            self.assertTrue(any(c.startswith(f"list-keychains -d user -s {orig_kc}") for c in calls_cancel[-3:]))
            self.assertTrue(any(c == f"default-keychain -d user -s {orig_kc}" for c in calls_cancel[-3:]))

            # Drain-timeout path preserves inflight state (orig_default, orig_list, kc_path, pgid)
            # without deleting/restoring prematurely; next caller restores original keychain BEFORE snapshot
            current_kc_file = tmp / "current-default.txt"
            current_kc_file.write_text(str(orig_kc), encoding="utf-8")
            fake_security.write_text(
                "#!/usr/bin/env bash\n"
                "printf '%s\\n' \"$*\" >> \"${FAKE_SECURITY_LOG}\"\n"
                "case \"$1\" in\n"
                "  default-keychain)\n"
                "    if [ \"${4:-}\" = \"-s\" ]; then\n"
                "      printf '%s' \"${5}\" > \"${FAKE_CURRENT_KC_FILE}\"\n"
                "      exit 0\n"
                "    fi\n"
                "    printf '    \"%s\"\\n' \"$(cat \"${FAKE_CURRENT_KC_FILE}\")\"\n"
                "    ;;\n"
                "  list-keychains)\n"
                "    if [ \"${4:-}\" = \"-s\" ]; then exit 0; fi\n"
                "    printf '    \"%s\"\\n' \"$(cat \"${FAKE_CURRENT_KC_FILE}\")\"\n"
                "    ;;\n"
                "  create-keychain)\n"
                "    touch \"$4\"\n"
                "    ;;\n"
                "  delete-keychain)\n"
                "    rm -f \"$2\"\n"
                "    ;;\n"
                "esac\n"
                "exit 0\n",
                encoding="utf-8",
            )
            fake_security.chmod(0o755)
            state_env = dict(env, FAKE_CURRENT_KC_FILE=str(current_kc_file))

            sec_log.write_text("", encoding="utf-8")
            sys.path.insert(0, str(ROOT / "scripts" / "ci"))
            import importlib.util
            spec = importlib.util.spec_from_file_location("ephemeral_kc", helper)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            orig_term = mod._terminate_verified_pgid
            try:
                mod._terminate_verified_pgid = lambda pgid, token, leader=None, grace_sec=2.0: False
                old_argv = sys.argv[:]
                old_env = os.environ.copy()
                try:
                    os.environ.update(state_env)
                    sys.argv = [str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"]
                    rc_undrained = mod.main()
                finally:
                    sys.argv = old_argv
                    os.environ.clear()
                    os.environ.update(old_env)
                self.assertEqual(1, rc_undrained)
                inflight_file = tmp / "locks" / "user-keychain.inflight.json"
                self.assertTrue(inflight_file.exists())
                # Ephemeral keychain is still current default and on disk while undrained
                abandoned_kcs = list(runner_temp.glob("*.keychain-db"))
                self.assertEqual(1, len(abandoned_kcs))
                self.assertEqual(str(abandoned_kcs[0].resolve()), str(pathlib.Path(current_kc_file.read_text(encoding="utf-8")).resolve()))
                undrained_calls = sec_log.read_text(encoding="utf-8").splitlines()
                self.assertFalse(any("delete-keychain" in c for c in undrained_calls))
            finally:
                mod._terminate_verified_pgid = orig_term

            # Next caller drains/cleans abandoned keychain and restores orig_kc instead of adopting abandoned kc
            res_recover = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=state_env,
                timeout=10,
            )
            self.assertEqual(0, res_recover.returncode, res_recover.stderr)
            self.assertFalse((tmp / "locks" / "user-keychain.inflight.json").exists())
            self.assertEqual(str(orig_kc), current_kc_file.read_text(encoding="utf-8"))
            self.assertEqual([], list(runner_temp.glob("*.keychain-db")))

            # Unrelated live PGID reuse refuses recovery without signaling the unrelated process group
            unrelated = subprocess.Popen(
                [sys.executable, "-c", "import time; time.sleep(60)"],
                start_new_session=True,
            )
            try:
                import json
                (tmp / "locks" / "user-keychain.inflight.json").write_text(
                    json.dumps(
                        {
                            "orig_default": str(orig_kc),
                            "orig_list": [str(orig_kc)],
                            "kc_path": str(runner_temp / "stale.keychain-db"),
                            "pgid": unrelated.pid,
                            "token": "mismatched-token",
                        }
                    ),
                    encoding="utf-8",
                )
                res_reused = subprocess.run(
                    [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                    cwd=ROOT,
                    capture_output=True,
                    text=True,
                    env=state_env,
                    timeout=10,
                )
                self.assertEqual(1, res_reused.returncode)
                self.assertIn("cannot verify identity of live PGID", res_reused.stderr)
                self.assertIsNone(unrelated.poll())
            finally:
                unrelated.terminate()
                try:
                    unrelated.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    unrelated.kill()
                    unrelated.wait(timeout=3)

            # Real orphan-recovery regression: immediate command exits immediately after spawning a
            # background grandchild; wrapper is SIGKILLed while worker still holds the group token;
            # subsequent run verifies the live PGID token, kills the orphan, and cleans up.
            (tmp / "locks" / "user-keychain.inflight.json").unlink(missing_ok=True)
            orphan_pid_file = tmp / "real-orphan.pid"
            orphan_spawner = tmp / "spawn-early-exit.py"
            orphan_spawner.write_text(
                "import pathlib, subprocess, sys\n"
                "gc = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
                f"pathlib.Path({str(orphan_pid_file)!r}).write_text(str(gc.pid), encoding='utf-8')\n"
                "sys.exit(0)\n",
                encoding="utf-8",
            )
            killed_wrapper = subprocess.Popen(
                [sys.executable, str(helper), str(runner_temp), sys.executable, str(orphan_spawner)],
                cwd=ROOT,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                env=state_env,
            )
            wait_end = time.monotonic() + 5.0
            while not orphan_pid_file.exists() and time.monotonic() < wait_end:
                time.sleep(0.05)
            self.assertTrue(orphan_pid_file.exists())
            time.sleep(0.2)  # spawner has exited, grandchild + token-bearing worker remain alive
            orphan_pid = int(orphan_pid_file.read_text(encoding="utf-8").strip())
            killed_wrapper.kill()
            killed_wrapper.wait(timeout=5)
            os.kill(orphan_pid, 0)  # confirm orphan is still alive after wrapper SIGKILL

            res_orphan_recover = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=state_env,
                timeout=15,
            )
            self.assertEqual(0, res_orphan_recover.returncode, res_orphan_recover.stderr)
            with self.assertRaises(ProcessLookupError):
                os.kill(orphan_pid, 0)
            self.assertFalse((tmp / "locks" / "user-keychain.inflight.json").exists())

            # Symlinked lock dir and out-of-root cleanup path are rejected
            sym_lock_dir = tmp / "symlink-locks"
            sym_lock_dir.symlink_to(tmp / "locks")
            sym_env = dict(state_env, CI_HEAVY_LOCK_DIR=str(sym_lock_dir))
            res_sym = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=sym_env,
                timeout=10,
            )
            self.assertEqual(1, res_sym.returncode)
            self.assertIn("refusing symlinked directory", res_sym.stderr)

            outside_env = dict(state_env, CI_EPHEMERAL_CLEANUP_PATHS=str(tmp / "outside-target"))
            res_outside = subprocess.run(
                [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=outside_env,
                timeout=10,
            )
            self.assertEqual(1, res_outside.returncode)
            self.assertIn("must be inside", res_outside.stderr)

            # Parent traversal paths ending in `..` or `sub/..` are rejected without deleting sibling files
            sentinel = tmp / "keep-alive.txt"
            sentinel.write_text("keep", encoding="utf-8")
            (runner_temp / "sub").mkdir(exist_ok=True)
            for dotdot_path in (f"{runner_temp}/..", f"{runner_temp}/sub/..", f"{runner_temp}/sub/../.."):
                traversal_env = dict(state_env, CI_EPHEMERAL_CLEANUP_PATHS=dotdot_path)
                res_trav = subprocess.run(
                    [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                    cwd=ROOT,
                    capture_output=True,
                    text=True,
                    env=traversal_env,
                    timeout=10,
                )
                self.assertEqual(1, res_trav.returncode)
                self.assertIn("must be inside", res_trav.stderr)
                self.assertTrue(sentinel.exists())

            # Intermediate symlink inside scratch root pointing outside + `..` or child path is rejected
            outside_dir = tmp / "outside-victim-dir"
            outside_dir.mkdir(exist_ok=True)
            victim_file = outside_dir / "victim.txt"
            victim_file.write_text("do-not-delete", encoding="utf-8")
            nested_link_parent = runner_temp / "a" / "b"
            nested_link_parent.mkdir(parents=True, exist_ok=True)
            escape_link = nested_link_parent / "escape-link"
            escape_link.symlink_to(outside_dir)
            for sym_escape in (
                f"{escape_link}/victim.txt",
                f"{escape_link}/../outside-victim-dir/victim.txt",
                f"{escape_link}/..",
            ):
                sym_escape_env = dict(state_env, CI_EPHEMERAL_CLEANUP_PATHS=sym_escape)
                res_sym_esc = subprocess.run(
                    [sys.executable, str(helper), str(runner_temp), "/bin/sh", "-c", "exit 0"],
                    cwd=ROOT,
                    capture_output=True,
                    text=True,
                    env=sym_escape_env,
                    timeout=10,
                )
                self.assertEqual(1, res_sym_esc.returncode)
                self.assertIn("must be inside", res_sym_esc.stderr)
                self.assertTrue(victim_file.exists())

    def test_ci_workflow_self_hosted_jobs_have_fork_guard_and_no_sudo_xcode_select(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertNotIn("macos-26", text)
        self.assertNotIn("sudo xcode-select", text)
        self.assertNotIn("/Applications/Xcode_26", text)
        self.assertEqual(2, text.count("runs-on: [self-hosted, ci-light]"))
        self.assertEqual(1, text.count("runs-on: [self-hosted, xcode-heavy, sim-heavy]"))
        self.assertNotIn("runs-on: [self-hosted, vitalstride-mac]", text)
        self.assertIn("${RUNNER_TEMP}/DerivedData", text)
        self.assertEqual(
            3,
            text.count(
                "if: ${{ github.event.pull_request == null || github.event.pull_request.head.repo.full_name == github.repository }}"
            ),
        )
        for check_name in ("    name: SPM ${{ matrix.package }}\n", "    name: App target\n", "    name: Lint & policy\n"):
            self.assertEqual(2, text.count(check_name))
        self.assertEqual(
            3,
            text.count(
                "if: ${{ github.event.pull_request != null && github.event.pull_request.head.repo.full_name != github.repository }}"
            ),
        )
        self.assertEqual(3, text.count("runs-on: ubuntu-latest"))
        for tool in ("xcodegen", "gitleaks", "swiftlint"):
            self.assertIn(f"command -v {tool} >/dev/null 2>&1 || brew install {tool}", text)

    def test_warm_derived_data_collision_resistance_and_leased_lru_pruning(self):
        helper = ROOT / "scripts" / "ci" / "select-ci-scope.py"
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            lock_dir = tmp / "locks"
            scratch = tmp / "scratch"
            p_slash = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/1/merge", "100-1"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            # Overlapping run on the same ref gets a disjoint-namespace isolated directory
            p_overlap = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/1/merge", "100-2"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            p_hash_ref = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/1/merge#100-2", "100-3"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            self.assertNotEqual(p_slash, p_overlap)
            self.assertNotEqual(p_overlap, p_hash_ref)
            self.assertTrue(pathlib.Path(p_overlap).name.startswith("iso-"))
            self.assertTrue(pathlib.Path(p_hash_ref).name.startswith("ref-"))

            p_slot = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/99/merge", "100-5"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            # If EITHER sim.inflight.json OR xcode.inflight.json (or xcode.slot-*.inflight.json) is
            # actively locked by a live holder, release-and-prune retains the lease EVEN past
            # WARM_LEASE_TTL_SECONDS AND skips LRU pruning!
            for inflight_name, flock_name, run_tag, ref_for_tag, orig_dir in (
                ("sim.inflight.json", "sim.flock", "100-2", "refs/pull/1/merge", p_overlap),
                ("xcode.inflight.json", "xcode.slot-1.flock", "100-3", "refs/pull/1/merge#100-2", p_hash_ref),
                ("xcode.slot-2.inflight.json", "xcode.slot-2.flock", "100-5", "refs/pull/99/merge", p_slot),
            ):
                inflight_file = lock_dir / inflight_name
                inflight_file.write_text('{"pgid": 99999999, "token": "live-tok"}', encoding="utf-8")
                held_fd = os.open(lock_dir / flock_name, os.O_CREAT | os.O_RDWR, 0o600)
                fcntl.flock(held_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                try:
                    subprocess.run(
                        [sys.executable, str(helper), "--warm-release-and-prune", str(lock_dir), str(scratch), ref_for_tag, run_tag],
                        check=True, capture_output=True, text=True,
                    )
                    undrained_leases = list((scratch / "DerivedData-ci-leases").glob(f"*.{run_tag}.lease"))
                    self.assertEqual(1, len(undrained_leases), f"locked {inflight_name} must prevent premature lease release")
                    expired_ts = time.time() - 10_000
                    os.utime(undrained_leases[0], (expired_ts, expired_ts))
                    p_rerun_while_inflight = subprocess.run(
                        [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), ref_for_tag, f"{run_tag}-rerun"],
                        check=True, capture_output=True, text=True,
                    ).stdout.strip()
                    self.assertNotEqual(orig_dir, p_rerun_while_inflight, f"locked {inflight_name} must prevent cache reuse while undrained")
                    self.assertTrue(pathlib.Path(orig_dir).is_dir(), f"locked {inflight_name} must prevent LRU pruning of undrained DerivedData")
                    self.assertTrue(undrained_leases[0].exists(), f"undrained lease must not expire via TTL while locked {inflight_name} exists")
                    self.assertTrue(inflight_file.exists(), f"locked {inflight_name} must NOT be reaped while flock is held")
                finally:
                    fcntl.flock(held_fd, fcntl.LOCK_UN)
                    os.close(held_fd)
                    inflight_file.unlink(missing_ok=True)
                subprocess.run(
                    [sys.executable, str(helper), "--warm-release-and-prune", str(lock_dir), str(scratch), ref_for_tag, f"{run_tag}-rerun"],
                    check=True, capture_output=True, text=True,
                )

            for ref, tag in (("refs/pull/1/merge", "100-2"), ("refs/pull/1/merge#100-2", "100-3"), ("refs/pull/99/merge", "100-5")):
                subprocess.run(
                    [sys.executable, str(helper), "--warm-release-and-prune", str(lock_dir), str(scratch), ref, tag],
                    check=True, capture_output=True, text=True,
                )

            p_dash = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs-pull-1-merge", "101-1"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            self.assertNotEqual(p_slash, p_dash)
            self.assertTrue(pathlib.Path(p_slash).is_dir())
            self.assertTrue(pathlib.Path(p_dash).is_dir())

            # Acquire 2 newer branches while refs/pull/1/merge (100-1) is still actively leased
            time.sleep(0.02)
            p_b3 = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/3/merge", "102-1"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            time.sleep(0.02)
            p_b4 = subprocess.run(
                [sys.executable, str(helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/4/merge", "103-1"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()

            # Release refs-pull-1-merge, 3, 4 while refs/pull/1/merge remains in-flight:
            # refs/pull/1/merge MUST survive even though it is oldest; oldest unleased dirs are evicted!
            for ref, tag in (("refs-pull-1-merge", "101-1"), ("refs/pull/3/merge", "102-1"), ("refs/pull/4/merge", "103-1")):
                subprocess.run(
                    [sys.executable, str(helper), "--warm-release-and-prune", str(lock_dir), str(scratch), ref, tag],
                    check=True, capture_output=True, text=True,
                )
            self.assertTrue(pathlib.Path(p_slash).is_dir(), "actively leased cache must not be pruned mid-run")
            self.assertFalse(pathlib.Path(p_dash).exists(), "oldest unleased cache should be pruned")
            self.assertTrue(pathlib.Path(p_b3).is_dir())
            self.assertTrue(pathlib.Path(p_b4).is_dir())

            # Once refs/pull/1/merge finishes and releases its lease, max 2 dirs remain
            subprocess.run(
                [sys.executable, str(helper), "--warm-release-and-prune", str(lock_dir), str(scratch), "refs/pull/1/merge", "100-1"],
                check=True, capture_output=True, text=True,
            )
            remaining = [p for p in (scratch / "DerivedData-ci-warm").iterdir() if p.is_dir()]
            self.assertEqual(2, len(remaining))

    def test_stale_slot_2_inflight_is_reaped_by_serial_slot_1_and_warm_prune_while_live_slot_2_is_preserved(self):
        scope_helper = ROOT / "scripts" / "ci" / "select-ci-scope.py"
        lock_helper = ROOT / "scripts" / "ci" / "run-with-heavy-lock.py"
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            lock_dir = tmp / "locks"
            scratch = tmp / "scratch"
            lock_dir.mkdir(mode=0o700)
            scratch.mkdir(mode=0o700)
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            fake_lock = fake_bin / "ci-heavy-lock"
            fake_lock.write_text(
                "#!/usr/bin/env bash\n"
                "while [ $# -gt 0 ]; do\n"
                "  if [ \"$1\" = \"--\" ]; then shift; break; fi\n"
                "  shift\n"
                "done\n"
                "exec \"$@\"\n",
                encoding="utf-8",
            )
            fake_lock.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:/usr/bin:/bin"
            env["CI_HEAVY_LOCK_DIR"] = str(lock_dir)
            env["CI_LOCK_MANAGED_SCRATCH_DIR"] = str(scratch)

            # Spawn a short-lived process group to get a guaranteed-dead PGID
            dead_proc = subprocess.Popen([sys.executable, "-c", "pass"], start_new_session=True)
            dead_proc.wait(timeout=5)
            dead_pgid = dead_proc.pid

            # Case 1: SIGKILLed slot-2 run leaves stale xcode.slot-2.inflight.json + xcode.inflight.json
            # (with no active flock on slot-2). A subsequent serial xcode/2 run acquires slot-1 ONLY,
            # opportunistically reaps stale slot-2, and clears xcode.inflight.json!
            stale_payload = f'{{"pgid": {dead_pgid}, "token": "dead-slot2-token", "cleanup_paths": []}}'
            (lock_dir / "xcode.slot-2.inflight.json").write_text(stale_payload, encoding="utf-8")
            (lock_dir / "xcode.inflight.json").write_text(stale_payload, encoding="utf-8")

            res_serial = subprocess.run(
                [sys.executable, str(lock_helper), "xcode", "2", "/usr/bin/true"],
                cwd=ROOT,
                env=env,
                capture_output=True,
                text=True,
                timeout=10,
            )
            self.assertEqual(0, res_serial.returncode, res_serial.stderr)
            self.assertFalse((lock_dir / "xcode.slot-2.inflight.json").exists(), "serial slot-1 run must reap unlocked dead slot-2")
            self.assertFalse((lock_dir / "xcode.inflight.json").exists(), "_sync_pool_mirror must clear stale xcode.inflight.json")

            # Case 2: Even if NO subsequent xcode lock is acquired, --warm-release-and-prune reaps
            # an unlocked dead slot-2 inflight file directly, releases leases, and enforces max-2 LRU!
            for idx in range(1, 5):
                subprocess.run(
                    [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), f"refs/pull/{idx}/merge", f"200-{idx}"],
                    check=True, capture_output=True, text=True,
                )
                time.sleep(0.02)
            (lock_dir / "xcode.slot-2.inflight.json").write_text(stale_payload, encoding="utf-8")
            (lock_dir / "xcode.inflight.json").write_text(stale_payload, encoding="utf-8")

            for idx in range(1, 5):
                subprocess.run(
                    [sys.executable, str(scope_helper), "--warm-release-and-prune", str(lock_dir), str(scratch), f"refs/pull/{idx}/merge", f"200-{idx}"],
                    check=True, capture_output=True, text=True,
                )
            self.assertFalse((lock_dir / "xcode.slot-2.inflight.json").exists(), "--warm-release-and-prune must reap unlocked dead slot-2")
            self.assertFalse((lock_dir / "xcode.inflight.json").exists(), "--warm-release-and-prune must clear stale mirror")
            self.assertEqual([], list((scratch / "DerivedData-ci-leases").glob("*.lease")))
            warm_dirs = [p for p in (scratch / "DerivedData-ci-warm").iterdir() if p.is_dir()]
            self.assertEqual(2, len(warm_dirs), "warm DerivedData must be pruned to max 2 dirs without unbounded growth")

            # Case 2b: Stale slot-1-ONLY case (xcode.slot-1.inflight.json + xcode.inflight.json, NO slot-2 file!):
            # reap_unlocked_pool_inflight must NOT hit slot_count <= 1 early return; it must clear BOTH files,
            # return False, and let --warm-release-and-prune release/prune cleanly!
            import importlib.util
            hl_spec = importlib.util.spec_from_file_location("run_with_heavy_lock_test", lock_helper)
            hl_mod = importlib.util.module_from_spec(hl_spec)
            hl_spec.loader.exec_module(hl_mod)
            (lock_dir / "xcode.slot-2.inflight.json").unlink(missing_ok=True)
            (lock_dir / "xcode.slot-1.inflight.json").write_text(stale_payload, encoding="utf-8")
            (lock_dir / "xcode.inflight.json").write_text(stale_payload, encoding="utf-8")
            self.assertFalse(
                hl_mod.reap_unlocked_pool_inflight(str(lock_dir), str(scratch), "xcode"),
                "reap_unlocked_pool_inflight must return False after reaping stale slot-1-only state",
            )
            self.assertFalse((lock_dir / "xcode.slot-1.inflight.json").exists())
            self.assertFalse((lock_dir / "xcode.inflight.json").exists(), "stale slot-1-only mirror must be cleared")

            p_slot1_only = subprocess.run(
                [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/88/merge", "201-1"],
                check=True, capture_output=True, text=True,
            ).stdout.strip()
            (lock_dir / "xcode.slot-1.inflight.json").write_text(stale_payload, encoding="utf-8")
            (lock_dir / "xcode.inflight.json").write_text(stale_payload, encoding="utf-8")
            subprocess.run(
                [sys.executable, str(scope_helper), "--warm-release-and-prune", str(lock_dir), str(scratch), "refs/pull/88/merge", "201-1"],
                check=True, capture_output=True, text=True,
            )
            self.assertFalse((lock_dir / "xcode.slot-1.inflight.json").exists())
            self.assertFalse((lock_dir / "xcode.inflight.json").exists())
            self.assertEqual([], list((scratch / "DerivedData-ci-leases").glob("*.lease")))
            self.assertEqual(2, len([p for p in (scratch / "DerivedData-ci-warm").iterdir() if p.is_dir()]))
            _ = p_slot1_only

            # Case 3 (Companion negative test): A LIVE/LOCKED slot-2 inflight state is NOT reaped
            # by either a serial slot-1 run or --warm-release-and-prune, and STILL blocks lease release/pruning!
            slot1_hold = os.open(lock_dir / "xcode.slot-1.flock", os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(slot1_hold, fcntl.LOCK_EX | fcntl.LOCK_NB)
            slot2_ready = tmp / "slot2-live.ready"
            slot2_release = tmp / "slot2-live.release"
            live_slot2 = subprocess.Popen(
                [
                    sys.executable,
                    str(lock_helper),
                    "xcode",
                    "2",
                    "/bin/sh",
                    "-c",
                    f"touch {slot2_ready}; while [ ! -f {slot2_release} ]; do sleep 0.02; done",
                ],
                cwd=ROOT,
                env=env,
            )
            try:
                deadline = time.monotonic() + 5.0
                while not slot2_ready.exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(slot2_ready.exists(), "live runner must acquire slot-2 while slot-1 is held")
                # Release slot-1 so slot-1 is free while slot-2 remains actively locked!
                fcntl.flock(slot1_hold, fcntl.LOCK_UN)
                os.close(slot1_hold)
                slot1_hold = -1

                p_live_ref = subprocess.run(
                    [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/50/merge", "300-1"],
                    check=True, capture_output=True, text=True,
                ).stdout.strip()
                p_extra = subprocess.run(
                    [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/51/merge", "300-2"],
                    check=True, capture_output=True, text=True,
                ).stdout.strip()

                # Run a serial slot-1 job while slot-2 is live: must NOT reap slot-2!
                res_slot1 = subprocess.run(
                    [sys.executable, str(lock_helper), "xcode", "2", "/usr/bin/true"],
                    cwd=ROOT,
                    env=env,
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                self.assertEqual(0, res_slot1.returncode, res_slot1.stderr)
                self.assertTrue((lock_dir / "xcode.slot-2.inflight.json").exists(), "live slot-2 inflight must NOT be reaped by slot-1")
                self.assertTrue((lock_dir / "xcode.inflight.json").exists(), "mirror must remain present while slot-2 is live")

                # Run --warm-release-and-prune while slot-2 is live: must retain leases and skip pruning!
                for ref, tag in (("refs/pull/50/merge", "300-1"), ("refs/pull/51/merge", "300-2")):
                    subprocess.run(
                        [sys.executable, str(scope_helper), "--warm-release-and-prune", str(lock_dir), str(scratch), ref, tag],
                        check=True, capture_output=True, text=True,
                    )
                self.assertTrue((lock_dir / "xcode.slot-2.inflight.json").exists(), "live slot-2 must survive warm-release-and-prune")
                self.assertEqual(1, len(list((scratch / "DerivedData-ci-leases").glob("*.300-1.lease"))))
                self.assertTrue(pathlib.Path(p_live_ref).is_dir())
                self.assertTrue(pathlib.Path(p_extra).is_dir())
                self.assertGreaterEqual(len([p for p in (scratch / "DerivedData-ci-warm").iterdir() if p.is_dir()]), 3)
            finally:
                if slot1_hold >= 0:
                    fcntl.flock(slot1_hold, fcntl.LOCK_UN)
                    os.close(slot1_hold)
                slot2_release.touch(exist_ok=True)
                live_slot2.wait(timeout=5)

    def test_warm_reused_phase1_failure_retries_once_clean_and_cold_does_not_retry(self):
        scope_helper = ROOT / "scripts" / "ci" / "select-ci-scope.py"
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = pathlib.Path(tmpdir)
            lock_dir = tmp / "locks"
            scratch = tmp / "scratch"
            count_file = tmp / "count.txt"
            dd_log = tmp / "dd-paths.txt"

            fake_runner = tmp / "fake-runner.sh"
            fake_runner.write_text(
                "#!/usr/bin/env bash\n"
                "count_file=\"${TEST_COUNT_FILE}\"\n"
                "dd_log=\"${TEST_DD_LOG}\"\n"
                "if [ -f \"$count_file\" ]; then cur=$(cat \"$count_file\"); else cur=0; fi\n"
                "next=$((cur + 1))\n"
                "printf '%s\\n' \"$next\" > \"$count_file\"\n"
                "dd_path=\"\"\n"
                "prev=\"\"\n"
                "for arg in \"$@\"; do\n"
                "  if [ \"$prev\" = \"-derivedDataPath\" ]; then dd_path=\"$arg\"; fi\n"
                "  prev=\"$arg\"\n"
                "done\n"
                "printf '%s:%s\\n' \"$2\" \"$dd_path\" >> \"$dd_log\"\n"
                "if [ \"$2\" = \"build-for-testing\" ]; then\n"
                "  if [ \"$next\" -eq 1 ]; then\n"
                "    echo 'error: remove failed: Invalid argument (22)'\n"
                "    echo '** TEST BUILD FAILED **'\n"
                "    exit 65\n"
                "  fi\n"
                "  if [ \"${TEST_RETRY_ALSO_FAIL:-0}\" = \"1\" ]; then\n"
                "    echo 'error: real Swift compiler error on clean build'\n"
                "    exit 66\n"
                "  fi\n"
                "fi\n"
                "exit 0\n",
                encoding="utf-8",
            )
            fake_runner.chmod(0o755)

            # (a) Pre-existing warm DerivedData failing Phase 1 triggers 1-shot clean retry -> succeeds (3 calls total)
            warm_dd = pathlib.Path(subprocess.run(
                [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/42/merge", "700-1"],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            lproj = warm_dd / "Build" / "zh-Hans.lproj"
            lproj.mkdir(parents=True)
            ro_strings = lproj / "Localizable.strings"
            ro_strings.write_text("stale\n", encoding="utf-8")
            ro_strings.chmod(0o444)
            lproj.chmod(0o555)

            env = os.environ.copy()
            env["APP_TARGET_RUNNER"] = str(fake_runner)
            env["APP_TARGET_DERIVED_DATA_PATH"] = str(warm_dd)
            env["APP_TARGET_WARM_LOCK_DIR"] = str(lock_dir)
            env["APP_TARGET_WARM_SCRATCH_ROOT"] = str(scratch)
            env["APP_TARGET_WARM_RUN_TAG"] = "700-1"
            env["APP_TARGET_LOG_PATH"] = str(tmp / "retry-pass.log")
            env["TEST_COUNT_FILE"] = str(count_file)
            env["TEST_DD_LOG"] = str(dd_log)

            res_retry_ok = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=env,
                timeout=15,
            )
            self.assertEqual(0, res_retry_ok.returncode, res_retry_ok.stdout + res_retry_ok.stderr)
            self.assertEqual("3\n", count_file.read_text(encoding="utf-8"))
            self.assertIn("invalidating poisoned cache and retrying once with a clean DerivedData directory", res_retry_ok.stdout)
            calls = dd_log.read_text(encoding="utf-8").splitlines()
            self.assertEqual(3, len(calls))
            self.assertEqual(f"build-for-testing:{warm_dd}", calls[0])
            retry_dd = calls[1].split(":", 1)[1]
            self.assertNotEqual(str(warm_dd), retry_dd)
            self.assertEqual(f"build-for-testing:{retry_dd}", calls[1])
            self.assertEqual(f"test-without-building:{retry_dd}", calls[2])
            self.assertFalse(warm_dd.exists(), "poisoned warm DerivedData must be cleaned up when drained")

            # (b) When the clean retry ALSO fails, stops after 1 retry (2 invocations) and returns real exit status
            count_file.unlink()
            dd_log.unlink()
            warm_dd2 = pathlib.Path(subprocess.run(
                [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/43/merge", "700-2"],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            (warm_dd2 / "Build").mkdir(parents=True)
            (warm_dd2 / "Build" / "prev.o").write_text("old\n", encoding="utf-8")

            env_fail = dict(
                env,
                APP_TARGET_DERIVED_DATA_PATH=str(warm_dd2),
                APP_TARGET_WARM_RUN_TAG="700-2",
                APP_TARGET_LOG_PATH=str(tmp / "retry-fail.log"),
                TEST_RETRY_ALSO_FAIL="1",
            )
            res_retry_fail = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=env_fail,
                timeout=15,
            )
            self.assertEqual(66, res_retry_fail.returncode)
            self.assertEqual("2\n", count_file.read_text(encoding="utf-8"))
            self.assertIn("real Swift compiler error on clean build", res_retry_fail.stdout)

            # (c) Cold / empty DerivedData failing Phase 1 does NOT retry (1 invocation only)
            count_file.unlink()
            dd_log.unlink()
            cold_dd = pathlib.Path(subprocess.run(
                [sys.executable, str(scope_helper), "--warm-acquire", str(lock_dir), str(scratch), "refs/pull/44/merge", "700-3"],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            env_cold = dict(
                env,
                APP_TARGET_DERIVED_DATA_PATH=str(cold_dd),
                APP_TARGET_WARM_RUN_TAG="700-3",
                APP_TARGET_LOG_PATH=str(tmp / "cold-fail.log"),
            )
            env_cold.pop("TEST_RETRY_ALSO_FAIL", None)
            res_cold = subprocess.run(
                ["bash", str(SCRIPT)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                env=env_cold,
                timeout=15,
            )
            self.assertEqual(65, res_cold.returncode)
            self.assertEqual("1\n", count_file.read_text(encoding="utf-8"))
            self.assertNotIn("retrying once with a clean DerivedData directory", res_cold.stdout)


if __name__ == "__main__":
    unittest.main()
