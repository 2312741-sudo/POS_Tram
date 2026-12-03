// lib/data/repositories/rtdb_rest_query.dart
//
// Đọc 1 lần một truy vấn hóa đơn theo khoảng thời gian THẲNG TỪ MÁY CHỦ qua REST (giống web), không qua bộ nhớ đệm
// trên máy của SDK.
//
// Lý do: app bật lưu bộ nhớ đệm (persistence). Bộ đệm từng bị `Query.get()` ghi sai (kết quả truy vấn bị lưu như toàn
// bộ nút) → truy vấn cả tháng trả NGAY bản trong bộ đệm (chỉ vài ngày gần đây) và máy chủ trả bản đủ chậm hơn thời gian
// chờ → báo cáo tháng 11 chỉ còn 28 triệu / 428 đơn trong khi web (không có bộ đệm) báo đúng 194 triệu.
// REST luôn hỏi máy chủ, không đọc / không ghi bộ đệm của SDK → không ảnh hưởng listener hóa đơn hôm nay.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth;
import 'package:http/http.dart' as http;

const String kRtdbUrl = 'https://tramapp-36f53-default-rtdb.asia-southeast1.firebasedatabase.app';

class RtdbRestException implements Exception {
  final String message;
  final int? statusCode;
  RtdbRestException(this.message, [this.statusCode]);
  @override
  String toString() => 'RtdbRestException($statusCode): $message';
}

/// Tạo URL REST cho truy vấn `orderByChild` có biên. [startAt] / [endAt] là số hoặc chuỗi (mã hóa JSON như REST yêu cầu).
Uri buildRtdbRestQueryUri(
  String path, {
  required String orderBy,
  Object? startAt,
  Object? endAt,
  String? authToken,
  String baseUrl = kRtdbUrl,
}) {
  var p = path.trim();
  while (p.startsWith('/')) {
    p = p.substring(1);
  }
  while (p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  String enc(Object v) {
    if (v is num) {
      return v == v.truncateToDouble() ? v.toInt().toString() : v.toString();
    }
    return jsonEncode(v);
  }

  final params = <String, String>{'orderBy': jsonEncode(orderBy)};
  if (startAt != null) params['startAt'] = enc(startAt);
  if (endAt != null) params['endAt'] = enc(endAt);
  if (authToken != null && authToken.isNotEmpty) params['auth'] = authToken;
  final base = Uri.parse(baseUrl);
  return base.replace(path: '/$p.json', queryParameters: params);
}

/// Đọc 1 lần truy vấn từ máy chủ. Lỗi mạng / quyền / quá giờ → ném lỗi (KHÔNG trả rỗng).
Future<Object?> rtdbRestQuery(
  String path, {
  required String orderBy,
  Object? startAt,
  Object? endAt,
  Duration timeout = const Duration(seconds: 30),
  http.Client? client,
}) async {
  final user = FirebaseAuth.instance.currentUser;
  Future<http.Response> send(bool refreshToken) async {
    final token = user == null ? null : await user.getIdToken(refreshToken);
    final uri = buildRtdbRestQueryUri(path, orderBy: orderBy, startAt: startAt, endAt: endAt, authToken: token);
    final c = client ?? http.Client();
    try {
      return await c.get(uri).timeout(timeout);
    } finally {
      if (client == null) c.close();
    }
  }

  var res = await send(false);
  if ((res.statusCode == 401 || res.statusCode == 403) && user != null) {
    res = await send(true); // mã đăng nhập hết hạn → làm mới 1 lần
  }
  if (res.statusCode != 200) {
    throw RtdbRestException('Đọc dữ liệu thất bại', res.statusCode);
  }
  return jsonDecode(utf8.decode(res.bodyBytes));
}
