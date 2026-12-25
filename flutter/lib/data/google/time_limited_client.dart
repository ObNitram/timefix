import 'package:http/http.dart' as http;

/// Gives up on a server that stops answering: the user waits for the answer in
/// the editor.
class TimeLimitedClient extends http.BaseClient {
  TimeLimitedClient(this._inner, {this.timeout = const Duration(seconds: 30)});

  final http.Client _inner;
  final Duration timeout;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request).timeout(timeout);
    return http.StreamedResponse(
      // Between two pieces of the answer.
      response.stream.timeout(timeout),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}
