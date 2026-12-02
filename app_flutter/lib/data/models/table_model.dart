import 'dart:convert';
import '../../core/utils/format_utils.dart';
import 'order_item_model.dart';
import 'order_action_log_model.dart';
import 'promotion_model.dart';
import '../../core/domain/deleted_items.dart';

// ==================== TABLE MODEL (KIOTVIET FNB) ====================
class TableModel {
  final String name;
  final String zone;
  bool inUse;
  String _currentOrderJson;

  /// Bản currentOrderJson máy này đã ĐỌC từ server (không lưu lên server). Khi lưu bàn, chỉ phần máy này đổi
  /// so với bản này được gộp vào đơn mới nhất trên server (OrderMerge) → không xóa món máy khác vừa thêm.
  /// null = bàn dựng mới trên máy (chưa đọc từ server) → ghi đè như cũ.
  String? syncedOrderJson;

  /// Các trường ngoài món mà nhiều máy có thể cùng sửa: lưu theo luật "máy nào đổi thì lấy của máy đó,
  /// không đổi thì giữ của server" (so với bản đã đọc [syncedMeta]).
  static const List<String> mergedMetaFields = ['discountsJson', 'guestCount', 'note', 'customerId', 'customerName', 'customerPhone'];

  /// Giá trị [mergedMetaFields] máy này đã đọc từ server (không lưu lên server)
  Map<String, Object?>? syncedMeta;

  /// Khóa node thật trên server khi bàn được đọc từ server (thường trùng [firebaseKey])
  String? dbKey;

  /// Đánh dấu trạng thái hiện tại là bản đã có trên server (sau khi chính máy này vừa ghi bàn thành công)
  void markSynced() {
    syncedOrderJson = currentOrderJson;
    syncedMeta = metaSnapshot();
  }

  /// Chụp giá trị hiện tại của [mergedMetaFields] (theo đúng dạng ghi lên server)
  Map<String, Object?> metaSnapshot() {
    final m = toMap();
    return {for (final f in mergedMetaFields) f: m[f]};
  }
  String? mergedIntoTable; // Name of parent table if merged
  String? currentBillId; // Mã hóa đơn thanh toán (HD-yyMMdd-HHmmss)
  String? currentOrderCode; // Mã đặt món / gọi món kiểm soát (OD-yyMMdd-HHmmss)
  /// Mã hóa đơn vừa đóng trên bàn (thanh toán / hủy / dọn bàn). Luật Firebase từ chối mọi lần ghi
  /// lại bàn với đúng mã này → đơn đã thanh toán không thể "sống lại" do một lần lưu bàn cũ tới muộn.
  String? closedBillId;

  /// Thời điểm đóng đơn cuối cùng trên bàn (epoch ms) để dọn an toàn các bàn tách tự động sau grace window.
  int? closedAt;

  // Đặt bàn trước KiotViet (Reservations)
  bool isReserved;
  String? reservationCustomer;
  String? reservationPhone;
  String? reservationTime;
  int reservationDeposit;
  int capacity;
  int? openedAt; // Thời điểm khách vào ngồi
  int? guestCount; // Số lượng khách tại bàn do nhân viên nhập
  String? actionLogsJson; // Lịch sử thao tác đơn hàng (Audit trail)

  /// Món đã lưu bị xóa / giảm số lượng (JSON mảng [DeletedItemEntry]). Hợp đồng chung
  /// với web: field `deletedItemsJson` trên node tables/{key}. Đi theo đơn khi chuyển
  /// bàn, nối vào bàn đích khi gộp, chép vào hóa đơn khi thanh toán/hủy, xóa khi dọn bàn.
  String? deletedItemsJson;

  // Trạng thái "Chờ thanh toán": đã in phiếu tạm tính (epoch ms) và người in (username).
  // Hợp đồng chung với web: field `prePrintedAt` / `prePrintedBy` trên node tables/{key}.
  // Bị XÓA khi: thanh toán, dọn bàn, hủy đơn, chuyển/gộp bàn đi (bàn nguồn), và khi món
  // trong đơn thay đổi (thêm/bớt/sửa số lượng, ghi chú, topping, giá, giảm giá dòng) –
  // xem setter [currentOrderJson]. Khi chuyển bàn, trạng thái đi theo đơn sang bàn đích.
  int? prePrintedAt;
  String? prePrintedBy;

