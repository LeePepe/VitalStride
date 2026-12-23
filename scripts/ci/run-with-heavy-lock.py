#!/usr/bin/env python3
"""Run a command under a host flock + ci-heavy-lock, blocking teardown until full process-group exit."""
import errno
import fcntl
import json
import os
import shutil
import signal
import subprocess
import sys
import time
import uuid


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
    """Return True if a live member of pgid carries --inflight-token=<token> in argv, False if pgid is dead, None if live without token."""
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
    needle = f"--inflight-token={token}"
    if needle in res.stdout:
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
    tmp_path = f"{state_path}.tmp.{os.getpid()}"
    with open(tmp_path, "w", encoding="utf-8") as fh:
        json.dump(payload, fh)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp_path, state_path)


def _cleanup_list(paths: list[str]) -> bool:
    ok = True
    for entry in paths:
        target = entry.strip()
        if not target or not os.path.exists(target):
            continue
        if os.path.isdir(target) and not os.path.islink(target):
            shutil.rmtree(target, ignore_errors=True)
            if os.path.exists(target):
                ok = False
        else:
            try:
                os.remove(target)
            except OSError:
                ok = False
    return ok


def _other_pgid_members_alive(pgid: int, self_pids: set[int]) -> bool:
    res = subprocess.run(
        ["ps", "-g", str(pgid), "-o", "pid="],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        return False
    for tok in res.stdout.split():
        if tok.isdigit() and int(tok) not in self_pids:
            return True
    return False


def _run_child_worker() -> int:
    # argv: script --child-worker --inflight-token=<tok> <parent_pid> <pool> <slots> <cmd...>
    parent_pid = int(sys.argv[3])
    pool = sys.argv[4]
    slots = sys.argv[5]
    cmd = sys.argv[6:]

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
    if os.getppid() != parent_pid:
        self_pids = {os.getpid(), pgid}
        while _other_pgid_members_alive(pgid, self_pids):
            time.sleep(0.1)
    return rc


def main() -> int:
    if len(sys.argv) >= 2 and sys.argv[1] == "--child-worker":
        return _run_child_worker()

    if len(sys.argv) < 4:
        print("usage: run-with-heavy-lock.py <pool> <slots> <command...>", file=sys.stderr)
        return 2

    pool = sys.argv[1]
    slots = sys.argv[2]
    cmd = sys.argv[3:]
    lock_dir = os.environ.get("CI_HEAVY_LOCK_DIR", "/tmp/ci-heavy-locks")
    os.makedirs(lock_dir, exist_ok=True)

    raw_cleanup = os.environ.get("CI_HEAVY_LOCK_CLEANUP_PATHS", "")
    cleanup_paths = [p.strip() for p in raw_cleanup.split(os.pathsep) if p.strip()] if raw_cleanup else []
    for p in cleanup_paths:
        parent = os.path.dirname(p)
        if parent:
            os.makedirs(parent, mode=0o700, exist_ok=True)

    state_path = os.path.join(lock_dir, f"{pool}.inflight.json")
    orig_handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    fd = os.open(os.path.join(lock_dir, f"{pool}.flock"), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if os.path.exists(state_path):
            try:
                with open(state_path, "r", encoding="utf-8") as fh:
                    prior = json.load(fh)
            except (OSError, ValueError):
                print("run-with-heavy-lock: corrupt in-flight state file; refusing to proceed", file=sys.stderr)
                return 1
            stale_pgid = int(prior.get("pgid") or 0)
            stale_token = str(prior.get("token") or "")
            if stale_pgid > 0:
                match = _group_matches_token(stale_pgid, stale_token)
                if match is None:
                    print(
                        f"run-with-heavy-lock: cannot verify identity of live PGID {stale_pgid}; refusing to signal or proceed",
                        file=sys.stderr,
                    )
                    return 1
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
                        return 1
            prior_cleanup = prior.get("cleanup_paths")
            if isinstance(prior_cleanup, list):
                if not _cleanup_list([str(x) for x in prior_cleanup]):
                    return 1
            try:
                os.remove(state_path)
            except OSError:
                return 1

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
            str(os.getpid()),
            pool,
            slots,
            *cmd,
        ]
        proc = subprocess.Popen(gated_cmd, preexec_fn=_spawn_gated, close_fds=True)
        pgid = proc.pid
        _write_state_atomic(
            state_path,
            {"pgid": pgid, "token": token, "cleanup_paths": cleanup_paths},
        )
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
                if not _cleanup_list(cleanup_paths):
                    rc = 1
                else:
                    try:
                        if os.path.exists(state_path):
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
