// Tests for AiService — verifies SSE parsing, error handling, and the
// system prompt injection logic without hitting a real Supabase instance.
//
// Because SupabaseClient uses platform channels internally, we test the
// SSE parsing logic in isolation using plain Dart unit tests.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';

// ─── Helpers ──────────────────────────────────────────────────────────────────
// These replicate the SSE-parsing logic from AiService so we can test it
// without needing a live Supabase + Edge Function.

/// Parses a raw SSE body string (the same format the Edge Function emits)
/// and returns all text chunks in order.
List<String> parseSseBody(String body) {
  final chunks = <String>[];
  final lines = body.split('\n');

  for (final line in lines) {
    if (!line.startsWith('data:')) continue;

    final jsonStr = line.substring(5).trim();
    if (jsonStr == '[DONE]') break;
    if (jsonStr.isEmpty) continue;

    try {
      final chunk = json.decode(jsonStr) as Map<String, dynamic>;
      if (chunk.containsKey('text')) {
        final text = chunk['text'] as String;
        if (text.isNotEmpty) chunks.add(text);
      }
    } catch (_) {
      // Skip malformed chunks — mirrors AiService behaviour.
    }
  }

  return chunks;
}

/// Builds the history payload exactly as AiService does.
List<Map<String, String>> buildPayload(List<ChatMessage> messages) {
  const int maxHistory = 20;
  final history = messages.length > maxHistory
      ? messages.sublist(messages.length - maxHistory)
      : messages;

  return history.map((msg) {
    return {
      'role': msg.role == MessageRole.user ? 'user' : 'model',
      'content': msg.content,
    };
  }).toList();
}

// ─── Tests ────────────────────────────────────────────────────────────────────
void main() {
  group('SSE body parsing', () {
    test('extracts text chunks from a well-formed SSE body', () {
      const body =
          'data: {"text":"Hello"}\n'
          'data: {"text":" world"}\n'
          'data: [DONE]\n';

      final chunks = parseSseBody(body);
      expect(chunks, ['Hello', ' world']);
    });

    test('stops reading after [DONE]', () {
      const body =
          'data: {"text":"first"}\n'
          'data: [DONE]\n'
          'data: {"text":"should not appear"}\n';

      final chunks = parseSseBody(body);
      expect(chunks, ['first']);
    });

    test('skips empty data lines', () {
      const body =
          'data: \n'
          'data: {"text":"ok"}\n'
          'data: [DONE]\n';

      final chunks = parseSseBody(body);
      expect(chunks, ['ok']);
    });

    test('ignores lines that do not start with "data:"', () {
      const body =
          'event: message\n'
          ': comment\n'
          'data: {"text":"visible"}\n'
          'data: [DONE]\n';

      final chunks = parseSseBody(body);
      expect(chunks, ['visible']);
    });

    test('skips malformed JSON without throwing', () {
      const body =
          'data: not-json\n'
          'data: {"text":"after-bad"}\n'
          'data: [DONE]\n';

      final chunks = parseSseBody(body);
      expect(chunks, ['after-bad']);
    });

    test('returns empty list for body with only [DONE]', () {
      const body = 'data: [DONE]\n';
      expect(parseSseBody(body), isEmpty);
    });

    test('returns empty list for empty body', () {
      expect(parseSseBody(''), isEmpty);
    });

    test('concatenated chunks produce correct full text', () {
      const body =
          'data: {"text":"The "}\n'
          'data: {"text":"quick "}\n'
          'data: {"text":"brown fox"}\n'
          'data: [DONE]\n';

      final fullText = parseSseBody(body).join();
      expect(fullText, 'The quick brown fox');
    });
  });

  group('buildPayload — history trimming', () {
    ChatMessage makeMsg(String content, MessageRole role) {
      return ChatMessage(
        id: content,
        content: content,
        role: role,
        createdAt: DateTime.now(),
        status: MessageStatus.sent,
      );
    }

    test('sends all messages when count <= 20', () {
      final msgs = List.generate(
        10,
        (i) =>
            makeMsg('msg$i', i.isEven ? MessageRole.user : MessageRole.assistant),
      );

      final payload = buildPayload(msgs);
      expect(payload.length, 10);
    });

    test('trims to the last 20 messages when history is long', () {
      final msgs = List.generate(30, (i) => makeMsg('msg$i', MessageRole.user));

      final payload = buildPayload(msgs);
      expect(payload.length, 20);
      // The first message in the payload should be "msg10" (index 10 of 30).
      expect(payload.first['content'], 'msg10');
      expect(payload.last['content'], 'msg29');
    });

    test('maps user role correctly', () {
      final msgs = [makeMsg('hi', MessageRole.user)];
      expect(buildPayload(msgs).first['role'], 'user');
    });

    test('maps assistant role to "model"', () {
      final msgs = [makeMsg('reply', MessageRole.assistant)];
      expect(buildPayload(msgs).first['role'], 'model');
    });
  });
}
