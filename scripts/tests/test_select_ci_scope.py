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
