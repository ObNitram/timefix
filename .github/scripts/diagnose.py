#!/usr/bin/env python3
"""Temporary: repeats a change of the time zone during a background refresh,
and shows what every thread does when the alarms are not planned again.

  diagnose.py <apk> <server port> <folder> <both|alone> <rounds>
"""
import random
import sys
import time
from datetime import timedelta

from alarms_on_emulator import add_event, planned
from emulator import (APK, APP, adb, become_root, close_app, now, open_app, prepare_phone, refresh_in_background,
                      running, shell, sign_in, wait_for)

MODE, ROUNDS = sys.argv[4], int(sys.argv[5])


def show(title, command, lines=400):
    print(f'::group::{title}')
    out = shell(command, check=False).splitlines()
    print('\n'.join(line[:300] for line in out[-lines:]))
    print('::endgroup::', flush=True)


def report():
    pid = running()
    print('  process:', pid or 'none', flush=True)
    if pid:
        show('native stacks', f'debuggerd -b {pid}', 3000)
        shell('rm -f /data/anr/*', check=False)
        shell(f'kill -3 {pid}', check=False)
        time.sleep(4)
        show('java stacks', 'cat /data/anr/*', 3000)
    show('crashes', 'logcat -b crash -d')
    show('log', "logcat -d | grep -E 'WM-|flutter|[Ss]qflite|SQLite|timefix|libc|DEBUG|AndroidRuntime|lowmemory|am_|jni'", 300)
    show('jobs', f'dumpsys jobscheduler {APP}', 200)


prepare_phone()
adb('install', '-g', APK)
sign_in()
time.sleep(8)
become_root()
shell('setprop log.tag.WM-WorkerWrapper DEBUG; logcat -G 8M')
add_event('All day', now() + timedelta(days=5), all_day=True, trigger='PT9H')
close_app()
refresh_in_background()
utc = wait_for('the alarm is planned', lambda: planned().get('All day'), 90)
time.sleep(10)
failures = 0
for i in range(ROUNDS):
    tokyo = i % 2 == 0
    goal = utc - timedelta(hours=9) if tokyo else utc
    shell('logcat -c', check=False)
    close_app()
    if MODE == 'both':
        refresh_in_background()
        time.sleep(random.uniform(0, 2.5))
        close_app()
    start = time.time()
    shell(f"cmd alarm set-timezone {'Asia/Tokyo' if tokyo else 'UTC'}")
    while planned().get('All day') != goal and time.time() - start < 45:
        time.sleep(0.5)
    works = shell("logcat -d -s WM-WorkerWrapper | grep fluttercommunity | grep -cE 'Starting|SUCCESS'", check=False).strip()
    late = planned().get('All day') != goal
    print(f'round {i}: {"STUCK" if late else "ok"} after {time.time() - start:.1f} s, {works} lines, {now()}', flush=True)
    if late:
        failures += 1
        report()
        if failures == 3:
            break
        shell(f'am force-stop {APP}')
        open_app()
        time.sleep(15)
    else:
        time.sleep(4)
print(f'{failures} stuck, {i + 1} rounds')
