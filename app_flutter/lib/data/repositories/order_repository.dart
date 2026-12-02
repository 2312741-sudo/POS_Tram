import 'dart:async';
import 'dart:convert';
import 'rtdb_query_once.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../../core/domain/order_merge.dart';
import '../../core/domain/order_guards.dart';
import '../../core/domain/order_integrity.dart';
import '../../core/domain/deleted_items.dart';
import '../../core/domain/item_options.dart';
import '../../core/domain/kitchen_sla.dart';
import '../models/staff_call_model.dart';
import '../../core/domain/menu_copy.dart';
import '../../core/domain/zone_plan.dart';
import '../../core/reports/report_models.dart';
import '../../core/utils/format_utils.dart';
import '../models/app_models.dart';
import '../services/inventory_service.dart';
import '../services/campaign_service.dart';
import '../services/loyalty_service.dart';
import '../../core/services/auth_service.dart';
import '../../core/permissions/app_permissions.dart';
import 'seed_data.dart';
import 'today_bills_store.dart';
import '../../core/reports/bill_query_window.dart';

class OrderRepository {
  final DatabaseReference Function() _getRoot;
  final String Function() _getCurrentStoreCode;
  final DatabaseReference Function() _getTablesRef;
  final DatabaseReference Function() _getBillsRef;
  final DatabaseReference Function() _getPromotionsRef;
  final DatabaseReference Function() _getZonesRef;
  final DatabaseReference Function() _getKitchenOrdersRef;
  final DatabaseReference Function() _getOnlineOrdersRef;
  final TodayBillsStore _todayBillsStore;
  final Future<void> Function(AuditLogModel log) _logAction;
  /// Hủy / xóa hóa đơn đã thanh toán → trừ ở ca đã thu tiền (ReportRepository.reverseBillFromShift), trả mô tả
  final Future<String> Function(BillModel bill)? _onReverseBillShift;
  final void Function(String storeCode)? _onBillsMutated;

  OrderRepository({
    required DatabaseReference Function() getRoot,
    required String Function() getCurrentStoreCode,
    required DatabaseReference Function() getTablesRef,
    required DatabaseReference Function() getBillsRef,
    required DatabaseReference Function() getPromotionsRef,
    required DatabaseReference Function() getZonesRef,
    required DatabaseReference Function() getKitchenOrdersRef,
    required DatabaseReference Function() getOnlineOrdersRef,
    required TodayBillsStore todayBillsStore,
    required Future<void> Function(AuditLogModel log) logAction,
    Future<String> Function(BillModel bill)? onReverseBillShift,
    void Function(String storeCode)? onBillsMutated,
  })  : _getRoot = getRoot,
        _getCurrentStoreCode = getCurrentStoreCode,
        _getTablesRef = getTablesRef,
        _getBillsRef = getBillsRef,
        _getPromotionsRef = getPromotionsRef,
        _getZonesRef = getZonesRef,
        _getKitchenOrdersRef = getKitchenOrdersRef,
        _getOnlineOrdersRef = getOnlineOrdersRef,
        _todayBillsStore = todayBillsStore,
        _logAction = logAction,
        _onReverseBillShift = onReverseBillShift,
        _onBillsMutated = onBillsMutated;

  DatabaseReference get _root => _getRoot();
  String get _currentStoreCode => _getCurrentStoreCode();
  DatabaseReference get tablesRef => _getTablesRef();
  DatabaseReference get billsRef => _getBillsRef();
  DatabaseReference get promotionsRef => _getPromotionsRef();
  DatabaseReference get zonesRef => _getZonesRef();
  DatabaseReference get kitchenOrdersRef => _getKitchenOrdersRef();
  DatabaseReference get onlineOrdersRef => _getOnlineOrdersRef();

  // Parsing helper
  List<T> _parseList<T>(dynamic raw, T Function(dynamic key, dynamic val) mapper) {
    if (raw == null) return [];
    final list = <T>[];
    if (raw is Map) {
      for (final e in raw.entries) {
        try {
          list.add(mapper(e.key, e.value));
        } catch (_) {}
      }
      return list;
    } else if (raw is List) {
      for (int i = 0; i < raw.length; i++) {
        if (raw[i] != null) {
          try {
            list.add(mapper(i.toString(), raw[i]));
          } catch (_) {}
        }
      }
      return list;
    }
    return [];
  }

  // ==================== GHI DỮ LIỆU AN TOÀN ====================
  static const Duration _writeAckTimeout = Duration(seconds: 6);
  static const Duration _readTimeout = Duration(seconds: 3);
  static const Duration _txnTimeout = Duration(seconds: 4);

  /// Chờ server xác nhận một thao tác ghi.
  /// - true: server đã xác nhận.
  /// - false: quá thời gian chờ (mất mạng) - dữ liệu đã nằm trong bộ đệm cục bộ và
  ///   Firebase SDK sẽ tự đồng bộ (nguyên tử) khi có mạng lại.
  /// - Lỗi thật (VD: permission-denied) được ném ra dạng [DataWriteException].
  Future<bool> _commitWrite(Future<void> write, String what) async {
    try {
      await write.timeout(_writeAckTimeout);
      return true;
    } on TimeoutException {
      debugPrint('[OrderRepository] Chưa có xác nhận từ server cho "$what" - đang chờ đồng bộ.');
      unawaited(write.catchError((Object e) {
        debugPrint('[OrderRepository] Ghi "$what" thất bại khi đồng bộ: $e');
        _safeLog(AuditLogModel(
          timestamp: DateTime.now().millisecondsSinceEpoch,
          username: 'system',
          userFullName: 'Hệ thống',
          userRole: 'SYSTEM',
          action: 'SYNC_WRITE_FAILED',
          targetType: 'DATA',
          targetId: what,
          details: 'Ghi "$what" bị từ chối khi đồng bộ: $e',
          isSuspicious: true,
        ));
      }));
      return false;
    } catch (e) {
      throw DataWriteException('Không lưu được $what: $e', e);
    }
  }

  /// Ghi audit log nhưng không bao giờ ném lỗi (dùng cho tác vụ phụ)
  Future<void> _safeLog(AuditLogModel log) async {
    try {
      await _logAction(log).timeout(_writeAckTimeout);
    } catch (e) {
      debugPrint('[OrderRepository] Không ghi được audit log ${log.action}: $e');
    }
  }

  final Map<String, String> _storeNameCache = {};

  /// Tên cửa hàng thật từ stores/{code}/storeInfo/storeName (có cache, fallback = mã cửa hàng)
  Future<String> _resolveStoreName(String storeCode) async {
    Future<String?> fetch() async {
      try {
        final snap = await _root.child('stores/$storeCode/storeInfo/storeName').get().timeout(_readTimeout);
        final name = snap.value?.toString().trim();
        if (name != null && name.isNotEmpty) {
          _storeNameCache[storeCode] = name;
          return name;
        }
      } catch (_) {}
      return null;
    }

    final cached = _storeNameCache[storeCode];
    if (cached != null) {
      unawaited(fetch()); // làm mới nền
      return cached;
    }
    return await fetch() ?? storeCode;
  }

  // ==================== TABLES ====================
  /// Chuẩn hóa danh sách bàn hiển thị trên sơ đồ bàn:
  /// 1. Gộp các khóa trùng cùng (zone, name) — ưu tiên bàn đang có khách hoặc đang được gọi món.
  /// 2. Tự động ẩn các bàn tách tạm (`isAutoSplit`, VD: "Bàn 01 (2)", "Mang về (2)") khi đã trống
  ///    (`!inUse && !isReserved && !isActivelyOrdering`), giúp sơ đồ bàn luôn gọn gàng.
  /// 3. Với bàn "Mang về" gốc: nếu tất cả các ô "Mang về" hiện có đều đang bận (`inUse` hoặc đang order),
  ///    tự động hiển thị sẵn 1 ô trống kế tiếp ("Mang về (2)", "Mang về (3)"...) để nhân viên khác
  ///    luôn có thể bấm tạo đơn mang về độc lập ngay lập tức mà không bao giờ gộp nhầm đơn.
  static List<TableModel> normalizeTablesList(Iterable<TableModel> rawTables, {int? nowMs}) {
    final byName = <String, TableModel>{};
    for (final t in rawTables) {
      final k = '${t.zone.trim()}\u0000${t.name.trim()}';
      final cur = byName[k];
      if (cur == null) {
        byName[k] = t;
      } else {
        final curBusy = cur.inUse || cur.isActivelyOrdering(nowMs: nowMs);
        final tBusy = t.inUse || t.isActivelyOrdering(nowMs: nowMs);
        if (!curBusy && tBusy) {
          byName[k] = t;
        }
      }
    }

    // Ẩn các bàn tách tự động đã hoàn tất (trống, không đặt trước, không ai đang chọn món)
    final visible = byName.values
        .where((t) => !(t.isAutoSplit && !t.inUse && !t.isReserved && !t.isActivelyOrdering(nowMs: nowMs)))
        .toList();

    // Với mỗi bàn Mang về gốc: nếu mọi bàn cùng nhóm (Mang về, Mang về (2)...) đều đang bận,
    // tự động thêm 1 ô Mang về (k) trống sẵn sàng cho khách tiếp theo.
    final takeawayBases = visible.where((t) => !t.isAutoSplit && t.isTakeaway).toList();
    for (final base in takeawayBases) {
      final group = visible.where((t) =>
          t.zone.trim().toLowerCase() == base.zone.trim().toLowerCase() &&
          t.baseName.toLowerCase() == base.baseName.toLowerCase());
      final hasFreeSlot = group.any((t) => !t.inUse && !t.isReserved && !t.isActivelyOrdering(nowMs: nowMs));
      if (!hasFreeSlot) {
        final existingNamesInZone = visible
            .where((t) => t.zone.trim().toLowerCase() == base.zone.trim().toLowerCase())
            .map((t) => t.name);
        final nextName = TableModel.nextSplitTableName(base.baseName, existingNamesInZone);
        visible.add(TableModel(
          name: nextName,
          zone: base.zone,
          capacity: base.capacity,
          isSplitTable: true,
        ));
      }
    }

    return visible..sort(compareTables);
  }

  /// Giải quyết xung đột ngay khi nhân viên bấm vào bàn trống để bắt đầu gọi món (Kết hợp Phương án 1 + 2):
  /// - Nếu bàn thật sự đang trống và chưa có nhân viên nào khác đang mở menu chọn món:
  ///   Khóa/đánh dấu `orderingBy` cho nhân viên này và giữ nguyên bàn.
  /// - Nếu bàn vừa bị nhân viên khác bấm vào trước đó (`isActivelyOrdering`) hoặc vừa có đơn (`inUse`):
  ///   Tự động tạo một không gian bàn riêng (VD: "Bàn 01 (2)", "Mang về (2)") với mã hóa đơn & mã đơn riêng biệt.
  static ({TableModel targetTable, bool wasSplit, String? occupiedBy}) resolveTableForNewOrder(
    TableModel requestedTable,
    Iterable<TableModel> allTablesInStore, {
    required String staffUsername,
    required String staffName,
    int? nowMs,
  }) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final cleanUser = staffUsername.trim().isEmpty ? 'staff' : staffUsername.trim();
    final cleanName = staffName.trim().isEmpty ? cleanUser : staffName.trim();

    TableModel? latest;
    for (final t in allTablesInStore) {
      if (t.firebaseKey == requestedTable.firebaseKey ||
          (t.zone.trim().toLowerCase() == requestedTable.zone.trim().toLowerCase() &&
              t.name.trim().toLowerCase() == requestedTable.name.trim().toLowerCase())) {
        if (latest == null || (!latest.inUse && t.inUse) || (!latest.isActivelyOrdering(nowMs: now) && t.isActivelyOrdering(nowMs: now))) {
          latest = t;
        }
      }
    }

    final current = latest ?? requestedTable;
    final bool busyWithOrder = current.inUse && current.currentItems.isNotEmpty;
    final bool busyOrdering = current.isActivelyOrdering(excludeUsername: cleanUser, nowMs: now);

    if (busyWithOrder || busyOrdering) {
      final activeNamesInZone = <String>{
        current.name,
        ...allTablesInStore
            .where((t) =>
                t.zone.trim().toLowerCase() == current.zone.trim().toLowerCase() &&
                (t.inUse || t.isReserved || t.isActivelyOrdering(nowMs: now)))
            .map((t) => t.name),
      };
      final splitName = TableModel.nextSplitTableName(current.baseName, activeNamesInZone);
      final splitTable = TableModel(
        name: splitName,
        zone: current.zone,
        capacity: current.capacity,
        isSplitTable: true,
        openedAt: now,
        guestCount: (requestedTable.guestCount != null && requestedTable.guestCount! > 0) ? requestedTable.guestCount : 1,
        orderingBy: cleanUser,
        orderingByName: cleanName,
        orderingAt: now,
      )
        ..regenerateCodes()
        ..syncedOrderJson = '';
      splitTable.syncedMeta = splitTable.metaSnapshot();

      final occupiedBy = busyOrdering
          ? (current.orderingByName ?? current.orderingBy ?? 'nhân viên khác')
          : 'đơn đang phục vụ';
      return (targetTable: splitTable, wasSplit: true, occupiedBy: occupiedBy);
    }

