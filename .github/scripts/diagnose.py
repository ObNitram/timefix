#!/usr/bin/env python3
"""Temporary: the phone changes time zone, the app is opened while the background
task moves the alarms, and left at once. Who moves them, and when?"""
import random
import sys
import time
from datetime import timedelta

from alarms_on_emulator import add_event, planned
from emulator import (APK, APP, adb, become_root, close_app, in_memory, now, open_app, prepare_phone,
                      refresh_in_background, restart_phone, running, shell, shown, sign_in, wait_for)

MODE, ROUNDS = sys.argv[4], int(sys.argv[5])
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
# As on a phone short of memory: an activity that is left is destroyed, its process is not.
if MODE == 'destroy':
    shell('settings put global always_finish_activities 1')
    # Read when the phone starts.
    restart_phone()
    shell('input keyevent WAKEUP; wm dismiss-keyguard')
    wait_for('the calendar', lambda: (open_app(), shown('Open menu'))[1], 180)
    become_root()
    shell('setprop log.tag.WM-WorkerWrapper DEBUG; logcat -G 8M')
    shell('cmd alarm set-timezone UTC')
    time.sleep(10)
late = kept = gone = 0
for i in range(ROUNDS):
    tokyo = i % 2 == 0
    goal = utc - timedelta(hours=9) if tokyo else utc
    shell('logcat -c', check=False)
    try:
        close_app()
    except AssertionError:
        print('  still at work: stopped', flush=True)
        shell(f'am force-stop {APP}')
        open_app()
        time.sleep(15)
        close_app()
    before, opened = random.uniform(0.3, 2.5), random.uniform(0.0, 2.5)
    zone = f"cmd alarm set-timezone {'Asia/Tokyo' if tokyo else 'UTC'}"
    if MODE == 'destroy':
        # The app starts, and is asked before it is ready.
        shell(f'am start -n {APP}/.MainActivity')
        time.sleep(before)
        shell(zone)
        time.sleep(opened / 2)
    else:
        shell(zone)
        time.sleep(before)
        shell(f'am start -n {APP}/.MainActivity')
        time.sleep(opened)
    shell(f"input keyevent {'HOME' if MODE == 'destroy' else 'BACK'}")
    start = time.time()
    problem = None
    while planned().get('All day') != goal:
        time.sleep(0.5)
        if time.time() - start > 60:
            problem = 'LATE'
            break
    time.sleep(3)
    alive = bool(in_memory())
    kept += alive
    print(f'round {i}: {problem or "ok"} after {time.time() - start - 3:.1f} s, opened at {before:.1f} s for {opened:.1f} s, '
          f'activity {"kept" if alive else "destroyed"}, process {running() or "gone"}', flush=True)
    if not running():
        gone += 1
        print(shell(f'dumpsys activity exit-info {APP} | head -n 24; logcat -b crash -d | tail -n 60; '
                    "logcat -b events -d | grep -E 'am_(kill|crash|proc_died|anr)|wm_(finish|destroy)' | tail -n 20; "
                    "logcat -d | tail -n 120", check=False), flush=True)
    if problem:
        late += 1
        print(shell("logcat -d | grep -E 'WM-WorkerWrapper|flutter |AndroidRuntime' | tail -n 40", check=False), flush=True)
        shell(f'am force-stop {APP}')
        open_app()
        time.sleep(15)
print(f'RESULT: {late} late in {ROUNDS} rounds, activity kept {kept} times, process gone {gone} times')
