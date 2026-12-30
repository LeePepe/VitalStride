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
import stat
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


def _ensure_private_dir_no_symlink(path: pathlib.Path) -> pathlib.Path:
    if path.is_symlink():
        raise RuntimeError(f"refusing symlinked directory: {path}")
    path.mkdir(parents=True, mode=0o700, exist_ok=True)
    st = os.lstat(path)
    if not stat.S_ISDIR(st.st_mode) or stat.S_ISLNK(st.st_mode):
        raise RuntimeError(f"not a real directory: {path}")
    if st.st_uid != os.geteuid():
        raise RuntimeError(f"directory {path} not owned by current user")
    if (st.st_mode & 0o077) != 0:
        os.chmod(path, 0o700)
    return path.resolve(strict=True)


def _write_marker_nofollow(marker_path: pathlib.Path, content: str) -> None:
    parent = marker_path.parent
    if parent.is_symlink():
        raise RuntimeError(f"refusing symlinked marker parent: {parent}")
    tmp_path = parent / f".{marker_path.name}.tmp.{os.getpid()}.{time.time_ns()}"
    if os.path.lexists(tmp_path):
        tmp_path.unlink()
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
        os.replace(tmp_path, marker_path)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def _resolve_allowed_root(allowed_root: pathlib.Path) -> pathlib.Path | None:
    if allowed_root.is_symlink() or not allowed_root.is_dir():
        return None
    try:
        resolved = allowed_root.resolve(strict=True)
    except OSError:
        return None
    return resolved if resolved.is_dir() else None


def _is_parent_within_root(path: pathlib.Path, resolved_root: pathlib.Path) -> pathlib.Path | None:
    if not path.is_absolute() or ".." in path.parts or path.name in ("", ".", ".."):
        return None
    try:
        parent_real = path.parent.resolve(strict=True)
    except OSError:
        return None
    if parent_real != resolved_root and resolved_root not in parent_real.parents:
        return None
    return parent_real


def _clear_immutable_and_set_mode(path: pathlib.Path, resolved_root: pathlib.Path, *, preserve_existing: bool) -> None:
    if _is_parent_within_root(path, resolved_root) is None:
        return
    try:
        st = os.lstat(path)
    except OSError:
        return
    if stat.S_ISLNK(st.st_mode):
        return
    try:
        path_real = path.resolve(strict=True)
    except OSError:
        return
    if path_real == resolved_root or resolved_root not in path_real.parents:
        return
    if stat.S_ISREG(st.st_mode) and st.st_nlink > 1:
        # Never mutate mode or flags on multiply hard-linked regular files,
        # because unlinking a hard link only requires parent directory write+exec
        # and mutating the shared inode could affect files outside the warm cache.
        return

    uf_immutable = getattr(stat, "UF_IMMUTABLE", 0)
    if uf_immutable and hasattr(os, "chflags"):
        st_flags = getattr(st, "st_flags", 0)
        if st_flags & uf_immutable:
            try:
                os.chflags(path, st_flags & ~uf_immutable)
            except OSError:
                pass

    cur_mode = stat.S_IMODE(st.st_mode)
    if stat.S_ISDIR(st.st_mode):
        new_mode = (cur_mode | 0o700) if preserve_existing else 0o700
        if new_mode != cur_mode:
            try:
                os.chmod(path, new_mode)
            except OSError:
                pass
    elif stat.S_ISREG(st.st_mode):
        new_mode = (cur_mode | 0o600) if preserve_existing else 0o600
        if new_mode != cur_mode:
            try:
                os.chmod(path, new_mode)
            except OSError:
                pass


