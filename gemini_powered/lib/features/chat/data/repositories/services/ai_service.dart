import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:testing/features/chat/domain/models/chat_message.dart';

/// Communicates with the Supabase Edge Function that proxies Gemini requests.
///
/// The Gemini API key lives only in the Edge Function's secret store — it is
/// never placed in the Flutter app or in env.json.
///
/// Usage:
/// ```dart
/// final stream = _aiService.streamResponse(messages: _messages);
/// await for (final chunk in stream) {
///   // chunk is a plain-text fragment from Gemini
/// }
/// ```
class AiService {
  /// Optionally inject a [SupabaseClient] for unit testing.
  AiService({SupabaseClient? client})
    : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  /// Name of the deployed Supabase Edge Function.
  static const String _functionName = 'chat';

  /// Streams Aether AI's response text one chunk at a time.
  ///
  /// [messages] is the full conversation so far.  Only the last [_maxHistory]
  /// pairs are sent to stay inside the model's context window.
  ///
  /// Yields plain-text fragments as they arrive from Gemini's SSE stream.
  /// Throws [AiServiceException] if the call fails.
  Stream<String> streamResponse({required List<ChatMessage> messages}) async* {
    // ── Build the history payload ──────────────────────────────────────────────
    // Trim context: keep only the most recent _maxHistory messages so we don't
    // exceed Gemini's context window on long conversations.
    const int maxHistory = 20;
    final history = messages.length > maxHistory
        ? messages.sublist(messages.length - maxHistory)
        : messages;

    // Map Dart models → JSON the Edge Function expects.
    final payload = history.map((msg) {
      return {
        'role': msg.role == MessageRole.user ? 'user' : 'model',
        'content': msg.content,
      };
    }).toList();

    // ── Invoke the Edge Function ───────────────────────────────────────────────
    // `responseType` must be 'stream' so supabase_flutter returns raw bytes
    // instead of trying to JSON-decode the SSE body.
    final FunctionResponse response;
    try {
      response = await _client.functions.invoke(
        _functionName,
        body: {'messages': payload},
        headers: {'Content-Type': 'application/json'},
      );
    } on FunctionException catch (e) {
      debugPrint('[AiService] FunctionException: ${e.details}');
      throw AiServiceException(
        'Failed to reach the Aether AI service. '
        'Check your connection and try again.',
        cause: e,
      );
    } catch (e) {
      debugPrint('[AiService] Unexpected error invoking function: $e');
      throw AiServiceException(
        'An unexpected error occurred. Please try again.',
        cause: e,
      );
    }

    // ── Parse the SSE stream ──────────────────────────────────────────────────
    // The Edge Function returns text/event-stream.  `response.data` is either
    // a Uint8List (for small responses) or a stream — we normalise both.
    final dynamic rawData = response.data;

    String fullBody;
    if (rawData is List<int>) {
      fullBody = utf8.decode(rawData);
    } else if (rawData is String) {
      fullBody = rawData;
    } else {
      throw AiServiceException(
        'Received an unexpected response format from the AI service.',
      );
    }

    // The body is a series of SSE events:
    //   data: {"text":"Hello"}\n\n
    //   data: {"text":" world"}\n\n
    //   data: [DONE]\n\n
    final lines = fullBody.split('\n');
    for (final line in lines) {
      if (!line.startsWith('data:')) continue;

      final jsonStr = line.substring(5).trim(); // remove "data:" prefix

      if (jsonStr == '[DONE]') break;
      if (jsonStr.isEmpty) continue;

      try {
        final chunk = json.decode(jsonStr) as Map<String, dynamic>;

        // A streaming text chunk.
        if (chunk.containsKey('text')) {
          final text = chunk['text'] as String;
          if (text.isNotEmpty) yield text;
          continue;
        }

        // The Edge Function forwarded a Gemini-level error.
        if (chunk.containsKey('error')) {
          throw AiServiceException(
            chunk['error'] as String? ?? 'Unknown error from AI service.',
          );
        }
      } catch (e) {
        if (e is AiServiceException) rethrow;
        // Ignore malformed JSON chunks (network glitches, partial frames).
        debugPrint('[AiService] Skipping malformed SSE chunk: $line');
      }
    }
  }
}

/// Thrown when [AiService] encounters an error.
class AiServiceException implements Exception {
  const AiServiceException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'AiServiceException: $message';
}
