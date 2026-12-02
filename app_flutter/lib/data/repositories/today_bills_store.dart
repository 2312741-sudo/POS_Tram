// lib/data/repositories/today_bills_store.dart
//
// Một nguồn hóa đơn dùng chung (TodayBillsStore) cho các màn hình realtime trong ngày:
// bán hàng, Quản lý (Tổng quan / Doanh thu / Hóa đơn hôm nay), ca két, cuối ngày hôm nay.
// Chỉ lắng nghe hóa đơn từ đầu NGÀY KINH DOANH (hoặc từ lúc mở ca hiện tại nếu vắt qua ngày),
// tự động dời cửa sổ khi `BusinessDay.startMinutes` đổi hoặc khi đồng hồ qua mốc ngày mới.

import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:firebase_database/firebase_database.dart';
import '../../core/domain/business_day.dart';
import '../../core/reports/bill_query_window.dart';
import '../../core/reports/report_calculator.dart';
import '../models/bill_model.dart';

int _diagN(Object? x) => x is Map ? x.length : 0;

class _TodaySubscriber {
  final MultiStreamController<List<BillModel>> controller;
  final int? minSinceMs;

  _TodaySubscriber(this.controller, this.minSinceMs);
}

class _StoreTodayEntry {
  final String storeCode;
  final Set<_TodaySubscriber> subscribers = <_TodaySubscriber>{};

  List<BillModel>? cachedBills;
  int? activeSinceMs;
  bool attached = false;

  Object? billsByTs;
  Object? billsByCreated;
  Object? billsByCancelled;
  Object? historyByTs;
  Object? historyByCancelled;

  // Bản đọc 1 lần TRỰC TIẾP từ máy chủ (get) sau khi gắn truy vấn: lúc mới mở app, listener có thể chỉ nhận bản
  // trống / thiếu từ bộ nhớ tạm trên máy và không tự đầy đủ cho tới khi kéo làm mới → gộp thêm bản này.
  Object? primedBills;
  Object? primedHistory;
  int generation = 0;

  bool hasPrimaryBillsSnapshot = false;
  bool hasPrimaryHistorySnapshot = false;

  StreamSubscription<DatabaseEvent>? subBillsTs;
  StreamSubscription<DatabaseEvent>? subBillsCreated;
  StreamSubscription<DatabaseEvent>? subBillsCancelled;
  StreamSubscription<DatabaseEvent>? subHistoryTs;
  StreamSubscription<DatabaseEvent>? subHistoryCancelled;
  Timer? rolloverTimer;

  _StoreTodayEntry(this.storeCode);

  int? get earliestSubscriberSinceMs {
    int? minVal;
    for (final s in subscribers) {
      final v = s.minSinceMs;
      if (v != null && v > 0 && (minVal == null || v < minVal)) {
        minVal = v;
      }
    }
    return minVal;
  }

  void cancelRtdbSubscriptions() {
    subBillsTs?.cancel();
    subBillsCreated?.cancel();
    subBillsCancelled?.cancel();
    subHistoryTs?.cancel();
    subHistoryCancelled?.cancel();
    subBillsTs = null;
    subBillsCreated = null;
    subBillsCancelled = null;
    subHistoryTs = null;
    subHistoryCancelled = null;
    rolloverTimer?.cancel();
    rolloverTimer = null;
    attached = false;
    activeSinceMs = null;
  }

  void resetRawSnapshots() {
    primedBills = null;
    primedHistory = null;
    billsByTs = null;
    billsByCreated = null;
    billsByCancelled = null;
    historyByTs = null;
    historyByCancelled = null;
    hasPrimaryBillsSnapshot = false;
    hasPrimaryHistorySnapshot = false;
  }
}

class TodayBillsStore {
  final DatabaseReference Function() _getRootRef;
  final Map<String, _StoreTodayEntry> _entries = <String, _StoreTodayEntry>{};
  bool _listeningBusinessDay = false;