def _safe_rmtree(target: pathlib.Path, allowed_root: pathlib.Path) -> bool:
    resolved_root = _resolve_allowed_root(allowed_root)
    if resolved_root is None:
        return False
    parent_real = _is_parent_within_root(target, resolved_root)
    if parent_real is None:
        return False
    if (parent_real / target.name) == resolved_root:
        return False

    if target.is_symlink():
        if parent_real != resolved_root:
            _clear_immutable_and_set_mode(parent_real, resolved_root, preserve_existing=True)
        try:
            target.unlink()
        except OSError:
            pass
        return not target.exists() and not target.is_symlink()

    if not os.path.lexists(target):
        return True

    try:
        target_real = target.resolve(strict=True)
    except OSError:
        return False
    if target_real == resolved_root or resolved_root not in target_real.parents:
        return False

    if not target.is_dir():
        _clear_immutable_and_set_mode(target, resolved_root, preserve_existing=False)
        try:
            target.unlink()
        except OSError:
            pass
        return not target.exists() and not target.is_symlink()

    _clear_immutable_and_set_mode(target, resolved_root, preserve_existing=False)
    for dirpath, dirnames, filenames in os.walk(target, topdown=True, followlinks=False):
        dp = pathlib.Path(dirpath)
        try:
            dp_real = dp.resolve(strict=True)
        except OSError:
            dirnames.clear()
            continue
        if dp_real != target_real and target_real not in dp_real.parents:
            dirnames.clear()
            continue
        kept_dirs: list[str] = []
        for d in dirnames:
            child_dir = dp / d
            if child_dir.is_symlink():
                continue
            _clear_immutable_and_set_mode(child_dir, resolved_root, preserve_existing=False)
            kept_dirs.append(d)
        dirnames[:] = kept_dirs
        for f in filenames:
            child_file = dp / f
            if not child_file.is_symlink():
                _clear_immutable_and_set_mode(child_file, resolved_root, preserve_existing=False)

    def _on_rm_error(func, path_str, _exc):
        p = pathlib.Path(path_str)
        p_parent_real = _is_parent_within_root(p, resolved_root)
        if p_parent_real is None:
            return
        if p_parent_real != resolved_root:
            _clear_immutable_and_set_mode(p_parent_real, resolved_root, preserve_existing=False)
        if not p.is_symlink():
            _clear_immutable_and_set_mode(p, resolved_root, preserve_existing=False)
        try:
            func(path_str)
        except OSError:
            pass

    try:
        if sys.version_info >= (3, 12):
            shutil.rmtree(target, onexc=_on_rm_error)
        else:
            shutil.rmtree(target, onerror=_on_rm_error)
    except OSError:
        pass
    return not target.exists() and not target.is_symlink()


def _normalize_warm_dir_permissions(target: pathlib.Path, allowed_root: pathlib.Path) -> None:
    resolved_root = _resolve_allowed_root(allowed_root)
    if resolved_root is None:
        return
    if _is_parent_within_root(target, resolved_root) is None:
        return
    if target.is_symlink() or not target.is_dir():
        return
    try:
        target_real = target.resolve(strict=True)
    except OSError:
        return
    if target_real == resolved_root or resolved_root not in target_real.parents:
        return

    _clear_immutable_and_set_mode(target, resolved_root, preserve_existing=True)
    for dirpath, dirnames, filenames in os.walk(target, topdown=True, followlinks=False):
        dp = pathlib.Path(dirpath)
        try:
            dp_real = dp.resolve(strict=True)
        except OSError:
            dirnames.clear()
            continue
        if dp_real != target_real and target_real not in dp_real.parents:
            dirnames.clear()
            continue
        kept_dirs: list[str] = []
        for d in dirnames:
            child_dir = dp / d
            if child_dir.is_symlink():
                continue
            _clear_immutable_and_set_mode(child_dir, resolved_root, preserve_existing=True)
            kept_dirs.append(d)
        dirnames[:] = kept_dirs
        for f in filenames:
            child_file = dp / f
            if not child_file.is_symlink():
                _clear_immutable_and_set_mode(child_file, resolved_root, preserve_existing=True)


def _reap_or_skip_poisoned(
    key: str,
    *,
    warm_root: pathlib.Path,
    lease_dir: pathlib.Path,
    active: dict[str, set[str]],
    inflight: bool,
) -> bool:
    poison_marker = lease_dir / f"{key}.poisoned"
    if not os.path.lexists(poison_marker):
        return True
    if inflight or active.get(key):
        return False
    if _safe_rmtree(warm_root / key, warm_root):
        try:
            poison_marker.unlink()
        except OSError:
            pass
        return not os.path.lexists(poison_marker)
    return False


