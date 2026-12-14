import 'dart:io';
import 'dart:typed_data';

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/api_exception.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  ApiClient client(FakeResponse r) =>
      ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = FakeAdapter((_) async => r));

  test('success with null data reaches the parser', () async {
    final result = await client((status: 200, body: ok(null)))
        .get<String?>('/x', parse: (d) => d == null ? 'none' : 'some');
    expect(result, 'none');
  });

  test('unexpected response shape is a clear error, not a crash', () async {
    await expectLater(
      client((status: 200, body: ok('not a map'))).get('/x', parse: (d) => (d! as Map<String, dynamic>)['id']),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Unexpected response from server.')),
    );
  });

  test('success=false with 200 is still an error with the server message', () async {
    await expectLater(
      client((status: 200, body: errorBody('Insufficient wallet balance'))).get('/x', parse: (d) => d),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Insufficient wallet balance')),
    );
  });

  group('may the server have done it?', () {
    final request = RequestOptions(path: '/x');
    ApiException of(DioExceptionType type, {Object? error, int? status}) => ApiException.fromDio(
      DioException(
        requestOptions: request,
        type: type,
        error: error,
        response: status == null ? null : Response(requestOptions: request, statusCode: status),
      ),
    );

    test('yes: the request went out and the answer did not come back', () {
      final lost = {
        'no answer in time': of(DioExceptionType.receiveTimeout),
        'sending took too long': of(DioExceptionType.sendTimeout),
        'closed before the answer': of(
          DioExceptionType.connectionError,
          error: const HttpException('Connection closed before full header was received'),
        ),
        'connection reset': of(DioExceptionType.unknown, error: const SocketException('Connection reset by peer')),
        'cut inside the answer': of(
          DioExceptionType.unknown,
          error: const HttpException('Connection closed while receiving data'),
        ),
        'bad gateway': of(DioExceptionType.badResponse, status: 502),
        'gateway timeout': of(DioExceptionType.badResponse, status: 504),
      };
      lost.forEach((why, e) => expect(e.outcomeUnknown, isTrue, reason: why));
      expect(lost['connection reset']!.kind, ApiErrorKind.network);
    });

    test('with real connections: dropped, reset, cut inside the answer, and nobody listening', () async {
      Future<ApiException> post(void Function(Socket s) onRequest, {bool listening = true}) async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((s) => s.listen((_) => onRequest(s), onError: (_) {}));
        final port = server.port;
        if (!listening) await server.close();
        try {
          await ApiClient(Dio(BaseOptions(baseUrl: 'http://127.0.0.1:$port')))
              .post('/x', body: {'a': 1}, parse: (d) => d);
          fail('no error');
        } on ApiException catch (e) {
          return e;
        } finally {
          if (listening) await server.close();
        }
      }

      final dropped = await post((s) => s.destroy());
      expect((dropped.outcomeUnknown, dropped.kind), (true, ApiErrorKind.network));

      final reset = await post((s) {
        // SO_LINGER 0 (level SOL_SOCKET): closing sends a reset instead of a normal close.
        s.setRawOption(
          RawSocketOption(
            RawSocketOption.levelSocket,
            Platform.isMacOS ? 0x80 : 13,
            Uint8List.fromList([1, 0, 0, 0, 0, 0, 0, 0]),
          ),
        );
        s.destroy();
      });
      expect((reset.outcomeUnknown, reset.kind), (true, ApiErrorKind.network));

      final cut = await post((s) async {
        s.write('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 500\r\n\r\n{"succ');
        await s.flush();
        s.destroy();
      });
      expect(cut.outcomeUnknown, isTrue, reason: '$cut');

      final nobody = await post((_) {}, listening: false);
      expect((nobody.outcomeUnknown, nobody.kind), (false, ApiErrorKind.network));
    });

    test('no: it never left the phone, or the server said no', () {
      final never = {
        'could not connect in time': of(DioExceptionType.connectionTimeout),
        'no internet': of(DioExceptionType.connectionError, error: const SocketException('Failed host lookup')),
        'no secure connection': of(DioExceptionType.unknown, error: const HandshakeException('x')),
        'refused': of(DioExceptionType.badResponse, status: 400),
        'server error': of(DioExceptionType.badResponse, status: 500),
        'server busy': of(DioExceptionType.badResponse, status: 503),
      };
      never.forEach((why, e) => expect(e.outcomeUnknown, isFalse, reason: why));
    });
  });

  group('an answer the app cannot explain says what it was', () {
    final request = RequestOptions(path: '/x');
    test('an odd HTTP status with no message names the status', () {
      final e = ApiException.fromDio(
        DioException(
          requestOptions: request,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: request, statusCode: 302, data: '<html>moved</html>'),
        ),
      );
      expect(e.message, 'Something went wrong (HTTP 302).');
    });

    test('no answer at all names what failed', () {
      final e = ApiException.fromDio(DioException(requestOptions: request, type: DioExceptionType.badCertificate));
      expect(e.message, 'Something went wrong (badCertificate).');
    });
  });
}
