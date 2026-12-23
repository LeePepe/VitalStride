#!/usr/bin/env python3
"""Run a command with an unlocked ephemeral user keychain protected by a private host flock."""
import errno
import fcntl
import json
import os
import pathlib
import shutil
import signal
import stat
import subprocess
import sys
import time
import uuid


def _default_lock_dir() -> str:
    return os.path.join(os.path.expanduser("~"), ".cache", "vitalstride-ci-locks")


def _default_scratch_root() -> str:
    return os.path.join(os.path.expanduser("~"), ".cache", "vitalstride-ci-scratch")


def _ensure_private_dir(path: str) -> str:
    target = pathlib.Path(path)
    if target.is_symlink():
        raise RuntimeError(f"refusing symlinked directory: {path}")
    target.mkdir(parents=True, mode=0o700, exist_ok=True)
    st = target.lstat()
    if not stat.S_ISDIR(st.st_mode) or stat.S_ISLNK(st.st_mode):
        raise RuntimeError(f"not a real directory: {path}")
    if st.st_uid != os.geteuid():
        raise RuntimeError(f"directory {path} not owned by current user")
    if (st.st_mode & 0o077) != 0:
        os.chmod(target, 0o700)
        st = target.lstat()
        if (st.st_mode & 0o077) != 0:
            raise RuntimeError(f"directory {path} has group/other permissions")
    return str(target.resolve())


def _validated_scratch_target(candidate: str, allowed_root: str) -> str | None:
    try:
        raw = candidate.strip()
        if not raw or not os.path.isabs(raw) or raw.endswith(os.sep):
            return None
        segments = [seg for seg in raw.split(os.sep) if seg != ""]
        if not segments or any(seg in (".", "..") for seg in segments):
            return None
        name = os.path.basename(raw)
        if not name or name in (".", ".."):
            return None
        root_resolved = pathlib.Path(allowed_root).resolve()
        parent_resolved = pathlib.Path(os.path.dirname(raw)).resolve()
        if parent_resolved != root_resolved and root_resolved not in parent_resolved.parents:
            return None
        cand = parent_resolved / name
        if cand == root_resolved or root_resolved not in cand.parents:
            return None
        if os.path.lexists(cand) and not os.path.islink(cand):
            real_cand = cand.resolve()
            if real_cand == root_resolved or root_resolved not in real_cand.parents:
                return None
        return str(cand)
    except OSError:
        return None


def _pgid_alive(pgid: int, leader: subprocess.Popen[bytes] | None = None) -> bool:
    if leader is not None:
        leader.poll()
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError as exc:
        return exc.errno != errno.ESRCH


def _group_matches_token(pgid: int, token: str) -> bool | None:
    if pgid <= 0 or not _pgid_alive(pgid):
        return False
    if not token:
        return None
    res = subprocess.run(
        ["ps", "-ww", "-g", str(pgid), "-o", "command="],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        return False if not _pgid_alive(pgid) else None
    if f"--inflight-token={token}" in res.stdout:
        return True
    return False if not _pgid_alive(pgid) else None


def _terminate_own_pgid(
    pgid: int,
    leader: subprocess.Popen[bytes] | None = None,
    grace_sec: float = 2.0,
) -> bool:
    if not _pgid_alive(pgid, leader):
        return True
    try:
        os.killpg(pgid, signal.SIGTERM)
    except OSError:
        pass
    deadline = time.monotonic() + grace_sec
    while time.monotonic() < deadline:
        if not _pgid_alive(pgid, leader):
            return True
        time.sleep(0.05)

    max_wait_raw = os.environ.get("CI_PGID_DRAIN_MAX_SECONDS", "")
    kill_deadline = time.monotonic() + float(max_wait_raw) if max_wait_raw else None
    next_kill = 0.0
    next_log = time.monotonic() + 5.0
    while _pgid_alive(pgid, leader):
        now = time.monotonic()
        if kill_deadline is not None and now >= kill_deadline:
            return False
        if now >= next_kill:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except OSError:
                pass
            next_kill = now + 0.25
        if now >= next_log:
            print(
                f"run-with-ephemeral-keychain: waiting for process group {pgid} to exit before releasing lock...",
                file=sys.stderr,
            )
            next_log = now + 5.0
        time.sleep(0.05)
    return True


def _terminate_verified_pgid(
    pgid: int,
    token: str,
    leader: subprocess.Popen[bytes] | None = None,
    grace_sec: float = 2.0,
) -> bool:
    if leader is not None:
        return _terminate_own_pgid(pgid, leader, grace_sec=grace_sec)
    match = _group_matches_token(pgid, token)
    if match is False:
        return True
    if match is None:
        return False
    return _terminate_own_pgid(pgid, None, grace_sec=grace_sec)


def _write_state_atomic(state_path: str, payload: dict[str, object]) -> None:
    if os.path.islink(state_path):
        raise RuntimeError(f"refusing symlinked state file: {state_path}")
    tmp_path = f"{state_path}.tmp.{os.getpid()}"
    if os.path.islink(tmp_path):
        raise RuntimeError(f"refusing symlinked temp state file: {tmp_path}")
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(payload, fh)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp_path, state_path)


