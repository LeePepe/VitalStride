#!/usr/bin/env python3
"""Run a command under a private host flock + ci-heavy-lock, blocking teardown until full process-group exit."""
import errno
import fcntl
import json
import os
import pathlib
import re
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
                f"run-with-heavy-lock: waiting for process group {pgid} to exit before releasing lock...",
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


def _cleanup_list(paths: list[str], allowed_root: str) -> bool:
    ok = True
    for entry in paths:
        if not entry.strip():
            continue
        validated = _validated_scratch_target(entry, allowed_root)
        if validated is None:
            print(f"run-with-heavy-lock: refusing cleanup outside scratch root: {entry}", file=sys.stderr)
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
    # argv: script --child-worker --inflight-token=<tok> <pool> <slots> <cmd...>
    pool = sys.argv[3]
    slots = sys.argv[4]
    cmd = sys.argv[5:]

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.SIG_IGN)

    def _restore_dfl() -> None:
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_DFL)

    child = subprocess.Popen(
        ["ci-heavy-lock", "--pool", pool, "--slots", slots, "--", *cmd],
        preexec_fn=_restore_dfl,
    )
    rc = child.wait()
    pgid = os.getpgrp()
    self_pids = {os.getpid(), pgid}
    while _other_pgid_members_alive(pgid, self_pids):
        time.sleep(0.05)
    return rc


def _reap_locked_state_file(state_path: str, scratch_root: str) -> bool:
    """Verify and reap a stale inflight state file while its slot/pool flock is held.

    Returns True if state_path is clean/removed, False if undrained or unverifiable (fail-closed).
    """
    if not os.path.lexists(state_path):
        return True
    if os.path.islink(state_path):
        print(f"run-with-heavy-lock: symlinked state file {state_path}; refusing to proceed", file=sys.stderr)
        return False
    try:
        st = os.lstat(state_path)
        if st.st_uid != os.geteuid():
            print(f"run-with-heavy-lock: state file {state_path} not owned by current user", file=sys.stderr)
            return False
        with open(state_path, "r", encoding="utf-8") as fh:
            prior = json.load(fh)
        if not isinstance(prior, dict):
            raise ValueError("inflight payload is not an object")
        raw_pgid = prior.get("pgid", 0)
        stale_pgid = int(raw_pgid) if raw_pgid is not None else 0
        stale_token = str(prior.get("token") or "")
    except (OSError, ValueError, TypeError):
        print(f"run-with-heavy-lock: corrupt in-flight state file {state_path}; refusing to proceed", file=sys.stderr)
        return False

    if stale_pgid < 0:
        return False
    if stale_pgid > 0:
        match = _group_matches_token(stale_pgid, stale_token)
        if match is None:
            print(
                f"run-with-heavy-lock: cannot verify identity of live PGID {stale_pgid}; refusing to signal or proceed",
                file=sys.stderr,
            )
            return False
        if match is True:
            print(
                f"run-with-heavy-lock: prior verified process group {stale_pgid} still alive; blocking until exit",
                file=sys.stderr,
            )
            if not _terminate_verified_pgid(stale_pgid, stale_token):
                print(
                    f"run-with-heavy-lock: prior process group {stale_pgid} refused to exit",
                    file=sys.stderr,
                )
                return False

    prior_cleanup = prior.get("cleanup_paths")
    if isinstance(prior_cleanup, list):
        if not _cleanup_list([str(x) for x in prior_cleanup], scratch_root):
            return False
    try:
        os.remove(state_path)
    except OSError:
        return False
    return True


