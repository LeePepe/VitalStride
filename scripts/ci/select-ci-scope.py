#!/usr/bin/env python3
"""Select expensive CI steps without changing the required check names."""

import argparse
import fcntl
import hashlib
import importlib.util
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time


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
WARM_LEASE_TTL_SECONDS = 7200
WARM_MAX_UNLEASED_DIRS = 2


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
            or path.startswith("Packages/VitalModels/Sources/VitalModels/Models/Exercise")
            or path == "Packages/VitalModels/Sources/VitalModels/Persistence/ModelContainerConfiguration.swift"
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


def warm_branch_key(raw: str, *, isolated_tag: str = "") -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", raw).strip("-")[:32] or "main"
    if isolated_tag:
        digest = hashlib.sha256(f"iso\0{raw}\0{isolated_tag}".encode("utf-8")).hexdigest()[:12]
        return f"iso-{slug}-{digest}"
    digest = hashlib.sha256(f"ref\0{raw}".encode("utf-8")).hexdigest()[:12]
    return f"ref-{slug}-{digest}"


_HEAVY_LOCK_MOD = None


def _heavy_lock_helper():
    global _HEAVY_LOCK_MOD
    if _HEAVY_LOCK_MOD is None:
        helper_path = pathlib.Path(__file__).resolve().with_name("run-with-heavy-lock.py")
        spec = importlib.util.spec_from_file_location("run_with_heavy_lock", helper_path)
        if spec is None or spec.loader is None:
            raise RuntimeError(f"cannot load {helper_path}")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _HEAVY_LOCK_MOD = mod
    return _HEAVY_LOCK_MOD


def _has_app_target_inflight(lock_dir: pathlib.Path, scratch_root: pathlib.Path) -> bool:
    try:
        reaper = _heavy_lock_helper().reap_unlocked_pool_inflight
    except Exception:
        reaper = None
    active = False
    for prefix in ("xcode", "sim"):
        if reaper is not None:
            if reaper(str(lock_dir), str(scratch_root), prefix):
                active = True
        else:
            if (lock_dir / f"{prefix}.inflight.json").exists():
                active = True
            elif any(lock_dir.glob(f"{prefix}.slot-*.inflight.json")):
                active = True
    return active


def _active_lease_map(lease_dir: pathlib.Path, now: float, *, inflight: bool = False) -> dict[str, set[str]]:
    active: dict[str, set[str]] = {}
    for lease_file in lease_dir.glob("*.lease"):
        undrained_marker = lease_file.with_suffix(".lease.undrained")
        if undrained_marker.exists() and not inflight:
            try:
                undrained_marker.unlink()
            except OSError:
                pass
            try:
                lease_file.unlink()
            except OSError:
                pass
            continue
        try:
            st = lease_file.stat()
        except OSError:
            continue
        if (now - st.st_mtime) >= WARM_LEASE_TTL_SECONDS and not (inflight or undrained_marker.exists()):
            try:
                lease_file.unlink()
            except OSError:
                pass
            continue
        parts = lease_file.name.rsplit(".", 2)
        if len(parts) == 3:
            active.setdefault(parts[0], set()).add(parts[1])
    return active


