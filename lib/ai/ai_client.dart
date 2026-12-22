import 'dart:convert';

import 'package:http/http.dart' as http;

import 'ai_exception.dart';

export 'ai_exception.dart';

/// Client for the AI service (default) or a direct Ollama-compatible server.
///
/// Default base URL is `/api/ai`, which nginx routes to the AI microservice.
/// The AI service proxies to Ollama and requires Bearer auth.
/// For direct Ollama access, pass an Ollama base URL such as
/// `http://localhost:11434` or `/ai`.
class AiClient {
  AiClient({http.Client? client, String? baseUrl, Duration? timeout})
      : _client = client ?? http.Client(),
        baseUrl = _normalize(baseUrl ?? defaultBaseUrl),
        _timeout = timeout ?? const Duration(minutes: 5);

  static const String defaultBaseUrl =
      String.fromEnvironment('AI_BASE_URL', defaultValue: '/api/ai');

  final http.Client _client;
  final String baseUrl;
  final Duration _timeout;
  http.Client? _activeStreamClient;

  void cancelActive() {
    final c = _activeStreamClient;
    _activeStreamClient = null;
    try {
      c?.close();
    } catch (_) {}
  }

  static String _normalize(String value) =>
      value.trim().replaceAll(RegExp(r'/+$'), '');

  String _resolveBaseUrl(String? override) {
    final v = (override ?? '').trim();
    if (v.isEmpty) return baseUrl;
    return _normalize(v);
  }

  bool _isServiceApi(String root) {
    final r = root.toLowerCase();
    return r.endsWith('/api/ai') || r == '/api/ai';
  }

  bool _isOpenAiCompatible(String root) {
    final r = root.toLowerCase();
    return r.contains('openrouter.ai') || r.endsWith('/v1');
  }

  Map<String, String> _headers(String? authToken, {bool json = false, String? modelApiKey, String? root}) {
    final h = <String, String>{};
    if (json) h['Content-Type'] = 'application/json';
    final t = (authToken ?? '').trim();
    final k = (modelApiKey ?? '').trim();
    final service = _isServiceApi((root ?? baseUrl).toLowerCase());
    if (service) {
      if (t.isNotEmpty) h['Authorization'] = 'Bearer $t';
      if (k.isNotEmpty) h['X-Model-Key'] = k;
    } else {
      final bearer = k.isNotEmpty ? k : t;
      if (bearer.isNotEmpty) h['Authorization'] = 'Bearer $bearer';
    }
    return h;
  }

  /// Names of the models installed on the AI server.
  Future<List<String>> listModels({String? baseUrl, String? authToken, String? modelApiKey}) async {
    final root = _resolveBaseUrl(baseUrl);
    final path = _isOpenAiCompatible(root)
        ? '/models'
        : (_isServiceApi(root) ? '/models' : '/api/tags');
    final response = await _get('$root$path', root: root, authToken: authToken, modelApiKey: modelApiKey);
    final decoded = jsonDecode(response) as Map<String, dynamic>;
    final models = decoded['models'] as List? ?? decoded['data'] as List? ?? const [];
    return <String>[
      for (final model in models)
        if (model is Map && (model['name'] ?? model['model'] ?? model['id']) != null)
          (model['name'] ?? model['model'] ?? model['id']).toString(),
    ];
  }

  /// Builds (or rebuilds) the index of a project on the AI service.
  ///
  /// The returned map contains the compact index `text` (ready to be sent to
  /// the model) together with `files`, `chunks` and `chars` counters.
  Future<Map<String, dynamic>> indexProject({
    required Map<String, dynamic> payload,
    String? baseUrl,
    String? authToken,
    String? modelApiKey,
  }) async {
    final root = _resolveBaseUrl(baseUrl);
    final response = await _postJson(
      '$root/index',
      payload,
      root: root,
      authToken: authToken,
      modelApiKey: modelApiKey,
    );
    return jsonDecode(response) as Map<String, dynamic>;
  }

