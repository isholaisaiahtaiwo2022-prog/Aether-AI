import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:testing/features/chat/data/repositories/services/ai_service.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';

class _FakeFunctionsClient extends Fake implements FunctionsClient {
  Future<FunctionResponse> Function(
    String functionName, {
    Map<String, String>? headers,
    Object? body,
    HttpMethod method,
  })?
  onInvoke;

  String? lastFunctionName;
  Object? lastBody;
  Map<String, String>? lastHeaders;

  @override
  Future<FunctionResponse> invoke(
    String functionName, {
    Map<String, String>? headers,
    Object? body,
    Iterable<dynamic>? files,
    Map<String, dynamic>? queryParameters,
    HttpMethod method = HttpMethod.post,
    String? region,
    Future<void>? abortSignal,
  }) async {
    lastFunctionName = functionName;
    lastBody = body;
    lastHeaders = headers;

    final handler = onInvoke;
    if (handler == null) {
      throw StateError('No onInvoke handler configured');
    }

    return handler(functionName, headers: headers, body: body, method: method);
  }
}

ChatMessage _makeMsg(String content, MessageRole role) {
  return ChatMessage(
    id: content,
    content: content,
    role: role,
    createdAt: DateTime.utc(2026, 12, 1),
    status: MessageStatus.sent,
  );
}

