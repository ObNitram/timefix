import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timefix/data/google/time_limited_client.dart';

void main() {
  final url = Uri.parse('https://google.test');

  TimeLimitedClient client(Future<http.StreamedResponse> Function() answer) =>
      TimeLimitedClient(MockClient.streaming((_, _) => answer()), timeout: const Duration(milliseconds: 50));

  test('gives up without an answer, or when the answer stops half-way', () async {
    await expectLater(client(() => Completer<http.StreamedResponse>().future).get(url), throwsA(isA<TimeoutException>()));
    final body = StreamController<List<int>>()..add([65]);
    await expectLater(client(() async => http.StreamedResponse(body.stream, 200)).get(url), throwsA(isA<TimeoutException>()));
  });

  test('changes nothing in an answer', () async {
    final response = await client(() async => http.StreamedResponse(Stream.value([65]), 412,
        headers: {'etag': '"1"'}, reasonPhrase: 'Precondition Failed')).get(url);
    expect((response.statusCode, response.body, response.headers['etag'], response.reasonPhrase),
        (412, 'A', '"1"', 'Precondition Failed'));
  });
}