  // Khách (CRM tích điểm) đã chọn cho bàn: lưu trên node tables/{key} để thoát bàn vào lại
  // không mất. Hợp đồng chung với web: `customerId` / `customerName` / `customerPhone`.
  // Đi theo đơn khi chuyển bàn; gộp bàn giữ khách bàn đích (chưa có thì lấy của bàn nguồn);
  // bị XÓA khi dọn bàn / thanh toán / hủy đơn (xem [clearTable]).
  String? customerId;
  String? customerName;
  String? customerPhone;

  /// Ghi chú bàn của lượt khách hiện tại (VD: "Khách VIP", "Cần ghế trẻ em"); xóa khi dọn bàn.
  /// Hợp đồng chung với web: field `note` trên node tables/{key}.
  String? note;

  /// Danh sách ưu đãi khuyến mãi / voucher đã áp dụng trên bàn (JSON mảng [BillDiscountModel]).
  /// Giúp treo đơn qua giờ combo không bị mất khuyến mãi đã chọn trước đó.
  String? discountsJson;

  /// Đánh dấu không gian bàn tách tự động (VD: "Bàn 01 (2)", "Mang về (2)") khi 2 nhân viên
  /// cùng order hoặc tách đơn độc lập trên cùng bàn/mang về. Tự động ẩn/dọn khi thanh toán/hủy.
  bool isSplitTable;

  /// Trạng thái khóa tạm khi nhân viên đang mở màn hình chọn món cho bàn trống (Option 2).
  String? orderingBy;
  String? orderingByName;
  int? orderingAt;

  static const int orderingLockTtlMs = 180000; // 3 phút tự nhả khóa nếu thoát đột ngột

  TableModel({
    required this.name,
    required this.zone,
    this.inUse = false,
    String currentOrderJson = '',
    this.mergedIntoTable,
    this.currentBillId,
    this.currentOrderCode,
    this.closedBillId,
    this.closedAt,
    this.isReserved = false,
    this.reservationCustomer,
    this.reservationPhone,
    this.reservationTime,
    this.reservationDeposit = 0,
    this.capacity = 4,
    this.openedAt,
    this.guestCount,
    this.actionLogsJson,
    this.deletedItemsJson,
    this.prePrintedAt,
    this.prePrintedBy,
    this.customerId,
    this.customerName,
    this.customerPhone,
    this.note,
    this.discountsJson,
    this.isSplitTable = false,
    this.orderingBy,
    this.orderingByName,
    this.orderingAt,
  }) : _currentOrderJson = currentOrderJson;

