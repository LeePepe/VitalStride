#!/usr/bin/env python3
"""Run a command with an unlocked ephemeral user keychain protected by a host flock."""
import errno
import fcntl
import os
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
                f"run-with-ephemeral-keychain: waiting for process group {pgid} to exit before releasing lock...",
                file=sys.stderr,
            )
            next_log = now + 5.0
        time.sleep(0.05)
    return True


def _drain_poison_if_present(poison_path: str) -> bool:
    if not os.path.exists(poison_path):
        return True
    try:
        with open(poison_path, "r", encoding="utf-8") as pf:
            stale_pgid = int(pf.read().strip())
    except (OSError, ValueError):
        stale_pgid = 0
    if stale_pgid > 0 and _pgid_alive(stale_pgid):
        print(
            f"run-with-ephemeral-keychain: prior undrained process group {stale_pgid} still alive; blocking until exit",
            file=sys.stderr,
        )
        if not _terminate_pgid_until_exit(stale_pgid):
            print(
                f"run-with-ephemeral-keychain: undrained process group {stale_pgid} refused to exit",
                file=sys.stderr,
            )
            return False
    try:
        os.remove(poison_path)
    except OSError:
        pass
    return True


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: run-with-ephemeral-keychain.py <runner-temp> <command...>", file=sys.stderr)
        return 2

    runner_temp = sys.argv[1]
    cmd = sys.argv[2:]
    lock_dir = os.environ.get("CI_HEAVY_LOCK_DIR", "/tmp/ci-heavy-locks")
    os.makedirs(lock_dir, exist_ok=True)
    os.makedirs(runner_temp, exist_ok=True)

    poison_path = os.path.join(lock_dir, "user-keychain.undrained-pgid")
    orig_handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    fd = os.open(os.path.join(lock_dir, "user-keychain.flock"), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if not _drain_poison_if_present(poison_path):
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

        kc_path = os.path.join(runner_temp, f"ci-ephemeral-{uuid.uuid4().hex}.keychain-db")
        kc_pass = uuid.uuid4().hex

        proc: subprocess.Popen[bytes] | None = None
        pgid: int | None = None
        rc = 1
        mutated = False

        def _forward_signal(signum: int, _frame: object) -> None:
            if pgid is not None:
                try:
                    os.killpg(pgid, signum)
                except OSError:
                    pass
            raise KeyboardInterrupt

        for sig in orig_handlers:
            signal.signal(sig, _forward_signal)

        try:
            subprocess.run(["security", "create-keychain", "-p", kc_pass, kc_path], check=True)
            subprocess.run(["security", "set-keychain-settings", kc_path], check=True)
            subprocess.run(["security", "unlock-keychain", "-p", kc_pass, kc_path], check=True)
            mutated = True
            subprocess.run(["security", "list-keychains", "-d", "user", "-s", kc_path, *orig_list], check=True)
            subprocess.run(["security", "default-keychain", "-d", "user", "-s", kc_path], check=True)

            proc = subprocess.Popen(cmd, start_new_session=True)
            pgid = proc.pid
            rc = proc.wait()
        except KeyboardInterrupt:
            rc = 130
        finally:
            for sig in orig_handlers:
                signal.signal(sig, signal.SIG_IGN)

            group_exited = True
            if pgid is not None:
                group_exited = _terminate_pgid_until_exit(pgid, proc)
            if proc is not None and proc.poll() is None:
                group_exited = False

            if not group_exited:
                if pgid is not None:
                    try:
                        with open(poison_path, "w", encoding="utf-8") as pf:
                            pf.write(f"{pgid}\n")
                    except OSError:
                        pass
                print(
                    f"run-with-ephemeral-keychain: process group {pgid} still alive; skipping keychain teardown and poisoning lock",
                    file=sys.stderr,
                )
                rc = 1
            else:
                restore_failed = False
                if mutated:
                    r_list = subprocess.run(["security", "list-keychains", "-d", "user", "-s", *orig_list], check=False)
                    r_def = subprocess.run(["security", "default-keychain", "-d", "user", "-s", orig_default], check=False)
                    if r_list.returncode != 0 or r_def.returncode != 0:
                        print(
                            "run-with-ephemeral-keychain: failed to restore original user keychain settings",
                            file=sys.stderr,
                        )
                        restore_failed = True

                if os.path.exists(kc_path):
                    if subprocess.run(["security", "delete-keychain", kc_path], check=False).returncode != 0:
                        try:
                            os.remove(kc_path)
                        except OSError:
                            restore_failed = True

                if restore_failed and rc == 0:
                    rc = 1
        return rc
    finally:
        for sig, handler in orig_handlers.items():
            signal.signal(sig, handler)
        os.close(fd)


if __name__ == "__main__":
    sys.exit(main())
