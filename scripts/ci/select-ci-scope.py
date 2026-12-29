#!/usr/bin/env python3
"""Select expensive CI steps without changing the required check names."""

import argparse
import json
import os
import re
import subprocess
import sys


SPM_PACKAGES = (
    "VitalModels", "HealthKitService", "AIService", "VitalUI", "TelemetryKit", "DesignKit",
)
FLAGS = tuple(f"spm_{package}" for package in SPM_PACKAGES) + (
    "run_app_target", "run_ui_tests", "run_swiftlint", "run_prototype_build",
    "run_exercise_catalog", "run_review_contracts",
)
PACKAGE_FLAGS = {
    "VitalModels": {"spm_VitalModels", "spm_HealthKitService", "spm_VitalUI", "run_app_target"},
    "HealthKitService": {"spm_HealthKitService", "run_app_target"},
    "AIService": {"spm_AIService", "run_app_target"},
    "VitalUI": {"spm_VitalUI", "run_app_target"},
    "TelemetryKit": {"spm_TelemetryKit", "run_app_target"},
    "DesignKit": {"spm_DesignKit", "run_app_target", "run_prototype_build"},
    "FlightKit": {"run_app_target"},
    "MicroRSIKit": {"spm_AIService", "run_app_target"},
}
APP_PREFIXES = (
    "VitalStride/", "VitalStrideWidgets/", "VitalStrideWatch Watch App/",
    "VitalStrideTests/", "VitalStrideUITests/",
)
APP_FILES = {
    "project.yml", "scripts/ci/run-app-target-tests.sh", "scripts/ci/run-with-heavy-lock.py",
}
UI_TEST_FILES = {
    "project.yml", "VitalStride/Resources/Exercises.xcstrings",
    "VitalStride/Sources/App/VitalStrideApp.swift",
}
GLOBAL_FILES = {".github/workflows/ci.yml", "scripts/ci/select-ci-scope.py"}
PR_EVENTS = {"pull_request", "pull_request_target"}


class ScopeError(Exception):
    """An input or Git failure that requires running all CI steps."""


class ScopeArgumentParser(argparse.ArgumentParser):
    def error(self, message: str) -> None:
        raise ScopeError("invalid-arguments")


def summary(reason: str, *, full: bool = False, enabled: set[str] = frozenset()) -> dict:
    return {"full": full, "reason": reason, **{flag: full or flag in enabled for flag in FLAGS}}


def classify(paths: list[str]) -> dict:
    if not paths:
        return summary("empty-diff", full=True)

    enabled = set()
    ui_change = False
    for path in paths:
        parent, _, filename = path.rpartition("/")
        if path in GLOBAL_FILES or filename == "Package.resolved":
            return summary("global-invalidation", full=True)

        if path.startswith("Packages/"):
            package, separator, _ = path.removeprefix("Packages/").partition("/")
            if separator:
                enabled.update(PACKAGE_FLAGS.get(package, ()))
        if path == "scripts/ci/run-with-ephemeral-keychain.py":
            enabled.update(PACKAGE_FLAGS["AIService"])
        if path.startswith(APP_PREFIXES) or path in APP_FILES:
            enabled.add("run_app_target")

        catalog = (
            parent == "VitalStride/Resources"
            and filename.startswith("exercises-")
            and filename.endswith(".json")
        )
        if path.endswith(".swift") or path in {".swiftlint.yml", ".swiftlint-baseline.json"}:
            enabled.add("run_swiftlint")
        if path.startswith("Prototype/"):
            enabled.add("run_prototype_build")
        if catalog or path == "scripts/validate_exercise_muscles.py":
            enabled.add("run_exercise_catalog")
        if path.startswith("scripts/ci/") or (parent == ".github/workflows" and "review" in filename):
            enabled.add("run_review_contracts")

        ui_change = ui_change or (
            catalog
            or path in UI_TEST_FILES
            or path.startswith(("VitalStrideUITests/", "Packages/DesignKit/"))
            or (path.startswith("VitalStride/") and "ExercisePicker" in path)
        )

    if ui_change and "run_app_target" in enabled:
        enabled.add("run_ui_tests")
    return summary("pr-diff", enabled=enabled)


def git(repo_root: str | None, reason: str, *args: str) -> bytes:
    try:
        return subprocess.run(
            ["git", *args], cwd=repo_root, capture_output=True, check=True,
        ).stdout
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise ScopeError(reason) from error


def commit_oid(repo_root: str, value: str, endpoint: str) -> str:
    reason = f"invalid-{endpoint}-sha"
    default_head = endpoint == "head" and value == "HEAD"
    if not default_head and (not re.fullmatch(r"[0-9a-fA-F]{4,64}", value) or not value.strip("0")):
        raise ScopeError(reason)
    oid = git(repo_root, reason, "rev-parse", "--verify", "--end-of-options", f"{value}^{{commit}}")
    resolved = os.fsdecode(oid).rstrip("\n")
    if not default_head and not resolved.startswith(value.lower()):
        raise ScopeError(reason)
    return resolved


def select_scope(args: argparse.Namespace) -> dict:
    if args.event_name not in PR_EVENTS:
        return summary("non-pr-event", full=True)

    repo_root = args.repo_root or os.fsdecode(
        git(None, "repo-root-unavailable", "rev-parse", "--show-toplevel").removesuffix(b"\n")
    )
    base = commit_oid(repo_root, args.base_sha, "base")
    head = commit_oid(repo_root, args.head_sha, "head")
    if args.changed_files_stdin:
        try:
            paths = sys.stdin.read().split("\n")
        except (OSError, UnicodeError) as error:
            raise ScopeError("stdin-read-error") from error
    else:
        diff = git(
            repo_root, "git-diff-failed", "diff", "--name-only", "-z", "--no-renames",
            "--no-relative", "--ignore-submodules=none", f"{base}...{head}", "--",
        )
        paths = os.fsdecode(diff).split("\0")
    return classify([path for path in paths if path])


def main() -> None:
    parser = ScopeArgumentParser(description=__doc__)
    parser.add_argument("--event-name", default=os.environ.get("GITHUB_EVENT_NAME", ""))
    parser.add_argument("--base-sha", default=os.environ.get("CI_BASE_SHA", ""))
    parser.add_argument("--head-sha", default=os.environ.get("CI_HEAD_SHA", "HEAD"))
    parser.add_argument("--repo-root")
    github_output = os.environ.get("GITHUB_OUTPUT", "")
    parser.add_argument("--github-output", default=github_output)
    parser.add_argument("--changed-files-stdin", action="store_true")

    try:
        args = parser.parse_args()
        github_output = args.github_output
        result = select_scope(args)
    except ScopeError as error:
        result = summary(str(error), full=True)

    if github_output:
        try:
            with open(github_output, "a", encoding="utf-8") as output:
                output.writelines(
                    f"{key}={value if isinstance(value, str) else str(value).lower()}\n"
                    for key, value in sorted(result.items())
                )
        except (OSError, ValueError):
            result = summary("github-output-error", full=True)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
