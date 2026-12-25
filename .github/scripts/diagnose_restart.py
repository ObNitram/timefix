#!/usr/bin/env python3
"""Temporary: restarts the phone many times and looks for the widget."""
import base64
import io
import sys
import time

from PIL import Image

from emulator import adb, label, nodes, restart_phone, shell, sign_in
from widget_on_emulator import add_event, go_to_widget, pin, prepare, title_of_widget


def picture():
    try:
        image = Image.open(io.BytesIO(adb('exec-out', 'screencap', '-p', binary=True))).convert('RGB')
        image.thumbnail((360, 800))
        out = io.BytesIO()
        image.save(out, 'JPEG', quality=45)
        print('  picture:' + base64.b64encode(out.getvalue()).decode(), flush=True)
    except Exception as e:
        print('  no picture:', e, flush=True)


def report():
    print('  screen:', [label(n).strip()[:60] for n in nodes() if label(n).strip()][:40], flush=True)
    print('  dump:', adb('exec-out', 'uiautomator', 'dump', '/dev/tty', check=False)[-300:], flush=True)
    print(shell('dumpsys window | grep -E "mCurrentFocus|mFocusedApp|KeyguardShowing|isKeyguard"; '
                'dumpsys power | grep mWakefulness=; '
                'dumpsys activity activities | grep -E "ResumedActivity"', check=False), flush=True)
    print('::group::widgets')
    print(shell('dumpsys appwidget | tail -n 60', check=False))
    print('::endgroup::')
    print('::group::log')
    print(shell("logcat -d | grep -iE 'ANR in|FATAL|AndroidRuntime|launcher3|uiautomator|TimefixWidget|appwidget|lowmemory' | tail -n 150",
                check=False))
    print('::endgroup::', flush=True)
    picture()


def attempt(seconds):
    start = time.time()
    tries = 0
    while time.time() - start < seconds:
        tries += 1
        shell('input keyevent HOME')
        for _ in range(3):
            time.sleep(1)
            screen = nodes()
            if title_of_widget(screen) is not None:
                return f'seen after {time.time() - start:.1f} s, {tries} tries'
            if not screen:
                print('  the screen cannot be read', flush=True)
            shell('input swipe 900 1000 200 1000 200')
    return None


today = prepare()
add_event('Design review', today, 11, 2)
sign_in()
pin()
problems = 0
for i in range(int(sys.argv[4])):
    if i == 1:
        shell('cmd uimode night yes')
        go_to_widget()
    restart_phone()
    shell('input keyevent WAKEUP; wm dismiss-keyguard')
    seen = attempt(120)
    print(f'round {i}: {seen or "NOT SEEN"}', flush=True)
    if not seen:
        problems += 1
        report()
        shell('input keyevent WAKEUP; wm dismiss-keyguard')
        print('  later:', attempt(120), flush=True)
        report()
print(f'RESULT: {problems} problems')
