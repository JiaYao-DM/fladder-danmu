import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'package:fladder/network_routes/models/server_route_profile.dart';

class ConfigShareFormatException implements Exception {
  const ConfigShareFormatException(this.message);

  final String message;

  @override
  String toString() => 'ConfigShareFormatException: $message';
}

/// Shareable non-Jellyfin configuration bundle.
///
/// SECURITY INVARIANTS:
/// - Jellyfin login credentials/tokens/passwords are NEVER accepted or emitted.
/// - Plaintext sharing (`encodePlain`) ALWAYS strips [danmuApiToken].
/// - Carrying [danmuApiToken] requires authenticated encryption
///   (`encodeEncrypted`) using PBKDF2-HMAC-SHA256 + AES-256-GCM.
class ShareableConfigBundle {
  const ShareableConfigBundle({
    this.schemaVersion = 1,
    required this.serverId,
    this.serverName = '',
    this.jellyfinRoutes = const [],
    this.danmuApiRoutes = const [],
    this.danmakuPreferences = const {},
    this.danmuApiToken,
  });

  final int schemaVersion;
  final String serverId;
  final String serverName;
  final List<ServerRouteEndpoint> jellyfinRoutes;
  final List<DanmuApiRoute> danmuApiRoutes;
  final Map<String, dynamic> danmakuPreferences;
  final String? danmuApiToken;

  ShareableConfigBundle withoutSecrets() {
    return ShareableConfigBundle(
      schemaVersion: schemaVersion,
      serverId: serverId,
      serverName: serverName,
      jellyfinRoutes: jellyfinRoutes,
      danmuApiRoutes: danmuApiRoutes,
      danmakuPreferences: danmakuPreferences,
      danmuApiToken: null,
    );
  }

  Map<String, dynamic> toJson({required bool includeDanmuToken}) {
    final map = <String, dynamic>{
      'v': schemaVersion,
      'serverId': serverId,
      'serverName': serverName,
      'jellyfinRoutes': jellyfinRoutes.map((r) => r.toJson()).toList(),
      'danmuApiRoutes': danmuApiRoutes.map((r) => r.toJson()).toList(),
      if (danmakuPreferences.isNotEmpty)
        'danmakuPreferences': _sanitizePreferences(danmakuPreferences),
    };
    if (includeDanmuToken &&
        danmuApiToken != null &&
        danmuApiToken!.trim().isNotEmpty) {
      map['danmuApiToken'] = danmuApiToken!.trim();
    }
    return map;
  }