def warm_cache_command(argv: list[str]) -> int:
    if not argv or argv[0] not in {"--warm-acquire", "--warm-release-and-prune"}:
        return -1
    if argv[0] == "--warm-acquire":
        if len(argv) != 5:
            print(
                "usage: select-ci-scope.py --warm-acquire <lock_dir> <scratch_root> <ref_raw> <run_tag>",
                file=sys.stderr,
            )
            return 2
        lock_dir = pathlib.Path(argv[1])
        scratch_root = pathlib.Path(argv[2])
        raw_ref = argv[3]
        run_tag = re.sub(r"[^A-Za-z0-9._-]+", "-", argv[4]).strip("-") or "local"
        warm_root = scratch_root / "DerivedData-ci-warm"
        lease_dir = scratch_root / "DerivedData-ci-leases"
        lock_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
        scratch_root.mkdir(parents=True, mode=0o700, exist_ok=True)
        warm_root.mkdir(parents=True, mode=0o700, exist_ok=True)
        lease_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
        base_key = warm_branch_key(raw_ref)
        fd = os.open(lock_dir / "warm-prune.flock", os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            now = time.time()
            inflight = _has_app_target_inflight(lock_dir, scratch_root)
            active = _active_lease_map(lease_dir, now, inflight=inflight)
            holders = active.get(base_key, set())
            if not holders or holders == {run_tag}:
                key = base_key
            else:
                seq = 0
                while True:
                    suffix = run_tag if seq == 0 else f"{run_tag}-{seq}"
                    candidate = warm_branch_key(raw_ref, isolated_tag=suffix)
                    cand_holders = active.get(candidate, set())
                    if not cand_holders or cand_holders == {run_tag}:
                        key = candidate
                        break
                    seq += 1
            target = warm_root / key
            target.mkdir(parents=True, mode=0o700, exist_ok=True)
            os.utime(target, None)
            (lease_dir / f"{key}.{run_tag}.lease").write_text(f"{int(now)}\n", encoding="utf-8")
            print(str(target))
        finally:
            os.close(fd)
        return 0

    if len(argv) != 5:
        print(
            "usage: select-ci-scope.py --warm-release-and-prune <lock_dir> <scratch_root> <ref_raw> <run_tag>",
            file=sys.stderr,
        )
        return 2
    lock_dir = pathlib.Path(argv[1])
    scratch_root = pathlib.Path(argv[2])
    raw_ref = argv[3]
    run_tag = re.sub(r"[^A-Za-z0-9._-]+", "-", argv[4]).strip("-") or "local"
    warm_root = scratch_root / "DerivedData-ci-warm"
    lease_dir = scratch_root / "DerivedData-ci-leases"
    lock_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
    lease_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
    fd = os.open(lock_dir / "warm-prune.flock", os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        now = time.time()
        if _has_app_target_inflight(lock_dir, scratch_root):
            # Retain lease while either xcode build or simulator test PGIDs are undrained;
            # once both pools drain on a subsequent release-and-prune, sweep abandoned leases!
            for lease_file in list(lease_dir.glob(f"*.{run_tag}.lease")):
                lease_file.with_suffix(".lease.undrained").write_text(f"{int(now)}\n", encoding="utf-8")
            print("::warning::Retaining warm DerivedData lease and skipping pruning while in-flight xcode/simulator state is recorded")
            return 0
        for lease_file in list(lease_dir.glob(f"*.{run_tag}.lease")) + list(lease_dir.glob(f"*.{run_tag}.lease.undrained")):
            try:
                lease_file.unlink()
            except OSError:
                pass
        for marker in list(lease_dir.glob("*.lease.undrained")):
            base_lease = marker.with_suffix("")
            try:
                base_lease.unlink()
            except OSError:
                pass
            try:
                marker.unlink()
            except OSError:
                pass
        if not warm_root.is_dir():
            return 0
        now = time.time()
        active = _active_lease_map(lease_dir, now, inflight=False)
        dirs = sorted(
            [p for p in warm_root.iterdir() if p.is_dir() and not p.is_symlink()],
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        unleased_kept = 0
        for entry in dirs:
            if entry.name in active:
                continue
            if unleased_kept < WARM_MAX_UNLEASED_DIRS:
                unleased_kept += 1
                continue
            shutil.rmtree(entry, ignore_errors=True)
    finally:
        os.close(fd)
    return 0


def main() -> None:
    warm_rc = warm_cache_command(sys.argv[1:])
    if warm_rc >= 0:
        sys.exit(warm_rc)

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
        except (OSError, ValueError) as error:
            print(f"select-ci-scope: failed to write GITHUB_OUTPUT: {error}", file=sys.stderr)
            sys.exit(1)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