    final claimed = TableModel.fromMap(current.toMap(), current.firebaseKey);
    claimed.openedAt ??= now;
    if (claimed.guestCount == null || claimed.guestCount! <= 0) {
      claimed.guestCount = (requestedTable.guestCount != null && requestedTable.guestCount! > 0) ? requestedTable.guestCount : 1;
    }
    claimed.orderingBy = cleanUser;
    claimed.orderingByName = cleanName;
    claimed.orderingAt = now;
    claimed.ensureCodes();
    claimed.syncedOrderJson = '';
    claimed.syncedMeta = claimed.metaSnapshot();
    return (targetTable: claimed, wasSplit: false, occupiedBy: null);
  }

  /// Giải quyết xung đột tại thời điểm lưu đơn mới (phòng trường hợp 2 máy bấm vào cùng 1 bàn
  /// ở đúng cùng 1 mili-giây hoặc khi mất mạng tạm thời):
  /// Nếu phát hiện trên server bàn đó đã có đơn của người khác (`remote.inUse` với `currentBillId` khác
  /// `sessionBillId` của phiên hiện tại), tuyệt đối KHÔNG ghi đè và KHÔNG gộp chung đơn, mà tự động
  /// tách đơn mới này sang không gian bàn riêng ("Bàn X (2)", "Mang về (2)") với mã đơn độc lập!
  static ({TableModel tableToSave, bool wasSplit}) resolveConcurrentOrderSave(
    TableModel localTable,
    Iterable<TableModel> remoteTablesInStore, {
    required String? sessionBillId,
    required bool isNewOrderSession,
    int? nowMs,
  }) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final copy = TableModel.fromMap(localTable.toMap(), localTable.firebaseKey);
    copy.clearOrderingLock();

    if (!isNewOrderSession || !copy.inUse || copy.currentItems.isEmpty) {
      return (tableToSave: copy, wasSplit: false);
    }

    TableModel? remote;
    for (final t in remoteTablesInStore) {
      if (t.firebaseKey == copy.firebaseKey ||
          (t.zone.trim().toLowerCase() == copy.zone.trim().toLowerCase() &&
              t.name.trim().toLowerCase() == copy.name.trim().toLowerCase())) {
        if (remote == null || (!remote.inUse && t.inUse)) {
          remote = t;
        }
      }
    }

    final effectiveSessionBillId = (sessionBillId != null && sessionBillId.trim().isNotEmpty)
        ? sessionBillId.trim()
        : copy.currentBillId?.trim();

    final bool hasRemoteCollision = remote != null &&
        remote.inUse &&
        remote.currentItems.isNotEmpty &&
        remote.currentBillId != null &&
        remote.currentBillId!.trim().isNotEmpty &&
        effectiveSessionBillId != null &&
        remote.currentBillId!.trim() != effectiveSessionBillId;

    if (!hasRemoteCollision) {
      return (tableToSave: copy, wasSplit: false);
    }

    final activeNamesInZone = <String>{
      copy.name,
      ...remoteTablesInStore
          .where((t) =>
              t.zone.trim().toLowerCase() == copy.zone.trim().toLowerCase() &&
              (t.inUse || t.isReserved || t.isActivelyOrdering(nowMs: now)))
          .map((t) => t.name),
    };
    final splitName = TableModel.nextSplitTableName(copy.baseName, activeNamesInZone);
    final map = copy.toMap();
    map['name'] = splitName;
    map['isSplitTable'] = true;
    final forked = TableModel.fromMap(map, '${copy.zone}_$splitName');
    forked.regenerateCodes();
    return (tableToSave: forked, wasSplit: true);
  }

  /// Danh sách bàn realtime. DB trống -> danh sách rỗng (bàn mẫu chỉ được tạo khi khởi tạo
  /// cửa hàng). Lỗi (VD: không có quyền) được đẩy ra stream để UI hiển thị, không trả bàn giả.
  Stream<List<TableModel>> tablesStream() {
    return tablesRef.onValue.map<List<TableModel>>((event) {
      if (event.snapshot.exists && event.snapshot.value != null) {
        final list = _parseList<TableModel>(
          event.snapshot.value,
          (k, v) {
            final t = TableModel.fromServer(v is Map ? v : {'name': k}, k.toString());
            _rememberClosed(t);
            return t;
          },
        );
        for (final t in list) {
          if (t.isAutoSplit) _tryRemoveInactiveSplitTable(t);
        }
        return normalizeTablesList(list);
      }
      return <TableModel>[];
    });
  }

  /// Giữ lại để tương thích (không còn dùng cho bàn đã thanh toán — xem [shouldRemoveInactiveSplitTable]).
  static const int splitTableClosedGraceMs = 10 * 60 * 1000;

  final Map<String, int> _splitTableFirstEmptyAt = <String, int>{};
  final Set<String> _splitRemovalInFlight = <String>{};

  static DateTime? _parseBillIdDate(String? billId) {
    if (billId == null) return null;
    final m = RegExp(r'^(?:HD|OD)-(\d{2})(\d{2})(\d{2})').firstMatch(billId.trim());
    if (m == null) return null;
    final yy = int.tryParse(m.group(1)!);
    final mm = int.tryParse(m.group(2)!);
    final dd = int.tryParse(m.group(3)!);
    if (yy == null || mm == null || dd == null || mm < 1 || mm > 12 || dd < 1 || dd > 31) {
      return null;
    }
    final dt = DateTime(2000 + yy, mm, dd);
    if (dt.year != 2000 + yy || dt.month != mm || dt.day != dd) return null;
    return dt;
  }

  /// Kiểm tra thuần khiết xem một node bàn tách tự động đã an toàn để xóa khỏi Firebase chưa.
  ///
  /// Bàn tách ĐÃ THANH TOÁN (có `closedBillId`) giữ dấu "đã đóng đơn" để chặn ghi muộn từ máy mất mạng làm đơn đã
  /// thanh toán hiện lại trên bàn. Vì vậy chỉ xóa khi đã đóng đơn TRƯỚC giờ bắt đầu NGÀY KINH DOANH hôm nay (máy mất
  /// mạng qua cả ngày gần như không có), không xóa sau vài phút. Bàn tách chưa từng có hóa đơn: dọn ngay như trước.
  /// [graceMs], [firstSeenEmptyAtMs]: giữ tham số cho tương thích, không còn dùng cho bàn đã thanh toán.
  static bool shouldRemoveInactiveSplitTable(
    TableModel table, {
    int? nowMs,
    int graceMs = splitTableClosedGraceMs,
    int? firstSeenEmptyAtMs,
    int? businessDayStartMinutes,
  }) {
    if (!table.isAutoSplit ||
        table.inUse ||
        table.isReserved ||
        table.isActivelyOrdering(nowMs: nowMs) ||
        table.currentItems.isNotEmpty) {
      return false;
    }
    final closedId = table.closedBillId?.trim();
    if (closedId == null || closedId.isEmpty) {
      return true;
    }
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final todayBiz = BillQueryWindow.currentBusinessDate(nowMs: now, businessDayStartMinutes: businessDayStartMinutes);
    final todayStartMs = BillQueryWindow.startOfBusinessDateMs(todayBiz, businessDayStartMinutes: businessDayStartMinutes);
    final closedAt = table.closedAt;
    if (closedAt != null && closedAt > 0) {
      return closedAt < todayStartMs;
    }
    // Dữ liệu cũ trước khi có closedAt: mã đơn thuộc ngày trước ngày kinh doanh hôm nay thì dọn.
    final billDate = _parseBillIdDate(closedId);
    return billDate != null && billDate.isBefore(todayBiz);
  }

  void _tryRemoveInactiveSplitTable(TableModel table) {
    final key = (table.dbKey != null && table.dbKey!.isNotEmpty) ? table.dbKey! : table.firebaseKey;
    final trackingKey = '$_currentStoreCode::$key';
    final now = DateTime.now().millisecondsSinceEpoch;

    if (!table.isAutoSplit ||
        table.inUse ||
        table.isReserved ||
        table.isActivelyOrdering(nowMs: now) ||
        table.currentItems.isNotEmpty) {
      _splitTableFirstEmptyAt.remove(trackingKey);
      return;
    }

    final firstSeen = _splitTableFirstEmptyAt.putIfAbsent(trackingKey, () => now);
    if (!shouldRemoveInactiveSplitTable(table, nowMs: now, firstSeenEmptyAtMs: firstSeen)) {
      return;
    }
    if (!_splitRemovalInFlight.add(trackingKey)) {
      return;
    }

    // Xóa nguyên tử qua transaction để không bao giờ xóa nhầm bàn vừa có khách ngồi lại.
    unawaited(
      tablesRef.child(key).runTransaction((Object? currentValue) {
        if (currentValue is! Map) {
          return Transaction.abort();
        }
        final serverTable = TableModel.fromMap(currentValue, key);
        final txNow = DateTime.now().millisecondsSinceEpoch;
        if (!shouldRemoveInactiveSplitTable(serverTable, nowMs: txNow, firstSeenEmptyAtMs: firstSeen)) {
          return Transaction.abort();
        }
        return Transaction.success(null);
      }).then((res) {
        if (res.committed) {
          _splitTableFirstEmptyAt.remove(trackingKey);
        }
      }).catchError((_) {}).whenComplete(() {
        _splitRemovalInFlight.remove(trackingKey);
      }),
    );
  }

  /// Lưu bàn. Lỗi thật được ném ra ([DataWriteException]); nếu mất mạng thì dữ liệu được
  /// giữ cục bộ và tự đồng bộ sau (không ném lỗi).
  /// Mã hóa đơn đã thanh toán / hủy theo từng bàn — chặn lần lưu bàn cũ tới muộn làm đơn hiện lại
  final Map<String, Set<String>> _closedBillIdsByTable = <String, Set<String>>{};

  void _rememberClosed(TableModel cleared) {
    final id = cleared.closedBillId;
    if (id != null && id.isNotEmpty) {
      _closedBillIdsByTable.putIfAbsent(cleared.firebaseKey, () => <String>{}).add(id);
    }
  }

  void _rememberClosedId(String firebaseKey, String? billId) {
    if (billId != null && billId.isNotEmpty) {
      _closedBillIdsByTable.putIfAbsent(firebaseKey, () => <String>{}).add(billId);
    }
  }

  void _forgetClosedId(String firebaseKey, String? billId) {
    if (billId != null && billId.isNotEmpty) {
      _closedBillIdsByTable[firebaseKey]?.remove(billId);
    }
  }

  /// Bàn mang đơn đã đóng (bản cũ còn giữ trong bộ nhớ) → không được ghi lại
  bool _isClosedOrder(TableModel t) {
    final id = t.currentBillId;
    if (id == null || id.isEmpty) return false;
    if (id == t.closedBillId) return true;
    return _closedBillIdsByTable[t.firebaseKey]?.contains(id) ?? false;
  }

  Future<void> saveTable(TableModel table) async {
    if (!table.inUse) {
      _rememberClosed(table);
    }
    if (_isClosedOrder(table)) {
      debugPrint('[OrderRepository] Bỏ qua lưu bàn ${table.name}: hóa đơn ${table.currentBillId} đã đóng');
      return;
    }
    if (table.inUse && table.currentItems.isNotEmpty) {
      table.clearOrderingLock();
    }
    if (table.isAutoSplit) {
      table.isSplitTable = true;
    }
    // Bàn đang có khách và máy này biết bản đơn đã đọc từ server → GỘP vào đơn mới nhất (không ghi đè món
    // máy khác vừa thêm). Mất mạng: transaction không chạy được → ghi như cũ để còn đồng bộ sau.
    final base = table.syncedOrderJson;
    if (base != null && table.inUse && _isOnline) {
      await _saveTableMerged(table, base);
    } else {
      await _commitWrite(
        tablesRef.child(table.firebaseKey).set(table.toMap()),
        'bàn ${table.name}',
      );
      table.syncedOrderJson = table.currentOrderJson;
      table.syncedMeta = table.metaSnapshot();
    }
    _tryRemoveInactiveSplitTable(table);
  }

  /// Theo dõi kết nối tới Firebase (.info/connected) để biết có chạy transaction được không
  bool _online = true;
  StreamSubscription<DatabaseEvent>? _connSub;
  bool get _isOnline {
    _connSub ??= _root.child('.info/connected').onValue.listen((e) => _online = e.snapshot.value == true, onError: (_) {});
    return _online;
  }

  /// Lưu bàn bằng transaction: gộp thay đổi của máy này (so với [base]) vào đơn mới nhất trên server.
  Future<void> _saveTableMerged(TableModel table, String base) async {
    final localJson = table.currentOrderJson;
    final localMap = table.toMap();
    // Bản gốc cho lần lưu sau = đúng những gì máy này biết (KHÔNG phải bản đã gộp): món máy khác thêm mà máy
    // này chưa hiển thị sẽ không bị coi là "đã xóa". Đặt TRƯỚC transaction vì sự kiện cập nhật bàn (bản đã gộp)
    // có thể tới ngay, trước khi transaction xong — màn giỏ hàng dùng bản gốc này để không cộng trùng số lượng.
    table.syncedOrderJson = localJson;
    final baseMeta = table.syncedMeta;
    final localMeta = table.metaSnapshot();
    table.syncedMeta = localMeta;
    final fut = tablesRef.child(table.firebaseKey).runTransaction((Object? current) {
      if (_isClosedOrder(table) || !table.inUse) {
        return Transaction.abort();
      }
      final out = Map<String, dynamic>.from(localMap);
      if (current is Map) {
        final billId = localMap['currentBillId']?.toString() ?? '';
        final serverClosedId = current['closedBillId']?.toString() ?? '';
        final tableClosedSet = _closedBillIdsByTable[table.firebaseKey];
        if (billId.isNotEmpty && (billId == serverClosedId || (tableClosedSet != null && tableClosedSet.contains(billId)))) {
          return Transaction.abort();
        }
        final rawInUse = current['inUse'];
        final serverInUse = rawInUse == true || rawInUse == 1 || rawInUse?.toString().toLowerCase() == 'true';
        if (base.trim().isNotEmpty && !serverInUse) {
          // Bàn trên server trống mà đơn này CHƯA đóng (không thanh toán / hủy / chuyển — những việc đó đều để lại
          // closedBillId = mã đơn): bàn bị xóa trắng (vd máy khác mở đơn mới đè lên bằng bản cũ). Không có ai
          // khác đang giữ bàn → ghi lại NGUYÊN đơn của máy này thay vì bỏ qua (trước đây im lặng bỏ → mất đơn).
          if (TableModel.fromServer(current, table.firebaseKey).isActivelyOrdering()) {
            return Transaction.abort();
          }
          final revived = Map<String, dynamic>.from(localMap);
          if (serverClosedId.isNotEmpty && revived['closedBillId'] == null) revived['closedBillId'] = serverClosedId;
          return Transaction.success(revived);
        }
        // Khuyến mãi / số khách / khách hàng / ghi chú: máy này không đổi thì giữ của server (máy khác vừa đổi)
        if (baseMeta != null) {
          for (final f in TableModel.mergedMetaFields) {
            if (jsonEncode(localMeta[f]) != jsonEncode(baseMeta[f])) continue;
            if (current[f] == null) {
              out.remove(f);
            } else {
              out[f] = current[f];
            }
          }
        }
        final serverJson = current['currentOrderJson']?.toString() ?? '';
        final mergedOrderJson = OrderMerge.mergeJson(base: base, local: localJson, server: serverJson);
        if (mergedOrderJson.trim().isEmpty || mergedOrderJson.trim() == '[]') {
          return Transaction.abort();
        }
        out['currentOrderJson'] = mergedOrderJson;
        if (serverClosedId.isNotEmpty && out['closedBillId'] == null) {
          out['closedBillId'] = serverClosedId;
        }
        // Nhật ký thao tác / món đã xóa: chỉ thêm, không mất phần máy khác vừa ghi
        final logs = OrderMerge.unionJsonLists(current['actionLogsJson'], localMap['actionLogsJson']);
        if (logs != null) out['actionLogsJson'] = logs;
        final deleted = OrderMerge.unionJsonLists(current['deletedItemsJson'], localMap['deletedItemsJson']);
        if (deleted != null) out['deletedItemsJson'] = deleted;
      }
      return Transaction.success(out);
    }, applyLocally: true);
    try {
      final res = await fut.timeout(_txnTimeout);
      if (!res.committed) {
        final snapVal = res.snapshot.value;
        if (snapVal is Map) {
          final closedId = snapVal['closedBillId']?.toString();
          _rememberClosedId(table.firebaseKey, closedId);
          final rawInUse = snapVal['inUse'];
          final srvInUse = rawInUse == true || rawInUse == 1 || rawInUse?.toString().toLowerCase() == 'true';
          if (closedId != null && closedId.isNotEmpty && closedId == localMap['currentBillId']) {
            debugPrint('[OrderRepository] Bỏ qua lưu gộp bàn ${table.name}: đơn đã đóng trên server');
            return;
          }
          if (!srvInUse) {
            throw DataWriteException(
              'Bàn ${table.name} vừa được máy khác mở đơn mới — đơn đang mở trên máy này CHƯA được lưu. '
              'Hãy chuyển đơn này sang bàn khác (hoặc Mang về) rồi lưu lại.',
            );
          }
        }
        if (_isClosedOrder(table) || !table.inUse) {
          debugPrint('[OrderRepository] Bỏ qua lưu gộp bàn ${table.name}: đơn đã đóng');
          return;
        }
        throw DataWriteException('Không lưu được bàn ${table.name}: bị từ chối');
      }
    } on TimeoutException {
      debugPrint('[OrderRepository] Chưa có xác nhận lưu bàn ${table.name} - đang chờ đồng bộ.');
      unawaited(fut.then<void>((_) {}, onError: (Object e) {
        debugPrint('[OrderRepository] Lưu bàn ${table.name} thất bại khi đồng bộ: $e');
      }));
    } on DataWriteException {
      table.syncedOrderJson = base;
      table.syncedMeta = baseMeta;
      rethrow;
    } catch (e) {
      table.syncedOrderJson = base;
      table.syncedMeta = baseMeta;
      throw DataWriteException('Không lưu được bàn ${table.name}: $e', e);
    }
  }

  /// Theo dõi một bàn (màn giỏ hàng tự cập nhật khi máy khác thêm / sửa món)
  Stream<TableModel?> tableStream(String firebaseKey) {
    return tablesRef.child(firebaseKey).onValue.map<TableModel?>((event) {
      final v = event.snapshot.value;
      if (v is Map) {
        final t = TableModel.fromServer(v, firebaseKey);
        _rememberClosed(t);
        return t;
      }
      return null;
    });
  }

  /// Khóa bàn tạm thời khi nhân viên bấm vào bàn trống, hoặc tự động tách sang bàn phụ
  /// ("Bàn 01 (2)", "Mang về (2)") nếu bàn vừa có nhân viên khác đang chọn món / vừa có đơn.
  Future<({TableModel targetTable, bool wasSplit, String? occupiedBy})> claimOrSplitTableForOrdering(
    TableModel requestedTable, {
    Iterable<TableModel>? knownTables,
    required String staffUsername,
    required String staffName,
  }) async {
    List<TableModel> latestTables = knownTables?.toList() ?? <TableModel>[];
    try {
      final snap = await tablesRef.get().timeout(const Duration(milliseconds: 1200));
      if (snap.exists && snap.value != null) {
        latestTables = _parseList<TableModel>(
          snap.value,
          (k, v) => TableModel.fromServer(v is Map ? v : {'name': k}, k.toString()),
        );
      }
    } catch (_) {
      // Nếu mạng chậm/offline, dùng danh sách bàn đã biết từ stream
    }

    var res = resolveTableForNewOrder(
      requestedTable,
      latestTables,
      staffUsername: staffUsername,
      staffName: staffName,
    );

    // Giữ bàn bằng TRANSACTION: chỉ ghi khi bàn trên server còn trống (chưa có đơn, không ai khác đang giữ).
    // Trước đây ghi đè thẳng cả bàn → 2 máy cùng mở đơn mới ở bàn Mang về chọn trùng tên bàn tách ("(4)"),
    // máy sau xóa mất đơn máy trước vừa lưu → đơn biến mất ngay khi gửi bếp.
    for (var attempt = 0; attempt < 5; attempt++) {
      if (_isClosedOrder(res.targetTable)) return res;
      final claim = await _claimTableNode(res.targetTable, staffUsername);
      if (claim == null) return res; // giữ được (hoặc mạng chậm: transaction tự chạy tiếp, lúc lưu đơn sẽ tách nếu trùng)
      // Bàn đã bận trên server → cập nhật bản server vào danh sách rồi chọn bàn tách khác
      latestTables = [
        for (final t in latestTables)
          if (t.firebaseKey != claim.firebaseKey) t,
        claim,
      ];
      res = resolveTableForNewOrder(
        res.wasSplit ? res.targetTable : requestedTable,
        latestTables,
        staffUsername: staffUsername,
        staffName: staffName,
      );
      if (res.targetTable.firebaseKey == claim.firebaseKey) {
        // Không chọn được bàn khác (hiếm) → dùng bàn tách mới tinh theo tên kế tiếp
        res = resolveTableForNewOrder(claim, latestTables, staffUsername: staffUsername, staffName: staffName);
      }
    }
    return res;
  }

  /// Ghi khóa giữ bàn nếu bàn trên server còn trống. Trả về null nếu đã giữ được (hoặc chưa có xác nhận vì
  /// mạng chậm); trả về bàn đang có trên server nếu bàn đó đã bận (có đơn / người khác đang giữ).
  Future<TableModel?> _claimTableNode(TableModel target, String staffUsername) async {
    final key = target.firebaseKey;
    final map = target.toMap();
    TableModel? busy;
    final fut = tablesRef.child(key).runTransaction((Object? current) {
      busy = null;
      if (current is Map) {
        final t = TableModel.fromServer(current, key);
        final hasOrder = t.inUse && t.currentItems.isNotEmpty;
        if (hasOrder || t.isActivelyOrdering(excludeUsername: staffUsername)) {
          busy = t;
          return Transaction.abort();
        }
        final out = Map<String, dynamic>.from(map);
        // Giữ dấu hóa đơn đã đóng của bàn (chặn lần ghi muộn làm đơn cũ sống lại)
        final closed = current['closedBillId'];
        if (out['closedBillId'] == null && closed != null && closed.toString().isNotEmpty) out['closedBillId'] = closed;
        return Transaction.success(out);
      }
      return Transaction.success(Map<String, dynamic>.from(map));
    }, applyLocally: false);
    try {
      final r = await fut.timeout(const Duration(seconds: 4));
      if (r.committed) return null;
      final v = r.snapshot.value;
      if (v is Map) return busy ?? TableModel.fromServer(v, key);
      return null;
    } on TimeoutException {
      unawaited(fut.then<void>((_) {}, onError: (_) {}));
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Nhả khóa đang chọn món khi nhân viên thoát màn hình chọn món mà không chọn món nào.
  Future<void> releaseTableOrderingClaim(TableModel table, {String? staffUsername}) async {
    if (table.inUse && table.currentItems.isNotEmpty) return;
    try {
      final snap = await tablesRef.child(table.firebaseKey).get().timeout(const Duration(milliseconds: 1200));
      if (snap.exists && snap.value is Map) {
        final remote = TableModel.fromServer(snap.value as Map, table.firebaseKey);
        if (remote.inUse && remote.currentItems.isNotEmpty) {
          return; // Đã có đơn thật trên bàn, không xóa!
        }
        if (staffUsername != null &&
            staffUsername.isNotEmpty &&
            remote.orderingBy != null &&
            remote.orderingBy!.isNotEmpty &&
            remote.orderingBy != staffUsername) {
          return; // Khóa đang thuộc về nhân viên khác
        }
      }
    } catch (_) {}

    table.clearTable();
    if (table.isAutoSplit) {
      table.isSplitTable = true;
    }
    unawaited(
      tablesRef.child(table.firebaseKey).set(table.toMap()).then((_) {
        _tryRemoveInactiveSplitTable(table);
      }).catchError((_) {}),
    );
  }

  /// Lưu đơn hàng của bàn một cách an toàn: nếu là lượt mở bàn mới (`isNewOrderSession == true`)
  /// mà bàn trên Firebase đã bị một nhân viên khác lưu đơn trước đó (khác `sessionBillId`),
  /// tự động tách đơn mới sang không gian bàn riêng ("Bàn X (2)", "Mang về (2)") để giữ cả 2 đơn độc lập.
  Future<({TableModel savedTable, bool wasSplit})> saveTableOrderSafe(
    TableModel table, {
    required String? sessionBillId,
    required bool isNewOrderSession,
  }) async {
    if (!isNewOrderSession || !table.inUse || table.currentItems.isEmpty) {
      await saveTable(table);
      return (savedTable: table, wasSplit: false);
    }

    List<TableModel> remoteTables = <TableModel>[];
    try {
      final snap = await tablesRef.get().timeout(_readTimeout);
      if (snap.exists && snap.value != null) {
        remoteTables = _parseList<TableModel>(
          snap.value,
          (k, v) => TableModel.fromServer(v is Map ? v : {'name': k}, k.toString()),
        );
      }
    } catch (_) {}

    final resolved = resolveConcurrentOrderSave(
      table,
      remoteTables,
      sessionBillId: sessionBillId,
      isNewOrderSession: isNewOrderSession,
    );

    // Nếu đơn bị tách sang bàn mới (VD: Bàn 01 (2)), nhả khóa orderingBy trên bàn gốc nếu còn
    if (resolved.wasSplit) {
      await saveTable(resolved.tableToSave);
      return (savedTable: resolved.tableToSave, wasSplit: true);
    }

    _applyTableState(table, resolved.tableToSave);
    await saveTable(table);
    return (savedTable: table, wasSplit: false);
  }

  Future<void> deleteTable(TableModel table) async {
    await tablesRef.child(table.firebaseKey).remove();
  }

  TableModel _copyTable(TableModel t) => TableModel.fromMap(t.toMap(), t.firebaseKey);

  void _applyTableState(TableModel dst, TableModel src) {
    dst.inUse = src.inUse;
    dst.currentOrderJson = src.currentOrderJson;
    dst.mergedIntoTable = src.mergedIntoTable;
    dst.currentBillId = src.currentBillId;
    dst.currentOrderCode = src.currentOrderCode;
    dst.openedAt = src.openedAt;
    dst.guestCount = src.guestCount;
    dst.actionLogsJson = src.actionLogsJson;
    dst.deletedItemsJson = src.deletedItemsJson;
    // Gán SAU currentOrderJson (setter có thể xóa cờ tạm tính khi món đổi).
    dst.prePrintedAt = src.prePrintedAt;
    dst.prePrintedBy = src.prePrintedBy;
    dst.customerId = src.customerId;
    dst.customerName = src.customerName;
    dst.customerPhone = src.customerPhone;
    dst.note = src.note;
    dst.discountsJson = src.discountsJson;
    dst.isSplitTable = src.isSplitTable;
    dst.orderingBy = src.orderingBy;
    dst.orderingByName = src.orderingByName;
    dst.orderingAt = src.orderingAt;
    dst.closedBillId = src.closedBillId ?? dst.closedBillId;
    dst.closedAt = src.closedAt ?? dst.closedAt;
    // Trạng thái lấy từ server → nhớ làm bản gốc cho lần lưu gộp sau
    if (src.syncedOrderJson != null) {
      dst.syncedOrderJson = src.syncedOrderJson;
      dst.syncedMeta = src.syncedMeta;
    }
  }

  /// Gộp bàn: chỉ cộng dồn các dòng món có cấu hình giống hệt nhau (size, topping, đường,
  /// đá, ghi chú, giá...). Ghi cả 2 bàn trong 1 lệnh multi-path (không thể áp dụng một nửa).
  Future<void> mergeTables(TableModel sourceTable, TableModel targetTable, {String? staffName, String? staffUsername}) async {
    if (sourceTable.firebaseKey == targetTable.firebaseKey) return;
    // Lấy đơn MỚI NHẤT của cả 2 bàn (không gộp trên bản cũ làm mất món máy khác vừa thêm). Lỗi đọc → dùng bản trên máy.
    final reads = await Future.wait([_readServerTable(sourceTable), _readServerTable(targetTable)]);
    final decision = OrderGuards.sourceForMove(
      tableName: sourceTable.name,
      localInUse: sourceTable.inUse,
      localItemCount: sourceTable.currentItems.length,
      localBillId: sourceTable.currentBillId,
      server: reads[0],
    );
    if (decision.blockReason != null) throw DataWriteException(decision.blockReason!);
    if (decision.useServer) {
      sourceTable.inUse = true;
      sourceTable.currentOrderJson = reads[0].orderJson;
    }
    final tRead = reads[1];
    if (tRead.ok && tRead.exists && tRead.inUse && tRead.items.isNotEmpty) {
      targetTable.currentOrderJson = tRead.orderJson;
    }
    final sourceItems = sourceTable.currentItems;
    final combined = OrderLineMerger.merge(targetTable.currentItems, sourceItems);

    final sourceItemNames = sourceItems.map((e) => "${e.name} (x${e.quantity})").join(", ");
    final target = _copyTable(targetTable);
    target.inUse = true;
    target.currentOrderJson = jsonEncode(combined.map((e) => e.toMap()).toList());
    // Đơn gộp đã khác phiếu tạm tính cũ → bàn đích quay về "Có khách".
    target.clearPrePrint();
    // Món đã xóa của bàn nguồn được nối vào bàn đích (vẫn được tính khi chốt đơn).
    if (sourceTable.deletedItems.isNotEmpty) {
      target.deletedItemsJson = DeletedItemsLogic.append(target.deletedItemsJson, sourceTable.deletedItems);
    }
    final int combinedGuests = (target.guestCount ?? 0) + (sourceTable.guestCount ?? 0);
    target.guestCount = combinedGuests > 0 ? combinedGuests : null;
    // Giữ khách của bàn đích; bàn đích chưa có khách thì lấy khách của bàn nguồn.
    target.adoptCustomerIfNone(sourceTable);
    if (target.openedAt == null || (sourceTable.openedAt != null && sourceTable.openedAt! < target.openedAt!)) {
      target.openedAt = sourceTable.openedAt ?? target.openedAt ?? DateTime.now().millisecondsSinceEpoch;
    }
    target.addActionLog(OrderActionLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      staffUsername: staffUsername ?? 'staff',
      staffFullName: staffName ?? 'Nhân viên',
      action: 'MERGE_TABLE',
      details: 'Gộp ${sourceTable.name} vào ${target.name}: chuyển ${sourceItems.length} món ($sourceItemNames)',
    ));

    final source = _copyTable(sourceTable);
    source.clearTable();
    source.mergedIntoTable = target.name;

    await _commitWrite(
      tablesRef.update({
        target.firebaseKey: target.toMap(),
        source.firebaseKey: source.toMap(),
      }),
      'gộp bàn ${sourceTable.name} -> ${targetTable.name}',
    );
    _applyTableState(targetTable, target);
    _applyTableState(sourceTable, source);
    // Máy này vừa ghi 2 bàn → đây là bản trên server (tránh so nhầm "máy khác vừa đổi" ở lần lưu / thanh toán sau)
    targetTable.markSynced();
    sourceTable.markSynced();
    _tryRemoveInactiveSplitTable(source);

    unawaited(_safeLog(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: staffUsername ?? 'staff',
      userFullName: staffName ?? 'Nhân viên',
      userRole: 'STAFF',
      action: 'MERGE_TABLE',
      targetType: 'TABLE',
      targetId: '${sourceTable.name} -> ${targetTable.name}',
      details: '${staffName ?? "Nhân viên"} gộp ${sourceTable.name} vào ${targetTable.name} (chuyển ${sourceItems.length} món: $sourceItemNames sang ${targetTable.name})',
    )));
  }

  /// Chuyển bàn: ghi bàn đích và dọn bàn nguồn trong 1 lệnh multi-path.
  /// Đọc lại một bàn từ server đúng node của nó. Lỗi / hết giờ / mất mạng → [ServerTableRead.failed] (không chặn).
  Future<ServerTableRead> _readServerTable(TableModel t) async {
    if (!_isOnline) return ServerTableRead.failed;
    try {
      final snap = await tablesRef.child(t.dbKey ?? t.firebaseKey).get().timeout(_readTimeout);
      return ServerTableRead.fromNode(snap.value);
    } catch (_) {
      return ServerTableRead.failed;
    }
  }

  Future<void> transferTable(TableModel sourceTable, TableModel targetTable, {String? staffName, String? staffUsername}) async {
    if (sourceTable.firebaseKey == targetTable.firebaseKey) return;
    // Lấy đơn MỚI NHẤT của bàn nguồn (gồm món máy khác vừa thêm). Chỉ chặn khi chắc chắn: bàn nguồn hết món
    // trên máy, hoặc server xác nhận đơn đã chuyển / đóng (bấm 2 lần từng chép đơn rỗng đè lên bàn đích).
    final reads = await Future.wait([_readServerTable(sourceTable), _readServerTable(targetTable)]);
    final decision = OrderGuards.sourceForMove(
      tableName: sourceTable.name,
      localInUse: sourceTable.inUse,
      localItemCount: sourceTable.currentItems.length,
      localBillId: sourceTable.currentBillId,
      server: reads[0],
    );
    if (decision.blockReason != null) throw DataWriteException(decision.blockReason!);
    if (decision.useServer) {
      sourceTable.inUse = true;
      sourceTable.currentOrderJson = reads[0].orderJson;
    }
    final tRead = reads[1];
    if (tRead.ok && tRead.exists && tRead.inUse && tRead.items.isNotEmpty) {
      throw DataWriteException('Bàn ${targetTable.name} vừa có khách (máy khác mới mở). Vui lòng chọn bàn khác.');
    }
    final itemCount = sourceTable.currentItems.length;
    final itemNames = sourceTable.currentItems.map((e) => "${e.name} (x${e.quantity})").join(", ");
    final target = _copyTable(targetTable);
    target.inUse = true;
    target.currentOrderJson = sourceTable.currentOrderJson;
    target.openedAt = sourceTable.openedAt;
    target.guestCount = sourceTable.guestCount;
    target.currentBillId = (targetTable.closedBillId != null && targetTable.closedBillId == sourceTable.currentBillId)
        ? FormatUtils.billCode()
        : sourceTable.currentBillId;
    target.currentOrderCode = sourceTable.currentOrderCode;
    target.actionLogsJson = sourceTable.actionLogsJson;
    target.deletedItemsJson = sourceTable.deletedItemsJson;
    target.discountsJson = sourceTable.discountsJson;
    // Trạng thái "Chờ thanh toán" đi theo đơn sang bàn đích.
    target.prePrintedAt = sourceTable.prePrintedAt;
    target.prePrintedBy = sourceTable.prePrintedBy;
    // Khách tích điểm đi theo đơn sang bàn đích.
    target.takeCustomerFrom(sourceTable);
    target.addActionLog(OrderActionLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      staffUsername: staffUsername ?? 'staff',
      staffFullName: staffName ?? 'Nhân viên',
      action: 'TRANSFER_TABLE',
      details: 'Chuyển toàn bộ món từ ${sourceTable.name} sang ${target.name}',
    ));

    final source = _copyTable(sourceTable);
    source.clearTable();

    await _commitWrite(
      tablesRef.update({
        target.firebaseKey: target.toMap(),
        source.firebaseKey: source.toMap(),
      }),
      'chuyển bàn ${sourceTable.name} -> ${targetTable.name}',
    );
    _applyTableState(targetTable, target);
    _applyTableState(sourceTable, source);
    // Máy này vừa ghi 2 bàn → đây là bản trên server (tránh so nhầm "máy khác vừa đổi" ở lần lưu / thanh toán sau)
    targetTable.markSynced();
    sourceTable.markSynced();
    _tryRemoveInactiveSplitTable(source);

    // Nhật ký ghi nền: không giữ hộp thoại mở thêm (khoảng chờ này từng cho phép bấm lần 2)
    unawaited(_safeLog(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: staffUsername ?? 'staff',
      userFullName: staffName ?? 'Nhân viên',
      userRole: 'STAFF',
      action: 'TRANSFER_TABLE',
      targetType: 'TABLE',
      targetId: '${sourceTable.name} -> ${targetTable.name}',
      details: '${staffName ?? "Nhân viên"} chuyển bàn từ ${sourceTable.name} sang ${targetTable.name} ($itemCount món: $itemNames)',
    )));
  }

  /// Tính toán trạng thái 2 bàn sau khi tách một phần (hoặc toàn bộ) món từ [sourceTable] sang [targetTable]:
  /// - Nếu [mergeIntoTarget] == true (ghép vào bàn đang có khách): cộng dồn [splitItems] vào [targetTable]
  ///   bằng [OrderLineMerger.merge], giữ nguyên mã hóa đơn của [targetTable].
  /// - Nếu [mergeIntoTarget] == false (thanh toán trước / chuyển sang bàn trống khác / tạo bàn tách mới "Bàn X (2)"):
  ///   mở [targetTable] với [splitItems] và cấp mã Hóa Đơn / Mã Đơn mới độc lập.
  /// - Cập nhật [sourceTable] với [remainingItems] (nếu hết món thì dọn sạch [sourceTable]).
  static ({TableModel updatedSource, TableModel updatedTarget}) planSplitTableItems({
    required TableModel sourceTable,
    required List<OrderItemModel> splitItems,
    required List<OrderItemModel> remainingItems,
    required TableModel targetTable,
    required bool mergeIntoTarget,
    String? staffUsername,
    String? staffName,
    int? nowMs,
  }) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final sUser = (staffUsername != null && staffUsername.trim().isNotEmpty) ? staffUsername.trim() : 'staff';
    final sName = (staffName != null && staffName.trim().isNotEmpty) ? staffName.trim() : 'Nhân viên';
    final splitSummary = splitItems.map((e) => '${e.quantity}x ${e.name}').join(', ');

    final target = TableModel.fromMap(targetTable.toMap(), targetTable.firebaseKey);
    target.clearOrderingLock();
    if (target.isAutoSplit) {
      target.isSplitTable = true;
    }

    if (mergeIntoTarget) {
      final combined = OrderLineMerger.merge(target.currentItems, splitItems);
      target.inUse = true;
      target.currentOrderJson = jsonEncode(combined.map((e) => e.toMap()).toList());
      target.clearPrePrint();
      target.openedAt ??= sourceTable.openedAt ?? now;
      target.guestCount ??= 1;
      target.ensureCodes();
      if (remainingItems.isEmpty && sourceTable.deletedItems.isNotEmpty) {
        target.deletedItemsJson = DeletedItemsLogic.append(target.deletedItemsJson, sourceTable.deletedItems);
      }
      target.adoptCustomerIfNone(sourceTable);
      target.addActionLog(OrderActionLogModel(
        timestamp: now,
        staffUsername: sUser,
        staffFullName: sName,
        action: 'SPLIT_MERGE_TABLE',
        details: '$sName tách & ghép từ ${sourceTable.name} vào ${target.name}: $splitSummary',
      ));
    } else {
      target.inUse = true;
      target.currentOrderJson = jsonEncode(splitItems.map((e) => e.toMap()).toList());
      target.clearPrePrint();
      target.openedAt = sourceTable.openedAt ?? now;
      target.guestCount ??= 1;
      target.regenerateCodes();
      if (remainingItems.isEmpty && sourceTable.deletedItems.isNotEmpty) {
        target.deletedItemsJson = sourceTable.deletedItemsJson;
      }
      for (final log in sourceTable.actionLogs) {
        if (log.action == 'SEND_KITCHEN' || log.action == 'ADD_ITEMS') {
          target.addActionLog(log);
        }
      }
      target.addActionLog(OrderActionLogModel(
        timestamp: now,
        staffUsername: sUser,
        staffFullName: sName,
        action: 'SPLIT_BILL',
        details: '$sName tách từ ${sourceTable.name} sang ${target.name} (${target.currentBillId}): $splitSummary',
      ));
    }

    final source = TableModel.fromMap(sourceTable.toMap(), sourceTable.firebaseKey);
    if (remainingItems.isEmpty) {
      source.clearTable();
      if (source.isAutoSplit) {
        source.isSplitTable = true;
      }
    } else {
      source.inUse = true;
      source.currentOrderJson = jsonEncode(remainingItems.map((e) => e.toMap()).toList());
      source.clearPrePrint();
      source.addActionLog(OrderActionLogModel(
        timestamp: now,
        staffUsername: sUser,
        staffFullName: sName,
        action: 'SPLIT_BILL',
        details: '$sName tách sang ${target.name} (${target.currentBillId ?? ""}): $splitSummary',
      ));
    }

    return (updatedSource: source, updatedTarget: target);
  }

  /// Tính toán hóa đơn ĐÃ THANH TOÁN (`status: 'PAID'`) và trạng thái bàn gốc sau khi
  /// khách chọn "Thanh toán trước phần món này" (`PAY_NOW`) trong hộp thoại Tách Đơn.
  static ({BillModel paidBill, TableModel updatedSource}) planPaySplitItemsNow({
    required TableModel sourceTable,
    required List<OrderItemModel> splitItems,
    required List<OrderItemModel> remainingItems,
    required String billCode,
    required String paymentMethod,
    String? shiftId,
    String? staffUid,
    String? staffUsername,
    String? staffFullName,
    int? nowMs,
  }) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final sUser = (staffUsername != null && staffUsername.trim().isNotEmpty) ? staffUsername.trim() : 'staff';
    final sName = (staffFullName != null && staffFullName.trim().isNotEmpty) ? staffFullName.trim() : 'Thu Ngân';
    final splitSummary = splitItems.map((e) => '${e.quantity}x ${e.name}').join(', ');
    final splitSubTotal = splitItems.fold<int>(0, (sum, item) => sum + item.itemTotal);

    String methodDisplay = 'Tiền mặt';
    if (paymentMethod == 'TRANSFER_QR') methodDisplay = 'VietQR';
    if (paymentMethod == 'SPLIT') methodDisplay = 'Hỗn hợp (Tiền mặt + QR)';

    final billLogs = <OrderActionLogModel>[
      ...sourceTable.actionLogs.where((l) => l.action == 'SEND_KITCHEN' || l.action == 'ADD_ITEMS'),
      OrderActionLogModel(
        timestamp: now,
        staffUsername: sUser,
        staffFullName: sName,
        action: 'SPLIT_BILL',
        details: '$sName tách thanh toán trước từ ${sourceTable.name} ($billCode): $splitSummary',
      ),
      OrderActionLogModel(
        timestamp: now,
        staffUsername: sUser,
        staffFullName: sName,
        action: 'PAY_BILL',
        details: '$sName thanh toán trước hóa đơn tách: ${FormatUtils.vnd(splitSubTotal)} ($methodDisplay)',
      ),
    ];

    final cleanCode = billCode.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final paidBill = BillModel(
      id: 'BILL_${now}_$cleanCode',
      billCode: billCode,
      orderCode: FormatUtils.orderCode(),
      tableName: '${sourceTable.name} (Tách)',
      zone: sourceTable.zone,
      createdAt: sourceTable.openedAt ?? now,
      closedAt: now,
      status: 'PAID',
      staffUid: staffUid,
      staffUsername: sUser,
      staffFullName: sName,
      items: splitItems,
      subTotal: splitSubTotal,
      finalAmount: splitSubTotal,
      paymentMethod: paymentMethod,
      notes: 'Tách thanh toán trước từ bàn ${sourceTable.name}',
      parentBillId: sourceTable.currentBillId ?? sourceTable.name,
      shiftId: shiftId,
      actionLogs: billLogs,
      deletedItems: remainingItems.isEmpty ? sourceTable.deletedItems : const [],
    );

    final source = TableModel.fromMap(sourceTable.toMap(), sourceTable.firebaseKey);
    if (remainingItems.isEmpty) {
      source.clearTable();
      if (source.isAutoSplit) {
        source.isSplitTable = true;
      }
    } else {
      source.inUse = true;
      source.currentOrderJson = jsonEncode(remainingItems.map((e) => e.toMap()).toList());
      source.clearPrePrint();
      source.addActionLog(OrderActionLogModel(
        timestamp: now,
        staffUsername: sUser,
        staffFullName: sName,
        action: 'SPLIT_BILL',
        details: '$sName tách thanh toán trước ($billCode • ${FormatUtils.vnd(splitSubTotal)}): $splitSummary',
      ));
    }

    return (paidBill: paidBill, updatedSource: source);
  }

  /// Tách món và chốt hóa đơn ĐÃ THANH TOÁN (`PAID`) ngay lập tức trong 1 lệnh multi-path
  /// (`bills/{id}`, `history/{id}`, `tables/{sourceKey}`), đảm bảo tính vào doanh thu và có hóa đơn ngay.
  Future<({BillModel paidBill, TableModel updatedSource, bool synced})> paySplitItemsNow({
    required TableModel sourceTable,
    required List<OrderItemModel> splitItems,
    required List<OrderItemModel> remainingItems,
    required String paymentMethod,
    String? shiftId,
    String? staffUid,
    String? staffUsername,
    String? staffFullName,
    String? staffRole,
    double? pointEarnRate,
    int? pointRedeemRate,
  }) async {
    final storeCode = _currentStoreCode;
    final splitBillCode = await allocateBillCode(storeCode: storeCode);
    final planned = planPaySplitItemsNow(
      sourceTable: sourceTable,
      splitItems: splitItems,
      remainingItems: remainingItems,
      billCode: splitBillCode,
      paymentMethod: paymentMethod,
      shiftId: shiftId,
      staffUid: staffUid,
      staffUsername: staffUsername,
      staffFullName: staffFullName,
    );

    final storeName = await _resolveStoreName(storeCode);
    final record = BillRecordBuilder.build(
      planned.paidBill,
      storeCode: storeCode,
      storeName: storeName,
      guestCount: 1,
    );

    final synced = await _commitWrite(
      _root.child('stores/$storeCode').update({
        'bills/${planned.paidBill.id}': record,
        'history/${planned.paidBill.id}': record,
        'tables/${planned.updatedSource.firebaseKey}': planned.updatedSource.toMap(),
      }),
      'hóa đơn tách ${planned.paidBill.billCode}',
    );

    _applyTableState(sourceTable, planned.updatedSource);
    sourceTable.markSynced();
    if (!planned.updatedSource.inUse) {
      _tryRemoveInactiveSplitTable(planned.updatedSource);
    }

    final splitSummary = splitItems.map((e) => '${e.quantity}x ${e.name}').join(', ');
    await _safeLog(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: staffUsername ?? 'staff',
      userFullName: staffFullName ?? 'Thu Ngân',
      userRole: staffRole ?? 'CASHIER',
      action: 'SPLIT_BILL',
      targetType: 'BILL',
      targetId: planned.paidBill.billCode,
      details:
          'Tách thanh toán trước từ ${sourceTable.name} (${planned.paidBill.billCode} • ${planned.paidBill.finalAmount}đ): $splitSummary',
    ));

    unawaited(_runPaymentFollowUps(
      planned.paidBill,
      storeCode,
      const [],
      synced,
      pointEarnRate: pointEarnRate,
      pointRedeemRate: pointRedeemRate,
    ));

    return (
      paidBill: planned.paidBill,
      updatedSource: planned.updatedSource,
      synced: synced,
    );
  }

  /// Thực thi tách món nguyên tử giữa [sourceTable] và [targetTable] trong 1 lệnh multi-path.
  Future<({TableModel updatedSource, TableModel updatedTarget})> splitTableItems({
    required TableModel sourceTable,
    required List<OrderItemModel> splitItems,
    required List<OrderItemModel> remainingItems,
    required TableModel targetTable,
    required bool mergeIntoTarget,
    String? staffUsername,
    String? staffName,
    String? staffRole,
  }) async {
    final planned = planSplitTableItems(
      sourceTable: sourceTable,
      splitItems: splitItems,
      remainingItems: remainingItems,
      targetTable: targetTable,
      mergeIntoTarget: mergeIntoTarget,
      staffUsername: staffUsername,
      staffName: staffName,
    );

    await _commitWrite(
      tablesRef.update({
        planned.updatedTarget.firebaseKey: planned.updatedTarget.toMap(),
        planned.updatedSource.firebaseKey: planned.updatedSource.toMap(),
      }),
      'tách món từ ${sourceTable.name} sang ${targetTable.name}',
    );

    _applyTableState(sourceTable, planned.updatedSource);
    _applyTableState(targetTable, planned.updatedTarget);
    sourceTable.markSynced();
    targetTable.markSynced();
    if (!planned.updatedSource.inUse) {
      _tryRemoveInactiveSplitTable(planned.updatedSource);
    }

    final splitSummary = splitItems.map((e) => '${e.quantity}x ${e.name}').join(', ');
    await _safeLog(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: staffUsername ?? 'staff',
      userFullName: staffName ?? 'Nhân viên',
      userRole: staffRole ?? 'STAFF',
      action: 'SPLIT_BILL',
      targetType: 'TABLE',
      targetId: '${sourceTable.name} -> ${planned.updatedTarget.name}',
      details: 'Tách từ ${sourceTable.name} sang ${planned.updatedTarget.name} (${planned.updatedTarget.currentBillId ?? ""}): $splitSummary',
    ));

    return planned;
  }

  Future<void> reserveTable({
    required TableModel table,
    required String customerName,
    required String phone,
    required String time,
    required int deposit,
  }) async {
    table.isReserved = true;
    table.reservationCustomer = customerName;
    table.reservationPhone = phone;
    table.reservationTime = time;
    table.reservationDeposit = deposit;
    await saveTable(table);
  }

  Future<void> cancelReservation(TableModel table) async {
    table.isReserved = false;
    table.reservationCustomer = null;
    table.reservationPhone = null;
    table.reservationTime = null;
    table.reservationDeposit = 0;
    await saveTable(table);
  }

  // ==================== BILLS ====================
  Stream<List<BillModel>> billsStream({int? minSinceMs}) {
    return _todayBillsStore.stream(storeCode: _currentStoreCode, minSinceMs: minSinceMs);
  }

  Future<BillModel?> getBill(String billId) async {
    try {
      final snap = await billsRef.child(billId).get().timeout(const Duration(seconds: 2));
      if (snap.exists && snap.value is Map) {
        return ReportBillModel.fromMap(Map<dynamic, dynamic>.from(snap.value as Map), billId);
      }
      if (_currentStoreCode.isNotEmpty) {
        final hSnap = await _root
            .child('stores')
            .child(_currentStoreCode)
            .child('history')
            .child(billId)
            .get()
            .timeout(const Duration(seconds: 2));
        if (hSnap.exists && hSnap.value is Map) {
          return ReportBillModel.fromMap(Map<dynamic, dynamic>.from(hSnap.value as Map), billId);
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveBill(BillModel bill) async {
    await billsRef.child(bill.id).set(bill.toMap());
  }

  // ==================== MÃ HÓA ĐƠN TUẦN TỰ ====================
  /// Cấp mã hóa đơn tuần tự HD-yyMMdd-NNNN bằng transaction trên
  /// stores/{store}/counters/bill_seq/{yyMMdd}. Nếu offline / lỗi thì dùng mã dự phòng
  /// (thời gian + hậu tố ngẫu nhiên) để không bao giờ chặn bán hàng.
  Future<String> allocateBillCode({String? storeCode, DateTime? at}) async {
    final now = at ?? DateTime.now();
    final sc = storeCode ?? _currentStoreCode;
    final day = BillCodeGenerator.dayKey(now);
    try {
      final result = await _root.child('stores/$sc/counters/bill_seq/$day').runTransaction((Object? current) {
        final n = current is num ? current.toInt() : 0;
        return Transaction.success(n + 1);
      }).timeout(_txnTimeout);
      final v = result.snapshot.value;
      if (result.committed && v is num && v > 0) {
        return BillCodeGenerator.sequential(v.toInt(), at: now);
      }
    } catch (e) {
      debugPrint('[OrderRepository] Không cấp được số hóa đơn tuần tự, dùng mã dự phòng: $e');
    }
    return BillCodeGenerator.fallback(at: now);
  }

  // ==================== THANH TOÁN ====================
  /// Thanh toán & đóng bàn.
  ///
  /// 1. Cấp mã hóa đơn tuần tự (bill.billCode được cập nhật tại chỗ).
  /// 2. Giữ lượt dùng khuyến mãi/voucher bằng transaction có kiểm tra giới hạn
  ///    (ném [PromotionLimitExceededException] nếu vượt).
  /// 3. Ghi NGUYÊN TỬ 1 lệnh multi-path: bills/{id}, history/{id}, tables/{key}.
  ///    Lỗi được ném ra ([DataWriteException]) và lượt khuyến mãi được hoàn tác.
  /// 2b. Đổi điểm khách (nếu có) qua callable redeemLoyaltyPoints (điểm dùng chung toàn chuỗi), idempotent theo hóa đơn.
  ///    Không đủ điểm → ném [InsufficientPointsException] TRƯỚC khi ghi hóa đơn
  ///    (lượt khuyến mãi đã giữ được hoàn tác).
  /// 4. Tác vụ phụ chạy nền (trừ kho, tích điểm, audit log) - lỗi được ghi audit log, không bị nuốt.
  ///
  /// [pointEarnRate] (% doanh thu) / [pointRedeemRate] (đ/điểm): cấu hình tích điểm; nếu không
  /// truyền sẽ đọc từ storeInfo.
  ///
  /// Trả về true nếu server đã xác nhận, false nếu đang chờ đồng bộ (mất mạng,
  /// dữ liệu đã lưu cục bộ và sẽ tự đồng bộ).
  Future<bool> closeAndPayBill(BillModel bill, TableModel table, {double? pointEarnRate, int? pointRedeemRate}) async {
    final storeCode = _currentStoreCode;
    // Chỉ chặn khi đọc được bàn trên server và đơn ở đó có món mà hóa đơn này THIẾU (máy khác vừa thêm,
    // máy này chưa cập nhật). Không đọc được / bàn tách chưa có trên server / chỉ khác trạng thái gửi bếp,
    // giảm giá, ghi chú → không chặn.
    final missing = OrderGuards.missingFromBill(await _readServerTable(table), bill.items);
    if (missing.isNotEmpty) {
      throw DataWriteException(
          'Đơn của bàn vừa có thêm món từ máy khác chưa nằm trong hóa đơn này: ${missing.join(", ")}. Vui lòng xem lại đơn rồi thanh toán lại.');
    }
    final closingBillId = table.currentBillId;
    _rememberClosedId(table.firebaseKey, closingBillId);
    try {
    if (!BillCodeGenerator.isSequential(bill.billCode)) {
      bill.billCode = await allocateBillCode(storeCode: storeCode);
    }
    bill.status = 'PAID';
    bill.closedAt = DateTime.now().millisecondsSinceEpoch;
    if (bill.deletedItems.isEmpty && table.deletedItems.isNotEmpty) {
      bill.deletedItems = table.deletedItems;
    }

    final lateProblems = <String>[];
    void onLate(String msg) {
      _safeLog(AuditLogModel(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        username: bill.staffUsername,
        userFullName: bill.staffFullName,
        userRole: 'CASHIER',
        action: 'PROMO_SYNC_FAILED',
        targetType: 'BILL',
        targetId: bill.billCode,
        details: 'Khuyến mãi của HĐ ${bill.billCode}: $msg',
        isSuspicious: true,
      ));
    }

    final promo = await _reservePromotions(bill, storeCode, onLate, lateProblems);

    // Đổi điểm: phải thành công (hoặc đang chờ đồng bộ) trước khi ghi hóa đơn
    final customerId = bill.customerId?.trim() ?? '';
    bool pointsRedeemed = false;
    if (customerId.isNotEmpty && bill.pointsUsed > 0) {
      try {
        await _loyalty.redeemForBill(
          storeCode: storeCode,
          customerId: customerId,
          billId: bill.id,
          billCode: bill.billCode,
          points: bill.pointsUsed,
          by: bill.staffUsername,
          timeout: _txnTimeout,
          onLate: (msg) => _logLoyaltyProblem(bill, msg),
        );
        pointsRedeemed = true;
      } catch (e) {
        final rollbackErrors = await _rollbackPromotions(promo, storeCode);
        if (rollbackErrors.isNotEmpty) {
          onLate('Hoàn tác khuyến mãi sau khi đổi điểm lỗi thất bại: ${rollbackErrors.join("; ")}');
        }
        rethrow;
      }
    }

    final storeName = await _resolveStoreName(storeCode);
    final record = BillRecordBuilder.build(bill, storeCode: storeCode, storeName: storeName, guestCount: table.guestCount);
    final cleared = _copyTable(table)..clearTable();

    final bool synced;
    try {
      synced = await _commitWrite(
        _root.child('stores/$storeCode').update({
          'bills/${bill.id}': record,
          'history/${bill.id}': record,
          'tables/${table.firebaseKey}': cleared.toMap(),
        }),
        'hóa đơn ${bill.billCode}',
      );
    } catch (e) {
      final rollbackErrors = await _rollbackPromotions(promo, storeCode);
      if (rollbackErrors.isNotEmpty) {
        onLate('Hoàn tác khuyến mãi sau khi ghi hóa đơn lỗi thất bại: ${rollbackErrors.join("; ")}');
      }
      if (pointsRedeemed) {
        try {
          await _loyalty.refundRedeem(
            storeCode: storeCode,
            customerId: customerId,
            billId: bill.id,
            billCode: bill.billCode,
            points: bill.pointsUsed,
            by: bill.staffUsername,
            timeout: _txnTimeout,
            onLate: (msg) => _logLoyaltyProblem(bill, msg),
          );
        } catch (re) {
          _logLoyaltyProblem(bill, 'Hoàn điểm đã đổi (${bill.pointsUsed}) sau khi ghi hóa đơn lỗi thất bại: $re');
        }
      }
      rethrow;
    }
    table.clearTable();
    _rememberClosed(cleared);
    _tryRemoveInactiveSplitTable(cleared);

    unawaited(_runPaymentFollowUps(
      bill,
      storeCode,
      [...promo.notes, ...lateProblems],
      synced,
      pointEarnRate: pointEarnRate,
      pointRedeemRate: pointRedeemRate,
    ));
    return synced;
    } catch (e) {
      _forgetClosedId(table.firebaseKey, closingBillId);
      rethrow;
    }
  }

  late final LoyaltyService _loyalty = LoyaltyService(() => _root);

  /// Lỗi điểm phát sinh muộn (khi đồng bộ) → audit log, không nuốt lỗi.
  void _logLoyaltyProblem(BillModel bill, String msg) {
    _safeLog(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: bill.staffUsername,
      userFullName: bill.staffFullName,
      userRole: 'CASHIER',
      action: 'LOYALTY_SYNC_FAILED',
      targetType: 'BILL',
      targetId: bill.id,
      details: 'Điểm khách của HĐ ${bill.billCode}: $msg',
      isSuspicious: true,
    ));
  }

  /// Trừ kho cho hóa đơn (idempotent - gọi lại chỉ trừ các dòng còn thiếu).
  /// Khi lỗi, hóa đơn được ghi vào stock_retry_queue để [retryPendingStock] chạy lại.
  Future<void> applyStockForBill(BillModel bill, {String? storeCode}) async {
    await InventoryService().consumeStockForBill(
      bill.items,
      bill.id,
      bill.staffUsername,
      storeCode: storeCode ?? _currentStoreCode,
      billCode: bill.billCode,
    );
  }

  /// Chạy lại hàng đợi trừ kho (stock_retry_queue) của chi nhánh; ghi audit log kết quả.
  Future<StockRetrySummary> retryPendingStock({String? storeCode, required String username, String? userFullName, String? userRole}) async {
    final sc = storeCode ?? _currentStoreCode;
    final summary = await InventoryService().retryPendingStock(storeCode: sc, username: username);
    if (summary.succeeded.isNotEmpty) {
      await _safeLog(AuditLogModel(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        username: username,
        userFullName: userFullName ?? username,
        userRole: userRole ?? 'CASHIER',
        action: 'STOCK_RETRY_APPLIED',
        targetType: 'INVENTORY',
        targetId: sc,
        details: 'Đã trừ kho bù cho ${summary.succeeded.length} hóa đơn: ${summary.succeeded.join(", ")}',
      ));
    }
    if (summary.failed.isNotEmpty) {
      await _safeLog(AuditLogModel(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        username: username,
        userFullName: userFullName ?? username,
        userRole: userRole ?? 'CASHIER',
        action: 'STOCK_RETRY_FAILED',
        targetType: 'INVENTORY',
        targetId: sc,
        details: 'Trừ kho bù còn lỗi: ${summary.failed.entries.map((e) => "${e.key}: ${e.value}").join(" | ")}',
        isSuspicious: true,
      ));
    }
    return summary;
  }

  Future<void> _runPaymentFollowUps(
    BillModel bill,
    String storeCode,
    List<String> problems,
    bool synced, {
    double? pointEarnRate,
    int? pointRedeemRate,
  }) async {
    try {
      await applyStockForBill(bill, storeCode: storeCode);
    } catch (e) {
      problems.add('Trừ kho chưa hoàn tất (đã đưa vào hàng đợi stock_retry_queue để thử lại): $e');
    }

    // Tích điểm (idempotent theo hóa đơn) - lỗi được ghi vào PAY_BILL_FOLLOWUP_FAILED
    final customerId = bill.customerId?.trim() ?? '';
    if (customerId.isNotEmpty && bill.finalAmount > 0) {
      try {
        // Số điểm tích do máy chủ tính từ hóa đơn PAID + cấu hình chuỗi (loyalty_config); pointEarnRate/pointRedeemRate chỉ còn để tương thích
        final r = await _loyalty.awardForBill(
          storeCode: storeCode,
          customerId: customerId,
          billId: bill.id,
          billCode: bill.billCode,
          by: bill.staffUsername,
          timeout: const Duration(seconds: 12),
          onLate: (msg) => _logLoyaltyProblem(bill, msg),
        );
        problems.addAll(r.notes);
      } catch (e) {
        problems.add('Tích điểm cho khách $customerId thất bại: $e');
        // Không im lặng: đưa vào hàng đợi thử lại + báo thu ngân (SnackBar ở màn hình giỏ hàng)
        await LoyaltyEarnQueue.add(storeCode: storeCode, billId: bill.id, customerId: customerId, billCode: bill.billCode, error: e);
      }
    }

    await _safeLog(AuditLogModel(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      username: bill.staffUsername,
      userFullName: bill.staffFullName,
      userRole: 'CASHIER',
      action: 'PAY_BILL',
      targetType: 'BILL',
      targetId: bill.billCode,
      details: 'Thanh toán hóa đơn ${bill.billCode} bàn ${bill.tableName}: ${bill.finalAmount}đ (${bill.paymentMethod})${synced ? "" : " [chờ đồng bộ]"}',
    ));

    if (problems.isNotEmpty) {
      await _safeLog(AuditLogModel(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        username: bill.staffUsername,
        userFullName: bill.staffFullName,
        userRole: 'CASHIER',
        action: 'PAY_BILL_FOLLOWUP_FAILED',
        targetType: 'BILL',
        targetId: bill.id,
        details: 'HĐ ${bill.billCode}: ${problems.join(" | ")}',
        isSuspicious: true,
      ));
    }
  }

  /// Giữ lượt dùng cho mọi khuyến mãi trên hóa đơn; nếu 1 khuyến mãi vượt giới hạn thì
  /// hoàn tác những cái đã giữ và ném lỗi.
  Future<_PromoCommit> _reservePromotions(
    BillModel bill,
    String storeCode,
    void Function(String) onLate,
    List<String> problems,
  ) async {
    final out = _PromoCommit();
    final cs = CampaignService();
    try {
      for (final d in bill.discounts) {
        final code = d.promoCode?.trim().toUpperCase() ?? '';
        final promoId = d.promoId?.trim() ?? '';
        String? campaignId;
        String? voucherCode;

        if (code.isNotEmpty) {
          try {
            final lookup = await _root.child('stores/$storeCode/voucher_lookup/$code').get().timeout(_readTimeout);
            if (lookup.value is Map) {
              campaignId = (lookup.value as Map)['campaignId']?.toString();
              voucherCode = code;
            }
          } catch (_) {
            // Mất mạng: giả định là voucher của chương trình promoId, để transaction chạy nền
            if (promoId.isNotEmpty) {
              campaignId = promoId;
              voucherCode = code;
            }
            out.notes.add('Không tra được voucher $code lúc thanh toán (mất mạng)');
          }
        }
        if (campaignId == null && promoId.isNotEmpty) {
          try {
            final snap = await _root.child('stores/$storeCode/campaigns/$promoId').get().timeout(_readTimeout);
            if (snap.exists) campaignId = promoId;
          } catch (_) {
            out.notes.add('Không đọc được khuyến mãi $promoId lúc thanh toán (mất mạng)');
          }
        }

        if (campaignId != null && campaignId.isNotEmpty) {
          final r = await cs.reservePromotionUsage(
            campaignId: campaignId,
            discountMoney: d.amount,
            customerId: bill.customerId,
            voucherCode: voucherCode,
            staffNote: d.staffNote,
            billId: bill.id,
            username: bill.staffUsername,
            billCode: bill.billCode,
            tableName: bill.tableName,
            staffName: bill.staffFullName,
            storeCode: storeCode,
            timeout: _txnTimeout,
            onLateFailure: onLate,
          );
          out.campaigns.add(r);
          if (r.unverified) out.notes.add('Lượt dùng khuyến mãi $campaignId chưa được server xác nhận (đang đồng bộ)');
        } else if (promoId.isNotEmpty) {
          final ok = await _changeLegacyPromotionUsage(storeCode, promoId, 1, onLate: onLate);
          if (ok == false) {
            throw PromotionLimitExceededException('Khuyến mãi "${d.description}" đã hết lượt sử dụng');
          }
          if (ok == true) out.legacyIds.add(promoId);
        }
      }
    } catch (e) {
      final errors = await _rollbackPromotions(out, storeCode);
      problems.addAll(errors);
      if (errors.isNotEmpty) onLate('Hoàn tác khuyến mãi lỗi: ${errors.join("; ")}');
      rethrow;
    }
    return out;
  }

  Future<List<String>> _rollbackPromotions(_PromoCommit promo, String storeCode) async {
    final errors = <String>[];
    for (final r in promo.campaigns) {
      errors.addAll(await CampaignService().rollbackPromotionUsage(r, timeout: _txnTimeout));
    }
    for (final id in promo.legacyIds) {
      final ok = await _changeLegacyPromotionUsage(storeCode, id, -1);
      if (ok != true) errors.add('Hoàn tác lượt dùng khuyến mãi $id chưa xác nhận');
    }
    promo.campaigns.clear();
    promo.legacyIds.clear();
    return errors;
  }

  /// Tăng/giảm usageCount của khuyến mãi cũ (promotions/{id}) bằng transaction,
  /// kiểm tra maxUsage trong transaction khi tăng.
  /// true = đã ghi; false = vượt giới hạn; null = khuyến mãi không tồn tại hoặc chưa xác nhận (offline).
  Future<bool?> _changeLegacyPromotionUsage(String storeCode, String promoId, int delta, {void Function(String)? onLate}) async {
    final ref = _root.child('stores/$storeCode/promotions/$promoId');
    final fut = ref.runTransaction((Object? current) {
      // Cache có thể trống: ghi null để server trả về dữ liệu thật rồi chạy lại
      if (current == null) return Transaction.success(null);
      final m = Map<String, dynamic>.from(current as Map);
      final maxUsage = (m['maxUsage'] as num?)?.toInt() ?? 0;
      final next = PromotionUsageMath.applyLegacyUsage(m['usageCount'], delta: delta, maxUsage: maxUsage);
      if (next == null) return Transaction.abort();
      m['usageCount'] = next;
      return Transaction.success(m);
    });
    try {
      final res = await fut.timeout(_txnTimeout);
      if (!res.committed) return false;
      return res.snapshot.value == null ? null : true;
    } on TimeoutException {
      unawaited(fut.then((res) {
        if (!res.committed) onLate?.call('Khuyến mãi $promoId vượt giới hạn khi đồng bộ');
      }, onError: (Object e) {
        onLate?.call('Cập nhật lượt dùng khuyến mãi $promoId lỗi: $e');
      }));
      return null;
    }
  }

  Future<void> cancelActiveBill(
    TableModel table, {
    required String reason,
    required String staffUsername,
    required String staffFullName,
    required String staffRole,
  }) async {
    final closingBillId = table.currentBillId;
    _rememberClosedId(table.firebaseKey, closingBillId);
    try {
    final storeCode = _currentStoreCode;
    final items = table.currentItems;
    final totalAmount = items.fold(0, (sum, i) => sum + i.itemTotal);
    final billCode = (table.currentBillId != null && table.currentBillId!.startsWith('HD-'))
        ? table.currentBillId!
        : FormatUtils.billCode();
    final orderCode = table.currentOrderCode ?? FormatUtils.orderCode();
    final now = DateTime.now().millisecondsSinceEpoch;
    final cancelBillId = 'BILL_CANCELLED_$now';
    unawaited(cancelKitchenOrdersForTable(tableName: table.name, orderCode: table.currentOrderCode));
    final deleted = table.deletedItems;
    final deletedSummary = DeletedItemsLogic.summarize(deleted);
    final cancelLog = OrderActionLogModel(
      timestamp: now,
      staffUsername: staffUsername,
      staffFullName: staffFullName,
      action: 'CANCEL_BILL',
      details: '$staffFullName hủy hóa đơn bàn ${table.name}. Lý do: $reason',
    ).toMap();

    final billRecord = {
      'id': cancelBillId,
      'billCode': billCode,
      'orderCode': orderCode,
      'tableName': table.name,
      'zone': table.zone,
      'storeCode': storeCode,
      'storeName': await _resolveStoreName(storeCode),
      'totalAmount': totalAmount,
      'subTotal': totalAmount,
      'discountAmount': 0,
      'totalDiscount': 0,
      'finalAmount': 0,
      'status': 'CANCELLED',
      'cancellationReason': reason,
      'cancelReason': reason,
      'timestamp': now,
      'createdAt': table.openedAt ?? now,
      'closedAt': now,
      'cancelledAt': now,
      'staffUsername': staffUsername,
      'staffFullName': staffFullName,
      'orderStaff': staffFullName,
      'items': items.map((i) => i.toMap()).toList(),
      'itemsJson': jsonEncode(items.map((i) => i.toMap()).toList()),
      'actionLogs': [...table.actionLogs.map((l) => l.toMap()), cancelLog],
      'actionLogsJson': jsonEncode([...table.actionLogs.map((l) => l.toMap()), cancelLog]),
      if (table.hasCustomer) 'customerId': table.customerId,
      if (table.hasCustomer && table.customerName != null) 'customerName': table.customerName,
      if (table.hasCustomer && table.customerPhone != null) 'customerPhone': table.customerPhone,
      'deletedItems': deleted.map((e) => e.toMap()).toList(),
      'deletedItemsCount': deletedSummary.count,
      'deletedItemsAmount': deletedSummary.amount,
    };
    final cleared = _copyTable(table)..clearTable();

    await _commitWrite(
      _root.child('stores/$storeCode').update({
        'history/$cancelBillId': billRecord,
        'bills/$cancelBillId': billRecord,
        'tables/${table.firebaseKey}': cleared.toMap(),
      }),
      'hủy hóa đơn bàn ${table.name}',
    );
    _onBillsMutated?.call(storeCode);
    table.clearTable();
    _rememberClosed(cleared);
    _tryRemoveInactiveSplitTable(cleared);

    await _safeLog(AuditLogModel(
      timestamp: now,
      username: staffUsername,
      userFullName: staffFullName,
      userRole: staffRole,
      action: 'CANCEL_BILL',
      targetType: 'TABLE',
      targetId: table.name,
      details: 'Hủy hóa đơn $billCode (Mã đơn: $orderCode) bàn ${table.name} (${items.length} món, ${FormatUtils.vnd(totalAmount)}). Lý do: $reason',
      isSuspicious: true,
    ));
    } catch (e) {
      _forgetClosedId(table.firebaseKey, closingBillId);
      rethrow;
    }
  }

  Future<void> cancelPaidBill({
    required BillModel bill,
    required String reason,
    required String staffUsername,
    required String staffFullName,
    required String staffRole,
  }) async {
    final role = staffRole.toUpperCase();
    final isStaff = role == 'ROLE_STAFF' || role == 'STAFF' || role == 'CASHIER' || role == 'WAITER';
    final auth = AuthService();
    final hasCancelBill = auth.isRootOwner || auth.isOwner || auth.can(AppPermissions.cancelBill);
    if (isStaff && !hasCancelBill) {
      throw StateError('Tài khoản nhân viên không có quyền hủy hóa đơn đã thanh toán.');
    }

    final storeCode = _currentStoreCode;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cancelLog = OrderActionLogModel(
      timestamp: now,
      staffUsername: staffUsername,
      staffFullName: staffFullName,
      action: 'CANCEL_BILL',
      details: '$staffFullName hủy hóa đơn ${bill.billCode}. Lý do: $reason',
    );
    final previousStatus = bill.status;
    final previousLogs = bill.actionLogs;
    bill.status = 'CANCELLED';
    bill.actionLogs = [...bill.actionLogs, cancelLog];

    final record = BillRecordBuilder.build(
      bill,
      storeCode: storeCode,
      storeName: await _resolveStoreName(storeCode),
      extra: {
        'cancelReason': reason,
        'cancellationReason': reason,
        'cancelledAt': now,
        'cancelledBy': staffFullName,
      },
    );
    try {
      await _commitWrite(
        _root.child('stores/$storeCode').update({
          'bills/${bill.id}': record,
          'history/${bill.id}': record,
        }),
        'hủy hóa đơn ${bill.billCode}',
      );
      _onBillsMutated?.call(storeCode);
    } catch (_) {
      bill.status = previousStatus;
      bill.actionLogs = previousLogs;
      rethrow;
    }

    // Chỉ hóa đơn ĐANG đã thanh toán mới trừ ca (hủy lại hóa đơn đã hủy không trừ lần 2)
    String shiftNote = '';
    if (previousStatus == 'PAID' && _onReverseBillShift != null) {
      shiftNote = await _onReverseBillShift(bill).catchError((Object e) => 'lỗi trừ ca: $e');
    }

    await _safeLog(AuditLogModel(
      timestamp: now,
      username: staffUsername,
      userFullName: staffFullName,
      userRole: staffRole,
      action: 'CANCEL_BILL',
      targetType: 'BILL',
      targetId: bill.billCode,
      details: 'Hủy hóa đơn ${bill.billCode} (Mã đơn: ${bill.orderCode ?? bill.billCode}) bàn ${bill.tableName} (${FormatUtils.vnd(bill.finalAmount)}). Lý do: $reason'
          '${shiftNote.isNotEmpty ? '. Ca két: $shiftNote' : ''}',
      isSuspicious: true,
    ));
  }

  Future<void> deleteBill({
    required BillModel bill,
    required String reason,
    required String staffUsername,
    required String staffFullName,
    required String staffRole,
  }) async {
    final role = staffRole.toUpperCase();
    final isStaff = role == 'ROLE_STAFF' || role == 'STAFF' || role == 'CASHIER' || role == 'WAITER';
    final auth = AuthService();
    final hasCancelBill = auth.isRootOwner || auth.isOwner || auth.can(AppPermissions.cancelBill);
    if (isStaff && !hasCancelBill) {
      throw StateError('Tài khoản nhân viên không có quyền xóa hóa đơn đã thanh toán.');
    }

    final now = DateTime.now().millisecondsSinceEpoch;

    await _commitWrite(
      _root.child('stores/$_currentStoreCode').update({
        'bills/${bill.id}': null,
        'history/${bill.id}': null,
      }),
      'xóa hóa đơn ${bill.billCode}',
    );
    _onBillsMutated?.call(_currentStoreCode);

    String shiftNote = '';
    if (bill.status == 'PAID' && _onReverseBillShift != null) {
      shiftNote = await _onReverseBillShift(bill).catchError((Object e) => 'lỗi trừ ca: $e');
    }

    await _safeLog(AuditLogModel(
      timestamp: now,
      username: staffUsername,
      userFullName: staffFullName,
      userRole: staffRole,
      action: 'DELETE_BILL',
      targetType: 'BILL',
      targetId: bill.billCode,
      details: 'Xóa vĩnh viễn hóa đơn ${bill.billCode} (Mã đơn: ${bill.orderCode ?? bill.billCode}) bàn ${bill.tableName} (${FormatUtils.vnd(bill.finalAmount)}). Lý do: $reason'
          '${shiftNote.isNotEmpty ? '. Ca két: $shiftNote' : ''}',
      isSuspicious: true,
    ));
  }

  // ==================== PROMOTIONS ====================
  Stream<List<PromotionModel>> promotionsStream() {
    return promotionsRef.onValue.map<List<PromotionModel>>((event) {
      if (!event.snapshot.exists || event.snapshot.value == null) return <PromotionModel>[];
      final map = Map<dynamic, dynamic>.from(event.snapshot.value as Map);
      return map.entries
          .map((e) => PromotionModel.fromMap(Map<dynamic, dynamic>.from(e.value), e.key.toString()))
          .toList();
    }).handleError((_) => <PromotionModel>[]);
  }

  Future<List<PromotionModel>> getPromotions() async {
    try {
      final snap = await promotionsRef.get().timeout(const Duration(seconds: 2));
      if (!snap.exists || snap.value == null) return [];
      final map = Map<dynamic, dynamic>.from(snap.value as Map);
      return map.entries
          .map((e) => PromotionModel.fromMap(Map<dynamic, dynamic>.from(e.value), e.key.toString()))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> savePromotion(PromotionModel promo) async {
    await promotionsRef.child(promo.id).set(promo.toMap());
  }

  Future<void> deletePromotion(String promoId) async {
    await promotionsRef.child(promoId).remove();
  }

  /// Tăng lượt dùng khuyến mãi (transaction, kiểm tra maxUsage).
  /// true = đã tăng; false = đã hết lượt; null = không tồn tại / chưa xác nhận (offline).
  Future<bool?> incrementPromotionUsage(String promoId) =>
      _changeLegacyPromotionUsage(_currentStoreCode, promoId, 1);

  // ==================== PRODUCTS & CATEGORIES ====================
  // Cache danh sách món theo chi nhánh trong bộ nhớ (cập nhật từ stream/get, dùng lại khi gửi bếp)
  final Map<String, List<ProductModel>> _productsCache = {};

  String _resolveStoreCode(String? storeCode) =>
      (storeCode != null && storeCode.trim().isNotEmpty)
          ? storeCode.trim().toUpperCase()
          : _currentStoreCode;

  List<ProductModel> cachedProducts({String? storeCode}) =>
      _productsCache[_resolveStoreCode(storeCode)] ?? const <ProductModel>[];

  void clearProductsCache() {
    _productsCache.clear();
    _splitTableFirstEmptyAt.clear();
    _splitRemovalInFlight.clear();
  }

  DatabaseReference getProductsRef([String? storeCode]) {
    final sc = _resolveStoreCode(storeCode);
    return _root.child('stores').child(sc).child('products');
  }

  DatabaseReference getCategoriesRef([String? storeCode]) {
    final sc = _resolveStoreCode(storeCode);
    return _root.child('stores').child(sc).child('categories');
  }

  Stream<List<ProductModel>> productsStream({String? storeCode}) {
    final sc = _resolveStoreCode(storeCode);
    final ref = getProductsRef(sc);
    return ref.onValue.map<List<ProductModel>>((event) {
      if (event.snapshot.exists && event.snapshot.value != null) {
        final list = _parseList<ProductModel>(event.snapshot.value, (k, v) => ProductModel.fromMap(v, k.toString()))
          ..sort((a, b) => a.name.compareTo(b.name));
        _productsCache[sc] = list;
        return list;
      }
      _productsCache[sc] = const <ProductModel>[];
      return <ProductModel>[];
    }).handleError((_) => <ProductModel>[]);
  }

  Future<List<ProductModel>> getProducts({String? storeCode}) async {
    final sc = _resolveStoreCode(storeCode);
    try {
      final ref = getProductsRef(sc);
      final snap = await ref.get().timeout(const Duration(seconds: 3));
      if (snap.exists && snap.value != null) {
        final list = _parseList<ProductModel>(snap.value, (k, v) => ProductModel.fromMap(v, k.toString()))
          ..sort((a, b) => a.name.compareTo(b.name));
        _productsCache[sc] = list;
        return list;
      }
      _productsCache[sc] = const <ProductModel>[];
      return <ProductModel>[];
    } catch (_) {
      return <ProductModel>[];
    }
  }

  Future<void> saveProduct(ProductModel product, {String? storeCode}) async {
    final ref = getProductsRef(storeCode);
    // Sửa món đã có: ghi đúng nút cũ (món sao chép từ cửa hàng khác / tạo trên web có khóa khác tên món),
    // nếu không sẽ sinh thêm 1 món trùng. Món mới: khóa theo tên món.
    final existingKey = product.dbKey?.trim() ?? '';
    final key = existingKey.isNotEmpty ? existingKey : product.name.replaceAll(RegExp(r'[.#$\[\]]'), '_');
    // Mỗi món phải có id SỐ riêng: món thiếu id bị coi là productId 0 dùng chung → tra nhầm món ở combo,
    // phiếu bếp, báo cáo... Món mới / món cũ chưa có id: cấp id = lớn nhất trong chi nhánh + 1.
    var toSave = product;
    if (product.id <= 0) {
      final snap = await ref.get();
      toSave = product.copyWith(id: nextProductId(snap.value));
    }
    await ref.child(key).set(toSave.toMap());
  }

  /// Id số kế tiếp cho món của chi nhánh: lớn nhất (trường id hoặc khóa số) + 1. Khớp nextProductId (web).
  static int nextProductId(Object? rawProducts) {
    int? posInt(Object? v) {
      final n = v is num ? v.toInt() : int.tryParse(v?.toString().trim() ?? '');
      return n != null && n > 0 ? n : null;
    }
    var max = 0;
    if (rawProducts is Map) {
      for (final e in rawProducts.entries) {
        final v = e.value;
        for (final n in [if (v is Map) posInt(v['id']), posInt(e.key)]) {
          if (n != null && n > max) max = n;
        }
      }
    }
    return max + 1;
  }

  /// Báo hết / bật lại món: chỉ ghi isAvailable + soldOutAt/By/Until (rules cho bếp & nhân viên đúng các trường này).
  Future<void> updateProductAvailability(ProductModel product, Map<String, Object?> patch, {String? storeCode}) async {
    final key = product.dbKey ?? product.name.replaceAll(RegExp(r'[.#$\[\]]'), '_');
    await getProductsRef(storeCode).child(key).update(patch);
  }

  Future<void> deleteProduct(ProductModel product, {String? storeCode}) async {
    final ref = getProductsRef(storeCode);
    final key = product.name.replaceAll(RegExp(r'[.#$\[\]]'), '_');
    await ref.child(key).remove();
  }

  Stream<List<CategoryModel>> categoriesStream({String? storeCode}) {
    final ref = getCategoriesRef(storeCode);
    return ref.onValue.map<List<CategoryModel>>((event) {
      if (event.snapshot.exists && event.snapshot.value != null) {
        return _parseList<CategoryModel>(event.snapshot.value, (k, v) => CategoryModel.fromMap(v, k.toString()))
          ..sort(compareCategories);
      }
      return <CategoryModel>[];
    }).handleError((_) => <CategoryModel>[]);
  }

  Future<List<CategoryModel>> getCategories({String? storeCode}) async {
    try {
      final ref = getCategoriesRef(storeCode);
      final snap = await ref.get().timeout(const Duration(seconds: 3));
      if (snap.exists && snap.value != null) {
        return _parseList<CategoryModel>(snap.value, (k, v) => CategoryModel.fromMap(v, k.toString()))
          ..sort(compareCategories);
      }
      return <CategoryModel>[];
    } catch (_) {
      return <CategoryModel>[];
    }
  }

  /// Lưu thứ tự danh mục (một lần ghi); chỉ ghi `order`, không đụng các trường khác
  Future<void> setCategoryOrder(List<String> orderedNames, {String? storeCode}) async {
    final ref = getCategoriesRef(storeCode);
    final updates = <String, Object?>{};
    for (var i = 0; i < orderedNames.length; i++) {
      updates['${orderedNames[i]}/name'] = orderedNames[i];
      updates['${orderedNames[i]}/order'] = i;
    }
    await ref.update(updates);
  }

  Future<void> saveCategory(CategoryModel category, {String? storeCode}) async {
    final ref = getCategoriesRef(storeCode);
    await ref.child(category.name).set(category.toMap());
  }

  Future<void> deleteCategory(CategoryModel category, {String? storeCode}) async {
    final ref = getCategoriesRef(storeCode);
    await ref.child(category.name).remove();
  }

  // ==================== PRODUCT NOTES (GHI CHÚ MẪU) ====================
  DatabaseReference getProductNotesRef([String? storeCode]) {
    final sc = (storeCode != null && storeCode.trim().isNotEmpty)
        ? storeCode.trim().toUpperCase()
        : _currentStoreCode;
    return _root.child('stores').child(sc).child('product_notes');
  }

  Stream<List<Map<String, dynamic>>> productNotesStream({String? storeCode}) {
    final ref = getProductNotesRef(storeCode);
    return ref.onValue.map<List<Map<String, dynamic>>>((event) {
      if (event.snapshot.exists && event.snapshot.value != null) {
        final val = event.snapshot.value;
        if (val is Map) {
          final list = <Map<String, dynamic>>[];
          val.forEach((k, v) {
            if (v is Map) {
              list.add({'id': k.toString(), ...Map<String, dynamic>.from(v)});
            } else if (v is String) {
              list.add({'id': k.toString(), 'text': v});
            }
          });
          return list;
        }
      }
      return <Map<String, dynamic>>[];
    }).handleError((_) => <Map<String, dynamic>>[]);
  }

  Future<void> saveProductNote(String noteId, Map<String, dynamic> data, {String? storeCode}) async {
    final ref = getProductNotesRef(storeCode);
    await ref.child(noteId).set(data);
  }

  Future<void> deleteProductNote(String noteId, {String? storeCode}) async {
    final ref = getProductNotesRef(storeCode);
    await ref.child(noteId).remove();
  }

  // ==================== DANH MỤC NOTE & TOPPING (note_groups / topping_groups) ====================
  String _sc(String? storeCode) => (storeCode != null && storeCode.trim().isNotEmpty)
      ? storeCode.trim().toUpperCase()
      : _currentStoreCode;

  /// Luồng toàn bộ danh mục note + topping của chi nhánh (gộp hai node)
  Stream<ItemCatalog> itemCatalogStream({String? storeCode}) {
    final sc = _sc(storeCode);
    final noteRef = _root.child('stores').child(sc).child('note_groups');
    final topRef = _root.child('stores').child(sc).child('topping_groups');
    late StreamController<ItemCatalog> ctrl;
    StreamSubscription<DatabaseEvent>? a;
    StreamSubscription<DatabaseEvent>? b;
    var notes = <NoteGroup>[];
    var tops = <ToppingGroup>[];
    void emit() {
      if (!ctrl.isClosed) ctrl.add(ItemCatalog(noteGroups: notes, toppingGroups: tops));
    }

    int byOrder(int so1, String n1, int so2, String n2) => so1 != so2 ? so1.compareTo(so2) : n1.compareTo(n2);
    ctrl = StreamController<ItemCatalog>(
      onListen: () {
        a = noteRef.onValue.listen((e) {
          final v = e.snapshot.value;
          notes = v is Map ? (v.entries.map((x) => NoteGroup.fromMap(x.key.toString(), x.value)).toList()
            ..sort((x, y) => byOrder(x.sortOrder, x.name, y.sortOrder, y.name))) : <NoteGroup>[];
          emit();
        }, onError: (_) {});
        b = topRef.onValue.listen((e) {
          final v = e.snapshot.value;
          tops = v is Map ? (v.entries.map((x) => ToppingGroup.fromMap(x.key.toString(), x.value)).toList()
            ..sort((x, y) => byOrder(x.sortOrder, x.name, y.sortOrder, y.name))) : <ToppingGroup>[];
          emit();
        }, onError: (_) {});
      },
      onCancel: () async {
        await a?.cancel();
        await b?.cancel();
      },
    );
    return ctrl.stream;
  }

  Future<void> saveNoteGroup(NoteGroup g, {String? storeCode}) =>
      _root.child('stores').child(_sc(storeCode)).child('note_groups').child(g.id).set(g.toMap());

  Future<void> deleteNoteGroup(String id, {String? storeCode}) =>
      _root.child('stores').child(_sc(storeCode)).child('note_groups').child(id).remove();

  Future<void> saveToppingGroup(ToppingGroup g, {String? storeCode}) =>
      _root.child('stores').child(_sc(storeCode)).child('topping_groups').child(g.id).set(g.toMap());

  Future<void> deleteToppingGroup(String id, {String? storeCode}) =>
      _root.child('stores').child(_sc(storeCode)).child('topping_groups').child(id).remove();

  /// Ghi nhiều đường dẫn (tương đối theo stores/{s}) trong một lần — dùng cho "Nhập từ cấu hình cũ"
  Future<void> updateStorePaths(Map<String, Object?> updates, {String? storeCode}) =>
      _root.child('stores').child(_sc(storeCode)).update(updates);

  /// Đọc một lần dữ liệu thô để dựng kế hoạch nhập từ cấu hình cũ
  Future<Map<String, dynamic>> loadLegacyNoteConfig({String? storeCode}) async {
    final sc = _sc(storeCode);
    final names = ['products', 'categories', 'product_notes', 'note_groups', 'topping_groups'];
    final snaps = await Future.wait(names.map((n) => _root.child('stores/$sc/$n').get()));
    return {for (var i = 0; i < names.length; i++) names[i]: snaps[i].value};
  }

  /// Đọc thô thực đơn một chi nhánh (món, nhóm, ghi chú mẫu) để dựng kế hoạch sao chép.
  Future<MenuSnapshot> loadMenuSnapshot(String storeCode) async {
    final sc = storeCode.trim().toUpperCase();
    final snaps = await Future.wait([
      _root.child('stores/$sc/products').get(),
      _root.child('stores/$sc/categories').get(),
      _root.child('stores/$sc/product_notes').get(),
      _root.child('stores/$sc/note_groups').get(),
      _root.child('stores/$sc/topping_groups').get(),
    ]);
    return MenuSnapshot(
      products: MenuCopy.toRecord(snaps[0].value),
      categories: MenuCopy.toRecord(snaps[1].value),
      notes: MenuCopy.toRecord(snaps[2].value),
      noteGroups: MenuCopy.toRecord(snaps[3].value),
      toppingGroups: MenuCopy.toRecord(snaps[4].value),
    );
  }

  /// Dựng kế hoạch (xem trước) sao chép từ [source] sang chi nhánh đích — chưa ghi gì.
  Future<CopyPlan> planMenuCopy({
    required MenuSnapshot source,
    required String toStoreCode,
    CopySelection selection = CopySelection.everything,
    CopyOptions options = const CopyOptions(),
  }) async {
    final target = await loadMenuSnapshot(toStoreCode);
    return MenuCopy.buildPlan(source: source, target: target, selection: selection, options: options);
  }

  /// Ghi kế hoạch bằng update() đa đường dẫn theo lô <= 400 đường dẫn, rồi ghi nhật ký COPY_MENU
  /// cho chi nhánh đích. KHÔNG xóa gì ở đích. Ném lỗi nếu một lô thất bại (nhật ký ghi nhận "chưa hoàn tất").
  Future<void> applyMenuCopyPlan({
    required String fromStoreCode,
    required String toStoreCode,
    required CopyPlan plan,
    String username = '',
    String fullName = '',
    String role = '',
    void Function(int done, int total)? onProgress,
  }) async {
    final to = toStoreCode.trim().toUpperCase();
    final from = fromStoreCode.trim().toUpperCase();
    final chunks = MenuCopy.chunkUpdates(plan.updates);
    var done = 0;
    Future<void> audit(bool failed) async {
      try {
        final now = DateTime.now().millisecondsSinceEpoch;
        await _root.child('stores/$to/audit_logs/LOG_${now}_${now % 9973}').set(MenuCopy.auditEntry(
              sourceStore: from,
              targetStore: to,
              created: failed ? 0 : plan.created + plan.duplicated,
              overwritten: failed ? 0 : plan.overwritten,
              skipped: plan.skipped,
              username: username,
              fullName: fullName,
              role: role,
              now: now,
              failed: failed,
            ));
      } catch (_) {}
    }

    try {
      for (final part in chunks) {
        await _root.child('stores/$to').update(part);
        done++;
        onProgress?.call(done, chunks.length);
      }
    } catch (e) {
      await audit(true);
      throw Exception('Sao chép sang $to lỗi ở lô $done/${chunks.length}: $e');
    }
    await audit(false);
  }

  /// Giữ chữ ký cũ: sao chép món (và nhóm) từ [fromStoreCode] sang [toStoreCode], ghi đè món trùng tên.
  /// Trả về số món đã tạo/ghi đè. Mã món ở đích được cấp không trùng (xem [MenuCopy]).
  Future<int> copyMenuBetweenStores({
    required String fromStoreCode,
    required String toStoreCode,
    List<String>? selectedCategories,
  }) async {
    final source = await loadMenuSnapshot(fromStoreCode);
    final plan = await planMenuCopy(
      source: source,
      toStoreCode: toStoreCode,
      selection: selectedCategories == null ? CopySelection.everything : CopySelection(categories: selectedCategories),
      options: const CopyOptions(conflict: ConflictPolicy.overwrite, copyNotes: false),
    );
    if (selectedCategories != null && selectedCategories.isEmpty) return 0;
    await applyMenuCopyPlan(fromStoreCode: fromStoreCode, toStoreCode: toStoreCode, plan: plan);
    return plan.copiedCount;
  }

  Future<void> clearStoreMenu(String storeCode) async {
    await getProductsRef(storeCode).remove();
    await getCategoriesRef(storeCode).remove();
  }

  Stream<List<ZoneModel>> zonesStream() {
    return zonesRef.onValue.map<List<ZoneModel>>((event) {
      if (event.snapshot.exists && event.snapshot.value != null) {
        final list = _parseList<ZoneModel>(event.snapshot.value, (k, v) => ZoneModel.fromMap(v is Map ? v : {'name': k}));
        if (list.isNotEmpty) return list;
      }
      return SeedData.defaultZones;
    }).handleError((_) => SeedData.defaultZones);
  }

  // ---- Thiết lập khu vực: lập kế hoạch ở core/domain/zone_plan.dart, ghi MỘT update kèm nhật ký ----

  /// Bàn thô (giữ mọi trường) của chi nhánh hiện tại
  Future<List<ZoneTableRecord>> _rawTableRecords() async {
    final raw = (await tablesRef.get()).value;
    if (raw is! Map) return <ZoneTableRecord>[];
    return [
      for (final e in raw.entries)
        if (e.value is Map) ZoneTableRecord(e.key.toString(), Map<String, dynamic>.from(e.value as Map)),
    ];
  }

  /// Khu đã khai báo (node zones) gộp với khu đang có bàn
  Future<List<String>> _declaredZoneNames(List<ZoneTableRecord> tables) async {
    final raw = (await zonesRef.get()).value;
    final names = <String>{};
    if (raw is Map) {
      for (final e in raw.entries) {
        final v = e.value;
        final n = (v is Map ? (v['name'] ?? e.key) : e.key).toString().trim();
        if (n.isNotEmpty) names.add(n);
      }
    }
    for (final t in tables) {
      final z = (t.value['zone'] ?? '').toString().trim();
      if (z.isNotEmpty) names.add(z);
    }
    return names.toList();
  }

  /// Ghi kế hoạch + một bản ghi nhật ký trong cùng một update (chi nhánh = node cha của zones)
  Future<void> _applyZonePlan(
    ZonePlan plan, {
    required String action,
    required String targetType,
    required String targetId,
    required String details,
    required ZoneAuditActor actor,
  }) async {
    final store = zonesRef.parent ?? _root.child('stores').child(_currentStoreCode);
    final now = DateTime.now().millisecondsSinceEpoch;
    await store.update({
      ...plan.updates,
      'audit_logs/log_${now}_zone_${now % 99991}': zoneAuditEntry(
        action: action,
        targetType: targetType,
        targetId: targetId,
        details: details,
        actor: actor,
        storeCode: _currentStoreCode,
        now: now,
      ),
    });
  }

  Future<ZonePlan> createZone({
    required String name,
    required String prefix,
    required int count,
    required ZoneAuditActor actor,
  }) async {
    final tables = await _rawTableRecords();
    final plan = planZoneCreate(
      zoneName: name,
      prefix: prefix,
      count: count,
      declaredZones: await _declaredZoneNames(tables),
      tables: tables,
    );
    if (plan.isOk) {
      final zone = name.trim();
      await _applyZonePlan(plan,
          action: 'ZONE_SAVE',
          targetType: 'ZONE',
          targetId: zone,
          details: 'Thêm khu vực "$zone" kèm ${plan.affected} bàn qua App',
          actor: actor);
    }
    return plan;
  }

  Future<ZonePlan> renameZone({
    required String oldName,
    required String newName,
    required ZoneAuditActor actor,
  }) async {
    final tables = await _rawTableRecords();
    final plan = planZoneRename(
      oldName: oldName,
      newName: newName,
      declaredZones: await _declaredZoneNames(tables),
      tables: tables,
    );
    if (plan.isOk) {
      await _applyZonePlan(plan,
          action: 'ZONE_RENAME',
          targetType: 'ZONE',
          targetId: oldName.trim(),
          details: 'Đổi tên khu vực "${oldName.trim()}" thành "${newName.trim()}" qua App',
          actor: actor);
    }
    return plan;
  }

  Future<ZonePlan> addTablesToZone({
    required String zone,
    required String prefix,
    required int count,
    required ZoneAuditActor actor,
  }) async {
    final tables = await _rawTableRecords();
    final plan = planAddTables(
      zoneName: zone,
      prefix: prefix,
      count: count,
      declaredZones: await _declaredZoneNames(tables),
      tables: tables,
    );
    if (plan.isOk) {
      await _applyZonePlan(plan,
          action: 'TABLE_ADD',
          targetType: 'TABLE',
          targetId: zone.trim(),
          details: 'Thêm ${plan.affected} bàn vào khu vực "${zone.trim()}" qua App',
          actor: actor);
    }
    return plan;
  }

  /// Ghim / bỏ ghim khu (chỉ ghi cờ pinned, không đụng tên khu và bàn)
  Future<void> setZonePinned(String zone, bool pinned) async {
    await zonesRef.child(zone.trim()).update({'name': zone.trim(), 'pinned': pinned ? true : null});
  }

  /// Lưu thứ tự bàn trong một khu (chỉ ghi tableOrder, không đụng node bàn đang có khách)
  Future<void> setZoneTableOrder(String zone, List<String> orderedTableNames) async {
    final z = zone.trim();
    await zonesRef.child(z).update({'name': z, 'tableOrder': orderedTableNames});
  }

  /// Lưu thứ tự khu theo danh sách tên đã sắp xếp (một lần ghi)
  Future<void> setZoneOrder(List<String> orderedNames) async {
    final updates = <String, Object?>{};
    for (var i = 0; i < orderedNames.length; i++) {
      final z = orderedNames[i].trim();
      updates['$z/name'] = z;
      updates['$z/order'] = i;
    }
    await zonesRef.update(updates);
  }

  Future<ZonePlan> deleteZone({required String zone, required ZoneAuditActor actor}) async {
    final tables = await _rawTableRecords();
    final plan = planZoneDelete(zoneName: zone, tables: tables);
    if (plan.isOk) {
      await _applyZonePlan(plan,
          action: 'ZONE_DELETE',
          targetType: 'ZONE',
          targetId: zone.trim(),
          details: 'Xóa khu vực "${zone.trim()}" qua App',
          actor: actor);
    }
    return plan;
  }

  Future<ZonePlan> deleteTableByName({
    required String zone,
    required String tableName,
    required ZoneAuditActor actor,
  }) async {
    final tables = await _rawTableRecords();
    final plan = planDeleteTable(zoneName: zone, tableName: tableName, tables: tables);
    if (plan.isOk) {
      await _applyZonePlan(plan,
          action: 'TABLE_DELETE',
          targetType: 'TABLE',
          targetId: '${zone.trim()}_${tableName.trim()}',
          details: 'Xóa bàn "${tableName.trim()}" khỏi khu vực "${zone.trim()}" qua App',
          actor: actor);
    }
    return plan;
  }

  Future<ZonePlan> dedupeTables({required ZoneAuditActor actor}) async {
    final tables = await _rawTableRecords();
    final plan = planDedupeTables(tables);
    if (plan.isOk) {
      await _applyZonePlan(plan,
          action: 'TABLE_DEDUPE',
          targetType: 'TABLE',
          targetId: 'all',
          details: 'Dọn ${plan.affected} bàn trùng qua App',
          actor: actor);
    }
    return plan;
  }

  // ==================== KITCHEN ORDERS & ONLINE ORDERS ====================
  static const int _kitchenLiveWindowMs = 24 * 3600 * 1000;
  static const int _onlineLiveWindowMs = 7 * 24 * 3600 * 1000;

  Stream<List<KitchenOrderModel>> kitchenOrdersStream() {
    final sinceMs = (DateTime.now().millisecondsSinceEpoch - _kitchenLiveWindowMs).toDouble();
    return kitchenOrdersRef.orderByChild('timestamp').startAt(sinceMs).onValue.map<List<KitchenOrderModel>>((event) {
      if (!event.snapshot.exists || event.snapshot.value == null) return <KitchenOrderModel>[];
      final map = Map<dynamic, dynamic>.from(event.snapshot.value as Map);
      return map.entries
          .map((e) => KitchenOrderModel.fromMap(Map<dynamic, dynamic>.from(e.value), key: e.key.toString()))
          .where((o) => !o.isDone)
          .toList()
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    }).handleError((_) => <KitchenOrderModel>[]);
  }

  /// Gửi phiếu bếp. Lỗi thật được ném ra ([DataWriteException]); mất mạng thì phiếu được
  /// giữ cục bộ và tự đồng bộ.
  Future<void> sendKitchenOrder(KitchenOrderModel order) async {
    final key = kitchenOrdersRef.push().key ?? DateTime.now().millisecondsSinceEpoch.toString();
    await _commitWrite(kitchenOrdersRef.child(key).set(order.toMap()), 'phiếu bếp bàn ${order.tableName}');
  }

  /// Tạo payload món gửi bếp, gắn `kitchenGroup` từ danh mục có sẵn trên món hoặc danh sách món trong bộ nhớ.
  static List<Map<String, dynamic>> buildKitchenItemsPayload(
    List<OrderItemModel> unsent,
    List<ProductModel> products,
  ) {
    // Món tạo từ web có id = 0 (dùng chung productId 0) → chỉ tin id > 0, còn lại tra theo tên món
    final categoryById = <int, String>{
      for (final p in products)
        if (p.id > 0) p.id: p.category,
    };
    final categoryByName = <String, String>{
      for (final p in products) p.name.trim().toLowerCase(): p.category,
    };
    return unsent.map((e) {
      final m = e.toMap();
      final cat = categoryByName[e.name.trim().toLowerCase()] ?? categoryById[e.productId];
      if (cat != null && cat.trim().isNotEmpty) {
        m['kitchenGroup'] = kitchenGroupOfCategory(cat);
      }
      return m;
    }).toList();
  }

  Future<void> sendOrderToKitchen({
    required TableModel table,
    required List<OrderItemModel> items,
    String? note,
    String? orderedBy,
    String? orderedByName,
    List<ProductModel>? products,
  }) async {
    final unsent = items.where((i) => !i.isSentKitchen).toList();
    if (unsent.isEmpty) return;

    final currentUser = AuthService().currentUser;
    final staffUser = orderedBy ?? currentUser?.username;
    final staffName = orderedByName ?? currentUser?.fullName;

    // Dùng danh sách món đã nạp trong bộ nhớ (tránh tải toàn bộ node products kèm ảnh mỗi lần gửi bếp).
    final prods = (products != null && products.isNotEmpty)
        ? products
        : (_productsCache[_resolveStoreCode(null)] ?? const <ProductModel>[]);
    final kitchenItems = buildKitchenItemsPayload(unsent, prods);

    final kitchenOrder = KitchenOrderModel(
      tableName: table.name,
      orderCode: table.currentOrderCode,
      billCode: table.currentBillId,
      itemsJson: jsonEncode(kitchenItems),
      timestamp: DateTime.now().millisecondsSinceEpoch,
      note: note,
      orderedBy: staffUser,
      orderedByName: staffName,
    );

    await sendKitchenOrder(kitchenOrder);

    final updatedItems = items.map((i) => i.copyWith(isSentKitchen: true)).toList();
    table.currentOrderJson = jsonEncode(updatedItems.map((e) => e.toMap()).toList());
    table.inUse = true;
    await saveTable(table);
  }

  static String _kitchenItemKey(Map m) {
    final tops = (m['selectedToppings'] is List ? (m['selectedToppings'] as List).map((e) => e.toString()).toList() : <String>[])..sort();
    // Có tên món: món tạo từ web / sao chép dùng chung productId 0
    return '${m['productId']}|${(m['name'] ?? '').toString().trim().toLowerCase()}|${m['selectedSize'] ?? ''}|${m['selectedSugar'] ?? ''}|${m['selectedIce'] ?? ''}|${tops.join(',')}';
  }

  /// Báo bếp HUỶ [removeQty] phần của [line] (món đã gửi bếp bị xóa/giảm). Tìm các phiếu bếp CHƯA XONG của bàn
  /// (khớp mã đặt món nếu có), ghi `cancelledQty` vào món tương ứng để màn bếp hiện "ĐÃ HUỶ". Không ném lỗi:
  /// việc xóa món ở bàn không được hỏng vì không báo được bếp.
  Future<void> cancelKitchenItems({
    required String tableName,
    String? orderCode,
    required OrderItemModel line,
    required int removeQty,
  }) async {
    if (removeQty <= 0) return;
    try {
      final sinceMs = (DateTime.now().millisecondsSinceEpoch - _kitchenLiveWindowMs).toDouble();
      final snap = await queryOnce(kitchenOrdersRef.orderByChild('timestamp').startAt(sinceMs), timeout: const Duration(seconds: 4));
      if (!snap.exists || snap.value is! Map) return;
      final want = _kitchenItemKey(line.toMap());
      var left = removeQty;
      final entries = (snap.value as Map).entries
          .where((e) => e.value is Map)
          .map((e) => (key: e.key.toString(), map: Map<dynamic, dynamic>.from(e.value as Map)))
          .where((e) => e.map['isDone'] != true && e.map['tableName']?.toString() == tableName)
          .where((e) => orderCode == null || orderCode.isEmpty || e.map['orderCode']?.toString() == orderCode)
          .toList()
        ..sort((a, b) => ((b.map['timestamp'] as num?) ?? 0).compareTo((a.map['timestamp'] as num?) ?? 0));
      final updates = <String, Object?>{};
      for (final e in entries) {
        if (left <= 0) break;
        final List items;
        try {
          items = jsonDecode(e.map['itemsJson']?.toString() ?? '[]') as List;
        } catch (_) {
          continue;
        }
        var changed = false;
        for (final raw in items) {
          if (left <= 0) break;
          if (raw is! Map || _kitchenItemKey(raw) != want) continue;
          final qty = (raw['quantity'] as num?)?.toInt() ?? 1;
          final cancelled = (raw['cancelledQty'] as num?)?.toInt() ?? 0;
          final take = (qty - cancelled).clamp(0, left);
          if (take <= 0) continue;
          raw['cancelledQty'] = cancelled + take;
          left -= take;
          changed = true;
        }
        if (changed) {
          updates['${e.key}/itemsJson'] = jsonEncode(items);
          updates['${e.key}/cancelledAt'] = DateTime.now().millisecondsSinceEpoch;
        }
      }
      if (updates.isNotEmpty) await kitchenOrdersRef.update(updates);
    } catch (e) {
      debugPrint('[OrderRepository] Không báo huỷ món cho bếp: $e');
    }
  }

  /// Hủy cả hóa đơn / dọn bàn: huỷ toàn bộ món của các phiếu bếp chưa xong của bàn
  Future<void> cancelKitchenOrdersForTable({required String tableName, String? orderCode}) async {
    try {
      final sinceMs = (DateTime.now().millisecondsSinceEpoch - _kitchenLiveWindowMs).toDouble();
      final snap = await queryOnce(kitchenOrdersRef.orderByChild('timestamp').startAt(sinceMs), timeout: const Duration(seconds: 4));
      if (!snap.exists || snap.value is! Map) return;
      final updates = <String, Object?>{};
      for (final e in (snap.value as Map).entries) {
        final v = e.value;
        if (v is! Map || v['isDone'] == true || v['tableName']?.toString() != tableName) continue;
        if (orderCode != null && orderCode.isNotEmpty && v['orderCode']?.toString() != orderCode) continue;
        final List items;
        try {
          items = jsonDecode(v['itemsJson']?.toString() ?? '[]') as List;
        } catch (_) {
          continue;
        }
        var changed = false;
        for (final raw in items) {
          if (raw is! Map) continue;
          final qty = (raw['quantity'] as num?)?.toInt() ?? 1;
          if (((raw['cancelledQty'] as num?)?.toInt() ?? 0) >= qty) continue;
          raw['cancelledQty'] = qty;
          changed = true;
        }
        if (changed) {
          updates['${e.key}/itemsJson'] = jsonEncode(items);
          updates['${e.key}/cancelledAt'] = DateTime.now().millisecondsSinceEpoch;
        }
      }
      if (updates.isNotEmpty) await kitchenOrdersRef.update(updates);
    } catch (e) {
      debugPrint('[OrderRepository] Không báo huỷ đơn cho bếp: $e');
    }
  }

  Future<void> markKitchenOrderDone(String key) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await kitchenOrdersRef.child(key).update({
      'isDone': true,
      'doneAt': now,
      'pickedUp': false,
    });
  }

  /// Bếp xong MỘT NHÓM (nước/bánh) của phiếu: tách phần đã xong thành phiếu mới (isDone, doneAt, cùng
  /// timestamp/batchId) nên luồng "món đã xong chờ lấy" của nhân viên dùng lại nguyên; phiếu gốc chỉ còn
  /// phần chưa xong. Nếu phiếu không có đủ 2 nhóm → xong cả phiếu. Ghi nguyên tử bằng multi-path update.
  Future<void> markKitchenOrderGroupDone(KitchenOrderModel order, String group) async {
    final key = order.firebaseKey;
    if (key == null) return;
    final List raw;
    try {
      raw = jsonDecode(order.itemsJson) as List;
    } catch (_) {
      return markKitchenOrderDone(key);
    }
    final doneItems = <dynamic>[];
    final restItems = <dynamic>[];
    for (final e in raw) {
      (e is Map && e['kitchenGroup']?.toString() == group ? doneItems : restItems).add(e);
    }
    if (doneItems.isEmpty || restItems.isEmpty) return markKitchenOrderDone(key);

    final now = DateTime.now().millisecondsSinceEpoch;
    final newKey = kitchenOrdersRef.push().key ?? now.toString();
    final batch = order.batchId ?? key;
    final donePart = order.copyWith(
      itemsJson: jsonEncode(doneItems),
      isDone: true,
      doneAt: now,
      pickedUp: false,
      batchId: batch,
      itemGroup: group,
    );
    await _commitWrite(
      kitchenOrdersRef.update({
        '$key/itemsJson': jsonEncode(restItems),
        '$key/batchId': batch,
        newKey: donePart.toMap(),
      }),
      'xong một phần phiếu bếp bàn ${order.tableName}',
    );
  }

  /// Bếp bấm hoàn thành TỪNG MÓN của phiếu:
  /// - Nếu phiếu chỉ còn đúng 1 món → xong cả phiếu.
  /// - Nếu phiếu có nhiều món → tách món đã chọn thành phiếu mới (isDone: true, doneAt: now),
  ///   phiếu cũ giữ lại các món chưa nấu xong.
  Future<void> markKitchenOrderItemDone(KitchenOrderModel order, int itemIndex) async {
    final key = order.firebaseKey;
    if (key == null) return;
    final List raw;
    try {
      raw = jsonDecode(order.itemsJson) as List;
    } catch (_) {
      return markKitchenOrderDone(key);
    }
    if (itemIndex < 0 || itemIndex >= raw.length) return;
    if (raw.length <= 1) {
      return markKitchenOrderDone(key);
    }

    final doneItem = raw[itemIndex];
    final restItems = List<dynamic>.from(raw)..removeAt(itemIndex);

    final now = DateTime.now().millisecondsSinceEpoch;
    final newKey = kitchenOrdersRef.push().key ?? now.toString();
    final batch = order.batchId ?? key;
    final donePart = order.copyWith(
      itemsJson: jsonEncode([doneItem]),
      isDone: true,
      doneAt: now,
      pickedUp: false,
      batchId: batch,
      itemGroup: doneItem is Map ? doneItem['kitchenGroup']?.toString() : null,
    );
    await _commitWrite(
      kitchenOrdersRef.update({
        '$key/itemsJson': jsonEncode(restItems),
        '$key/batchId': batch,
        newKey: donePart.toMap(),
      }),
      'xong món ${doneItem is Map ? doneItem['name'] : ''} bàn ${order.tableName}',
    );
  }

  // ==================== GỌI NHÂN VIÊN (BẾP → PHỤC VỤ) ====================
  DatabaseReference staffCallsRefFor([String? storeCode]) {
    final sc = (storeCode != null && storeCode.trim().isNotEmpty) ? storeCode.trim().toUpperCase() : _currentStoreCode;
    return _root.child('stores').child(sc).child('staff_calls');
  }

  Future<void> callStaff({String message = ''}) async {
    final user = AuthService().currentUser;
    final call = StaffCallModel(
      message: message.trim(),
      fromName: user?.fullName ?? user?.username ?? 'Bếp',
      fromUsername: user?.username,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    final ref = staffCallsRefFor().push();
    await _commitWrite(ref.set(call.toMap()), 'gọi nhân viên');
  }

  /// Các lời gọi chưa ai xác nhận trong [maxAge] gần nhất, mới nhất trước.
  Stream<List<StaffCallModel>> pendingStaffCallsStream({Duration maxAge = const Duration(hours: 2)}) {
    final cutoff = DateTime.now().millisecondsSinceEpoch - maxAge.inMilliseconds;
    return staffCallsRefFor().orderByChild('createdAt').startAt(cutoff.toDouble()).onValue.map<List<StaffCallModel>>((event) {
      final v = event.snapshot.value;
      if (!event.snapshot.exists || v is! Map) return <StaffCallModel>[];
      final nowCutoff = DateTime.now().millisecondsSinceEpoch - maxAge.inMilliseconds;
      return v.entries
          .where((e) => e.value is Map)
          .map((e) => StaffCallModel.fromMap(Map<dynamic, dynamic>.from(e.value as Map), key: e.key.toString()))
          .where((c) => !c.acknowledged && c.createdAt >= nowCutoff)
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }).handleError((_) => <StaffCallModel>[]);
  }

  Future<void> ackStaffCall(String key, {String? by}) async {
    final user = AuthService().currentUser;
    await _commitWrite(
      staffCallsRefFor().child(key).update({
        'ackAt': DateTime.now().millisecondsSinceEpoch,
        'ackBy': by ?? user?.fullName ?? user?.username ?? 'Nhân viên',
      }),
      'xác nhận gọi nhân viên',
    );
  }

  /// Phiếu bếp của một cửa hàng gửi trong [fromMs, toMs] (cho báo cáo SLA). Dữ liệu cũ thiếu trường vẫn parse được.
  Future<List<KitchenOrderModel>> kitchenOrdersInRange({String? storeCode, required int fromMs, required int toMs}) async {
    final sc = (storeCode != null && storeCode.trim().isNotEmpty) ? storeCode.trim().toUpperCase() : _currentStoreCode;
    final ref = _root.child('stores').child(sc).child('kitchen_orders');
    final snap = await queryOnce(ref.orderByChild('timestamp').startAt(fromMs).endAt(toMs));
    final v = snap.value;
    if (!snap.exists || v is! Map) return [];
    return v.entries
        .where((e) => e.value is Map)
        .map((e) => KitchenOrderModel.fromMap(Map<dynamic, dynamic>.from(e.value as Map), key: e.key.toString()))
        .toList();
  }

  /// Xoá dữ liệu đơn bếp đã hoàn thành (SOS/SLA) trong khoảng [fromMs, toMs] hoặc toàn bộ nếu không truyền.
  /// Chỉ xoá các phiếu đã nấu xong (`isDone == true`), giữ nguyên các phiếu đang chờ chế biến trong bếp.
  Future<int> clearKitchenSlaData({String? storeCode, int? fromMs, int? toMs}) async {
    final sc = (storeCode != null && storeCode.trim().isNotEmpty) ? storeCode.trim().toUpperCase() : _currentStoreCode;
    final ref = _root.child('stores').child(sc).child('kitchen_orders');
    final DataSnapshot snap;
    if (fromMs != null && toMs != null) {
      snap = await queryOnce(ref.orderByChild('timestamp').startAt(fromMs).endAt(toMs));
    } else {
      snap = await ref.get();
    }
    final v = snap.value;
    if (!snap.exists || v is! Map) return 0;

    final Map<String, Object?> updates = {};
    for (final entry in v.entries) {
      final val = entry.value;
      if (val is Map && val['isDone'] == true) {
        final ts = (val['timestamp'] as num?)?.toInt() ?? 0;
        if (fromMs != null && ts < fromMs) continue;
        if (toMs != null && ts > toMs) continue;
        updates[entry.key.toString()] = null;
      }
    }
    if (updates.isEmpty) return 0;

    await _commitWrite(ref.update(updates), 'xoá dữ liệu SOS bếp');
    return updates.length;
  }

  Future<void> markKitchenOrderPickedUp(String key, {String? pickedUpBy}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final staff = pickedUpBy ?? AuthService().currentUser?.fullName ?? AuthService().currentUser?.username;
    await kitchenOrdersRef.child(key).update({
      'pickedUp': true,
      'pickedUpAt': now,
      if (staff != null) 'pickedUpBy': staff,
    });
  }

  /// Lắng nghe các đơn món bếp đã nấu xong và chưa được nhân viên mang ra bàn trong 1-2 tiếng qua.
  Stream<List<KitchenOrderModel>> readyToServeKitchenOrdersStream({Duration maxAge = const Duration(hours: 2)}) {
    final sinceMs = (DateTime.now().millisecondsSinceEpoch - _kitchenLiveWindowMs).toDouble();
    return kitchenOrdersRef.orderByChild('timestamp').startAt(sinceMs).onValue.map<List<KitchenOrderModel>>((event) {
      if (!event.snapshot.exists || event.snapshot.value == null) return <KitchenOrderModel>[];
      final map = Map<dynamic, dynamic>.from(event.snapshot.value as Map);
      final now = DateTime.now().millisecondsSinceEpoch;
      final maxAgeMs = maxAge.inMilliseconds;
      return map.entries
          .map((e) => KitchenOrderModel.fromMap(Map<dynamic, dynamic>.from(e.value), key: e.key.toString()))
          .where((o) {
            if (!o.isDone || o.pickedUp) return false;
            final itemTime = o.doneAt ?? o.timestamp;
            return (now - itemTime) <= maxAgeMs;
          })
          .toList()
        ..sort((a, b) => (b.doneAt ?? b.timestamp).compareTo(a.doneAt ?? a.timestamp));
    }).handleError((_) => <KitchenOrderModel>[]);
  }

  Stream<List<OnlineOrderModel>> onlineOrdersStream() {
    final sinceMs = (DateTime.now().millisecondsSinceEpoch - _onlineLiveWindowMs).toDouble();
    return onlineOrdersRef.orderByChild('timestamp').startAt(sinceMs).onValue.map<List<OnlineOrderModel>>((event) {
      if (!event.snapshot.exists || event.snapshot.value == null) return <OnlineOrderModel>[];
      final map = Map<dynamic, dynamic>.from(event.snapshot.value as Map);
      return map.entries
          .map((e) => OnlineOrderModel.fromMap(Map<dynamic, dynamic>.from(e.value), key: e.key.toString()))
          .toList()
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    }).handleError((_) => <OnlineOrderModel>[]);
  }

  Future<void> updateOnlineOrderStatus(String key, String status) async {
    await onlineOrdersRef.child(key).update({'status': status});
  }

  /// Duyệt đơn QR Online và gộp trực tiếp món vào bàn
  Future<bool> confirmOnlineOrderAndAddToTable(
    OnlineOrderModel order, {
    String? staffUsername,
    String? staffFullName,
  }) async {
    try {
      final tableKey = '${order.tableZone}_${order.tableName}';
      final tableSnap = await tablesRef.child(tableKey).get();
      TableModel table;
      if (tableSnap.exists && tableSnap.value != null) {
        table = TableModel.fromMap(tableSnap.value as Map, tableKey);
      } else {
        // Tìm bàn theo tên & khu vực phòng trường hợp định dạng key lệch
        final allSnap = await tablesRef.get();
        TableModel? found;
        if (allSnap.exists && allSnap.value is Map) {
          final allMap = allSnap.value as Map;
          for (final e in allMap.entries) {
            if (e.value is Map) {
              final t = TableModel.fromMap(e.value as Map, e.key.toString());
              if (t.name == order.tableName && t.zone == order.tableZone) {
                found = t;
                break;
              }
            }
          }
        }
        table = found ?? TableModel(name: order.tableName, zone: order.tableZone);
      }

      final newItems = order.items;
      if (newItems.isNotEmpty) {
        final currentItems = table.currentItems;
        final Map<String, OrderItemModel> map = {};
        for (final item in currentItems) {
          final k = '${item.productId}_${item.selectedSize}_${item.selectedSugar}_${item.selectedIce}_${item.selectedToppings.join(',')}';
          map[k] = item;
        }
        for (final item in newItems) {
          final k = '${item.productId}_${item.selectedSize}_${item.selectedSugar}_${item.selectedIce}_${item.selectedToppings.join(',')}';
          if (map.containsKey(k)) {
            final exist = map[k]!;
            map[k] = exist.copyWith(
              quantity: exist.quantity + item.quantity,
              note: '${exist.note} ${item.note}'.trim(),
            );
          } else {
            map[k] = item;
          }
        }

        table.inUse = true;
        table.openedAt ??= DateTime.now().millisecondsSinceEpoch;
        table.currentOrderJson = jsonEncode(map.values.map((e) => e.toMap()).toList());
        table.addActionLog(OrderActionLogModel(
          timestamp: DateTime.now().millisecondsSinceEpoch,
          staffUsername: staffUsername ?? 'staff',
          staffFullName: staffFullName ?? 'Nhân viên',
          action: 'CONFIRM_ONLINE_ORDER',
          details: 'Duyệt đơn QR Online: thêm ${newItems.length} món',
        ));

        await saveTable(table);

        // Bắn lệnh vào bếp cho các món mới
        await sendOrderToKitchen(
          table: table,
          items: newItems,
          note: order.notes,
          orderedBy: staffUsername ?? 'QR_CUSTOMER',
          orderedByName: staffFullName ?? 'Khách gọi qua QR',
        );
      }

      // Cập nhật trạng thái đơn online
      if (order.firebaseKey != null) {
        await updateOnlineOrderStatus(order.firebaseKey!, 'CONFIRMED');
      }
      return true;
    } catch (e) {
      debugPrint('Error confirming online order: $e');
      return false;
    }
  }

  static int compareTables(TableModel a, TableModel b) {
    if (a.zone != b.zone) {
      return a.zone.toLowerCase().compareTo(b.zone.toLowerCase());
    }
    return compareNatural(a.name, b.name);
  }

  static int compareNatural(String a, String b) {
    final regex = RegExp(r'(\d+)|(\D+)');
    final matchesA = regex.allMatches(a).map((m) => m.group(0)!).toList();
    final matchesB = regex.allMatches(b).map((m) => m.group(0)!).toList();
    final minLen = matchesA.length < matchesB.length ? matchesA.length : matchesB.length;
    for (int i = 0; i < minLen; i++) {
      final partA = matchesA[i];
      final partB = matchesB[i];
      final numA = int.tryParse(partA);
      final numB = int.tryParse(partB);
      if (numA != null && numB != null) {
        final cmp = numA.compareTo(numB);
        if (cmp != 0) return cmp;
      } else {
        final cmp = partA.toLowerCase().compareTo(partB.toLowerCase());
        if (cmp != 0) return cmp;
      }
    }
    return matchesA.length.compareTo(matchesB.length);
  }
}

/// Các lượt khuyến mãi đã giữ cho 1 hóa đơn (để hoàn tác nếu ghi hóa đơn thất bại)
class _PromoCommit {
  final List<PromotionUsageReservation> campaigns = [];
  final List<String> legacyIds = [];
  final List<String> notes = [];
}
