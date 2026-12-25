import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/credentials.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';
import '../helpers.dart';

void main() {
  test('the views are refreshed when a slow server answers at last', () async {
    final server = FakeCalDavServer()..addCalendar('home', 'Perso');
    final container = ProviderContainer(overrides: [
      repositoryProvider.overrideWithValue(InMemoryCalendarRepository()),
      credentialStoreProvider.overrideWithValue(InMemoryCredentialStore()),
      googleGatewayProvider.overrideWithValue(FakeGoogleGateway()),
      calDavClientFactoryProvider.overrideWithValue(server.client),
    ]);
    addTearDown(container.dispose);
    final sync = container.read(syncServiceProvider);
    await sync.addCalDavAccount(serverUrl: server.host, username: server.user, password: server.password);
    sync.caldav.patience = const Duration(milliseconds: 20);
    final resume = Completer<void>();
    server.afterApply = (_, _) => resume.future;
    final revision = container.read(dataRevisionProvider);
    final events = container.read(eventServiceProvider);
    await events.create(CalendarEvent(
        id: events.newEventId(),
        calendarId: (await sync.repository.getCalendars()).single.id,
        title: 'Dentiste',
        start: utc(3),
        end: utc(3, 9)));
    expect(container.read(dataRevisionProvider), revision);
    resume.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(dataRevisionProvider), revision + 1);
  });

  test('the synchronisation of one account waits for the one in progress', () async {
    final server = FakeCalDavServer()..addCalendar('home', 'Perso');
    final container = ProviderContainer(overrides: [
      repositoryProvider.overrideWithValue(InMemoryCalendarRepository()),
      credentialStoreProvider.overrideWithValue(InMemoryCredentialStore()),
      googleGatewayProvider.overrideWithValue(FakeGoogleGateway()),
      calDavClientFactoryProvider.overrideWithValue(server.client),
    ]);
    addTearDown(container.dispose);
    final source = await container
        .read(syncServiceProvider)
        .addCalDavAccount(serverUrl: server.host, username: server.user, password: server.password);
    server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));

    final resume = Completer<void>();
    server.afterApply = (_, _) => resume.future;
    server.log.clear();
    final controller = container.read(syncControllerProvider.notifier);
    final revision = container.read(dataRevisionProvider);

    final all = controller.syncAll();
    final one = controller.syncSource(source);
    expect(await controller.syncAll(), isNull, reason: 'already running');
    await pumpEventQueue();
    expect(server.log, hasLength(1));
    expect(container.read(syncControllerProvider).running, isTrue);

    resume.complete();
    expect((await all)!.errors, isEmpty);
    await one;
    expect(container.read(syncControllerProvider).running, isFalse);
    expect(container.read(dataRevisionProvider), revision + 2);
    expect(server.log.where((l) => l.startsWith('PROPFIND')), hasLength(2));
  });
}
