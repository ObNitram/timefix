#!/usr/bin/env python3
"""Checks on an Android emulator what no other test can: the alarms ring when
the app is closed, on a locked phone, after a restart, and follow the changes
made on another device.

  alarms_on_emulator.py <apk> <server port on this machine> <screenshot folder>

The server is a development one (admin / admin-dev-password).
"""
import json
import re
import struct
import subprocess
import time
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone

from emulator import (APK, APP, adb, become_root, close_app, displayed, now, open_app, prepare_phone, put_event,
                      refresh_in_background, restart_phone, run, screenshot, set_clock, shell, shown, sign_in, tap,
                      tap_on, wait_for)

PIN = '1234'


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


def planned():
    """The alarms handed to Android, by title. One that is being moved is missing for a moment."""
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


def check_silent():
    wait_for('the service stopped', lambda: not service_rings(), 15)
    wait_for('the sound stopped', lambda: not sound_plays(), 15)


def add_event(title, at, all_day=False, trigger='PT0S'):
    """As another device would, with an alarm."""
    date = (f'DTSTART;VALUE=DATE:{at:%Y%m%d}' if all_day
            else f'DTSTART:{at:%Y%m%dT%H%M%SZ}\r\nDTEND:{at + timedelta(minutes=30):%Y%m%dT%H%M%SZ}')
    put_event(title, date, 'BEGIN:VALARM', 'ACTION:AUDIO', f'TRIGGER:{trigger}', f'DESCRIPTION:{title}',
              'X-TIMEFIX-REMINDER-TYPE:ALARM', 'END:VALARM')


def next_minute(seconds):
    return (now() + timedelta(seconds=seconds + 59)).replace(second=0)


def wait_until(at):
    print(f'  waiting for {at:%H:%M:%S}', flush=True)
    while now() < at:
        time.sleep(1)


# ------------------------------------------------------------- Scenarios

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
    restart_phone()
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
    refresh_in_background()
    wait_for('the new alarms are planned', lambda: planned().get('Tomorrow') == tomorrow and 'All day' in planned(), 90)


def time_zone():
    print('The time zone changes while the app is closed', flush=True)
    close_app()
    before = wait_for('the alarm is planned', lambda: planned().get('All day'))
    shell('cmd alarm set-timezone Asia/Tokyo')
    wait_for('9:00 is now the one of Tokyo', lambda: planned().get('All day') == before - timedelta(hours=9), 90)


def main():
    prepare_phone()
    adb('install', '-g', APK)
    first = next_minute(180)
    add_event('Locked', first)
    sign_in()
    locked_phone(first)
    restart(phone_in_use())
    background_refresh()
    time_zone()


if __name__ == '__main__':
    run(main, lambda: f'planned: {planned()}')
