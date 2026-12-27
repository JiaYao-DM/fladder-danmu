import 'dart:developer';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Platform secure storage boundary for sensitive non-Jellyfin secrets
/// (specifically the optional self-hosted `danmu-api` token).
abstract class SecureTokenStore {
  Future<String?> readDanmuToken(String serverId);
  Future<void> writeDanmuToken(String serverId, String token);
  Future<void> deleteDanmuToken(String serverId);
}

class FlutterSecureTokenStore implements SecureTokenStore {
  FlutterSecureTokenStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock,
            ),
          );

  final FlutterSecureStorage _storage;

  static String _keyFor(String serverId) {
    final normalized = serverId.trim().toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9_-]'),
      '_',
    );
    return 'fladder_danmu_api_token_${normalized.isEmpty ? 'default' : normalized}';
  }

  @override
  Future<String?> readDanmuToken(String serverId) async {
    try {
      final value = await _storage.read(key: _keyFor(serverId));
      final trimmed = value?.trim();
      return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    } catch (e) {
      log('SecureTokenStore read failed: ${e.runtimeType}');
      return null;
    }
  }

  @override
  Future<void> writeDanmuToken(String serverId, String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await deleteDanmuToken(serverId);
      return;
    }
    await _storage.write(key: _keyFor(serverId), value: trimmed);
  }

  @override
  Future<void> deleteDanmuToken(String serverId) async {
    try {
      await _storage.delete(key: _keyFor(serverId));
    } catch (e) {
      log('SecureTokenStore delete failed: ${e.runtimeType}');
    }
  }
}

class InMemorySecureTokenStore implements SecureTokenStore {
  final Map<String, String> _tokens = {};

  @override
  Future<String?> readDanmuToken(String serverId) async => _tokens[serverId];

  @override
  Future<void> writeDanmuToken(String serverId, String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      _tokens.remove(serverId);
    } else {
      _tokens[serverId] = trimmed;
    }
  }

  @override
  Future<void> deleteDanmuToken(String serverId) async {
    _tokens.remove(serverId);
  }
}

final secureTokenStoreProvider = Provider<SecureTokenStore>((ref) {
  return FlutterSecureTokenStore();
});