void main() {
  group('AiService.parseSseByteStream', () {
    test('yields text chunks incrementally across split byte frames', () async {
      // Split an SSE frame mid-line and split a multi-byte UTF-8 emoji across
      // two separate byte chunks to verify stateful UTF-8 and line buffering.
      final fullSseBytes = utf8.encode(
        'data: {"text":"Hello "}\n\n'
        'data: {"text":"Aether ✨"}\n\n'
        'data: [DONE]\n\n',
      );

      final splitPoint1 = 12; // inside first JSON chunk
      final splitPoint2 = fullSseBytes.length - 18; // inside UTF-8 emoji/line

      final byteStream = Stream<List<int>>.fromIterable([
        fullSseBytes.sublist(0, splitPoint1),
        fullSseBytes.sublist(splitPoint1, splitPoint2),
        fullSseBytes.sublist(splitPoint2),
      ]);

      final chunks = await AiService.parseSseByteStream(byteStream).toList();
      expect(chunks, ['Hello ', 'Aether ✨']);
    });

    test('stops reading after [DONE]', () async {
      final stream = Stream<List<int>>.value(
        utf8.encode(
          'data: {"text":"first"}\n'
          'data: [DONE]\n'
          'data: {"text":"should not appear"}\n',
        ),
      );

      final chunks = await AiService.parseSseByteStream(stream).toList();
      expect(chunks, ['first']);
    });

    test('skips empty lines, comments, and malformed JSON safely', () async {
      final stream = Stream<List<int>>.value(
        utf8.encode(
          ': keep-alive\n'
          'event: message\n'
          'data: \n'
          'data: not-json\n'
          'data: {"text":"visible"}\n'
          'data: [DONE]\n',
        ),
      );

      final chunks = await AiService.parseSseByteStream(stream).toList();
      expect(chunks, ['visible']);
    });

    test(
      'throws AiServiceException when stream emits an error chunk',
      () async {
        final stream = Stream<List<int>>.value(
          utf8.encode(
            'data: {"text":"partial"}\n'
            'data: {"error":"Stream interrupted"}\n',
          ),
        );

        await expectLater(
          AiService.parseSseByteStream(stream).toList(),
          throwsA(
            isA<AiServiceException>().having(
              (e) => e.message,
              'message',
              'Stream interrupted',
            ),
          ),
        );
      },
    );
  });

  group('AiService.buildPayload', () {
    test('sends all messages when count <= 20', () {
      final msgs = List.generate(
        10,
        (i) => _makeMsg(
          'msg$i',
          i.isEven ? MessageRole.user : MessageRole.assistant,
        ),
      );

      final payload = AiService.buildPayload(msgs);
      expect(payload.length, 10);
    });

    test('trims to the last 20 messages when history is long', () {
      final msgs = List.generate(
        30,
        (i) => _makeMsg('msg$i', MessageRole.user),
      );

      final payload = AiService.buildPayload(msgs);
      expect(payload.length, 20);
      expect(payload.first['content'], 'msg10');
      expect(payload.last['content'], 'msg29');
    });

    test('maps user and assistant roles correctly', () {
      final payload = AiService.buildPayload([
        _makeMsg('hi', MessageRole.user),
        _makeMsg('reply', MessageRole.assistant),
      ]);

      expect(payload, [
        {'role': 'user', 'content': 'hi'},
        {'role': 'model', 'content': 'reply'},
      ]);
    });
  });

  group('AiService.streamResponse', () {
    test(
      'streams live Stream<List<int>> response (functions_client SSE)',
      () async {
        final fakeFunctions = _FakeFunctionsClient()
          ..onInvoke = (name, {headers, body, method = HttpMethod.post}) async {
            final controller = StreamController<List<int>>();
            // Emit SSE chunks asynchronously as they arrive from network.
            scheduleMicrotask(() {
              controller.add(utf8.encode('data: {"text":"I am "}\n\n'));
              controller.add(utf8.encode('data: {"text":"Aether AI."}\n\n'));
              controller.add(utf8.encode('data: [DONE]\n\n'));
              controller.close();
            });

            return FunctionResponse(data: controller.stream, status: 200);
          };

        final service = AiService(functionsClient: fakeFunctions);
        final chunks = await service
            .streamResponse(
              messages: [_makeMsg('Which AI is this?', MessageRole.user)],
            )
            .toList();

        expect(fakeFunctions.lastFunctionName, 'chat');
        expect(fakeFunctions.lastBody, {
          'messages': [
            {'role': 'user', 'content': 'Which AI is this?'},
          ],
        });
        expect(chunks.join(), 'I am Aether AI.');
      },
    );

    test('also supports buffered Uint8List and String responses', () async {
      final fakeBytes = _FakeFunctionsClient()
        ..onInvoke = (name, {headers, body, method = HttpMethod.post}) async {
          return FunctionResponse(
            data: Uint8List.fromList(
              utf8.encode('data: {"text":"bytes-ok"}\n\ndata: [DONE]\n\n'),
            ),
            status: 200,
          );
        };

      final bytesService = AiService(functionsClient: fakeBytes);
      expect(
        await bytesService
            .streamResponse(messages: [_makeMsg('hi', MessageRole.user)])
            .toList(),
        ['bytes-ok'],
      );

      final fakeString = _FakeFunctionsClient()
        ..onInvoke = (name, {headers, body, method = HttpMethod.post}) async {
          return const FunctionResponse(
            data: 'data: {"text":"string-ok"}\n\ndata: [DONE]\n\n',
            status: 200,
          );
        };

      final stringService = AiService(functionsClient: fakeString);
      expect(
        await stringService
            .streamResponse(messages: [_makeMsg('hi', MessageRole.user)])
            .toList(),
        ['string-ok'],
      );
    });

    test('wraps FunctionException into AiServiceException', () async {
      final fakeFunctions = _FakeFunctionsClient()
        ..onInvoke = (name, {headers, body, method = HttpMethod.post}) async {
          throw const FunctionException(status: 500, details: 'boom');
        };

      final service = AiService(functionsClient: fakeFunctions);

      await expectLater(
        service
            .streamResponse(messages: [_makeMsg('hi', MessageRole.user)])
            .toList(),
        throwsA(isA<AiServiceException>()),
      );
    });

    test('throws AiServiceException on unexpected response type', () async {
      final fakeFunctions = _FakeFunctionsClient()
        ..onInvoke = (name, {headers, body, method = HttpMethod.post}) async {
          return const FunctionResponse(
            data: {'unexpected': true},
            status: 200,
          );
        };

      final service = AiService(functionsClient: fakeFunctions);

      await expectLater(
        service
            .streamResponse(messages: [_makeMsg('hi', MessageRole.user)])
            .toList(),
        throwsA(isA<AiServiceException>()),
      );
    });
  });
}
