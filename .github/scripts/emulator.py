"""What the checks on an Android emulator have in common. Their arguments:

  <apk> <server port on this machine> <screenshot folder>

The server is a development one (admin / admin-dev-password).
"""
import base64
import re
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


def become_root():
    def is_root():
        adb('root', check=False)
        time.sleep(3)
        adb('wait-for-device')
        return shell('id -u', check=False).strip() == '0'
    wait_for('the clock can be changed', is_root)
    shell('settings put global auto_time 0')


def prepare_phone():
    adb('wait-for-device')
    # These checks change the PIN and the clock.
    assert adb('get-serialno').startswith('emulator-'), 'Only for an emulator, not for a real phone'
    shell('settings put global hide_error_dialogs 1; settings put global auto_time_zone 0')
    shell('cmd alarm set-timezone UTC')
    shell('svc power stayon false; settings put system screen_off_timeout 600000')


def restart_phone():
    adb('reboot')
    time.sleep(10)
    adb('wait-for-device')
    wait_for('the phone has started', lambda: shell('getprop sys.boot_completed', check=False).strip() == '1', 300)


def screenshot(name):
    SHOTS.mkdir(parents=True, exist_ok=True)
    (SHOTS / f'{name}.png').write_bytes(adb('exec-out', 'screencap', '-p', binary=True))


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


def bounds(node):
    """Left, top, right, bottom."""
    return map(int, re.findall(r'\d+', node.get('bounds')))


def tap(node):
    x1, y1, x2, y2 = bounds(node)
    shell(f'input tap {(x1 + x2) // 2} {(y1 + y2) // 2}')


def tap_on(text, seconds=60):
    tap(wait_for(f'"{text}" on the screen', lambda: shown(text), seconds))


# ------------------------------------------------------------------- App

def running():
    return shell(f'pidof {APP}', check=False).strip()


def in_memory():
    """Whether Android keeps the app as the user left it."""
    return re.search(rf'Hist +#\d+: ActivityRecord\{{.*{APP}/\.MainActivity', shell('dumpsys activity activities'))


def open_app():
    shell(f'am start -W -n {APP}/.MainActivity')


def close_app():
    """As Android does to get memory back: what is checked must not need the app."""
    shell('input keyevent HOME')

    def killed():
        shell(f'am kill {APP}')
        return not running()
    wait_for('the app is closed', killed)


def displayed():
    """Whether the screen shows the app; None when it cannot be read."""
    return any(n.get('package') == APP for n in found) if (found := nodes()) else None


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


def refresh_in_background():
    """Runs the periodic synchronization, that Android would run later."""
    # Past the half-hour between two refreshes.
    set_clock(now() + timedelta(minutes=40))
    jobs = shell(f'dumpsys jobscheduler {APP}')
    # "JOB #u0a190/3: …" or, on recent versions, "JOB name.space:u0a190/3: …".
    job = re.search(r'JOB (?:#|(?P<space>\S+):)u0a\d+/(?P<id>\d+): .*SystemJobService', jobs)
    assert job, '\n'.join(['No periodic job:', *(line for line in jobs.splitlines() if APP in line)])
    space = f"-n {job['space']} " if job['space'] else ''
    print(' ', shell(f"cmd jobscheduler run -f {space}{APP} {job['id']}").strip())


# ---------------------------------------------------------------- Server

def request(method, path, body=None, **headers):
    r = urllib.request.Request(f'http://127.0.0.1:{PORT}{path}', body and body.encode(), headers, method=method)
    r.add_header('Authorization', 'Basic ' + base64.b64encode(':'.join(LOGIN).encode()).decode())
    with urllib.request.urlopen(r, timeout=30) as answer:
        return answer.read().decode()


def children(path):
    """Addresses of what the folder [path] of the server holds."""
    hrefs = re.findall(r'<[^>]*href>([^<]+)<', request('PROPFIND', path, Depth='1'))
    return [h for h in hrefs if h.startswith(path) and h != path]


def calendar_path():
    return children(f'/dav/calendars/{LOGIN[0]}/')[0]


def put_event(title, *lines):
    """As another device would."""
    uid = re.sub(r'\W', '-', title.lower())
    request('PUT', f'{calendar_path()}{uid}.ics', '\r\n'.join([
        'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//TimeFix//CI//EN', 'BEGIN:VEVENT',
        f'UID:{uid}', 'DTSTAMP:20260101T000000Z', f'SUMMARY:{title}', *lines, 'END:VEVENT', 'END:VCALENDAR', '',
    ]), **{'Content-Type': 'text/calendar; charset=utf-8'})


# ---------------------------------------------------------------- Script

def run(main, state=None):
    """Runs [main]; if it fails, shows the screen and what [state] returns."""
    try:
        main()
    except BaseException:
        traceback.print_exc()
        adb('wait-for-device')
        screenshot('failure')
        print('\n'.join(filter(None, (label(n).strip() for n in nodes()))))
        # Why the screen cannot be read, if nothing is above.
        print(adb('exec-out', 'uiautomator', 'dump', '/dev/null', check=False)[-500:])
        print(shell('dumpsys window | grep mCurrentFocus; dumpsys power | grep mWakefulness=', check=False))
        if state:
            print(state())
        sys.exit(1)
    finally:
        log = adb('logcat', '-d', '-s', 'TimefixAlarm', 'TimefixBoot', 'TimefixWidget', 'TimefixLaunch', 'flutter',
                  'AndroidRuntime:E', 'WM-WorkerWrapper')
        print('\n'.join(line for line in log.splitlines() if 'WM-' not in line or 'fluttercommunity' in line))