  /// Searches the project index stored by the AI service for the fragments
  /// relevant to [query].
  Future<List<Map<String, dynamic>>> searchProjectIndex({
    required String projectId,
    required String query,
    int limit = 8,
    String? baseUrl,
    String? authToken,
    String? modelApiKey,
  }) async {
    final root = _resolveBaseUrl(baseUrl);
    final response = await _postJson(
      '$root/index/${Uri.encodeComponent(projectId)}/search',
      <String, dynamic>{'query': query, 'limit': limit},
      root: root,
      authToken: authToken,
      modelApiKey: modelApiKey,
    );
    final decoded = jsonDecode(response) as Map<String, dynamic>;
    return <Map<String, dynamic>>[
      for (final item in decoded['results'] as List? ?? const [])
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// Asks the AI service for suggestions of what to add or improve in the
  /// indexed project [projectId].
  Future<List<String>> generateProjectSuggestions({
    required String projectId,
    required String model,
    String language = 'English',
    int count = 4,
    String? baseUrl,
    String? authToken,
    String? modelApiKey,
  }) async {
    final root = _resolveBaseUrl(baseUrl);
    final response = await _postJson(
      '$root/index/${Uri.encodeComponent(projectId)}/suggestions',
      <String, dynamic>{
        'model': model,
        'language': language,
        'count': count,
      },
      root: root,
      authToken: authToken,
      modelApiKey: modelApiKey,
    );
    final decoded = jsonDecode(response) as Map<String, dynamic>;
    return <String>[
      for (final item in decoded['suggestions'] as List? ?? const [])
        if (item.toString().trim().isNotEmpty) item.toString().trim(),
    ];
  }

  /// Whether the AI service currently holds an index for [projectId].
  Future<bool> hasProjectIndex({
    required String projectId,
    String? baseUrl,
    String? authToken,
    String? modelApiKey,
  }) async {
    final root = _resolveBaseUrl(baseUrl);
    final uri = Uri.parse('$root/index/${Uri.encodeComponent(projectId)}');
    try {
      final response = await _client
          .get(
            uri,
            headers: _headers(authToken, modelApiKey: modelApiKey, root: root),
          )
          .timeout(_timeout);
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Forgets the project index stored by the AI service.
  Future<void> deleteProjectIndex({
    required String projectId,
    String? baseUrl,
    String? authToken,
    String? modelApiKey,
  }) async {
    final root = _resolveBaseUrl(baseUrl);
    final uri = Uri.parse('$root/index/${Uri.encodeComponent(projectId)}');
    final http.Response response;
    try {
      response = await _client
          .delete(
            uri,
            headers: _headers(authToken, modelApiKey: modelApiKey, root: root),
          )
          .timeout(_timeout);
    } catch (error) {
      throw AiException('Cannot reach the AI server at $root.\n$error');
    }
    if (response.statusCode != 200) {
      throw AiException(
        'AI server returned ${response.statusCode}. ${response.body.trim()}',
      );
    }
  }

  /// Sends [prompt] to [model] and returns the generated text.
  Future<String> generate({
    required String model,
    required String prompt,
    String? system,
    String? baseUrl,
    String? authToken,
    List<String>? images,
    String? modelApiKey,
  }) async {
    final buffer = StringBuffer();
    await for (final chunk in generateStream(
      model: model,
      prompt: prompt,
      system: system,
      baseUrl: baseUrl,
      authToken: authToken,
      images: images,
      modelApiKey: modelApiKey,
    )) {
      buffer.write(chunk);
    }
    return buffer.toString();
  }

  /// Streams generated text chunks as they arrive.
  Stream<String> generateStream({
    required String model,
    required String prompt,
    String? system,
    String? baseUrl,
    String? authToken,
    List<String>? images,
    String? modelApiKey,
  }) async* {
    final root = _resolveBaseUrl(baseUrl);
    final streamClient = http.Client();
    _activeStreamClient = streamClient;
    try {
      if (_isOpenAiCompatible(root)) {
        yield* _generateStreamOpenAiCompatible(
          root: root,
          model: model,
          prompt: prompt,
          system: system,
          authToken: authToken,
          modelApiKey: modelApiKey,
          images: images,
          client: streamClient,
        );
        return;
      }
      final path = _isServiceApi(root) ? '/generate' : '/api/generate';
      final uri = Uri.parse('$root$path');
      final request = http.Request('POST', uri)
        ..headers.addAll(_headers(authToken, json: true, modelApiKey: modelApiKey, root: root))
        ..body = jsonEncode(<String, dynamic>{
          'model': model,
          'prompt': prompt,
          if (system != null && system.isNotEmpty) 'system': system,
          if (images != null && images.isNotEmpty) 'images': images,
          'stream': true,
        });
      final http.StreamedResponse response;
      try {
        response = await streamClient.send(request);
      } catch (error) {
        throw AiException('Cannot reach the AI server at $root.\n$error');
      }
      if (response.statusCode != 200) {
        final body = await response.stream.bytesToString();
        throw AiException('AI server returned ${response.statusCode}. ${body.trim()}');
      }
      await for (final line
          in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.trim().isEmpty) continue;
        try {
          final decoded = jsonDecode(line) as Map<String, dynamic>;
          final chunk = decoded['response'] as String?;
          if (chunk != null && chunk.isNotEmpty) {
            yield chunk;
          }
          if (decoded['done'] == true) {
            break;
          }
        } catch (_) {
          // Ignore malformed partial lines.
        }
      }
    } finally {
      if (identical(_activeStreamClient, streamClient)) {
        _activeStreamClient = null;
      }
      try {
        streamClient.close();
      } catch (_) {}
    }
  }

  Stream<String> _generateStreamOpenAiCompatible({
    required String root,
    required String model,
    required String prompt,
    String? system,
    String? authToken,
    String? modelApiKey,
    List<String>? images,
    http.Client? client,
  }) async* {
    final uri = Uri.parse('$root/chat/completions');
    final messages = <Map<String, dynamic>>[];
    if (system != null && system.isNotEmpty) {
      messages.add(<String, dynamic>{'role': 'system', 'content': system});
    }
    if (images != null && images.isNotEmpty) {
      final parts = <Map<String, dynamic>>[
        <String, dynamic>{'type': 'text', 'text': prompt},
        for (final img in images)
          <String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{'url': 'data:image/png;base64,$img'},
          },
      ];
      messages.add(<String, dynamic>{'role': 'user', 'content': parts});
    } else {
      messages.add(<String, dynamic>{'role': 'user', 'content': prompt});
    }

    final headers = _headers(authToken, json: true, modelApiKey: modelApiKey, root: root);
    // OpenRouter recommends these but they are optional.
    if (root.toLowerCase().contains('openrouter.ai')) {
      headers['HTTP-Referer'] = 'http://localhost';
      headers['X-Title'] = 'Graphical Editor';
    }

    final request = http.Request('POST', uri)
      ..headers.addAll(headers)
      ..body = jsonEncode(<String, dynamic>{
        'model': model,
        'messages': messages,
        'stream': true,
      });

    final http.StreamedResponse response;
    try {
      response = await (client ?? _client).send(request);
    } catch (error) {
      throw AiException('Cannot reach the AI server at $root.\n$error');
    }
    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      throw AiException('AI server returned ${response.statusCode}. ${body.trim()}');
    }

    await for (final line
        in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || !trimmed.startsWith('data:')) continue;
      final data = trimmed.substring(5).trim();
      if (data == '[DONE]') break;
      try {
        final decoded = jsonDecode(data) as Map<String, dynamic>;
        final choices = decoded['choices'];
        if (choices is List && choices.isNotEmpty) {
          final choice = choices.first;
          if (choice is Map) {
            final delta = choice['delta'];
            if (delta is Map) {
              final content = delta['content'];
              if (content is String && content.isNotEmpty) {
                yield content;
              }
            }
            // non-stream fallback
            final message = choice['message'];
            if (message is Map) {
              final content = message['content'];
              if (content is String && content.isNotEmpty) {
                yield content;
              }
            }
          }
        }
      } catch (_) {
        // Ignore malformed partial lines.
      }
    }
  }

  Future<String> _postJson(
    String url,
    Map<String, dynamic> body, {
    String? root,
    String? authToken,
    String? modelApiKey,
  }) async {
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse(url),
            headers: _headers(
              authToken,
              json: true,
              modelApiKey: modelApiKey,
              root: root ?? url,
            ),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } catch (error) {
      throw AiException('Cannot reach the AI server at ${root ?? baseUrl}.\n$error');
    }
    if (response.statusCode != 200) {
      throw AiException(
        'AI server returned ${response.statusCode}. ${response.body.trim()}',
      );
    }
    return response.body;
  }

  Future<String> _get(String url, {String? root, String? authToken, String? modelApiKey}) async {
    final http.Response response;
    try {
      response = await _client
          .get(Uri.parse(url), headers: _headers(authToken, modelApiKey: modelApiKey, root: root ?? url))
          .timeout(_timeout);
    } catch (error) {
      throw AiException('Cannot reach the AI server at ${root ?? baseUrl}.\n$error');
    }
    if (response.statusCode != 200) {
      throw AiException('AI server returned ${response.statusCode}.');
    }
    return response.body;
  }

  void close() => _client.close();
}
