import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

/// Bộ nhớ đệm LRU lưu bytes ảnh đã giải mã từ base64 theo mã món.
/// Tránh gọi `base64Decode` đồng bộ trên UI thread mỗi lần dựng widget.
class Base64ImageCache {
  static const int maxEntries = 60; // giữ ít để máy yếu không thiếu RAM
  static final LinkedHashMap<String, Uint8List> _cache = LinkedHashMap<String, Uint8List>();

  static String _cacheKey(String itemKey, String rawBase64) {
    final len = rawBase64.length;
    final head = len >= 16 ? rawBase64.substring(0, 16) : rawBase64;
    final tail = len >= 16 ? rawBase64.substring(len - 16) : rawBase64;
    return '$itemKey|$len|$head|$tail';
  }

  /// Trả về [Uint8List] đã giải mã (hoặc null nếu chuỗi base64 không hợp lệ / rỗng).
  static Uint8List? decode(String itemKey, String rawBase64) {
    final trimmed = rawBase64.trim();
    if (trimmed.isEmpty) return null;
    final key = _cacheKey(itemKey, trimmed);
    final hit = _cache.remove(key);
    if (hit != null) {
      // Đưa lên cuối để duy trì thứ tự LRU
      _cache[key] = hit;
      return hit;
    }
    try {
      final cleanBase64 = trimmed.contains(',') ? trimmed.split(',').last : trimmed;
      final bytes = base64Decode(cleanBase64);
      if (bytes.isEmpty) return null;
      _cache[key] = bytes;
      while (_cache.length > maxEntries) {
        _cache.remove(_cache.keys.first);
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  static int get length => _cache.length;

  static void clear() {
    _cache.clear();
  }
}