def warm_cache_command(argv: list[str]) -> int:
    if not argv or argv[0] not in {
        "--warm-acquire",
        "--warm-release-and-prune",
        "--warm-invalidate-for-retry",
    }:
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
        try:
            _ensure_private_dir_no_symlink(lock_dir)
            _ensure_private_dir_no_symlink(scratch_root)
            _ensure_private_dir_no_symlink(warm_root)
            _ensure_private_dir_no_symlink(lease_dir)
        except (OSError, RuntimeError) as exc:
            print(f"select-ci-scope: {exc}", file=sys.stderr)
            return 1
        base_key = warm_branch_key(raw_ref)
        fd = os.open(lock_dir / "warm-prune.flock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            now = time.time()
            inflight = _has_app_target_inflight(lock_dir, scratch_root)
            active = _active_lease_map(lease_dir, now, inflight=inflight)
            holders = active.get(base_key, set())
            if (not holders or holders == {run_tag}) and _reap_or_skip_poisoned(
                base_key,
                warm_root=warm_root,
                lease_dir=lease_dir,
                active=active,
                inflight=inflight,
            ):
                key = base_key
            else:
                seq = 0
                while True:
                    suffix = run_tag if seq == 0 else f"{run_tag}-{seq}"
                    candidate = warm_branch_key(raw_ref, isolated_tag=suffix)
                    cand_holders = active.get(candidate, set())
                    if (not cand_holders or cand_holders == {run_tag}) and _reap_or_skip_poisoned(
                        candidate,
                        warm_root=warm_root,
                        lease_dir=lease_dir,
                        active=active,
                        inflight=inflight,
                    ):
                        key = candidate
                        break
                    seq += 1
            target = warm_root / key
            if os.path.lexists(target) and (target.is_symlink() or not target.is_dir()):
                if inflight or not _safe_rmtree(target, warm_root):
                    raise RuntimeError(f"cannot replace non-directory warm DerivedData entry: {target}")
            if target.exists() and not target.is_symlink() and target.is_dir():
                _normalize_warm_dir_permissions(target, warm_root)
            target.mkdir(parents=True, mode=0o700, exist_ok=True)
            if stat.S_ISLNK(os.lstat(target).st_mode):
                raise RuntimeError(f"refusing symlinked warm DerivedData directory: {target}")
            os.utime(target, None)
            _write_marker_nofollow(lease_dir / f"{key}.{run_tag}.lease", f"{int(now)}\n")
            print(str(target))
        finally:
            os.close(fd)
        return 0

    if argv[0] == "--warm-invalidate-for-retry":
        if len(argv) != 5:
            print(
                "usage: select-ci-scope.py --warm-invalidate-for-retry <lock_dir> <scratch_root> <derived_data_path> <run_tag>",
                file=sys.stderr,
            )
            return 2
        lock_dir = pathlib.Path(argv[1])
        scratch_root = pathlib.Path(argv[2])
        derived_data_path = pathlib.Path(argv[3])
        run_tag = re.sub(r"[^A-Za-z0-9._-]+", "-", argv[4]).strip("-") or "local"
        warm_root = scratch_root / "DerivedData-ci-warm"
        lease_dir = scratch_root / "DerivedData-ci-leases"
        try:
            _ensure_private_dir_no_symlink(lock_dir)
            _ensure_private_dir_no_symlink(scratch_root)
            resolved_warm_root = _ensure_private_dir_no_symlink(warm_root)
            _ensure_private_dir_no_symlink(lease_dir)
        except (OSError, RuntimeError) as exc:
            print(f"select-ci-scope: {exc}", file=sys.stderr)
            return 1

        if (
            ".." in derived_data_path.parts
            or derived_data_path.name in ("", ".", "..")
            or derived_data_path.is_symlink()
        ):
            print(
                f"select-ci-scope: invalid derived_data_path for retry: {derived_data_path}",
                file=sys.stderr,
            )
            return 2
        try:
            dd_parent_real = derived_data_path.parent.resolve(strict=True)
        except OSError:
            print(
                f"select-ci-scope: derived_data_path parent unavailable: {derived_data_path}",
                file=sys.stderr,
            )
            return 2
        if dd_parent_real != resolved_warm_root:
            print(
                f"select-ci-scope: derived_data_path must be a direct child of {resolved_warm_root}: {derived_data_path}",
                file=sys.stderr,
            )
            return 2

        old_key = derived_data_path.name
        fd = os.open(lock_dir / "warm-prune.flock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            now = time.time()
            _write_marker_nofollow(lease_dir / f"{old_key}.poisoned", f"{int(now)}\n")
            inflight = _has_app_target_inflight(lock_dir, scratch_root)
            old_lease = lease_dir / f"{old_key}.{run_tag}.lease"
            old_undrained = lease_dir / f"{old_key}.{run_tag}.lease.undrained"
            if inflight:
                if not old_lease.exists() or old_lease.is_symlink():
                    _write_marker_nofollow(old_lease, f"{int(now)}\n")
                _write_marker_nofollow(old_undrained, f"{int(now)}\n")
            else:
                for p in (old_lease, old_undrained):
                    try:
                        p.unlink()
                    except OSError:
                        pass
                active_after = _active_lease_map(lease_dir, now, inflight=False)
                if old_key not in active_after:
                    if _safe_rmtree(warm_root / old_key, warm_root):
                        try:
                            (lease_dir / f"{old_key}.poisoned").unlink()
                        except OSError:
                            pass

            active = _active_lease_map(lease_dir, now, inflight=inflight)
            seq = 0
            while True:
                suffix = f"{run_tag}-cleanretry" if seq == 0 else f"{run_tag}-cleanretry-{seq}"
                candidate = warm_branch_key(old_key, isolated_tag=suffix)
                if (
                    candidate != old_key
                    and not active.get(candidate)
                    and not os.path.lexists(lease_dir / f"{candidate}.poisoned")
                    and not os.path.lexists(warm_root / candidate)
                ):
                    new_key = candidate
                    break
                seq += 1

            new_target = warm_root / new_key
            new_target.mkdir(parents=True, mode=0o700, exist_ok=True)
            if stat.S_ISLNK(os.lstat(new_target).st_mode):
                raise RuntimeError(f"refusing symlinked warm DerivedData directory: {new_target}")
            os.utime(new_target, None)
            _write_marker_nofollow(lease_dir / f"{new_key}.{run_tag}.lease", f"{int(now)}\n")
            print(str(new_target))
        finally:
            os.close(fd)
        return 0

    invalidate = False
    positional: list[str] = []
    for arg in argv[1:]:
        if arg == "--invalidate":
            invalidate = True
        else:
            positional.append(arg)
    if len(positional) != 4:
        print(
            "usage: select-ci-scope.py --warm-release-and-prune [--invalidate] <lock_dir> <scratch_root> <ref_raw> <run_tag>",
            file=sys.stderr,
        )
        return 2
    lock_dir = pathlib.Path(positional[0])
    scratch_root = pathlib.Path(positional[1])
    raw_ref = positional[2]
    run_tag = re.sub(r"[^A-Za-z0-9._-]+", "-", positional[3]).strip("-") or "local"
    warm_root = scratch_root / "DerivedData-ci-warm"
    lease_dir = scratch_root / "DerivedData-ci-leases"
    try:
        _ensure_private_dir_no_symlink(lock_dir)
        _ensure_private_dir_no_symlink(scratch_root)
        _ensure_private_dir_no_symlink(lease_dir)
        if warm_root.is_symlink():
            raise RuntimeError(f"refusing symlinked warm_root: {warm_root}")
    except (OSError, RuntimeError) as exc:
        print(f"select-ci-scope: {exc}", file=sys.stderr)
        return 1
    fd = os.open(lock_dir / "warm-prune.flock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        now = time.time()
        inflight = _has_app_target_inflight(lock_dir, scratch_root)
        if invalidate:
            keys_to_poison: set[str] = set()
            lease_suffix = f".{run_tag}.lease"
            undrained_suffix = f".{run_tag}.lease.undrained"
            for lf in lease_dir.glob(f"*{lease_suffix}"):
                if lf.name.endswith(lease_suffix):
                    keys_to_poison.add(lf.name[:-len(lease_suffix)])
            for uf in lease_dir.glob(f"*{undrained_suffix}"):
                if uf.name.endswith(undrained_suffix):
                    keys_to_poison.add(uf.name[:-len(undrained_suffix)])
            if not keys_to_poison:
                active_before = _active_lease_map(lease_dir, now, inflight=inflight)
                fallback_key = warm_branch_key(raw_ref)
                other_holders = active_before.get(fallback_key, set()) - {run_tag}
                if not other_holders:
                    keys_to_poison.add(fallback_key)
            for p_key in keys_to_poison:
                if p_key and "/" not in p_key and ".." not in p_key:
                    _write_marker_nofollow(lease_dir / f"{p_key}.poisoned", f"{int(now)}\n")

        if inflight:
            # Retain lease while either xcode build or simulator test PGIDs are undrained;
            # once both pools drain on a subsequent release-and-prune, sweep abandoned leases!
            for lease_file in list(lease_dir.glob(f"*.{run_tag}.lease")):
                _write_marker_nofollow(lease_file.with_suffix(".lease.undrained"), f"{int(now)}\n")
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
        now = time.time()
        active = _active_lease_map(lease_dir, now, inflight=False)
        for poison_marker in list(lease_dir.glob("*.poisoned")):
            p_key = poison_marker.name[:-len(".poisoned")]
            if not p_key or p_key in active:
                continue
            if not warm_root.is_dir() or _safe_rmtree(warm_root / p_key, warm_root):
                try:
                    poison_marker.unlink()
                except OSError:
                    pass
        if not warm_root.is_dir():
            return 0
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
            _safe_rmtree(entry, warm_root)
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
