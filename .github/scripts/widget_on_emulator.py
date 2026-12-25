#!/usr/bin/env python3
"""Checks the week on the home screen of an Android emulator: the launcher
shows it, its parts can be touched, and it follows the calendar, the dark mode,
a restart and midnight while the app is closed.

  widget_on_emulator.py <apk> <server port on this machine> <screenshot folder>

The app is installed again, and the server loses its events.
"""
import struct
import time
from datetime import timedelta

from emulator import (APK, APP, adb, become_root, bounds, calendar_path, children, close_app, in_memory, label, nodes,
                      now, open_app, prepare_phone, put_event, refresh_in_background, request, restart_phone, run,
                      screenshot, set_clock, shell, shown, sign_in, tap, tap_on, wait_for)


def add_event(title, day, hour, hours=1, *lines):
    start = day.replace(hour=hour, minute=0, second=0)
    put_event(title, f'DTSTART:{start:%Y%m%dT%H%M%SZ}', f'DTEND:{start + timedelta(hours=hours):%Y%m%dT%H%M%SZ}', *lines)


def spoken(day):
    return f'{day:%A} {day.day} {day:%B}'


def scroll_to(text):
    def visible():
        if (node := shown(text)) is None:
            shell('input swipe 400 1600 400 900 400')
        return node
    return wait_for(f'"{text}" on the screen', visible, 90)


def title_of_widget(screen):
    return next((n for n in screen if n.get('resource-id') == f'{APP}:id/week_widget_title'), None)


def go_to_widget():
    def visible():
        shell('input keyevent HOME')
        # The launcher adds a page when the first one is full.
        for _ in range(3):
            time.sleep(1)
            if (title := title_of_widget(nodes())) is not None:
                return title
            shell('input swipe 900 1000 200 1000 200')
        return None
    return wait_for('the widget is on the home screen', visible, 120)


def on_widget(text, seconds=30):
    def visible():
        screen = nodes()
        return title_of_widget(screen) is not None and next((n for n in screen if text in label(n)), None)
    return wait_for(f'"{text.strip()}" on the widget', visible, seconds)


def in_app(text):
    def visible():
        screen = nodes()
        return title_of_widget(screen) is None and next((n for n in screen if text in label(n)), None)
    return wait_for(f'"{text}" in the app', visible)


def is_dark():
    """Whether the end of the title, where nothing is written, is dark."""
    _, y1, x2, y2 = bounds(go_to_widget())
    raw = adb('exec-out', 'screencap', binary=True)
    width, height = struct.unpack('<II', raw[:8])
    pixel = len(raw) - width * height * 4 + ((y1 + y2) // 2 * width + x2 - 3) * 4
    return max(raw[pixel:pixel + 3]) < 100


# ------------------------------------------------------------- Scenarios

def prepare():
    print('A new phone, on a Wednesday at 10:20', flush=True)
    prepare_phone()
    become_root()
    adb('uninstall', APP, check=False)
    for event in children(calendar_path()):
        request('DELETE', event)
    today = now()
    set_clock((today + timedelta(days=(2 - today.weekday()) % 7)).replace(hour=10, minute=20))
    shell('cmd uimode night no')
    adb('install', '-g', APK)
    return now()


def pin():
    print('The app offers the widget', flush=True)
    tap_on('Open menu', 120)
    tap(scroll_to('Settings'))
    tap(scroll_to('Add the widget to the home screen'))
    # "Add automatically" on Android 11.
    tap(wait_for('the launcher asks where to put it', lambda: next(
        (n for n in nodes() if n.get('class') == 'android.widget.Button' and n.get('package') != APP
         and 'add' in label(n).lower()), None)))
    time.sleep(3)
    go_to_widget()


def shows_the_week(today):
    print('The widget shows the week', flush=True)
    on_widget(f'Design review, {spoken(today)}, 11:00 AM – 1:00 PM')
    on_widget('Dentist')
    on_widget(f'{spoken(today)}, today')
    screenshot('2-widget')


def arrows():
    print('The arrows change the week', flush=True)
    tap_on('Next week')
    on_widget('Planning')
    assert shown('Design review') is None, 'Two weeks at once'
    screenshot('3-next-week')
    tap_on('Back to today')
    on_widget('Design review')
    tap_on('Previous week')
    wait_for('last week is empty', lambda: shown('Previous week') is not None and shown('Design review') is None)
    tap_on('Back to today')
    on_widget('Design review')


def taps(today):
    print('Its parts open the app', flush=True)
    tap(on_widget('Design review'))
    in_app('Bring the plans')
    screenshot('4-event')
    go_to_widget()
    # The day itself, not an event whose description ends with it.
    tap(on_widget(f'\n{spoken(today + timedelta(days=2))}'))
    in_app('Dentist')
    assert shown('Design review') is None, 'It is not the day that was touched'
    screenshot('5-day')
    go_to_widget()
    tap(on_widget('New event'))
    in_app('Save')
    screenshot('6-new-event')


def back():
    print('"Back" leaves the app as "Home" does', flush=True)
    close_app()
    open_app()
    wait_for('the calendar', lambda: shown('Open menu'), 90)
    shell('input keyevent BACK')
    go_to_widget()
    # Destroyed, it could be in the middle of a change.
    time.sleep(5)
    wait_for('the app is still there', in_memory, 1)


def background(today):
    print('Another device changes the calendar while the app is closed', flush=True)
    close_app()
    add_event('Added elsewhere', today, 14)
    refresh_in_background()
    go_to_widget()
    on_widget('Added elsewhere', 90)
    screenshot('7-added')


def dark_mode():
    print('The phone goes dark', flush=True)
    assert not is_dark()
    shell('cmd uimode night yes')
    wait_for('the widget is dark', is_dark)
    screenshot('8-dark')


def restart():
    print('The phone restarts', flush=True)
    before = now()
    restart_phone()
    shell('input keyevent WAKEUP; wm dismiss-keyguard')
    # Up to a minute on Android 16, and more when the machine is slow.
    wait_for('the screen can be read', nodes, 300)
    go_to_widget()
    # The emulator takes the time of this machine again.
    become_root()
    set_clock(before)
    on_widget('Design review')
    # "*walarm*" would wake the phone up.
    wait_for('it will be drawn again', lambda: f'*alarm*:{APP}.widget.REDRAW' in shell('dumpsys alarm'))
    screenshot('9-after-restart')


def midnight(today):
    print('A new day begins', flush=True)
    set_clock(today.replace(hour=23, minute=59, second=40))
    on_widget(f'{spoken(today + timedelta(days=1))}, today', 90)
    screenshot('10-midnight')


def main():
    today = prepare()
    add_event('Design review', today, 11, 2, 'DESCRIPTION:Bring the plans')
    add_event('Dentist', today + timedelta(days=2), 15)
    add_event('Planning', today + timedelta(days=7), 11)
    sign_in()
    pin()
    shows_the_week(today)
    arrows()
    taps(today)
    back()
    background(today)
    dark_mode()
    restart()
    midnight(today)


if __name__ == '__main__':
    run(main)
