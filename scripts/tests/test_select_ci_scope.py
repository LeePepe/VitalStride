"""Verify the CI scope contract and its package dependency coverage."""

import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SELECTOR = ROOT / 'scripts/ci/select-ci-scope.py'
SPM_PACKAGES = (
    'VitalModels', 'HealthKitService', 'AIService', 'VitalUI', 'TelemetryKit', 'DesignKit',
)
FLAGS = {f'spm_{package}' for package in SPM_PACKAGES} | {
    'run_app_target', 'run_ui_tests', 'run_swiftlint', 'run_prototype_build',
    'run_exercise_catalog', 'run_review_contracts',
}
CI_ENV_KEYS = {'GITHUB_EVENT_NAME', 'CI_BASE_SHA', 'CI_HEAD_SHA', 'GITHUB_OUTPUT'}


class SelectCIScopeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name)
        self.env = {
            key: value for key, value in os.environ.items()
            if key not in CI_ENV_KEYS and not key.startswith('GIT_')
        }
        self.env.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
        self.git('init', '-q')
        self.git('config', 'core.hooksPath', os.devnull)
        self.git('config', 'user.name', 'Scope Fixture')
        self.git('config', 'user.email', 'ci@example.invalid')
        self.base = self.commit_file('README.md')

    def git(self, *args):
        return subprocess.run(
            ['git', *args], cwd=self.repo, env=self.env, check=True, capture_output=True, text=True,
        ).stdout.strip()

    def commit_file(self, path):
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text('fixture\n', encoding='utf-8')
        self.git('add', '--', path)
        self.git('commit', '-qm', 'Add fixture')
        return self.git('rev-parse', 'HEAD')

    def select(self, *args, paths=None, env=None, cwd=None):
        command = [sys.executable, '-B', str(SELECTOR), *args]
        changed_files = None
        if paths is not None:
            command.append('--changed-files-stdin')
            changed_files = '\n'.join(paths)
        process = subprocess.run(
            command, cwd=cwd or self.repo, env={**self.env, **(env or {})}, input=changed_files,
            check=True, capture_output=True, text=True,
        )
        result = json.loads(process.stdout)
        self.assertEqual(process.stdout, json.dumps(result, indent=2, sort_keys=True) + '\n')
        return result

    def select_paths(self, *paths):
        return self.select('--event-name', 'pull_request', '--base-sha', self.base, paths=paths)

    def assert_scope(self, result, *enabled, full=False, reason='pr-diff'):
        self.assertEqual(result, {
            'full': full,
            'reason': reason,
            **{flag: full or flag in enabled for flag in FLAGS},
        })
        for flag in FLAGS | {'full'}:
            self.assertIs(type(result[flag]), bool)

    def test_app_ui_only(self):
        self.assert_scope(
            self.select_paths('VitalStride/Sources/Overview/HeartOverviewCard.swift'),
            'run_app_target', 'run_swiftlint',
        )

    def test_each_exercise_picker_ui_trigger(self):
        paths = (
            'VitalStride/Sources/ExercisePicker/ExercisePickerView.swift',
            'VitalStride/Sources/Previews/ExercisePickerPreviews.swift',
            'VitalStride/Sources/App/VitalStrideApp.swift',
            'VitalStrideUITests/ExercisePickerSearchFocusUITests.swift',
        )
        for path in paths:
            with self.subTest(path=path):
                self.assert_scope(
                    self.select_paths(path), 'run_app_target', 'run_ui_tests', 'run_swiftlint',
                )
        self.assert_scope(
            self.select_paths('VitalStride/Resources/Exercises.xcstrings', 'project.yml'),
            'run_app_target', 'run_ui_tests',
        )
        for path in ('VitalStride/Resources/Exercises.xcstrings', 'project.yml'):
            with self.subTest(path=path):
                self.assert_scope(self.select_paths(path), 'run_app_target', 'run_ui_tests')
        for path in (
            'Packages/VitalModels/Sources/VitalModels/Models/Exercise.swift',
            'Packages/VitalModels/Sources/VitalModels/Models/ExerciseSection.swift',
            'Packages/VitalModels/Sources/VitalModels/Persistence/ModelContainerConfiguration.swift',
        ):
            with self.subTest(path=path):
                self.assert_scope(
                    self.select_paths(path),
                    'spm_VitalModels', 'spm_HealthKitService', 'spm_VitalUI',
                    'run_app_target', 'run_ui_tests', 'run_swiftlint',
                )
        self.assert_scope(
            self.select_paths('Packages/VitalModels/Sources/VitalModels/Models/Workout.swift'),
            'spm_VitalModels', 'spm_HealthKitService', 'spm_VitalUI',
            'run_app_target', 'run_swiftlint',
        )

    def test_package_scopes(self):
        cases = {
            'VitalModels': ('spm_VitalModels', 'spm_HealthKitService', 'spm_VitalUI'),
            'HealthKitService': ('spm_HealthKitService',),
            'VitalUI': ('spm_VitalUI',),
            'MicroRSIKit': ('spm_AIService',),
            'AIService': ('spm_AIService',),
            'TelemetryKit': ('spm_TelemetryKit',),
            'DesignKit': ('spm_DesignKit', 'run_prototype_build', 'run_ui_tests'),
            'FlightKit': (),
        }
        for package, expected in cases.items():
            with self.subTest(package=package):
                self.assert_scope(
                    self.select_paths(f'Packages/{package}/Package.swift'),
                    'run_app_target', 'run_swiftlint', *expected,
                )

    def test_app_and_ci_helpers(self):
        for path in (
            'VitalStrideWidgets/Widget.swift', 'VitalStrideWatch Watch App/Watch.swift',
            'VitalStrideTests/Test.swift',
        ):
            with self.subTest(path=path):
                self.assert_scope(self.select_paths(path), 'run_app_target', 'run_swiftlint')
        for path in ('scripts/ci/run-app-target-tests.sh', 'scripts/ci/run-with-heavy-lock.py'):
            with self.subTest(path=path):
                self.assert_scope(self.select_paths(path), 'run_app_target', 'run_review_contracts')
        self.assert_scope(
            self.select_paths('scripts/ci/run-with-ephemeral-keychain.py'),
            'spm_AIService', 'run_app_target', 'run_review_contracts',
        )

    def test_unrelated_paths_do_not_run_build_jobs(self):
        cases = {
            'docs/adr/0099-test.md': (),
            'VitalStrideMac/MacRoot.swift': ('run_swiftlint',),
            'VitalStrideWatchTests/WatchTest.swift': ('run_swiftlint',),
            'docs/ExercisePicker.md': (),
            'specs/999-test/spec.md': (),
            'README.md': (),
            '.github/workflows/nested/review.yml': (),
            'VitalStride/Resources/Nested/exercises-test.json': ('run_app_target',),
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.assert_scope(self.select_paths(path), *expected)

    def test_lint_policy_step_scopes(self):
        cases = {
            'Prototype/Sources/Preview.swift': ('run_prototype_build', 'run_swiftlint'),
            'VitalStride/Resources/exercises-catalog.json': (
                'run_app_target', 'run_ui_tests', 'run_exercise_catalog',
            ),
            'scripts/validate_exercise_muscles.py': ('run_exercise_catalog',),
            '.github/workflows/codex-review-target.yml': ('run_review_contracts',),
            '.swiftlint.yml': ('run_swiftlint',),
            '.swiftlint-baseline.json': ('run_swiftlint',),
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.assert_scope(self.select_paths(path), *expected)

    def test_combines_paths(self):
        self.assert_scope(
            self.select_paths('Packages/VitalModels/README.md', 'Packages/TelemetryKit/README.md',
                              'scripts/validate_exercise_muscles.py'),
            'spm_VitalModels', 'spm_HealthKitService', 'spm_VitalUI', 'spm_TelemetryKit',
            'run_app_target', 'run_exercise_catalog',
        )

    def test_global_paths_fail_closed(self):
        for path in (
            '.github/workflows/ci.yml', 'scripts/ci/select-ci-scope.py', 'Package.resolved',
            'VitalStride.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved',
        ):
            with self.subTest(path=path):
                self.assert_scope(self.select_paths(path), full=True, reason='global-invalidation')

    def test_non_pr_events_fail_closed(self):
        for event in ('push', 'workflow_dispatch', 'schedule', ''):
            with self.subTest(event=event):
                self.assert_scope(
                    self.select('--event-name', event, paths=['README.md']),
                    full=True, reason='non-pr-event',
                )

    def test_missing_base_defaults_to_full(self):
        self.assert_scope(
            self.select('--event-name', 'pull_request'), full=True, reason='invalid-base-sha',
        )

    def test_invalid_endpoints_fail_closed_even_with_stdin(self):
        blob = self.git('rev-parse', 'HEAD:README.md')
        for endpoint in ('base', 'head'):
            for value in ('', '0' * 40, 'f' * 40, 'not-hex', blob):
                with self.subTest(endpoint=endpoint, value=value):
                    sha_args = {'base': self.base, 'head': self.base, endpoint: value}
                    self.assert_scope(
                        self.select(
                            '--event-name', 'pull_request', '--base-sha', sha_args['base'],
                            '--head-sha', sha_args['head'], paths=['README.md'],
                        ),
                        full=True, reason=f'invalid-{endpoint}-sha',
                    )

    def test_cli_errors_fail_closed(self):
        self.assert_scope(self.select('--base-sha'), full=True, reason='invalid-arguments')
        bad_out = subprocess.run(
            [
                sys.executable, '-B', str(SELECTOR), '--event-name', 'pull_request',
                '--base-sha', self.base, '--github-output', str(self.repo), '--changed-files-stdin',
            ],
            cwd=self.repo, env=self.env, input='README.md\n', capture_output=True, text=True,
        )
        self.assertEqual(1, bad_out.returncode)
        self.assertIn('failed to write GITHUB_OUTPUT', bad_out.stderr)

    def test_empty_git_diff_and_empty_stdin_fail_closed(self):
        for paths in (None, []):
            with self.subTest(paths=paths):
                self.assert_scope(
                    self.select('--event-name', 'pull_request', '--base-sha', self.base, paths=paths),
                    full=True, reason='empty-diff',
                )

    def test_unrelated_git_commits_fail_closed(self):
        tree = self.git('rev-parse', 'HEAD^{tree}')
        unrelated = self.git('commit-tree', tree, '-m', 'Unrelated root')
        self.assert_scope(
            self.select('--event-name', 'pull_request', '--base-sha', self.base, '--head-sha', unrelated),
            full=True, reason='git-diff-failed',
        )

    def test_git_integration_uses_merge_base_and_appends_output(self):
        advanced_base = self.commit_file('.github/workflows/ci.yml')
        self.git('checkout', '--detach', self.base)
        head = self.commit_file('VitalStride/Sources/Overview/Heart\nOverview Card.swift')
        output = self.repo / 'github-output'
        output.write_text('previous=preserved\n', encoding='utf-8')
        result = self.select(env={
            'GITHUB_EVENT_NAME': 'pull_request_target', 'CI_BASE_SHA': advanced_base,
            'CI_HEAD_SHA': head, 'GITHUB_OUTPUT': str(output),
        }, cwd=self.repo / 'VitalStride/Sources')
        self.assert_scope(result, 'run_app_target', 'run_swiftlint')
        expected = {**result, 'previous': 'preserved'}
        lines = output.read_text(encoding='utf-8').splitlines()
        self.assertEqual(lines[0], 'previous=preserved')
        self.assertEqual(len(lines), len(expected))
        self.assertEqual(dict(line.split('=', 1) for line in lines), {
            key: value if isinstance(value, str) else str(value).lower()
            for key, value in expected.items()
        })

    def test_git_rename_preserves_removed_global_path(self):
        base = self.commit_file('.github/workflows/ci.yml')
        self.git('mv', '.github/workflows/ci.yml', 'former-ci.yml')
        self.git('commit', '-qm', 'Move fixture')
        self.assert_scope(
            self.select('--event-name', 'pull_request', '--base-sha', base,
                        '--repo-root', str(self.repo), cwd=ROOT),
            full=True, reason='global-invalidation',
        )


class DependencyGraphTests(unittest.TestCase):
    def test_scope_map_matches_transitive_local_manifest_dependencies(self):
        def local_dependencies(manifest):
            proc = subprocess.run(
                ['swift', 'package', '--package-path', str(manifest.parent), 'dump-package'],
                check=True, capture_output=True, text=True,
            )
            payload = json.loads(proc.stdout)
            deps = set()
            for entry in payload.get('dependencies', ()):
                for fs in entry.get('fileSystem', ()):
                    dep_path = Path(fs['path']).resolve()
                    if dep_path.parent == (ROOT / 'Packages').resolve():
                        deps.add(dep_path.name)
            return deps

        dependencies = {
            manifest.parent.name: local_dependencies(manifest)
            for manifest in sorted((ROOT / 'Packages').glob('*/Package.swift'))
        }

        def closure(packages):
            pending = list(packages)
            visited = set()
            while pending:
                package = pending.pop()
                if package not in visited:
                    visited.add(package)
                    pending.extend(dependencies[package])
            return visited

        expected = {package: set() for package in dependencies}

        def apply_flag(packages, flag):
            for package in closure(packages):
                expected[package].add(flag)

        for package in SPM_PACKAGES:
            apply_flag([package], f'spm_{package}')
        apply_flag(local_dependencies(ROOT / 'Prototype/Package.swift'), 'run_prototype_build')
        project_packages = re.findall(
            r'^    path: Packages/([^/\s]+)\s*$', (ROOT / 'project.yml').read_text(encoding='utf-8'), re.M,
        )
        apply_flag(project_packages, 'run_app_target')

        self.assertEqual(runpy.run_path(str(SELECTOR))['PACKAGE_FLAGS'], expected)


class WarmDerivedDataSelfHealingTests(unittest.TestCase):
    def _load_selector_module(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location('select_ci_scope_test', SELECTOR)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod

    def test_safe_rmtree_handles_readonly_immutable_and_rejects_escapes(self):
        import stat
        mod = self._load_selector_module()
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            warm_root = tmp / 'DerivedData-ci-warm'
            warm_root.mkdir(mode=0o700)

            # (a) Read-only 0o555 dir + 0o444 file (simulating zh-Hans.lproj/Localizable.strings)
            poisoned = warm_root / 'ref-readonly-1234567890ab'
            lproj = poisoned / 'Build' / 'Products' / 'zh-Hans.lproj'
            lproj.mkdir(parents=True)
            strings_file = lproj / 'Localizable.strings'
            strings_file.write_text('/* cached */\n', encoding='utf-8')
            strings_file.chmod(0o444)
            lproj.chmod(0o555)
            poisoned.chmod(0o555)

            self.assertTrue(mod._safe_rmtree(poisoned, warm_root))
            self.assertFalse(poisoned.exists())

            # (b) UF_IMMUTABLE (chflags uchg) on macOS when permitted
            uf_immutable = getattr(stat, 'UF_IMMUTABLE', 0)
            if uf_immutable and hasattr(os, 'chflags'):
                imm_dir = warm_root / 'ref-immutable-1234567890ab'
                imm_sub = imm_dir / 'sub'
                imm_sub.mkdir(parents=True)
                imm_file = imm_sub / 'locked.strings'
                imm_file.write_text('locked\n', encoding='utf-8')
                try:
                    os.chflags(imm_file, uf_immutable)
                    os.chflags(imm_sub, uf_immutable)
                except OSError:
                    # EPERM in restricted environments — clean up and skip immutable assertion
                    self.assertTrue(mod._safe_rmtree(imm_dir, warm_root))
                else:
                    self.assertTrue(mod._safe_rmtree(imm_dir, warm_root))
                    self.assertFalse(imm_dir.exists())

            # (c) Rejects out-of-root paths, '..' traversal, and root itself
            outside_dir = tmp / 'outside-victim'
            outside_dir.mkdir()
            outside_file = outside_dir / 'keep.txt'
            outside_file.write_text('precious\n', encoding='utf-8')

            self.assertFalse(mod._safe_rmtree(outside_dir, warm_root))
            self.assertFalse(mod._safe_rmtree(warm_root, warm_root))
            self.assertFalse(mod._safe_rmtree(warm_root / '..', warm_root))
            self.assertFalse(mod._safe_rmtree(warm_root / '..' / 'outside-victim', warm_root))
            self.assertFalse(mod._safe_rmtree(warm_root / 'sub' / '..' / '..' / 'outside-victim', warm_root))
            self.assertTrue(outside_file.exists())

            # (d) Symlink at target pointing outside is unlinked without deleting outside target
            direct_link = warm_root / 'evil-direct-link'
            direct_link.symlink_to(outside_dir)
            self.assertTrue(mod._safe_rmtree(direct_link, warm_root))
            self.assertFalse(direct_link.is_symlink())
            self.assertTrue(outside_file.exists())

            # (e) Nested symlink inside target pointing outside is not traversed; outside stays intact
            nested_target = warm_root / 'ref-nested-link-1234567890ab'
            nested_target.mkdir()
            (nested_target / 'escape').symlink_to(outside_dir)
            self.assertTrue(mod._safe_rmtree(nested_target, warm_root))
            self.assertFalse(nested_target.exists())
            self.assertTrue(outside_file.exists())

            # (f) Path through symlinked intermediate directory pointing outside is rejected
            escape_parent = warm_root / 'escape-parent'
            escape_parent.symlink_to(outside_dir)
            self.assertFalse(mod._safe_rmtree(escape_parent / 'keep.txt', warm_root))
            self.assertTrue(outside_file.exists())
            escape_parent.unlink()

            # (g) Hard-linked regular file inside target is unlinked WITHOUT mutating shared inode mode
            shared_exec = outside_dir / 'shared-tool.sh'
            shared_exec.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
            shared_exec.chmod(0o755)
            hl_dir = warm_root / 'ref-hardlink-1234567890ab'
            hl_dir.mkdir()
            os.link(shared_exec, hl_dir / 'linked-tool.sh')
            self.assertTrue(mod._safe_rmtree(hl_dir, warm_root))
            self.assertFalse(hl_dir.exists())
            self.assertEqual(0o755, stat.S_IMODE(shared_exec.stat().st_mode))

    def test_symlinked_lease_dir_and_marker_nofollow_protection(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            lock_dir = tmp / 'locks'
            scratch = tmp / 'scratch'
            outside = tmp / 'outside'
            outside.mkdir()
            victim = outside / 'victim.txt'
            victim.write_text('keep-intact\n', encoding='utf-8')

            p1 = Path(subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-acquire', str(lock_dir), str(scratch), 'refs/pull/88/merge', '800-1'],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            lease_dir = scratch / 'DerivedData-ci-leases'
            poison_path = lease_dir / f'{p1.name}.poisoned'
            poison_path.symlink_to(victim)

            # --invalidate must atomically replace symlinked or hard-linked markers instead of truncating victim
            subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-release-and-prune', '--invalidate', str(lock_dir), str(scratch), 'refs/pull/88/merge', '800-1'],
                check=True, capture_output=True, text=True,
            )
            self.assertEqual('keep-intact\n', victim.read_text(encoding='utf-8'))

            p1b = Path(subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-acquire', str(lock_dir), str(scratch), 'refs/pull/88/merge', '800-1b'],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            hl_poison = lease_dir / f'{p1b.name}.poisoned'
            os.link(victim, hl_poison)
            subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-release-and-prune', '--invalidate', str(lock_dir), str(scratch), 'refs/pull/88/merge', '800-1b'],
                check=True, capture_output=True, text=True,
            )
            self.assertEqual('keep-intact\n', victim.read_text(encoding='utf-8'))

            # Symlinked DerivedData-ci-leases directory is rejected fail-closed
            import shutil as _shutil
            _shutil.rmtree(lease_dir)
            lease_dir.symlink_to(outside)
            res_sym = subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-acquire', str(lock_dir), str(scratch), 'refs/pull/88/merge', '800-2'],
                capture_output=True, text=True,
            )
            self.assertNotEqual(0, res_sym.returncode)
            self.assertIn('refusing symlinked directory', res_sym.stderr)

    def test_normalize_warm_dir_permissions_restores_writable_without_following_symlinks(self):
        import stat
        mod = self._load_selector_module()
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            warm_root = tmp / 'DerivedData-ci-warm'
            warm_root.mkdir(mode=0o700)
            outside_dir = tmp / 'outside'
            outside_dir.mkdir()
            outside_file = outside_dir / 'ro.txt'
            outside_file.write_text('keep-ro\n', encoding='utf-8')
            outside_file.chmod(0o444)

            target = warm_root / 'ref-norm-1234567890ab'
            sub = target / 'zh-Hans.lproj'
            sub.mkdir(parents=True)
            f = sub / 'Localizable.strings'
            f.write_text('hi\n', encoding='utf-8')
            (target / 'out-link').symlink_to(outside_dir)
            f.chmod(0o444)
            sub.chmod(0o555)

            mod._normalize_warm_dir_permissions(target, warm_root)
            self.assertEqual(0o700, stat.S_IMODE(sub.stat().st_mode) & 0o700)
            self.assertEqual(0o600, stat.S_IMODE(f.stat().st_mode) & 0o600)
            # Outside file through symlink was NOT modified
            self.assertEqual(0o444, stat.S_IMODE(outside_file.stat().st_mode))
            outside_file.chmod(0o644)

    def test_warm_release_invalidate_drained_and_undrained_lifecycle(self):
        import fcntl
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            lock_dir = tmp / 'locks'
            scratch = tmp / 'scratch'

            # Acquire warm dir and populate with read-only 0o555/0o444 files
            p1 = Path(subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-acquire', str(lock_dir), str(scratch), 'refs/pull/77/merge', '500-1'],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            lproj = p1 / 'Build' / 'zh-Hans.lproj'
            lproj.mkdir(parents=True)
            ro_file = lproj / 'Localizable.strings'
            ro_file.write_text('cached\n', encoding='utf-8')
            ro_file.chmod(0o444)
            lproj.chmod(0o555)

            # (a) Drained --invalidate deletes poisoned dir (even with 0o555/0o444) and clears .poisoned
            subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-release-and-prune', '--invalidate', str(lock_dir), str(scratch), 'refs/pull/77/merge', '500-1'],
                check=True, capture_output=True, text=True,
            )
            self.assertFalse(p1.exists(), 'drained --invalidate must delete poisoned warm DerivedData dir')
            self.assertFalse((scratch / 'DerivedData-ci-leases' / f'{p1.name}.poisoned').exists())

            # (b) Undrained --invalidate preserves dir on disk, writes .poisoned, and forces next acquire to isolate
            p2 = Path(subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-acquire', str(lock_dir), str(scratch), 'refs/pull/77/merge', '500-2'],
                check=True, capture_output=True, text=True,
            ).stdout.strip())
            self.assertEqual(p1, p2)
            (p2 / 'Build').mkdir(parents=True, exist_ok=True)
            (p2 / 'Build' / 'marker.txt').write_text('live\n', encoding='utf-8')

            inflight_file = lock_dir / 'xcode.slot-1.inflight.json'
            inflight_file.write_text('{"pgid": 99999999, "token": "live-tok"}', encoding='utf-8')
            held_fd = os.open(lock_dir / 'xcode.slot-1.flock', os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(held_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                subprocess.run(
                    [sys.executable, str(SELECTOR), '--warm-release-and-prune', '--invalidate', str(lock_dir), str(scratch), 'refs/pull/77/merge', '500-2'],
                    check=True, capture_output=True, text=True,
                )
                self.assertTrue(p2.is_dir(), 'undrained --invalidate must NOT delete dir under live process')
                poison_marker = scratch / 'DerivedData-ci-leases' / f'{p2.name}.poisoned'
                self.assertTrue(poison_marker.exists(), 'undrained --invalidate must write .poisoned marker')

                # Subsequent --warm-acquire for same ref must NOT hand out poisoned dir
                p_iso = Path(subprocess.run(
                    [sys.executable, str(SELECTOR), '--warm-acquire', str(lock_dir), str(scratch), 'refs/pull/77/merge', '500-3'],
                    check=True, capture_output=True, text=True,
                ).stdout.strip())
                self.assertNotEqual(p2, p_iso)
                self.assertTrue(p_iso.name.startswith('iso-'))
                self.assertTrue(p2.is_dir())
            finally:
                fcntl.flock(held_fd, fcntl.LOCK_UN)
                os.close(held_fd)
                inflight_file.unlink(missing_ok=True)

            # Once drained, next --warm-release-and-prune reaps the poisoned dir and clears .poisoned
            subprocess.run(
                [sys.executable, str(SELECTOR), '--warm-release-and-prune', str(lock_dir), str(scratch), 'refs/pull/77/merge', '500-3'],
                check=True, capture_output=True, text=True,
            )
            self.assertFalse(p2.exists(), 'drained release-and-prune must reap previously poisoned dir')
            self.assertFalse((scratch / 'DerivedData-ci-leases' / f'{p2.name}.poisoned').exists())
            self.assertTrue(p_iso.is_dir())
