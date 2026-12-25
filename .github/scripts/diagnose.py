#!/usr/bin/env python3
"""Temporary: repeats a change of the time zone during a background refresh,
and shows what every thread does when the alarms are not planned again.

  diagnose.py <apk> <server port> <folder> <both|open> <rounds>
"""
import random
import sys
import time
from datetime import timedelta

from alarms_on_emulator import add_event, planned
from emulator import (APK, APP, adb, become_root, close_app, label, nodes, now, open_app, prepare_phone, put_event,
                      refresh_in_background, running, shell, shown, sign_in, wait_for)

MODE, ROUNDS = sys.argv[4], int(sys.argv[5])


def show(title, command, lines=400):
    print(f'::group::{title}')
    out = shell(command, check=False).splitlines()
    print('\n'.join(line[:300] for line in out[-lines:]))
    print('::endgroup::', flush=True)


def report():
    pid = running()
    print('  process:', pid or 'none', flush=True)
    print('  screen:', [label(n).strip()[:80] for n in nodes() if label(n).strip()][:40], flush=True)
    print(shell('dumpsys window | grep -E "mCurrentFocus|mFocusedApp"', check=False), flush=True)
    if pid:
        show('native stacks', f'debuggerd -b {pid}', 3000)
        shell('rm -f /data/anr/*', check=False)
        shell(f'kill -3 {pid}', check=False)
        time.sleep(4)
        show('java stacks', 'cat /data/anr/*', 3000)
    show('crashes', 'logcat -b crash -d')
    show('log', "logcat -d | grep -E 'WM-|flutter|[Ss]qflite|SQLite|timefix|libc|DEBUG|AndroidRuntime|lowmemory|am_|jni'", 300)
    show('jobs', f'dumpsys jobscheduler {APP}', 200)


def close():
    """False when Android does not let the app go: a task is still at work."""
    try:
        close_app()
        return True
    except AssertionError:
        return False


def refresh():
    """Killing the app as this script does cancels its job, sometimes until it is opened again."""
    try:
        refresh_in_background()
    except AssertionError:
        print('  no job: open the app again', flush=True)
        open_app()
        time.sleep(20)
        close_app()
        refresh_in_background()


def change_calendar(i):
    """As another device would: the refresh has something to save."""
    for n in range(10):
        at = now() + timedelta(hours=n)
        put_event(f'Event {i} {n}', f'DTSTART:{at:%Y%m%dT%H%M%SZ}', f'DTEND:{at + timedelta(minutes=30):%Y%m%dT%H%M%SZ}')


prepare_phone()
adb('install', '-g', APK)
sign_in()
wait_for('the calendar', lambda: shown('Open menu'), 90)
time.sleep(8)
become_root()
shell('setprop log.tag.WM-WorkerWrapper DEBUG; logcat -G 8M')
add_event('All day', now() + timedelta(days=5), all_day=True, trigger='PT9H')
close_app()
refresh_in_background()
utc = wait_for('the alarm is planned', lambda: planned().get('All day'), 90)
time.sleep(10)
failures = done = 0
for i in range(ROUNDS):
    tokyo = i % 2 == 0
    goal = utc - timedelta(hours=9) if tokyo else utc
    shell('logcat -c', check=False)
    problem = None if close() else 'NOT CLOSED'
    start = time.time()
    if not problem:
        change_calendar(i)
        refresh()
        time.sleep(random.uniform(0.2, 2.5))
        start = time.time()
        if MODE == 'both':
            problem = None if close() else 'NOT CLOSED'
            shell(f"cmd alarm set-timezone {'Asia/Tokyo' if tokyo else 'UTC'}")
            while not problem and planned().get('All day') != goal:
                time.sleep(0.5)
                if time.time() - start > 45:
                    problem = 'STUCK'
        else:
            shell(f'am start -n {APP}/.MainActivity')
            while shown('Open menu') is None:  # an element without children is false
                time.sleep(1)
                if time.time() - start > 30:
                    problem = 'BLANK'
                    break
    done += 1
    print(f'round {i}: {problem or "ok"} after {time.time() - start:.1f} s', flush=True)
    if problem:
        failures += 1
        if failures < 3:
            report()
        # Start again from the time zone of the next round.
        shell(f'am force-stop {APP}')
        if MODE == 'both':
            shell(f"cmd alarm set-timezone {'Asia/Tokyo' if tokyo else 'UTC'}")
        open_app()
        time.sleep(15)
        if failures == 8:
            break
    else:
        time.sleep(4)
print(f'RESULT: {failures} problems in {done} rounds')
