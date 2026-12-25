import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';

import '../helpers.dart';

void main() {
  final now = DateTime(2026, 11, 10, 12);
  const channel = MethodChannel('timefix/launch');

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.localesTestValue = const [Locale('fr', 'FR')];
  });

  Future<void> open(WidgetTester tester, Map<String, Object?> message) => tester.binding.defaultBinaryMessenger
      .handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall('open', message)), (_) {});

  testWidgets('an event proposed by another app opens in the editor and is not saved', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final repo = await seededRepository(today: now);
    await tester.pumpWidget(await buildTestApp(repository: repo, now: now));
    await tester.pumpAndSettle();
    await open(tester, {
      'kind': 'insert',
      'title': 'Dîner',
      'eventLocation': 'Chez Paul',
      'beginTime': DateTime(2026, 11, 20, 19, 30).millisecondsSinceEpoch,
      'endTime': DateTime(2026, 11, 20, 22).millisecondsSinceEpoch,
    });
    await tester.pumpAndSettle();
    expect(find.byType(EventEditorScreen), findsOneWidget);
    for (final text in ['Dîner', 'Chez Paul', '19:30', '22:00']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(await repo.searchEvents('Dîner', {'local:default', 'local:sport'}), isEmpty);

    await tester.tap(find.byTooltip('Fermer'));
    await tester.pumpAndSettle();
    await open(tester, {'kind': 'ics', 'text': 'pas un calendrier'});
    await tester.pumpAndSettle();
    expect(find.text('Ce fichier ne contient aucun événement lisible.'), findsOneWidget);
    expect(find.byType(EventEditorScreen), findsNothing);
  });
}