def _cleanup_paths(paths: list[str], allowed_root: str) -> bool:
    ok = True
    for raw in paths:
        if not raw.strip():
            continue
        validated = _validated_scratch_target(raw, allowed_root)
        if validated is None:
            print(f"run-with-ephemeral-keychain: refusing cleanup outside scratch root: {raw}", file=sys.stderr)
            ok = False
            continue
        if not os.path.lexists(validated):
            continue
        if os.path.islink(validated) or not os.path.isdir(validated):
            try:
                os.unlink(validated)
            except OSError:
                ok = False
        else:
            shutil.rmtree(validated, ignore_errors=True)
            if os.path.lexists(validated):
                ok = False
    return ok


def _restore_and_delete(
    orig_list: list[str],
    orig_default: str,
    kc_path: str,
    cleanup_paths: list[str],
    allowed_root: str,
) -> bool:
    ok = True
    # Merge current user keychain search list (excluding kc_path) with orig_list so concurrent/prior
    # TestFlight additions (e.g. login.keychain-db) are preserved while removing our ephemeral kc_path.
    cur_res = subprocess.run(
        ["security", "list-keychains", "-d", "user"],
        capture_output=True,
        text=True,
        close_fds=False,
        check=False,
    )
    kc_resolved = str(pathlib.Path(kc_path).resolve()) if kc_path else ""
    merged_list: list[str] = []
    seen: set[str] = set()
    sources = (
        [line.strip().strip('"') for line in cur_res.stdout.splitlines() if line.strip()] + orig_list
        if cur_res.returncode == 0
        else list(orig_list)
    )
    for item in sources:
        if not item:
            continue
        item_res = str(pathlib.Path(item).resolve())
        if kc_path and (item == kc_path or item_res == kc_resolved):
            continue
        if item not in seen:
            seen.add(item)
            merged_list.append(item)

    if merged_list:
        r_list = subprocess.run(
            ["security", "list-keychains", "-d", "user", "-s", *merged_list],
            close_fds=False,
            check=False,
        )
        if r_list.returncode != 0:
            ok = False
    if orig_default and os.path.exists(orig_default):
        r_def = subprocess.run(
            ["security", "default-keychain", "-d", "user", "-s", orig_default],
            close_fds=False,
            check=False,
        )
        if r_def.returncode != 0:
            ok = False
    else:
        ok = False

    if kc_path:
        validated_kc = _validated_scratch_target(kc_path, allowed_root)
        if validated_kc is None:
            print(f"run-with-ephemeral-keychain: refusing to delete keychain outside scratch root: {kc_path}", file=sys.stderr)
            ok = False
        elif os.path.lexists(validated_kc):
            if os.path.islink(validated_kc):
                try:
                    os.unlink(validated_kc)
                except OSError:
                    ok = False
            elif subprocess.run(["security", "delete-keychain", validated_kc], close_fds=False, check=False).returncode != 0:
                try:
                    os.remove(validated_kc)
                except OSError:
                    ok = False
    if not _cleanup_paths(cleanup_paths, allowed_root):
        ok = False
    return ok


def _recover_prior_state_if_present(state_path: str, allowed_root: str) -> bool:
    if not os.path.lexists(state_path):
        return True
    if os.path.islink(state_path):
        print("run-with-ephemeral-keychain: symlinked state file; refusing to proceed", file=sys.stderr)
        return False
    try:
        st = os.lstat(state_path)
        if st.st_uid != os.geteuid():
            print("run-with-ephemeral-keychain: state file not owned by current user", file=sys.stderr)
            return False
        with open(state_path, "r", encoding="utf-8") as fh:
            prior = json.load(fh)
    except (OSError, ValueError):
        print(
            "run-with-ephemeral-keychain: corrupt in-flight state file; refusing to mutate keychain",
            file=sys.stderr,
        )
        return False

    stale_pgid = int(prior.get("pgid") or 0)
    stale_token = str(prior.get("token") or "")
    if stale_pgid > 0:
        match = _group_matches_token(stale_pgid, stale_token)
        if match is None:
            print(
                f"run-with-ephemeral-keychain: cannot verify identity of live PGID {stale_pgid}; refusing to signal or mutate",
                file=sys.stderr,
            )
            return False
        if match is True:
            print(
                f"run-with-ephemeral-keychain: prior verified process group {stale_pgid} still alive; blocking until exit",
                file=sys.stderr,
            )
            if not _terminate_verified_pgid(stale_pgid, stale_token):
                print(
                    f"run-with-ephemeral-keychain: prior process group {stale_pgid} refused to exit",
                    file=sys.stderr,
                )
                return False

    orig_default = str(prior.get("orig_default") or "")
    raw_list = prior.get("orig_list")
    orig_list = [str(x) for x in raw_list] if isinstance(raw_list, list) else []
    kc_path = str(prior.get("kc_path") or "")
    raw_cleanup = prior.get("cleanup_paths")
    cleanup_paths = [str(x) for x in raw_cleanup] if isinstance(raw_cleanup, list) else []
    if not _restore_and_delete(orig_list, orig_default, kc_path, cleanup_paths, allowed_root):
        print(
            "run-with-ephemeral-keychain: failed to restore prior abandoned keychain state",
            file=sys.stderr,
        )
        return False

    try:
        os.remove(state_path)
    except OSError:
        return False
    return True


