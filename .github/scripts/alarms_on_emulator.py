#!/usr/bin/env python3
"""Checks on an Android emulator what no other test can: the alarms ring when
the app is closed, on a locked phone, after a restart, and follow the changes
made on another device.

  alarms_on_emulator.py <apk> <server port on this machine> <screenshot folder>

The server is a development one (admin / admin-dev-password).
"""
import base64
import json
import re
import struct
import subprocess
import sys
import time
import traceback
import urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone
from pathlib import Path

APK, PORT, SHOTS = sys.argv[1], sys.argv[2], Path(sys.argv[3])
APP = 'com.obnitram.timefix'
PIN = '1234'
LOGIN = ('admin', 'admin-dev-password')


# ----------------------------------------------------------------- Phone

def adb(*args, check=True, binary=False):
    r = subprocess.run(['adb', *args], capture_output=True, timeout=180)
    if check and r.returncode:
        raise RuntimeError(f'adb {args}: {r.stdout.decode()} {r.stderr.decode()}')
    return r.stdout if binary else r.stdout.decode(errors='replace')


def shell(command, check=True):
    return adb('shell', command, check=check)


def wait_for(what, condition, seconds=60):
    end = time.time() + seconds
    while True:
        result = condition()
        # An element without children is false.
        if isinstance(result, ET.Element) or result:
            print(f'  ok: {what}', flush=True)
            return result
        if time.time() > end:
            raise AssertionError(f'Expected within {seconds} s: {what}')
        time.sleep(1)


def now():
    """Clock of the phone."""
    return datetime.fromtimestamp(int(shell('date +%s')), timezone.utc)


def set_clock(at):
    shell(f'date @{int(at.timestamp())}')


def screenshot(name):
    SHOTS.mkdir(parents=True, exist_ok=True)
    (SHOTS / f'{name}.png').write_bytes(adb('exec-out', 'screencap', '-p', binary=True))


