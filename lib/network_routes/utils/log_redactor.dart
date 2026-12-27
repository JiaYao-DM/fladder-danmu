/// Redacts credentials, Jellyfin API keys, and danmu-api tokens from URLs
/// and log strings before writing to logs or sharing diagnostics.
class LogRedactor {
  LogRedactor._();

  static const String placeholder = '<REDACTED>';

  static const Set<String> _sensitiveQueryKeys = {
    'api_key',
    'apikey',
    'token',
    'x-emby-token',
    'x-mediabrowser-token',
    'password',
    'passwd',
    'secret',
    'auth',
    'authorization',
    'access_token',
  };

  static final RegExp _danmuTokenPathPattern = RegExp(
    r'(^|/)(?!api(?:/|$))([^/]+)(/api/v2(?:/|$))',
    caseSensitive: false,
  );

  static final RegExp _authHeaderTokenPattern = RegExp(
    r'(Token\s*=\s*")([^"]*)(")',
    caseSensitive: false,
  );

  static final RegExp _urlInTextPattern = RegExp(
    r'(?:https?|wss?)://[^\s"<>]+',
    caseSensitive: false,
  );

  /// Redacts sensitive query parameters, userinfo, and danmu-api path tokens in [rawUrl].
  static String redactUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return rawUrl;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      return redactText(rawUrl);
    }

    var changed = false;

    String? newUserInfo = uri.userInfo.isNotEmpty ? placeholder : null;
    if (newUserInfo != null) {
      changed = true;
    }

    var newPath = uri.path;
    final redactedPath = newPath.replaceAllMapped(_danmuTokenPathPattern, (m) {
      changed = true;
      return '${m.group(1)}$placeholder${m.group(3)}';
    });
    newPath = redactedPath;

    String? newQuery;
    if (uri.hasQuery) {
      final redactedParams = <String>[];
      for (final entry in uri.queryParametersAll.entries) {
        final keyLower = entry.key.toLowerCase();
        if (_sensitiveQueryKeys.contains(keyLower)) {
          changed = true;
          redactedParams.add(
            '${Uri.encodeQueryComponent(entry.key)}=$placeholder',
          );
        } else {
          for (final value in entry.value) {
            redactedParams.add(
              '${Uri.encodeQueryComponent(entry.key)}=${Uri.encodeQueryComponent(value)}',
            );
          }
        }
      }
      newQuery = redactedParams.join('&');
    }

    if (!changed) return trimmed;

    return Uri(
      scheme: uri.scheme,
      userInfo: newUserInfo ?? '',
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: newPath,
      query: newQuery,
      fragment: uri.hasFragment ? uri.fragment : null,
    ).toString();
  }

  /// Redacts any embedded URLs and MediaBrowser authorization tokens inside [message].
  static String redactText(String message) {
    if (message.isEmpty) return message;
    var sanitized = message.replaceAllMapped(
      _urlInTextPattern,
      (m) => redactUrl(m.group(0)!),
    );
    sanitized = sanitized.replaceAllMapped(
      _authHeaderTokenPattern,
      (m) => '${m.group(1)}$placeholder${m.group(3)}',
    );
    return sanitized;
  }
}