def _other_pgid_members_alive(pgid: int, self_pids: set[int]) -> bool:
    res = subprocess.run(
        ["ps", "-g", str(pgid), "-o", "pid="],
        capture_output=True,
        text=True,
        start_new_session=True,
        check=False,
    )
    if res.returncode != 0:
        return False
    for tok in res.stdout.split():
        if tok.isdigit() and int(tok) not in self_pids:
            return True
    return False


def _run_child_worker() -> int:
    # argv: script --child-worker --inflight-token=<tok> <kc_path> <kc_pass> <orig_json> <cmd...>
    kc_path = sys.argv[3]
    kc_pass = sys.argv[4]
    orig_json = sys.argv[5]
    cmd = sys.argv[6:]
    orig_list = [str(x) for x in json.loads(orig_json)]

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.SIG_IGN)

    def _restore_dfl() -> None:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_DFL)

    for setup_cmd in (
        ["security", "create-keychain", "-p", kc_pass, kc_path],
        ["security", "set-keychain-settings", kc_path],
        ["security", "unlock-keychain", "-p", kc_pass, kc_path],
        ["security", "list-keychains", "-d", "user", "-s", kc_path, *orig_list],
        ["security", "default-keychain", "-d", "user", "-s", kc_path],
    ):
        r = subprocess.run(setup_cmd, preexec_fn=_restore_dfl, check=False)
        if r.returncode != 0:
            return r.returncode

    child = subprocess.Popen(cmd, preexec_fn=_restore_dfl)
    rc = child.wait()
    pgid = os.getpgrp()
    # Unconditionally stay alive until ALL other members of our PGID have exited so our
    # `--inflight-token=<token>` argv remains visible in `ps -ww -g <pgid>` even if the
    # immediate command exited early while background descendants remain alive!
    self_pids = {os.getpid(), pgid}
    while _other_pgid_members_alive(pgid, self_pids):
        time.sleep(0.05)
    return rc


