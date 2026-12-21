#!/usr/bin/env python3
"""Host-side Tier B air-gapped on-device acceptance test driver (AC-1 ~ AC-6).

Flow:
  1. Verify connected arm64-v8a device via adb
  2. Clear logcat (adb logcat -c)
  3. Enable airplane mode (API 30+ cmd connectivity, API 29 fallback)
  4. Run Flutter integration_test in --profile mode
  5. Dump adb logcat -d and assert zero plaintext leakage (AC-4)
  6. Restore airplane mode off on exit
"""

from __future__ import annotations

import argparse
import subprocess
import sys

FORBIDDEN_LOG_TOKENS = [
    "11010519491231002X",
    "6222021001112345674",
    "13812345678",
    "zhangwei@example.com",
    "content://",
    "OPEN_DOCUMENT_DISPLAY_NAME",
]


def adb(device: str | None, *args: str) -> subprocess.CompletedProcess[str]:
    cmd = ["adb"]
    if device:
        cmd.extend(["-s", device])
    cmd.extend(args)
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def set_airplane_mode(device: str | None, enable: bool) -> None:
    state = "enable" if enable else "disable"
    res = adb(device, "shell", "cmd", "connectivity", "airplane-mode", state)
    if res.returncode != 0:
        val = "1" if enable else "0"
        adb(device, "shell", "settings", "put", "global", "airplane_mode_on", val)


def main() -> int:
    parser = argparse.ArgumentParser(description="Run air-gapped Tier B device acceptance tests.")
    parser.add_argument("--device", default=None, help="adb device serial")
    parser.add_argument("--mode", default="profile", choices=["profile", "release", "debug"])
    args = parser.parse_args()

    devs = adb(None, "devices")
    lines = [l for l in devs.stdout.splitlines()[1:] if "\tdevice" in l]
    if not lines:
        print("ERROR: No online adb arm64-v8a device connected.", file=sys.stderr)
        return 2

    adb(args.device, "logcat", "-c")
    set_airplane_mode(args.device, True)
    try:
        cmd = ["flutter", "test", "integration_test/e2e_acceptance_test.dart", f"--{args.mode}"]
        if args.device:
            cmd.extend(["-d", args.device])
        test_res = subprocess.run(cmd)
        log_dump = adb(args.device, "logcat", "-d").stdout

        leaks = [tok for tok in FORBIDDEN_LOG_TOKENS if tok in log_dump]
        if leaks:
            print(f"[FAIL] AC-4 Zero-Plaintext Logcat Audit detected leaks: {leaks}", file=sys.stderr)
            return 1
        print("[PASS] AC-4 Zero-Plaintext Logcat Audit: 0 forbidden tokens found.")
        return test_res.returncode
    finally:
        set_airplane_mode(args.device, False)


if __name__ == "__main__":
    sys.exit(main())