def sample(raw):
    """Some pixels of the output of "screencap"."""
    width, height = struct.unpack('<II', raw[:8])
    header = len(raw) - width * height * 4
    return [raw[header + (y * height // 40 * width + x * width // 20) * 4:][:3] for y in range(40) for x in range(20)]


def film_while(action):
    """What the screen shows during the seconds that follow [action]."""
    folder = '/data/local/tmp/film'
    film = subprocess.Popen(['adb', 'shell', f'mkdir -p {folder}; for i in $(seq 10 39); '
                             f'do screencap {folder}/$i; done'])
    action()
    film.wait(120)
    names = shell(f'ls {folder}').split()
    images = [sample(adb('exec-out', 'cat', f'{folder}/{name}', binary=True)) for name in names]
    shell(f'rm -r {folder}')
    return images


def alike(a, b):
    return sum(x == y for x, y in zip(a, b)) / len(a)


def nodes():
    """What the screen shows, as an accessibility service sees it."""
    out = adb('exec-out', 'uiautomator', 'dump', '/dev/tty', check=False)
    end = out.rfind('</hierarchy>')
    if end < 0:
        return []
    return list(ET.fromstring(out[out.index('<hierarchy'):end + len('</hierarchy>')]).iter('node'))


def label(node):
    return f"{node.get('text')}\n{node.get('content-desc')}"


def shown(text):
    return next((n for n in nodes() if text.lower() in label(n).lower()), None)


def text_fields():
    return [n for n in nodes() if n.get('class') == 'android.widget.EditText']


def tap(node):
    x1, y1, x2, y2 = map(int, re.findall(r'\d+', node.get('bounds')))
    shell(f'input tap {(x1 + x2) // 2} {(y1 + y2) // 2}')


def tap_on(text, seconds=60):
    tap(wait_for(f'"{text}" on the screen', lambda: shown(text), seconds))


# ------------------------------------------------------------------- App

def unlock():
    """Unlocks the phone, then removes its PIN."""
    def unlocked():
        if 'KeyguardShowing=true' not in shell('dumpsys activity activities'):
            return True
        shell('input keyevent WAKEUP; wm dismiss-keyguard')
        time.sleep(2)
        shell(f'input text {PIN}; input keyevent ENTER')
        time.sleep(2)
    wait_for('the phone is unlocked', unlocked)
    shell(f'locksettings clear --old {PIN}')


def running():
    return shell(f'pidof {APP}', check=False).strip()


def open_app():
    shell(f'am start -W -n {APP}/.MainActivity')


def close_app():
    """As Android does to get memory back: the alarms must not need the app."""
    shell('input keyevent HOME')

    def killed():
        shell(f'am kill {APP}')
        return not running()
    wait_for('the app is closed', killed)


def planned():
    """The alarms handed to Android, by title."""
    xml = shell(f'run-as {APP} cat shared_prefs/timefix_alarms.xml', check=False)
    if '<map' not in xml:
        return {}
    alarms = next((s.text for s in ET.fromstring(xml).iter('string') if s.get('name') == 'planned'), '[]')
    return {a['title']: datetime.fromtimestamp(a['at'] / 1000, timezone.utc) for a in json.loads(alarms)}


def armed():
    """How many alarms Android itself knows."""
    return len(re.findall(r'type=RTC_WAKEUP.*\n?.*reminders\.FIRE|tag=\*walarm\*:' + re.escape(APP) + r'\.reminders\.FIRE',
                          shell('dumpsys alarm')))


def service_rings():
    state = shell(f'dumpsys activity services {APP}')
    return 'AlarmService' in state and 'isForeground=true' in state


def sound_plays():
    return any('USAGE_ALARM' in line and 'state:started' in line for line in shell('dumpsys audio').splitlines())


def displayed():
    """Whether the screen shows the app; None when it cannot be read."""
    return any(n.get('package') == APP for n in found) if (found := nodes()) else None


def check_silent():
    wait_for('the service stopped', lambda: not service_rings(), 15)
    wait_for('the sound stopped', lambda: not sound_plays(), 15)


# ---------------------------------------------------------------- Server

def request(method, path, body=None, **headers):
    r = urllib.request.Request(f'http://127.0.0.1:{PORT}{path}', body and body.encode(), headers, method=method)
    r.add_header('Authorization', 'Basic ' + base64.b64encode(':'.join(LOGIN).encode()).decode())
    with urllib.request.urlopen(r, timeout=30) as answer:
        return answer.read().decode()


def calendar_path():
    home = f'/dav/calendars/{LOGIN[0]}/'
    hrefs = re.findall(r'<[^>]*href>([^<]+)<', request('PROPFIND', home, Depth='1'))
    return next(h for h in hrefs if h.startswith(home) and h != home)


def add_event(title, at, all_day=False, trigger='PT0S'):
    """As another device would, with an alarm."""
    date = (f'DTSTART;VALUE=DATE:{at:%Y%m%d}' if all_day
            else f'DTSTART:{at:%Y%m%dT%H%M%SZ}\r\nDTEND:{at + timedelta(minutes=30):%Y%m%dT%H%M%SZ}')
    uid = re.sub(r'\W', '-', title.lower())
    request('PUT', f'{calendar_path()}{uid}.ics', '\r\n'.join([
        'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//TimeFix//CI//EN', 'BEGIN:VEVENT',
        f'UID:{uid}', 'DTSTAMP:20260101T000000Z', date, f'SUMMARY:{title}',
        'BEGIN:VALARM', 'ACTION:AUDIO', f'TRIGGER:{trigger}', f'DESCRIPTION:{title}',
        'X-TIMEFIX-REMINDER-TYPE:ALARM', 'END:VALARM', 'END:VEVENT', 'END:VCALENDAR', '',
    ]), **{'Content-Type': 'text/calendar; charset=utf-8'})


def next_minute(seconds):
    return (now() + timedelta(seconds=seconds + 59)).replace(second=0)


def wait_until(at):
    print(f'  waiting for {at:%H:%M:%S}', flush=True)
    while now() < at:
        time.sleep(1)


# ------------------------------------------------------------- Scenarios

def sign_in():
    print('Sign in on the first screen', flush=True)
    open_app()
    tap_on('Connect to my TimeFix server', 120)
    for i, text in enumerate((f'http://10.0.2.2:{PORT}', *LOGIN)):
        # They move when a warning appears under the address.
        time.sleep(2)
        tap(wait_for(f'field {i + 1}', lambda: len(f := text_fields()) == 3 and [f[i]])[0])
        time.sleep(1)
        shell(f"input text '{text}'")
    screenshot('1-sign-in')
    shell('input keyevent ENTER')


def locked_phone(at):
    print('The phone is locked and the app closed', flush=True)
    wait_for('the alarm is planned', lambda: planned().get('Locked') == at, 90)
    screenshot('2-calendar')
    calendar = sample(adb('exec-out', 'screencap', binary=True))
    shell(f'locksettings set-pin {PIN}')
    close_app()
    shell('input keyevent SLEEP')
    wait_until(at)
    wait_for('the service rings', service_rings, 20)
    wait_for('the alarm sound plays', sound_plays, 20)
    wait_for('the screen is on', lambda: 'mWakefulness=Awake' in shell('dumpsys power'), 20)
    wait_for('the app is over the lock screen', displayed, 30)
    stop = wait_for('the ringing screen', lambda: shown('Locked') is not None and shown('Stop'), 60)
    screenshot('3-locked')
    film = film_while(lambda: tap(stop))
    seen = [round(alike(calendar, image), 2) for image in film]
    print('  likeness to the calendar:', *seen)
    check_silent()
    assert max(seen) < 0.5, 'The calendar was visible on a locked phone'
    wait_for('the calendar is not left over the lock screen', lambda: displayed() is False, 30)
    screenshot('4-locked-after')
    unlock()


def phone_in_use():
    print('The phone is in use', flush=True)
    at = next_minute(60)
    add_event('In use', at)
    open_app()
    wait_for('the alarm is planned', lambda: planned().get('In use') == at, 60)
    close_app()
    wait_until(at)
    wait_for('the alarm sound plays', sound_plays, 20)
    time.sleep(3)
    screenshot('5-in-use')
    shell('cmd statusbar expand-notifications')
    time.sleep(3)
    assert sound_plays(), 'Opening the notification shade silenced the alarm'
    screenshot('6-shade')
    tap_on('Snooze', 20)
    check_silent()
    shell('cmd statusbar collapse')
    again = wait_for('it is planned again', lambda: planned().get('In use'), 15)
    assert timedelta(minutes=8) < again - now() < timedelta(minutes=11), f'Snoozed until {again}'
    return again


def restart(at):
    print('The phone restarts', flush=True)
    adb('reboot')
    time.sleep(10)
    adb('wait-for-device')
    wait_for('the phone has started', lambda: shell('getprop sys.boot_completed', check=False).strip() == '1', 300)
    wait_for('Android knows the alarm again', armed, 120)
    become_root()
    close_app()
    set_clock(at - timedelta(seconds=15))
    wait_until(at)
    wait_for('the alarm sound plays', sound_plays, 20)
    screenshot('7-after-restart')
    shell('cmd statusbar expand-notifications')
    tap_on('Stop', 30)
    check_silent()
    shell('cmd statusbar collapse')


def background_refresh():
    print('Another device changes the calendar while the app is closed', flush=True)
    tomorrow = (now() + timedelta(days=1)).replace(second=0)
    add_event('Tomorrow', tomorrow)
    add_event('All day', now() + timedelta(days=3), all_day=True, trigger='PT9H')
    close_app()
    # Past the half-hour between two refreshes.
    set_clock(now() + timedelta(minutes=40))
    jobs = shell(f'dumpsys jobscheduler {APP}')
    # "JOB #u0a190/3: …" or, on recent versions, "JOB name.space:u0a190/3: …".
    job = re.search(r'JOB (?:#|(?P<space>\S+):)u0a\d+/(?P<id>\d+): .*SystemJobService', jobs)
    assert job, '\n'.join(['No periodic job:', *(line for line in jobs.splitlines() if APP in line)])
    space = f"-n {job['space']} " if job['space'] else ''
    print(' ', shell(f"cmd jobscheduler run -f {space}{APP} {job['id']}").strip())
    wait_for('the new alarms are planned', lambda: planned().get('Tomorrow') == tomorrow and 'All day' in planned(), 90)


def time_zone():
    print('The time zone changes while the app is closed', flush=True)
    close_app()
    before = planned()['All day']
    shell('cmd alarm set-timezone Asia/Tokyo')
    wait_for('9:00 is now the one of Tokyo', lambda: planned()['All day'] == before - timedelta(hours=9), 90)


def become_root():
    def is_root():
        adb('root', check=False)
        time.sleep(3)
        adb('wait-for-device')
        return shell('id -u', check=False).strip() == '0'
    wait_for('the clock can be changed', is_root)
    shell('settings put global auto_time 0')


def main():
    adb('wait-for-device')
    # It changes the PIN and the clock.
    assert adb('get-serialno').startswith('emulator-'), 'Only for an emulator, not for a real phone'
    shell('settings put global hide_error_dialogs 1; settings put global auto_time_zone 0')
    shell('cmd alarm set-timezone UTC')
    shell('svc power stayon false; settings put system screen_off_timeout 600000')
    adb('install', '-g', APK)
    first = next_minute(180)
    add_event('Locked', first)
    sign_in()
    locked_phone(first)
    restart(phone_in_use())
    background_refresh()
    time_zone()


try:
    main()
except BaseException:
    traceback.print_exc()
    adb('wait-for-device')
    screenshot('failure')
    print('\n'.join(filter(None, (label(n).strip() for n in nodes()))))
    print('planned:', planned())
    sys.exit(1)
finally:
    log = adb('logcat', '-d', '-s', 'TimefixAlarm', 'TimefixBoot', 'flutter', 'AndroidRuntime:E', 'WM-WorkerWrapper')
    print('\n'.join(line for line in log.splitlines() if 'WM-' not in line or 'fluttercommunity' in line))
