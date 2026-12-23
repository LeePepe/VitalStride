#!/usr/bin/env python3
"""Run a command with an unlocked ephemeral user keychain protected by a host flock."""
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
    tmp_path = f"{state_path}.tmp.{os.getpid()}"
    with open(tmp_path, "w", encoding="utf-8") as fh:
        json.dump(payload, fh)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp_path, state_path)


def _cleanup_paths(paths: list[str]) -> bool:
    ok = True
    for raw in paths:
        target = raw.strip()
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


def _restore_and_delete(orig_list: list[str], orig_default: str, kc_path: str, cleanup_paths: list[str]) -> bool:
    ok = True
    if orig_list:
        r_list = subprocess.run(
            ["security", "list-keychains", "-d", "user", "-s", *orig_list],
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

    if kc_path and os.path.exists(kc_path):
        if subprocess.run(["security", "delete-keychain", kc_path], close_fds=False, check=False).returncode != 0:
            try:
                os.remove(kc_path)
            except OSError:
                ok = False
    if not _cleanup_paths(cleanup_paths):
        ok = False
    return ok


def _recover_prior_state_if_present(state_path: str) -> bool:
    if not os.path.exists(state_path):
        return True
    try:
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
    if not _restore_and_delete(orig_list, orig_default, kc_path, cleanup_paths):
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
        check=False,
    )
    if res.returncode != 0:
        return False
    for tok in res.stdout.split():
        if tok.isdigit() and int(tok) not in self_pids:
            return True
    return False


def _run_child_worker() -> int:
    # argv: script --child-worker --inflight-token=<tok> <parent_pid> <kc_path> <kc_pass> <orig_json> <cmd...>
    parent_pid = int(sys.argv[3])
    kc_path = sys.argv[4]
    kc_pass = sys.argv[5]
    orig_json = sys.argv[6]
    cmd = sys.argv[7:]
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
    # If the parent wrapper died (orphaned), keep this token-bearing leader alive as long as
    # any descendant in pgid remains alive so recovery can always verify the group's token.
    if os.getppid() != parent_pid:
        self_pids = {os.getpid(), pgid}
        while _other_pgid_members_alive(pgid, self_pids):
            time.sleep(0.1)
    return rc


def main() -> int:
    if len(sys.argv) >= 2 and sys.argv[1] == "--child-worker":
        return _run_child_worker()

    if len(sys.argv) < 3:
        print("usage: run-with-ephemeral-keychain.py <keychain-dir> <command...>", file=sys.stderr)
        return 2

    kc_dir = sys.argv[1]
    cmd = sys.argv[2:]
    lock_dir = os.environ.get("CI_HEAVY_LOCK_DIR", "/tmp/ci-heavy-locks")
    os.makedirs(lock_dir, exist_ok=True)
    os.makedirs(kc_dir, mode=0o700, exist_ok=True)

    raw_cleanup = os.environ.get("CI_EPHEMERAL_CLEANUP_PATHS", "")
    cleanup_paths = [p.strip() for p in raw_cleanup.split(os.pathsep) if p.strip()] if raw_cleanup else []

    state_path = os.path.join(lock_dir, "user-keychain.inflight.json")
    orig_handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
    fd = os.open(os.path.join(lock_dir, "user-keychain.flock"), os.O_CREAT | os.O_RDWR, 0o600)
    os.set_inheritable(fd, True)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if not _recover_prior_state_if_present(state_path):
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

        kc_name = os.environ.get("CI_EPHEMERAL_KEYCHAIN_NAME") or f"ci-ephemeral-{uuid.uuid4().hex}.keychain-db"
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
            str(os.getpid()),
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
                if not _restore_and_delete(orig_list, orig_default, kc_path, cleanup_paths):
                    print(
                        "run-with-ephemeral-keychain: failed to restore original user keychain settings",
                        file=sys.stderr,
                    )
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
