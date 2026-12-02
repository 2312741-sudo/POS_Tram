// lib/data/repositories/rtdb_query_once.dart
//
// Đọc 1 lần một TRUY VẤN Realtime Database (orderByChild / startAt / limitToLast…) KHÔNG dùng `Query.get()`.
//
// Lý do: SDK Firebase trên máy ghi kết quả `get()` của một truy vấn vào bộ nhớ đệm như thể đó là TOÀN BỘ nút
// → các listener khác đang mở trên cùng nút (vd hóa đơn hôm nay) tính lại từ bộ nhớ đệm và đột ngột báo RỖNG.
// Đã thấy thật: hóa đơn hôm nay về đủ 90 đơn rồi rớt về 0 ngay sau khi biểu đồ 6 ngày đọc bằng get().
// Mở listener rồi đóng ngay sau lần nhận dữ liệu là đường SDK xử lý đúng (truy vấn có gắn thẻ riêng).

import 'dart:async';
import 'package:firebase_database/firebase_database.dart';

/// Đọc 1 lần [q] bằng listener. [settle]: nếu bản đầu về quá nhanh (thường là bộ nhớ đệm trên máy), chờ thêm tối đa
/// [settle] để nhận bản mới hơn từ máy chủ (máy chủ không gửi lại nếu dữ liệu y hệt → hết thời gian thì dùng bản đầu).
/// Lỗi / quá [timeout] → ném lỗi.
Future<DataSnapshot> queryOnce(
  Query q, {
  Duration timeout = const Duration(seconds: 25),
  Duration settle = Duration.zero,
}) {
  final completer = Completer<DataSnapshot>();
  final started = DateTime.now();
  StreamSubscription<DatabaseEvent>? sub;
  Timer? timeoutTimer;
  Timer? settleTimer;
  DataSnapshot? latest;

  void finish() {
    timeoutTimer?.cancel();
    settleTimer?.cancel();
    final s = sub;
    sub = null;
    s?.cancel();
  }

  sub = q.onValue.listen(
    (ev) {
      if (completer.isCompleted) return;
      final first = latest == null;
      latest = ev.snapshot;
      final quick = DateTime.now().difference(started) < const Duration(milliseconds: 150);
      if (first && quick && settle > Duration.zero) {
        settleTimer = Timer(settle, () {
          if (!completer.isCompleted) completer.complete(latest!);
          finish();
        });
        return;
      }
      completer.complete(ev.snapshot);
      finish();
    },
    onError: (Object e, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(e, st);
      finish();
    },
  );
  timeoutTimer = Timer(timeout, () {
    if (!completer.isCompleted) {
      final l = latest;
      if (l != null) {
        completer.complete(l);
      } else {
        completer.completeError(TimeoutException('Đọc dữ liệu quá thời gian', timeout));
      }
    }
    finish();
  });
  return completer.future;
}
