import 'dart:convert';

const nhentaiAuthCookieNames = {'sessionid', 'access_token', 'refresh_token'};

/// 新的接口用 access_token 鉴权, 老网页登录只留 sessionid, 两者都算会话。
bool hasNhentaiSession(Map<String, String> values) =>
    ['sessionid', 'access_token'].any((name) {
      final value = values[name]?.trim();
      return value != null &&
          value.isNotEmpty &&
          value != 'null' &&
          value != 'undefined';
    });

/// 网页把令牌放在 localStorage 里, cookie 读不到时从这里补。
Map<String, String> decodeNhentaiAuthStorage(dynamic result) {
  try {
    dynamic decoded = result is String ? jsonDecode(result) : result;
    if (decoded is String) decoded = jsonDecode(decoded);
    if (decoded is! Map) return {};
    return {
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  } catch (_) {
    return {};
  }
}

/// 汇总 document.cookie + localStorage + sessionStorage, 交给 Dart 侧筛选。
const nhentaiAuthStorageScript = '''
(() => {
  try {
    const entries = {};
    for (const cookie of document.cookie.split(';')) {
      const i = cookie.indexOf('=');
      if (i > 0) entries[cookie.substring(0, i).trim()] = cookie.substring(i + 1).trim();
    }
    for (const storage of [localStorage, sessionStorage]) {
      for (let i = 0; i < storage.length; i++) {
        const key = storage.key(i);
        if (key) entries[key] = storage.getItem(key) || '';
      }
    }
    return JSON.stringify(entries);
  } catch (_) {
    return '{}';
  }
})();
''';
