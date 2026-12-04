import 'package:http/http.dart' as http;

/// On native platforms, Supabase uses its default `IOClient` which already
/// supports live HTTP byte streaming.
http.Client? createSupabaseHttpClient() => null;