  /// Danh sách ưu đãi khuyến mãi / voucher đã áp dụng trên bàn
  List<BillDiscountModel> get currentDiscounts {
    if (discountsJson == null || discountsJson!.isEmpty) return [];
    try {
      final List list = jsonDecode(discountsJson!);
      return list.map((e) => BillDiscountModel.fromMap(e)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Giỏ món hiện tại (JSON). Gán giá trị mới mà NỘI DUNG TÍNH TIỀN thay đổi (khác
  /// [billSignatureOf]) sẽ tự xóa trạng thái "đã in tạm tính" → bàn quay về "Có khách".
  /// Thay đổi chỉ cờ gửi bếp / người order (không ảnh hưởng phiếu) thì giữ nguyên.
  String get currentOrderJson => _currentOrderJson;
  set currentOrderJson(String value) {
    if (prePrintedAt != null && billSignatureOf(value) != billSignatureOf(_currentOrderJson)) {
      clearPrePrint();
    }
    _currentOrderJson = value;
  }

  /// Chữ ký nội dung tính tiền của giỏ món: những gì in lên phiếu tạm tính.
  static String billSignatureOf(String orderJson) {
    if (orderJson.isEmpty) return '';
    try {
      final List list = jsonDecode(orderJson);
      return list.map((e) {
        final i = OrderItemModel.fromMap(e);
        return [
          i.productId, i.name, i.unitPrice, i.quantity, i.note, i.selectedSize,
          i.selectedSugar, i.selectedIce, i.selectedToppings.join('+'), i.lineDiscountTotal,
        ].join('|');
      }).join('\n');
    } catch (_) {
      return orderJson;
    }
  }

  /// Bàn đang "Chờ thanh toán" (có khách và đã in phiếu tạm tính).
  bool get isAwaitingPayment => inUse && prePrintedAt != null;

  /// Đánh dấu đã in phiếu tạm tính.
  void markPrePrinted({String? by, int? at}) {
    prePrintedAt = at ?? DateTime.now().millisecondsSinceEpoch;
    prePrintedBy = (by != null && by.isNotEmpty) ? by : null;
  }

  /// Bàn đang gắn với một khách tích điểm.
  bool get hasCustomer => customerId != null && customerId!.isNotEmpty;

  void setCustomer({required String id, String? name, String? phone}) {
    customerId = id;
    customerName = (name != null && name.isNotEmpty) ? name : null;
    customerPhone = (phone != null && phone.isNotEmpty) ? phone : null;
  }

  void clearCustomer() {
    customerId = null;
    customerName = null;
    customerPhone = null;
  }

  /// Chuyển bàn: bàn này nhận khách của bàn nguồn (thay thế).
  void takeCustomerFrom(TableModel source) {
    customerId = source.customerId;
    customerName = source.customerName;
    customerPhone = source.customerPhone;
  }

  /// Gộp bàn: giữ khách của bàn này; chỉ lấy khách bàn nguồn khi bàn này chưa có.
  void adoptCustomerIfNone(TableModel source) {
    if (!hasCustomer && source.hasCustomer) takeCustomerFrom(source);
  }

  void clearPrePrint() {
    prePrintedAt = null;
    prePrintedBy = null;
  }

  factory TableModel.fromMap(Map<dynamic, dynamic> map, [String? key]) {
    String name = map['name']?.toString() ?? '';
    String zone = map['zone']?.toString() ?? '';

    // Auto-recover zone and name from key if missing (e.g. key: "Khu A_A1")
    if ((name.isEmpty || zone.isEmpty) && key != null && key.contains('_')) {
      final parts = key.split('_');
      if (zone.isEmpty) zone = parts.first;
      if (name.isEmpty) name = parts.sublist(1).join('_');
    } else if (name.isEmpty && key != null && key.isNotEmpty) {
      name = key;
    }
    if (zone.isEmpty) zone = 'Khu A';

    final rawInUse = map['inUse'];
    final inUse = rawInUse == true || rawInUse == 1 || rawInUse?.toString().toLowerCase() == 'true';

    // Robust parsing for openedAt (int timestamp or ISO 8601 string)
    int? openedAt;
    if (map['openedAt'] != null) {
      if (map['openedAt'] is num) {
        openedAt = (map['openedAt'] as num).toInt();
      } else {
        final str = map['openedAt'].toString();
        openedAt = int.tryParse(str) ?? DateTime.tryParse(str)?.millisecondsSinceEpoch;
      }
    }

    // Robust parsing for guestCount
    int? guestCount;
    if (map['guestCount'] != null) {
      if (map['guestCount'] is num) {
        guestCount = (map['guestCount'] as num).toInt();
      } else {
        guestCount = int.tryParse(map['guestCount'].toString());
      }
    }

    // Robust parsing for reservationDeposit
    int reservationDeposit = 0;
    if (map['reservationDeposit'] != null) {
      if (map['reservationDeposit'] is num) {
        reservationDeposit = (map['reservationDeposit'] as num).toInt();
      } else {
        reservationDeposit = int.tryParse(map['reservationDeposit'].toString()) ?? 0;
      }
    }

    // Robust parsing for capacity
    int capacity = 4;
    if (map['capacity'] != null) {
      if (map['capacity'] is num) {
        capacity = (map['capacity'] as num).toInt();
      } else {
        capacity = int.tryParse(map['capacity'].toString()) ?? 4;
      }
    }

    int? prePrintedAt;
    final rawPre = map['prePrintedAt'];
    if (rawPre is num) {
      prePrintedAt = rawPre.toInt();
    } else if (rawPre != null) {
      prePrintedAt = int.tryParse(rawPre.toString());
    }
    final prePrintedBy = map['prePrintedBy']?.toString();
    String? nz(Object? v) {
      final t = v?.toString().trim();
      return (t == null || t.isEmpty) ? null : t;
    }

    final rawIsReserved = map['isReserved'];
    final isReserved = rawIsReserved == true || rawIsReserved?.toString().toLowerCase() == 'true';

    final rawIsSplit = map['isSplitTable'];
    final isSplitTable = rawIsSplit == true || rawIsSplit == 1 || rawIsSplit?.toString().toLowerCase() == 'true';

    int? orderingAt;
    if (map['orderingAt'] != null) {
      if (map['orderingAt'] is num) {
        orderingAt = (map['orderingAt'] as num).toInt();
      } else {
        orderingAt = int.tryParse(map['orderingAt'].toString());
      }
    }

    int? closedAt;
    final rawClosedAt = map['closedAt'];
    if (rawClosedAt is num) {
      closedAt = rawClosedAt.toInt();
    } else if (rawClosedAt != null) {
      closedAt = int.tryParse(rawClosedAt.toString());
    }

    return TableModel(
      name: name,
      zone: zone,
      inUse: inUse,
      currentOrderJson: map['currentOrderJson']?.toString() ?? '',
      mergedIntoTable: map['mergedIntoTable']?.toString(),
      currentBillId: map['currentBillId']?.toString(),
      currentOrderCode: map['currentOrderCode']?.toString(),
      closedBillId: nz(map['closedBillId']),
      closedAt: closedAt,
      isReserved: isReserved,
      reservationCustomer: map['reservationCustomer']?.toString(),
      reservationPhone: map['reservationPhone']?.toString(),
      reservationTime: map['reservationTime']?.toString(),
      reservationDeposit: reservationDeposit,
      capacity: capacity,
      openedAt: openedAt,
      guestCount: guestCount,
      actionLogsJson: map['actionLogsJson']?.toString(),
      deletedItemsJson: map['deletedItemsJson']?.toString(),
      prePrintedAt: prePrintedAt,
      prePrintedBy: (prePrintedAt != null && prePrintedBy != null && prePrintedBy.isNotEmpty) ? prePrintedBy : null,
      customerId: nz(map['customerId']),
      customerName: nz(map['customerName']),
      customerPhone: nz(map['customerPhone']),
      note: nz(map['note']),
      discountsJson: nz(map['discountsJson']),
      isSplitTable: isSplitTable,
      orderingBy: nz(map['orderingBy']),
      orderingByName: nz(map['orderingByName']),
      orderingAt: orderingAt,
    );
  }

  /// Bàn đọc từ SERVER: nhớ bản đơn đã đọc để lần lưu sau gộp đúng (xem [syncedOrderJson]).
  /// Bản sao dựng từ dữ liệu cục bộ dùng [TableModel.fromMap] (không có bản gốc → ghi đè như cũ).
  factory TableModel.fromServer(Map<dynamic, dynamic> map, [String? key]) =>
      (TableModel.fromMap(map, key)
            ..syncedOrderJson = map['currentOrderJson']?.toString() ?? ''
            ..dbKey = key)
          .._markMetaSynced();

  void _markMetaSynced() => syncedMeta = metaSnapshot();

  Map<String, dynamic> toMap() => {
    if (note != null && note!.trim().isNotEmpty) 'note': note!.trim(),
    if (discountsJson != null && discountsJson!.isNotEmpty) 'discountsJson': discountsJson,
    'name': name,
    'zone': zone,
    'inUse': inUse,
    'currentOrderJson': currentOrderJson,
    if (mergedIntoTable != null) 'mergedIntoTable': mergedIntoTable,
    if (currentBillId != null) 'currentBillId': currentBillId,
    if (currentOrderCode != null) 'currentOrderCode': currentOrderCode,
    if (closedBillId != null && closedBillId!.isNotEmpty) 'closedBillId': closedBillId,
    if (closedAt != null && closedAt! > 0) 'closedAt': closedAt,
    'isReserved': isReserved,
    if (reservationCustomer != null) 'reservationCustomer': reservationCustomer,
    if (reservationPhone != null) 'reservationPhone': reservationPhone,
    if (reservationTime != null) 'reservationTime': reservationTime,
    'reservationDeposit': reservationDeposit,
    'capacity': capacity,
    if (openedAt != null) 'openedAt': openedAt,
    if (guestCount != null) 'guestCount': guestCount,
    if (actionLogsJson != null) 'actionLogsJson': actionLogsJson,
    if (deletedItemsJson != null && deletedItemsJson!.isNotEmpty) 'deletedItemsJson': deletedItemsJson,
    if (prePrintedAt != null) 'prePrintedAt': prePrintedAt,
    if (prePrintedAt != null && prePrintedBy != null) 'prePrintedBy': prePrintedBy,
    if (hasCustomer) 'customerId': customerId,
    if (hasCustomer && customerName != null) 'customerName': customerName,
    if (hasCustomer && customerPhone != null) 'customerPhone': customerPhone,
    if (isSplitTable || isAutoSplit) 'isSplitTable': true,
    if (orderingBy != null && orderingBy!.isNotEmpty) 'orderingBy': orderingBy,
    if (orderingByName != null && orderingByName!.isNotEmpty) 'orderingByName': orderingByName,
    if (orderingAt != null) 'orderingAt': orderingAt,
  };

  /// Kiểm tra xem bàn trống này có đang được một nhân viên (khác [excludeUsername]) mở menu chọn món không.
  bool isActivelyOrdering({String? excludeUsername, int? nowMs, int ttlMs = orderingLockTtlMs}) {
    if (inUse) return false;
    final by = orderingBy?.trim();
    if (by == null || by.isEmpty) return false;
    if (excludeUsername != null && excludeUsername.trim().isNotEmpty && by == excludeUsername.trim()) {
      return false;
    }
    final at = orderingAt;
    if (at == null || at <= 0) return false;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (now - at).abs() <= ttlMs;
  }

  void clearOrderingLock() {
    orderingBy = null;
    orderingByName = null;
    orderingAt = null;
  }

  /// Lấy tên bàn gốc (bỏ hậu tố tách bàn như " (2)", " (3)").
  static String extractBaseName(String rawName) {
    return rawName.trim().replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '').trim();
  }

  String get baseName => extractBaseName(name);

  /// Bàn tách tự động (VD: "Bàn 01 (2)", "Mang về (2)") — chỉ tồn tại khi đang có đơn/đang order.
  bool get isAutoSplit => isSplitTable || RegExp(r'\s\(\d+\)\s*$').hasMatch(name.trim());

  /// Kiểm tra có phải bàn Mang về hay không.
  bool get isTakeaway {
    final n = name.toLowerCase();
    final z = zone.toLowerCase();
    return n.contains('mang về') ||
        n.contains('mang ve') ||
        z.contains('mang về') ||
        z.contains('mang ve');
  }

  /// Cấp tên bàn tách tiếp theo chưa bị chiếm dụng trong khu vực:
  /// VD: base = "Bàn 01" -> "Bàn 01 (2)", "Bàn 01 (3)", ...
  /// VD: base = "Mang về" -> "Mang về (2)", "Mang về (3)", ...
  static String nextSplitTableName(String baseName, Iterable<String> activeNamesInZone) {
    final cleanBase = extractBaseName(baseName);
    final occupied = activeNamesInZone.map((s) => s.trim().toLowerCase()).toSet();
    int idx = 2;
    while (occupied.contains('$cleanBase ($idx)'.toLowerCase())) {
      idx++;
    }
    return '$cleanBase ($idx)';
  }

  /// Cấp mới hoàn toàn bộ mã Hóa Đơn (HD-...) và Mã Đặt Món (OD-...) cho không gian bàn tách mới.
  void regenerateCodes() {
    currentBillId = FormatUtils.billCode();
    currentOrderCode = FormatUtils.orderCode();
  }

  List<OrderActionLogModel> get actionLogs {
    if (actionLogsJson == null || actionLogsJson!.isEmpty) return [];
    try {
      final List list = jsonDecode(actionLogsJson!);
      return list.map((e) => OrderActionLogModel.fromMap(e)).toList();
    } catch (_) {
      return [];
    }
  }

  void addActionLog(OrderActionLogModel log) {
    final list = actionLogs;
    list.add(log);
    actionLogsJson = jsonEncode(list.map((e) => e.toMap()).toList());
  }

  List<DeletedItemEntry> get deletedItems => DeletedItemsLogic.decode(deletedItemsJson);

  void addDeletedItem(DeletedItemEntry entry) {
    deletedItemsJson = DeletedItemsLogic.append(deletedItemsJson, [entry]);
  }

  List<OrderItemModel> get currentItems {
    if (currentOrderJson.isEmpty) return [];
    try {
      final List list = jsonDecode(currentOrderJson);
      return list.map((e) => OrderItemModel.fromMap(e)).toList();
    } catch (_) {
      return [];
    }
  }

  int get currentTotal => currentItems.fold(0, (s, p) => s + p.itemTotal);

  /// Tiền khách phải trả của bàn = tiền món (đã trừ giảm giá từng món) − khuyến mãi / giảm đơn đang áp
  /// (discountsJson). Dùng cho "Đang phục vụ" / doanh thu ước tính. Khớp tablePayableTotal (web).
  int get payableTotal {
    final v = currentTotal - currentDiscounts.fold<int>(0, (s, d) => s + (d.amount > 0 ? d.amount : 0));
    return v < 0 ? 0 : v;
  }
  String get firebaseKey => '${zone}_$name';
  bool get isMerged => mergedIntoTable != null && mergedIntoTable!.isNotEmpty;

  /// Thời gian khách đã ngồi (Duration)
  Duration? get durationInUse {
    if (!inUse || openedAt == null) return null;
    return DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(openedAt!));
  }

  /// Đảm bảo luôn có đầy đủ cả Mã Hóa Đơn (HD-...) và Mã Đặt Món (OD-...)
  void ensureCodes() {
    // 1. Phục hồi hoặc sinh Mã Hóa Đơn chính thức (HD-...)
    if (currentBillId == null || currentBillId!.isEmpty) {
      currentBillId = FormatUtils.billCode();
    } else if (currentBillId!.startsWith('OD-')) {
      // Nếu dữ liệu cũ lưu nhầm OD- vào currentBillId thì chuyển sang currentOrderCode
      if (currentOrderCode == null || currentOrderCode!.isEmpty) {
        currentOrderCode = currentBillId;
      }
      currentBillId = FormatUtils.billCode();
    }

    // 2. Phục hồi hoặc sinh Mã Đặt Món kiểm soát (OD-...)
    if (currentOrderCode == null || currentOrderCode!.isEmpty) {
      currentOrderCode = FormatUtils.orderCode();
    }
  }

  /// Đưa bàn về trạng thái hoàn toàn TRỐNG (sạch sẽ, xóa giỏ hàng và cả 2 mã đơn)
  void clearTable() {
    inUse = false;
    currentOrderJson = '';
    syncedOrderJson = '';
    syncedMeta = null;
    openedAt = null;
    guestCount = null;
    if (currentBillId != null && currentBillId!.isNotEmpty) {
      closedBillId = currentBillId;
      closedAt = DateTime.now().millisecondsSinceEpoch;
    }
    currentBillId = null;
    currentOrderCode = null;
    mergedIntoTable = null;
    actionLogsJson = null;
    deletedItemsJson = null;
    discountsJson = null;
    note = null;
    clearOrderingLock();
    clearPrePrint();
    clearCustomer();
  }
}