def main() -> int:
    if len(sys.argv) >= 2 and sys.argv[1] == "--child-worker":
        return _run_child_worker()

    if len(sys.argv) >= 2 and sys.argv[1] == "--with-lock-only":
        if len(sys.argv) < 3:
            print("usage: run-with-ephemeral-keychain.py --with-lock-only <command...>", file=sys.stderr)
            return 2
        try:
            lock_dir = _ensure_private_dir(os.environ.get("CI_HEAVY_LOCK_DIR") or _default_lock_dir())
            scratch_root = _ensure_private_dir(os.environ.get("CI_LOCK_MANAGED_SCRATCH_DIR") or _default_scratch_root())
        except RuntimeError as exc:
            print(f"run-with-ephemeral-keychain: {exc}", file=sys.stderr)
            return 1
        state_path = os.path.join(lock_dir, "user-keychain.inflight.json")
        fd = os.open(os.path.join(lock_dir, "user-keychain.flock"), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        os.set_inheritable(fd, True)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            if not _recover_prior_state_if_present(state_path, scratch_root):
                return 1
            return subprocess.call(sys.argv[2:], close_fds=False)
        finally:
            os.close(fd)

    if len(sys.argv) < 3:
        print("usage: run-with-ephemeral-keychain.py <keychain-dir> <command...>", file=sys.stderr)
        return 2

    raw_kc_dir = sys.argv[1]
    cmd = sys.argv[2:]
    try:
        lock_dir = _ensure_private_dir(os.environ.get("CI_HEAVY_LOCK_DIR") or _default_lock_dir())
        kc_dir = _ensure_private_dir(raw_kc_dir)
    except RuntimeError as exc:
        print(f"run-with-ephemeral-keychain: {exc}", file=sys.stderr)
        return 1

    raw_cleanup = os.environ.get("CI_EPHEMERAL_CLEANUP_PATHS", "")
    raw_items = [p.strip() for p in raw_cleanup.split(os.pathsep) if p.strip()] if raw_cleanup else []
    cleanup_paths: list[str] = []
    for cp in raw_items:
        validated_cp = _validated_scratch_target(cp, kc_dir)
        if validated_cp is None:
            print(f"run-with-ephemeral-keychain: cleanup path {cp} must be inside {kc_dir}", file=sys.stderr)
            return 1
        cleanup_paths.append(validated_cp)

    state_path = os.path.join(lock_dir, "user-keychain.inflight.json")
    orig_handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    fd = os.open(os.path.join(lock_dir, "user-keychain.flock"), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    os.set_inheritable(fd, True)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if not _recover_prior_state_if_present(state_path, kc_dir):
            return 1

        default_res = subprocess.run(
            ["security", "default-keychain", "-d", "user"],
            capture_output=True,
            text=True,
        )
        list_res = subprocess.run(
            ["security", "list-keychains", "-d", "user"],
            capture_output=True,
            text=True,
        )
        orig_default = default_res.stdout.strip().strip('"')
        orig_list = [line.strip().strip('"') for line in list_res.stdout.splitlines() if line.strip()]
        if (
            default_res.returncode != 0
            or list_res.returncode != 0
            or not orig_default
            or not os.path.exists(orig_default)
            or not orig_list
        ):
            print(
                "run-with-ephemeral-keychain: failed to snapshot existing user keychain settings; refusing to mutate",
                file=sys.stderr,
            )
            return 1

        kc_name = os.path.basename(os.environ.get("CI_EPHEMERAL_KEYCHAIN_NAME") or f"ci-ephemeral-{uuid.uuid4().hex}.keychain-db")
        kc_path = os.path.join(kc_dir, kc_name)
        kc_pass = uuid.uuid4().hex
        token = uuid.uuid4().hex

        proc: subprocess.Popen[bytes] | None = None
        pgid: int | None = None
        rc = 1

        def _forward_signal(signum: int, _frame: object) -> None:
            if pgid is not None:
                try:
                    os.killpg(pgid, signum)
                except OSError:
                    pass
            raise KeyboardInterrupt

        for sig in orig_handlers:
            signal.signal(sig, _forward_signal)

        def _spawn_gated() -> None:
            os.setsid()
            signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGCONT])

        gated_cmd = [
            sys.executable,
            "-c",
            (
                "import os, signal, sys; "
                "signal.sigwait([signal.SIGCONT]); "
                "signal.pthread_sigmask(signal.SIG_UNBLOCK, [signal.SIGCONT]); "
                "os.execv(sys.executable, [sys.executable, *sys.argv[2:]])"
            ),
            f"--inflight-token={token}",
            os.path.abspath(__file__),
            "--child-worker",
            f"--inflight-token={token}",
            kc_path,
            kc_pass,
            json.dumps(orig_list),
            *cmd,
        ]

        try:
            proc = subprocess.Popen(gated_cmd, preexec_fn=_spawn_gated, close_fds=True)
            pgid = proc.pid
            _write_state_atomic(
                state_path,
                {
                    "orig_default": orig_default,
                    "orig_list": orig_list,
                    "kc_path": kc_path,
                    "cleanup_paths": cleanup_paths,
                    "pgid": pgid,
                    "token": token,
                },
            )
            os.killpg(pgid, signal.SIGCONT)
            rc = proc.wait()
        except KeyboardInterrupt:
            rc = 130
        finally:
            for sig in orig_handlers:
                signal.signal(sig, signal.SIG_IGN)

            group_exited = True
            if pgid is not None:
                group_exited = _terminate_verified_pgid(pgid, token, proc)
            if proc is not None and proc.poll() is None:
                group_exited = False

            if not group_exited:
                print(
                    f"run-with-ephemeral-keychain: process group {pgid} still alive; preserving {state_path}",
                    file=sys.stderr,
                )
                rc = 1
            else:
                if not _restore_and_delete(orig_list, orig_default, kc_path, cleanup_paths, kc_dir):
                    print(
                        "run-with-ephemeral-keychain: failed to restore original user keychain settings",
                        file=sys.stderr,
                    )
                    rc = 1
                else:
                    try:
                        if os.path.lexists(state_path):
                            os.remove(state_path)
                    except OSError:
                        rc = 1
        return rc
    finally:
        for sig, handler in orig_handlers.items():
            signal.signal(sig, handler)
        os.close(fd)


if __name__ == "__main__":
    sys.exit(main())
