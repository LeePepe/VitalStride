#!/usr/bin/env python3
"""Run a command with an unlocked ephemeral user keychain protected by a host flock."""
import fcntl
import os
import signal
import subprocess
import sys
import uuid


def main() -> int:
    if len(sys.argv) < 3:
        print("usage: run-with-ephemeral-keychain.py <runner-temp> <command...>", file=sys.stderr)
        return 2

    runner_temp = sys.argv[1]
    cmd = sys.argv[2:]
    lock_dir = os.environ.get("CI_HEAVY_LOCK_DIR", "/tmp/ci-heavy-locks")
    os.makedirs(lock_dir, exist_ok=True)
    os.makedirs(runner_temp, exist_ok=True)

    fd = os.open(os.path.join(lock_dir, "user-keychain.flock"), os.O_CREAT | os.O_RDWR, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)

    kc_path = os.path.join(runner_temp, f"ci-ephemeral-{uuid.uuid4().hex}.keychain-db")
    kc_pass = uuid.uuid4().hex

    orig_default = (
        subprocess.run(["security", "default-keychain", "-d", "user"], capture_output=True, text=True)
        .stdout.strip()
        .strip('"')
    )
    orig_list = [
        line.strip().strip('"')
        for line in subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout.splitlines()
        if line.strip()
    ]

    proc: subprocess.Popen[bytes] | None = None

    def _forward_signal(signum: int, _frame: object) -> None:
        if proc is not None and proc.poll() is None:
            try:
                os.killpg(proc.pid, signum)
            except OSError:
                proc.terminate()
        raise KeyboardInterrupt

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _forward_signal)

    try:
        subprocess.run(["security", "create-keychain", "-p", kc_pass, kc_path], check=True)
        subprocess.run(["security", "set-keychain-settings", kc_path], check=True)
        subprocess.run(["security", "unlock-keychain", "-p", kc_pass, kc_path], check=True)
        subprocess.run(["security", "list-keychains", "-d", "user", "-s", kc_path, *orig_list], check=True)
        subprocess.run(["security", "default-keychain", "-d", "user", "-s", kc_path], check=True)

        proc = subprocess.Popen(cmd, start_new_session=True)
        return proc.wait()
    except KeyboardInterrupt:
        if proc is not None:
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except OSError:
                    proc.kill()
        return 130
    finally:
        if orig_list:
            subprocess.run(["security", "list-keychains", "-d", "user", "-s", *orig_list], check=False)
        if orig_default and os.path.exists(orig_default):
            subprocess.run(["security", "default-keychain", "-d", "user", "-s", orig_default], check=False)
        if subprocess.run(["security", "delete-keychain", kc_path], check=False).returncode != 0:
            try:
                os.remove(kc_path)
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
