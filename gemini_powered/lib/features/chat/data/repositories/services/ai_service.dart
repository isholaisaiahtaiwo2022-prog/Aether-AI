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
  /// Optionally inject a [SupabaseClient] or [FunctionsClient] for unit
  /// testing.
  AiService({SupabaseClient? client, FunctionsClient? functionsClient})
    : _functionsClient =
          functionsClient ?? (client ?? Supabase.instance.client).functions;

  final FunctionsClient _functionsClient;

  /// Name of the deployed Supabase Edge Function.
  static const String _functionName = 'chat';

  /// Maximum number of recent messages forwarded to keep within context limits.
  static const int _maxHistory = 20;

  /// Timeout waiting for the Edge Function call or the next streamed byte chunk.
  static const Duration _requestTimeout = Duration(seconds: 45);

  /// Maps conversation history to the JSON payload expected by the Edge
  /// Function, keeping only the most recent [_maxHistory] messages.
  @visibleForTesting
  static List<Map<String, String>> buildPayload(List<ChatMessage> messages) {
    final history = messages.length > _maxHistory
        ? messages.sublist(messages.length - _maxHistory)
        : messages;

    return history.map((msg) {
      return {
        'role': msg.role == MessageRole.user ? 'user' : 'model',
        'content': msg.content,
      };
    }).toList();
  }

  /// Decodes a UTF-8 SSE byte stream into incremental plain-text fragments.
  @visibleForTesting
  static Stream<String> parseSseByteStream(Stream<List<int>> byteStream) {
    final lines = byteStream
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    return parseSseLines(lines);
  }

  /// Parses an SSE line stream (`data: {"text":"..."}` / `data: [DONE]`) and
  /// yields non-empty text chunks as they arrive.
  @visibleForTesting
  static Stream<String> parseSseLines(Stream<String> lines) async* {
    await for (final line in lines) {
      if (!line.startsWith('data:')) continue;

      final jsonStr = line.substring(5).trim();
      if (jsonStr == '[DONE]') break;
      if (jsonStr.isEmpty) continue;

      try {
        final chunk = json.decode(jsonStr);
        if (chunk is! Map<String, dynamic>) continue;

        if (chunk.containsKey('text')) {
          final text = chunk['text'];
          if (text is String && text.isNotEmpty) {
            yield text;
          }
          continue;
        }

        if (chunk.containsKey('error')) {
          throw AiServiceException(
            chunk['error'] as String? ?? 'Unknown error from AI service.',
          );
        }
      } on AiServiceException {
        rethrow;
      } catch (_) {
        // Ignore malformed JSON chunks (network glitches, partial frames).
        debugPrint('[AiService] Skipping malformed SSE chunk: $line');
      }
    }
  }

  /// Streams Aether AI's response text one chunk at a time.
  ///
  /// [messages] is the full conversation so far. Only the last [_maxHistory]
  /// messages are sent to stay inside the model's context window.
  ///
  /// Yields plain-text fragments as they arrive from Gemini's SSE stream.
  /// Throws [AiServiceException] if the call fails.
  Stream<String> streamResponse({required List<ChatMessage> messages}) async* {
    final payload = buildPayload(messages);

    // `functions_client` inspects the `Content-Type: text/event-stream` header
    // from the Edge Function and returns a `ByteStream` (`Stream<List<int>>`).
    final FunctionResponse response;
    try {
      response = await _functionsClient
          .invoke(
            _functionName,
            body: {'messages': payload},
            headers: {'Content-Type': 'application/json'},
          )
          .timeout(_requestTimeout);
    } on TimeoutException catch (e) {
      debugPrint('[AiService] Request timed out: $e');
      throw AiServiceException(
        'Aether AI took too long to respond. Please try again.',
        cause: e,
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

    final dynamic rawData = response.data;
    if (rawData is Stream<List<int>>) {
      yield* parseSseByteStream(
        rawData.timeout(
          _requestTimeout,
          onTimeout: (sink) {
            sink.addError(
              const AiServiceException(
                'Connection timed out while receiving response.',
              ),
            );
            sink.close();
          },
        ),
      );
    } else if (rawData is List<int>) {
      yield* parseSseByteStream(Stream<List<int>>.value(rawData));
    } else if (rawData is String) {
      yield* parseSseLines(
        Stream<String>.fromIterable(const LineSplitter().convert(rawData)),
      );
    } else {
      throw const AiServiceException(
        'Received an unexpected response format from the AI service.',
      );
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
