#!/usr/bin/env python3
"""Run a command under a host flock + ci-heavy-lock, blocking teardown until full process-group exit."""
import errno
import fcntl
import os
import shutil
import signal
import subprocess
import sys
import time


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


def _terminate_pgid_until_exit(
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


def _cleanup_paths() -> None:
    raw = os.environ.get("CI_HEAVY_LOCK_CLEANUP_PATHS", "")
    if not raw:
        return
    for entry in raw.split(os.pathsep):
        target = entry.strip()
        if not target or not os.path.exists(target):
            continue
        if os.path.isdir(target) and not os.path.islink(target):
            shutil.rmtree(target, ignore_errors=True)
        else:
            try:
                os.remove(target)
            except OSError:
                pass


def main() -> int:
    if len(sys.argv) < 4:
        print("usage: run-with-heavy-lock.py <pool> <slots> <command...>", file=sys.stderr)
        return 2

    pool = sys.argv[1]
    slots = sys.argv[2]
    cmd = sys.argv[3:]
    lock_dir = os.environ.get("CI_HEAVY_LOCK_DIR", "/tmp/ci-heavy-locks")
    os.makedirs(lock_dir, exist_ok=True)

    poison_path = os.path.join(lock_dir, f"{pool}.undrained-pgid")
    orig_handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    fd = os.open(os.path.join(lock_dir, f"{pool}.flock"), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if os.path.exists(poison_path):
            try:
                with open(poison_path, "r", encoding="utf-8") as pf:
                    stale_pgid = int(pf.read().strip())
            except (OSError, ValueError):
                stale_pgid = 0
            if stale_pgid > 0 and _pgid_alive(stale_pgid):
                print(
                    f"run-with-heavy-lock: prior undrained process group {stale_pgid} still alive; blocking until exit",
                    file=sys.stderr,
                )
                if not _terminate_pgid_until_exit(stale_pgid):
                    print(
                        f"run-with-heavy-lock: undrained process group {stale_pgid} refused to exit",
                        file=sys.stderr,
                    )
                    return 1
            try:
                os.remove(poison_path)
            except OSError:
                pass

        proc = subprocess.Popen(
            ["ci-heavy-lock", "--pool", pool, "--slots", slots, "--", *cmd],
            start_new_session=True,
        )
        pgid = proc.pid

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
            drained = _terminate_pgid_until_exit(pgid, proc)
            if proc.poll() is None:
                drained = False
            if not drained:
                try:
                    with open(poison_path, "w", encoding="utf-8") as pf:
                        pf.write(f"{pgid}\n")
                except OSError:
                    pass
                print(
                    f"run-with-heavy-lock: process group {pgid} still alive; skipping scratch cleanup and poisoning lock",
                    file=sys.stderr,
                )
                rc = 1
            else:
                _cleanup_paths()
        return rc
    finally:
        for sig, handler in orig_handlers.items():
            signal.signal(sig, handler)
        os.close(fd)


if __name__ == "__main__":
    sys.exit(main())