  // Kết nối máy chủ (.info/connected): lúc mới mở app, truy vấn có thể chỉ nhận bản trống từ bộ nhớ tạm trên máy
  // trước khi kết nối xong → khi vừa có kết nối thì gắn lại truy vấn để chắc chắn lấy dữ liệu thật từ máy chủ.
  StreamSubscription<DatabaseEvent>? _connSub;
  bool? _connected;
  bool _everConnected = false;

  void _ensureConnectionListener() {
    if (_connSub != null) return;
    try {
      _connSub = _getRootRef().root.child('.info/connected').onValue.listen((ev) {
        final now = ev.snapshot.value == true;
        final prev = _connected;
        _connected = now;
        final wasEver = _everConnected;
        if (now) _everConnected = true;
        // Lần kết nối ĐẦU lúc mở app: listener vừa gắn tự đồng bộ + _primeFromServer đã chờ kết nối → không gắn lại
        // (gắn lại = tải lại toàn bộ hóa đơn hôm nay lần nữa). Chỉ gắn lại khi mất mạng rồi có lại.
        if (now && prev == false && wasEver) {
          for (final e in _entries.values.toList()) {
            if (e.subscribers.isNotEmpty) _syncEntryWindow(e, force: true);
          }
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  void _maybeRemoveConnectionListener() {
    if (_entries.values.any((e) => e.subscribers.isNotEmpty)) return;
    _connSub?.cancel();
    _connSub = null;
    _connected = null;
    _everConnected = false;
  }

  TodayBillsStore({required DatabaseReference Function() getRootRef}) : _getRootRef = getRootRef;

  void _ensureBusinessDayListener() {
    if (_listeningBusinessDay) return;
    _listeningBusinessDay = true;
    BusinessDay.addStartMinutesListener(_onBusinessDayChanged);
  }

  void _maybeRemoveBusinessDayListener() {
    if (!_listeningBusinessDay) return;
    final hasAnyActive = _entries.values.any((e) => e.subscribers.isNotEmpty);
    if (!hasAnyActive) {
      _listeningBusinessDay = false;
      BusinessDay.removeStartMinutesListener(_onBusinessDayChanged);
    }
  }

  void _onBusinessDayChanged(int _) {
    for (final entry in _entries.values.toList()) {
      if (entry.subscribers.isNotEmpty) {
        _syncEntryWindow(entry);
      }
    }
  }

  /// Stream broadcast dùng chung theo [storeCode]. Truyền [minSinceMs] nếu cần nới cửa sổ
  /// về trước lúc mở ca hiện tại (ca mở vắt qua giờ bắt đầu ngày kinh doanh).
  Stream<List<BillModel>> stream({required String storeCode, int? minSinceMs}) {
    final code = storeCode.trim().toUpperCase();
    return Stream<List<BillModel>>.multi((controller) {
      final entry = _entries.putIfAbsent(code, () => _StoreTodayEntry(code));
      final sub = _TodaySubscriber(controller, minSinceMs);
      entry.subscribers.add(sub);
      _ensureBusinessDayListener();
      _ensureConnectionListener();

      if (entry.cachedBills != null && !controller.isClosed) {
        controller.add(entry.cachedBills!);
      }

      _syncEntryWindow(entry);

      controller.onCancel = () {
        entry.subscribers.remove(sub);
        if (entry.subscribers.isEmpty) {
          entry.cancelRtdbSubscriptions();
          entry.resetRawSnapshots();
          _maybeRemoveBusinessDayListener();
          _maybeRemoveConnectionListener();
        } else {
          // Thu hẹp lại cửa sổ nếu subscriber cuối cùng yêu cầu mở rộng đã thoát
          _syncEntryWindow(entry);
        }
      };
    }, isBroadcast: true);
  }

  void _syncEntryWindow(_StoreTodayEntry entry, {bool force = false}) {
    if (entry.subscribers.isEmpty || entry.storeCode.isEmpty) return;
    final desiredSinceMs = BillQueryWindow.liveSinceMs(
      earliestOpenShiftMs: entry.earliestSubscriberSinceMs,
    );
    if (!force && entry.attached && entry.activeSinceMs == desiredSinceMs) return;

    entry.cancelRtdbSubscriptions();
    entry.resetRawSnapshots();
    entry.attached = true;
    entry.activeSinceMs = desiredSinceMs;
    final gen = ++entry.generation;
    debugPrint('[DIAG today] attach ${entry.storeCode} gen=$gen since=${DateTime.fromMillisecondsSinceEpoch(desiredSinceMs)} '
        'bizStart=${BusinessDay.startMinutes} force=$force connected=$_connected');

    final storeNode = _getRootRef().child('stores').child(entry.storeCode);
    final bRef = storeNode.child('bills');
    final hRef = storeNode.child('history');
    final sinceNum = desiredSinceMs.toDouble();

    void onSubError() {
      if (entry.subscribers.isEmpty) return;
      final fallback = entry.cachedBills ?? const <BillModel>[];
      for (final s in entry.subscribers.toList()) {
        if (!s.controller.isClosed) {
          s.controller.add(fallback);
        }
      }
    }

    entry.subBillsTs = bRef.orderByChild('timestamp').startAt(sinceNum).onValue.listen(
      (ev) {
        entry.hasPrimaryBillsSnapshot = true;
        entry.billsByTs = ev.snapshot.exists ? ev.snapshot.value : null;
        debugPrint('[DIAG today] bills.ts n=${_diagN(entry.billsByTs)} gen=$gen connected=$_connected');
        if (_covers([entry.billsByTs], entry.primedBills)) entry.primedBills = null; // listener đã đủ → bỏ bản đọc 1 lần
        _emitEntry(entry);
      },
      onError: (_) => onSubError(),
    );

    // Không nghe thêm theo `createdAt`: mọi hóa đơn (app + web) đều ghi `timestamp` = giờ thanh toán (≥ giờ tạo) →
    // truy vấn createdAt trùng gần như toàn bộ, chỉ làm tải hóa đơn hôm nay 2 lần.

    entry.subBillsCancelled = bRef.orderByChild('cancelledAt').startAt(sinceNum).onValue.listen(
      (ev) {
        entry.billsByCancelled = ev.snapshot.exists ? ev.snapshot.value : null;
        if (entry.hasPrimaryBillsSnapshot || entry.billsByCancelled != null) {
          _emitEntry(entry);
        }
      },
      onError: (_) {},
    );

    entry.subHistoryTs = hRef.orderByChild('timestamp').startAt(sinceNum).onValue.listen(
      (ev) {
        entry.hasPrimaryHistorySnapshot = true;
        entry.historyByTs = ev.snapshot.exists ? ev.snapshot.value : null;
        debugPrint('[DIAG today] history.ts n=${_diagN(entry.historyByTs)} gen=$gen connected=$_connected');
        if (_covers([entry.historyByTs], entry.primedHistory)) entry.primedHistory = null;
        if (entry.hasPrimaryBillsSnapshot || entry.historyByTs != null) {
          _emitEntry(entry);
        }
      },
      onError: (_) {},
    );

    entry.subHistoryCancelled = hRef.orderByChild('cancelledAt').startAt(sinceNum).onValue.listen(
      (ev) {
        entry.historyByCancelled = ev.snapshot.exists ? ev.snapshot.value : null;
        if (entry.hasPrimaryBillsSnapshot || entry.historyByCancelled != null) {
          _emitEntry(entry);
        }
      },
      onError: (_) {},
    );

    unawaited(_primeFromServer(entry, gen, bRef, hRef, sinceNum));

    entry.rolloverTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (entry.subscribers.isEmpty) return;
      final nextSinceMs = BillQueryWindow.liveSinceMs(
        earliestOpenShiftMs: entry.earliestSubscriberSinceMs,
      );
      if (nextSinceMs != entry.activeSinceMs) {
        _syncEntryWindow(entry);
      }
    });
  }

  /// Chờ có kết nối máy chủ rồi đọc 1 lần cùng cửa sổ thời gian; gộp vào kết quả (listener vẫn cập nhật tiếp).
  Future<void> _primeFromServer(
    _StoreTodayEntry entry,
    int gen,
    DatabaseReference bRef,
    DatabaseReference hRef,
    double sinceNum,
  ) async {
    try {
      await _getRootRef()
          .root
          .child('.info/connected')
          .onValue
          .map((e) => e.snapshot.value == true)
          .firstWhere((c) => c, orElse: () => false)
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
    if (entry.generation != gen || entry.subscribers.isEmpty) return;
    Future<Object?> read(Query q) async {
      try {
        final snap = await q.get().timeout(const Duration(seconds: 10));
        return snap.exists ? snap.value : null;
      } catch (_) {
        return null;
      }
    }

    final parts = await Future.wait<Object?>([
      read(bRef.orderByChild('timestamp').startAt(sinceNum)),
      read(hRef.orderByChild('timestamp').startAt(sinceNum)),
    ]);
    if (entry.generation != gen || entry.subscribers.isEmpty) return;
    debugPrint('[DIAG today] prime gen=$gen bills=${_diagN(parts[0])} history=${_diagN(parts[1])}');
    entry.primedBills = BillQueryWindow.mergeRawNodeSnapshots([parts[0]]);
    entry.primedHistory = BillQueryWindow.mergeRawNodeSnapshots([parts[1]]);
    entry.hasPrimaryBillsSnapshot = true;
    _emitEntry(entry);
  }

  /// Bản listener [live] đã chứa mọi hóa đơn của bản đọc 1 lần [primed] (theo khóa)?
  static bool _covers(List<Object?> live, Object? primed) {
    if (primed is! Map || primed.isEmpty) return true;
    final liveKeys = BillQueryWindow.mergeRawNodeSnapshots(live).keys.toSet();
    return primed.keys.every((k) => liveKeys.contains(k.toString()));
  }

  /// Gắn lại truy vấn của chi nhánh (vd sau khi xóa hóa đơn) để bỏ bản đọc 1 lần cũ.
  void refreshStore(String storeCode) {
    final entry = _entries[storeCode.trim().toUpperCase()];
    if (entry != null && entry.subscribers.isNotEmpty) _syncEntryWindow(entry, force: true);
  }

  void _emitEntry(_StoreTodayEntry entry) {
    if (entry.subscribers.isEmpty) return;
    if (!entry.hasPrimaryBillsSnapshot &&
        !entry.hasPrimaryHistorySnapshot &&
        entry.billsByCreated == null &&
        entry.billsByCancelled == null &&
        entry.historyByCancelled == null) {
      return;
    }
    try {
      // Bản đọc 1 lần đặt TRƯỚC: dữ liệu listener (mới hơn) ghi đè cùng khóa
      final mergedRawBills = BillQueryWindow.mergeRawNodeSnapshots([
        entry.primedBills,
        entry.billsByTs,
        entry.billsByCreated,
        entry.billsByCancelled,
      ]);
      final mergedRawHistory = BillQueryWindow.mergeRawNodeSnapshots([
        entry.primedHistory,
        entry.historyByTs,
        entry.historyByCancelled,
      ]);
      final parsed = ReportCalculator.mergeAndParseBills(mergedRawBills, mergedRawHistory);
      entry.cachedBills = parsed;
      debugPrint('[DIAG today] emit ${entry.storeCode} total=${parsed.length} '
          'paid=${parsed.where((b) => b.status == 'PAID').length} subs=${entry.subscribers.length}');
      for (final s in entry.subscribers.toList()) {
        if (!s.controller.isClosed) {
          s.controller.add(parsed);
        }
      }
    } catch (_) {
      final fallback = entry.cachedBills ?? const <BillModel>[];
      for (final s in entry.subscribers.toList()) {
        if (!s.controller.isClosed) {
          s.controller.add(fallback);
        }
      }
    }
  }

  void clearStore(String storeCode) {
    final code = storeCode.trim().toUpperCase();
    final entry = _entries.remove(code);
    if (entry != null) {
      entry.cancelRtdbSubscriptions();
      entry.resetRawSnapshots();
      entry.cachedBills = null;
    }
    _maybeRemoveBusinessDayListener();
  }

  void clearAll() {
    for (final entry in _entries.values) {
      entry.cancelRtdbSubscriptions();
      entry.resetRawSnapshots();
      entry.cachedBills = null;
    }
    _entries.clear();
    _maybeRemoveBusinessDayListener();
    _maybeRemoveConnectionListener();
  }
}
