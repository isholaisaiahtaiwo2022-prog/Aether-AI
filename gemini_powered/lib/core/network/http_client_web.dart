import 'package:fetch_client/fetch_client.dart';
import 'package:http/http.dart' as http;

/// On Flutter Web, `BrowserClient` buffers the entire response until finished.
/// `FetchClient` uses the browser Fetch API's `ReadableStream` so SSE tokens
/// appear in real time as Gemini generates them.
http.Client? createSupabaseHttpClient() => FetchClient(mode: RequestMode.cors);