def reap_unlocked_pool_inflight(lock_dir: str, scratch_root: str, pool: str, *, exclude_slot: int = 0) -> bool:
    """Opportunistically reap unlocked stale slot/pool inflight files and return True if any remain active."""
    lock_path = pathlib.Path(lock_dir)
    if not lock_path.is_dir():
        return False

    slot_indices: set[int] = set()
    slot_re = re.compile(rf"^{re.escape(pool)}\.slot-([1-9][0-9]*)\.inflight\.json$")
    try:
        entries = list(lock_path.iterdir())
    except OSError:
        return True
    for entry in entries:
        m = slot_re.match(entry.name)
        if m:
            slot_indices.add(int(m.group(1)))

    any_active = False
    for idx in sorted(slot_indices):
        slot_state = os.path.join(lock_dir, f"{pool}.slot-{idx}.inflight.json")
        if idx == exclude_slot:
            if os.path.lexists(slot_state):
                any_active = True
            continue
        flock_file = os.path.join(lock_dir, f"{pool}.slot-{idx}.flock")
        try:
            sfd = os.open(flock_file, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        except OSError:
            any_active = True
            continue
        try:
            try:
                fcntl.flock(sfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                # Slot is actively held by a live run-with-heavy-lock.py owner!
                any_active = True
                continue
            if not _reap_locked_state_file(slot_state, scratch_root):
                any_active = True
        finally:
            os.close(sfd)

    single_state = os.path.join(lock_dir, f"{pool}.inflight.json")
    if slot_indices:
        # Also verify whether any OTHER slot-*.flock (even one whose slot-k.inflight.json hasn't been written yet)
        # is currently held before clearing the pool mirror!
        for cand_flock in sorted(lock_path.glob(f"{pool}.slot-*.flock")):
            m = re.match(rf"^{re.escape(pool)}\.slot-([1-9][0-9]*)\.flock$", cand_flock.name)
            if m and int(m.group(1)) == exclude_slot:
                continue
            try:
                cfd = os.open(str(cand_flock), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
            except OSError:
                any_active = True
                continue
            try:
                fcntl.flock(cfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                any_active = True
            finally:
                os.close(cfd)
        # Multi-slot pool: sync mirror file from remaining slot files under mirror lock.
        # Note: any *.slot-*.inflight.json belongs to a multi-slot pool (even when slot_indices == {1}),
        # so always pass max(2, max(slot_indices)) so _sync_pool_mirror never returns early on slot_count <= 1!
        # Also verify the mirror itself if no slot-*.inflight.json files remain!
        if not any_active or any(lock_path.glob(f"{pool}.slot-*.inflight.json")):
            _sync_pool_mirror(lock_dir, pool, max(2, max(slot_indices)))
        if os.path.lexists(single_state):
            any_active = True
        return any_active

    if not os.path.lexists(single_state) or exclude_slot < 0:
        return os.path.lexists(single_state)

    # Check whether any slot-*.flock OR single-slot <pool>.flock is currently held BEFORE touching <pool>.inflight.json!
    held_fds: list[int] = []
    try:
        slot_flocks = sorted(str(p) for p in lock_path.glob(f"{pool}.slot-*.flock"))
        pool_flock = os.path.join(lock_dir, f"{pool}.flock")
        for cand_flock in [*slot_flocks, pool_flock]:
            try:
                cfd = os.open(cand_flock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
            except OSError:
                return True
            try:
                fcntl.flock(cfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                held_fds.append(cfd)
            except BlockingIOError:
                os.close(cfd)
                return True

        mfd = os.open(
            os.path.join(lock_dir, f"{pool}.mirror.flock"),
            os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW,
            0o600,
        )
        try:
            fcntl.flock(mfd, fcntl.LOCK_EX)
            if any(lock_path.glob(f"{pool}.slot-*.inflight.json")):
                return True
            if not _reap_locked_state_file(single_state, scratch_root):
                return True
        finally:
            os.close(mfd)
    finally:
        for hfd in held_fds:
            try:
                os.close(hfd)
            except OSError:
                pass
    return os.path.lexists(single_state)


def _acquire_pool_slot(lock_dir: str, pool: str, slot_count: int) -> tuple[int, str, int]:
    if slot_count <= 1:
        fd = os.open(os.path.join(lock_dir, f"{pool}.flock"), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)
        return fd, os.path.join(lock_dir, f"{pool}.inflight.json"), 0

    fds: list[int] = []
    for idx in range(1, slot_count + 1):
        fd = os.open(
            os.path.join(lock_dir, f"{pool}.slot-{idx}.flock"),
            os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW,
            0o600,
        )
        fds.append(fd)

    while True:
        for idx, fd in enumerate(fds, start=1):
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                for other_fd in fds:
                    if other_fd != fd:
                        os.close(other_fd)
                fname = f"{pool}.slot-{idx}.inflight.json"
                return fd, os.path.join(lock_dir, fname), idx
            except BlockingIOError:
                continue
        time.sleep(0.1)


def _with_pool_mirror_lock(lock_dir: str, pool: str, fn) -> None:
    mfd = os.open(
        os.path.join(lock_dir, f"{pool}.mirror.flock"),
        os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW,
        0o600,
    )
    try:
        fcntl.flock(mfd, fcntl.LOCK_EX)
        fn()
    finally:
        os.close(mfd)


def _sync_pool_mirror(lock_dir: str, pool: str, slot_count: int, active_payload: dict[str, object] | None = None) -> None:
    if slot_count <= 1:
        return
    mirror = os.path.join(lock_dir, f"{pool}.inflight.json")
    lock_path = pathlib.Path(lock_dir)

    def _update() -> None:
        if active_payload is not None:
            _write_state_atomic(mirror, active_payload)
            return
        candidates = sorted(lock_path.glob(f"{pool}.slot-*.inflight.json"))
        for candidate_path in candidates:
            candidate = str(candidate_path)
            if os.path.lexists(candidate) and not os.path.islink(candidate):
                try:
                    with open(candidate, "r", encoding="utf-8") as fh:
                        payload = json.load(fh)
                    if isinstance(payload, dict):
                        _write_state_atomic(mirror, payload)
                        return
                except (OSError, ValueError):
                    return
        try:
            if os.path.lexists(mirror) and not os.path.islink(mirror):
                os.remove(mirror)
        except OSError:
            pass

    _with_pool_mirror_lock(lock_dir, pool, _update)


def main() -> int:
    if len(sys.argv) >= 2 and sys.argv[1] == "--child-worker":
        return _run_child_worker()

    if len(sys.argv) < 4:
        print("usage: run-with-heavy-lock.py <pool> <slots> <command...>", file=sys.stderr)
        return 2

    pool = sys.argv[1]
    slots = sys.argv[2]
    cmd = sys.argv[3:]
    if not pool.replace("-", "").replace("_", "").isalnum():
        print(f"run-with-heavy-lock: invalid pool name {pool!r}", file=sys.stderr)
        return 2
    if not slots.isdigit() or int(slots) < 1:
        print(f"run-with-heavy-lock: invalid slot count {slots!r}", file=sys.stderr)
        return 2
    slot_count = int(slots)

    try:
        lock_dir = _ensure_private_dir(os.environ.get("CI_HEAVY_LOCK_DIR") or _default_lock_dir())
        scratch_root = _ensure_private_dir(os.environ.get("CI_LOCK_MANAGED_SCRATCH_DIR") or _default_scratch_root())
    except RuntimeError as exc:
        print(f"run-with-heavy-lock: {exc}", file=sys.stderr)
        return 1

    raw_cleanup = os.environ.get("CI_HEAVY_LOCK_CLEANUP_PATHS", "")
    raw_items = [p.strip() for p in raw_cleanup.split(os.pathsep) if p.strip()] if raw_cleanup else []
    cleanup_paths: list[str] = []
    for p in raw_items:
        validated_p = _validated_scratch_target(p, scratch_root)
        if validated_p is None:
            print(f"run-with-heavy-lock: cleanup path {p} must be inside {scratch_root}", file=sys.stderr)
            return 1
        parent = os.path.dirname(validated_p)
        if parent:
            os.makedirs(parent, mode=0o700, exist_ok=True)
        cleanup_paths.append(validated_p)

    orig_handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    fd, state_path, acquired_slot = _acquire_pool_slot(lock_dir, pool, slot_count)
    try:
        if not _reap_locked_state_file(state_path, scratch_root):
            return 1
        if slot_count > 1:
            reap_unlocked_pool_inflight(lock_dir, scratch_root, pool, exclude_slot=acquired_slot)
            _sync_pool_mirror(lock_dir, pool, slot_count)

        def _spawn_gated() -> None:
            os.setsid()
            signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGCONT])

        token = uuid.uuid4().hex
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
            pool,
            slots,
            *cmd,
        ]
        proc = subprocess.Popen(gated_cmd, preexec_fn=_spawn_gated, close_fds=True)
        pgid = proc.pid
        state_payload = {"pgid": pgid, "token": token, "cleanup_paths": cleanup_paths}
        _write_state_atomic(state_path, state_payload)
        _sync_pool_mirror(lock_dir, pool, slot_count, active_payload=state_payload)
        os.killpg(pgid, signal.SIGCONT)

        def _forward_signal(signum: int, _frame: object) -> None:
            try:
                os.killpg(pgid, signum)
            except OSError:
                pass
            raise KeyboardInterrupt

        for sig in orig_handlers:
            signal.signal(sig, _forward_signal)

        rc = 130
        try:
            rc = proc.wait()
        except KeyboardInterrupt:
            rc = 130
        finally:
            for sig in orig_handlers:
                signal.signal(sig, signal.SIG_IGN)
            drained = _terminate_verified_pgid(pgid, token, proc)
            if proc.poll() is None:
                drained = False
            if not drained:
                print(
                    f"run-with-heavy-lock: process group {pgid} still alive; preserving {state_path}",
                    file=sys.stderr,
                )
                rc = 1
            else:
                if not _cleanup_list(cleanup_paths, scratch_root):
                    rc = 1
                else:
                    try:
                        if os.path.lexists(state_path):
                            os.remove(state_path)
                        if slot_count > 1:
                            reap_unlocked_pool_inflight(lock_dir, scratch_root, pool, exclude_slot=acquired_slot)
                        _sync_pool_mirror(lock_dir, pool, slot_count)
                    except OSError:
                        rc = 1
        return rc
    finally:
        for sig, handler in orig_handlers.items():
            signal.signal(sig, handler)
        os.close(fd)


if __name__ == "__main__":
    sys.exit(main())
