// lib/data/repositories/open_shift_local_store.dart
//
// Nhớ CA ĐANG MỞ của tài khoản trên máy (SharedPreferences). Máy yếu bị hệ điều hành tắt app vì thiếu RAM → mở lại app
// thì bộ nhớ trong mất, phải chờ đọc ca từ máy chủ; trong lúc chờ app tưởng chưa mở ca → hiện bảng "Mở ca" / khóa order.
// Có bản nhớ này thì mở lại app là vào bán tiếp ngay; máy chủ trả danh sách ca thật thì thay bằng bản thật.
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/shift_model.dart';

class OpenShiftLocalStore {
  static const String prefsKey = 'tram_open_shift_v1';

  CashShiftModel? _shift;
  String _uid = '';
  Future<void>? _loading;

  /// Đọc bản đã lưu (chỉ đọc 1 lần; gọi lại trả cùng Future)
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.isEmpty) return;
      final v = jsonDecode(raw);
      if (v is! Map) return;
      final data = v['shift'];
      final id = (v['id'] ?? '').toString();
      if (data is! Map || id.isEmpty) return;
      final s = CashShiftModel.fromMap(Map<dynamic, dynamic>.from(data), id);
      if (!s.isOpen) return;
      // Bản mới hơn đã được ghi trong lúc đọc → giữ bản mới
      if (_shift != null) return;
      _shift = s;
      _uid = (v['uid'] ?? '').toString();
    } catch (_) {}
  }

  /// Ca đang mở đã lưu của [uid] tại [storeCode] (null nếu không có / của người khác / cửa hàng khác)
  CashShiftModel? shiftFor({required String uid, required String storeCode}) {
    final s = _shift;
    if (s == null || !s.isOpen || uid.isEmpty || _uid != uid) return null;
    if (s.storeCode.isNotEmpty && storeCode.isNotEmpty && s.storeCode != storeCode) return null;
    return s;
  }

  void save(CashShiftModel s, String uid) {
    if (!s.isOpen || uid.isEmpty) return;
    final cur = _shift;
    if (cur != null && cur.id == s.id && _uid == uid && cur.isOpen) return; // không đổi → khỏi ghi
    _shift = s;
    _uid = uid;
    unawaited(_write(jsonEncode({'uid': uid, 'id': s.id, 'shift': s.toMap()})));
  }

  /// Bỏ bản đã lưu nếu là ca của [storeCode] (hoặc [shiftId]) — ca đã chốt / máy chủ báo không còn mở
  void clear({String? storeCode, String? shiftId}) {
    final cur = _shift;
    if (cur == null) return;
    if (shiftId != null && cur.id != shiftId) return;
    if (storeCode != null && cur.storeCode.isNotEmpty && cur.storeCode != storeCode) return;
    _shift = null;
    _uid = '';
    unawaited(_write(null));
  }

  Future<void> _write(String? value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value == null) {
        await prefs.remove(prefsKey);
      } else {
        await prefs.setString(prefsKey, value);
      }
    } catch (_) {}
  }
}