  static Map<String, dynamic> _sanitizePreferences(Map<String, dynamic> raw) {
    const forbiddenKeys = {
      'token',
      'apikey',
      'api_key',
      'password',
      'passwd',
      'secret',
      'authorization',
      'jellyfintoken',
      'credentials',
    };
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      if (forbiddenKeys.contains(entry.key.toLowerCase())) continue;
      result[entry.key] = entry.value;
    }
    return result;
  }

  factory ShareableConfigBundle.fromJson(
    Map<String, dynamic> json, {
    required bool allowDanmuToken,
  }) {
    final version = (json['v'] as num?)?.toInt() ?? 0;
    if (version != 1) {
      throw ConfigShareFormatException(
        'Unsupported config share schema version: $version',
      );
    }

    final rawJf = (json['jellyfinRoutes'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ServerRouteEndpoint.fromJson)
        .where((r) => r.baseUrl.isNotEmpty)
        .toList();
    final rawDm = (json['danmuApiRoutes'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(DanmuApiRoute.fromJson)
        .where((r) => r.baseUrl.isNotEmpty)
        .toList();
    final rawPrefs = json['danmakuPreferences'];
    final prefs = rawPrefs is Map<String, dynamic>
        ? _sanitizePreferences(rawPrefs)
        : const <String, dynamic>{};

    final token = allowDanmuToken
        ? (json['danmuApiToken'] as String?)?.trim()
        : null;

    return ShareableConfigBundle(
      schemaVersion: version,
      serverId: (json['serverId'] as String? ?? '').trim(),
      serverName: (json['serverName'] as String? ?? '').trim(),
      jellyfinRoutes: rawJf,
      danmuApiRoutes: rawDm,
      danmakuPreferences: prefs,
      danmuApiToken: (token == null || token.isEmpty) ? null : token,
    );
  }
}

class ConfigShareCodec {
  ConfigShareCodec._();

  static const String plainPrefix = 'FLADDER_DANMU_CFG_V1:';
  static const String encryptedPrefix = 'FLADDER_DANMU_ENC_V1:';
  static const int minPassphraseLength = 6;
  static const int _pbkdf2Iterations = 120000;
  static const int _saltLength = 16;
  static const int _nonceLength = 12;

  static final AesGcm _aesGcm = AesGcm.with256bits();

  static bool isEncryptedCode(String code) =>
      code.trim().startsWith(encryptedPrefix);

  static bool isSupportedCode(String code) {
    final trimmed = code.trim();
    return trimmed.startsWith(plainPrefix) ||
        trimmed.startsWith(encryptedPrefix);
  }

  /// Encodes routes and danmaku display preferences ONLY.
  ///
  /// Any [ShareableConfigBundle.danmuApiToken] is unconditionally stripped so
  /// plaintext QR/text codes never carry secrets.
  static String encodePlain(ShareableConfigBundle bundle) {
    final jsonBytes = utf8.encode(
      jsonEncode(bundle.toJson(includeDanmuToken: false)),
    );
    return '$plainPrefix${base64UrlEncode(jsonBytes)}';
  }

  /// Encodes the bundle (optionally including [ShareableConfigBundle.danmuApiToken])
  /// using PBKDF2-HMAC-SHA256 key derivation + AES-256-GCM authenticated encryption.
  static Future<String> encodeEncrypted(
    ShareableConfigBundle bundle, {
    required String passphrase,
    int? pbkdf2Iterations,
  }) async {
    if (passphrase.trim().length < minPassphraseLength) {
      throw const ConfigShareFormatException(
        'Passphrase must be at least $minPassphraseLength characters.',
      );
    }

    final iterations = pbkdf2Iterations ?? _pbkdf2Iterations;
    final salt = _randomBytes(_saltLength);
    final nonce = _randomBytes(_nonceLength);
    final secretKey = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: iterations,
    );

    final plaintext = utf8.encode(
      jsonEncode(bundle.toJson(includeDanmuToken: true)),
    );
    final secretBox = await _aesGcm.encrypt(
      plaintext,
      secretKey: secretKey,
      nonce: nonce,
    );

    final envelope = <String, dynamic>{
      'kdf': 'pbkdf2-hmac-sha256',
      'iter': iterations,
      'alg': 'aes-256-gcm',
      'salt': base64UrlEncode(salt),
      'nonce': base64UrlEncode(secretBox.nonce),
      'ct': base64UrlEncode(secretBox.cipherText),
      'mac': base64UrlEncode(secretBox.mac.bytes),
    };
    final encodedEnvelope = base64UrlEncode(utf8.encode(jsonEncode(envelope)));
    return '$encryptedPrefix$encodedEnvelope';
  }

  /// Decodes either a plaintext or authenticated-encrypted share code.
  static Future<ShareableConfigBundle> decode(
    String code, {
    String? passphrase,
  }) async {
    final trimmed = code.trim();
    if (trimmed.startsWith(plainPrefix)) {
      final raw = trimmed.substring(plainPrefix.length);
      final map = _decodeBase64Json(raw);
      return ShareableConfigBundle.fromJson(map, allowDanmuToken: false);
    }

    if (trimmed.startsWith(encryptedPrefix)) {
      if (passphrase == null || passphrase.isEmpty) {
        throw const ConfigShareFormatException(
          'This configuration code is encrypted and requires a passphrase.',
        );
      }
      final raw = trimmed.substring(encryptedPrefix.length);
      final envelope = _decodeBase64Json(raw);

      if (envelope['alg'] != 'aes-256-gcm' ||
          envelope['kdf'] != 'pbkdf2-hmac-sha256') {
        throw const ConfigShareFormatException(
          'Unsupported encryption algorithm in share code.',
        );
      }

      final iterations = (envelope['iter'] as num?)?.toInt() ?? 0;
      if (iterations < 10000 || iterations > 2000000) {
        throw const ConfigShareFormatException('Invalid KDF iteration count.');
      }

      final salt = _decodeBase64Field(envelope, 'salt');
      final nonce = _decodeBase64Field(envelope, 'nonce');
      final cipherText = _decodeBase64Field(envelope, 'ct');
      final macBytes = _decodeBase64Field(envelope, 'mac');

      final secretKey = await _deriveKey(
        passphrase: passphrase,
        salt: salt,
        iterations: iterations,
      );
      final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

      List<int> clearBytes;
      try {
        clearBytes = await _aesGcm.decrypt(secretBox, secretKey: secretKey);
      } catch (_) {
        throw const ConfigShareFormatException(
          'Invalid passphrase or tampered configuration code.',
        );
      }

      final decoded = jsonDecode(utf8.decode(clearBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const ConfigShareFormatException(
          'Decrypted payload is not a JSON object.',
        );
      }
      return ShareableConfigBundle.fromJson(decoded, allowDanmuToken: true);
    }

    throw const ConfigShareFormatException(
      'Unrecognized configuration share code prefix.',
    );
  }

  static Future<SecretKey> _deriveKey({
    required String passphrase,
    required List<int> salt,
    required int iterations,
  }) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(password: passphrase, nonce: salt);
  }

  static List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }

  static Map<String, dynamic> _decodeBase64Json(String input) {
    try {
      final normalized = base64Url.normalize(input);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is! Map<String, dynamic>) {
        throw const ConfigShareFormatException(
          'Configuration payload must be a JSON object.',
        );
      }
      return decoded;
    } on ConfigShareFormatException {
      rethrow;
    } catch (_) {
      throw const ConfigShareFormatException(
        'Malformed base64/JSON configuration code.',
      );
    }
  }

  static List<int> _decodeBase64Field(Map<String, dynamic> map, String key) {
    final raw = map[key];
    if (raw is! String || raw.isEmpty) {
      throw ConfigShareFormatException(
        'Missing encrypted envelope field: $key',
      );
    }
    try {
      return base64Url.decode(base64Url.normalize(raw));
    } catch (_) {
      throw ConfigShareFormatException('Malformed base64 field: $key');
    }
  }
}
