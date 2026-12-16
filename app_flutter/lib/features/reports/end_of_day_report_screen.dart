// lib/features/reports/end_of_day_report_screen.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import '../manager/manager_hub_screen.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:excel/excel.dart' hide Border;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/domain/shift_scope.dart';
import '../../core/reports/report_calculator.dart';
import '../../core/reports/report_models.dart';
import '../../core/reports/report_export_service.dart';
import '../../core/services/auth_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format_utils.dart';
import '../../data/models/app_models.dart';
import '../../data/services/firebase_service.dart';
import 'reports_hub_screen.dart';
import '../../core/utils/share_utils.dart';
import '../../core/domain/business_day.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/reports/topping_split.dart';

class EndOfDayReportScreen extends StatefulWidget {
  const EndOfDayReportScreen({super.key});

  @override
  State<EndOfDayReportScreen> createState() => _EndOfDayReportScreenState();
}

class _EndOfDayReportScreenState extends State<EndOfDayReportScreen>
    with SingleTickerProviderStateMixin {
  final _fb = FirebaseService();
  final _auth = AuthService();

  late TabController _tabController;

  List<BillModel> _bills = [];
  // Mã món hiện tại trong danh mục (hóa đơn cũ không lưu mã)
  Map<int, ProductModel> _productsMap = {};
  List<TableModel> _tables = [];
  List<CashShiftModel> _shifts = [];
  List<StoreInfoModel> _stores = [];
  bool _loading = true;
  int _fetchSeq = 0;
  String? _errorMessage;

  // Stream subscriptions & safety timer
  Timer? _safetyTimeoutTimer;
  StreamSubscription<List<BillModel>>? _billsSub;
  StreamSubscription<List<TableModel>>? _tablesSub;
  StreamSubscription<List<CashShiftModel>>? _shiftsSub;

  // Filter state
  String _selectedDateRange = 'TODAY'; // TODAY, YESTERDAY, 7DAYS, THIS_MONTH, CUSTOM
  DateTime? _customStartDate;
  DateTime? _customEndDate;
  String _selectedStoreCode = ''; // '' = current or ALL
  String _selectedStaff = 'ALL'; // 'ALL' or staff full name / username

  // Tab 3 (Hàng hoá) search, sort, and section
  String _productSearch = '';
  String _sortBy = 'REV_DESC'; // REV_DESC, QTY_DESC, NAME_ASC
  String _productViewMode = 'AMOUNT'; // 'AMOUNT' (Số tiền bán) or 'QUANTITY' (Số lượng bán)
  String _productSection = 'SERVING'; // 'SERVING' (Đang phục vụ) or 'SOLD' (Đã bán ra)

  // Memoization cho các phép tính nặng trong build()
  List<BillModel>? _memoBills;
  List<TableModel>? _memoTables;
  Map<int, ProductModel>? _memoProductsMap;
  Set<String>? _memoActiveStaffNames;
  String? _memoRange;
  DateTime? _memoCustomStart;
  DateTime? _memoCustomEnd;
  String? _memoDayKey;
  List<BillModel> _cachedRangeBills = const [];
  List<BillModel> _cachedPaidBills = const [];
  List<BillModel> _cachedCancelledBills = const [];
  OverviewReportResult? _cachedOverview;
  List<TableModel> _cachedServingTables = const [];
  int _cachedServingItemsCount = 0;
  int _cachedServingEstimatedRevenue = 0;
  List<String> _cachedStaffList = const [];

  List<BillModel>? _memoProdPaidBills;
  List<TableModel>? _memoProdServingTables;
  Map<int, ProductModel>? _memoProdProductsMap;
  String? _memoProdStaff;
  String? _memoProdSearch;
  String? _memoProdSortBy;
  String? _memoProdViewMode;
  List<Map<String, dynamic>> _cachedProductSalesList = const [];
  List<Map<String, dynamic>> _cachedServingProductList = const [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _selectedStoreCode = _auth.currentStoreCode;
    _loadStores();
    _loadProducts();
    _loadActiveStaff();
    _loadData();
  }

  @override
  void dispose() {
    _safetyTimeoutTimer?.cancel();
    _billsSub?.cancel();
    _tablesSub?.cancel();
    _shiftsSub?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  /// Tên (họ tên + username, viết thường) các tài khoản còn tồn tại ở cửa hàng hiện tại;
  /// null nếu chưa tải được hoặc đang xem chi nhánh khác (khi đó không lọc).
  Set<String>? _activeStaffNames;

  Future<void> _loadActiveStaff() async {
    final store = _selectedStoreCode;
    try {
      final users = store == _auth.currentStoreCode ? await _fb.getUsers() : await _fb.getUsersOfStore(store);
      if (!mounted || store != _selectedStoreCode) return;
      if (users.isEmpty) {
        setState(() => _activeStaffNames = null);
        return;
      }
      setState(() {
        _activeStaffNames = {
          for (final u in users) ...[
            if (u.fullName.trim().isNotEmpty) u.fullName.trim().toLowerCase(),
            if (u.username.trim().isNotEmpty) u.username.trim().toLowerCase(),
          ],
        };
      });
    } catch (_) {}
  }

  Future<void> _loadProducts() async {
    try {
      final prods = await _fb.getProducts(storeCode: _selectedStoreCode);
      if (!mounted) return;
      final map = <int, ProductModel>{};
      for (final p in prods) {
        if (p.effectiveId > 0) map[p.effectiveId] = p;
        if (p.id > 0) map[p.id] = p;
      }
      setState(() {
        _productsMap = map;
      });
    } catch (_) {}
  }

  String _codeOf(int productId, String name) => ReportCalculator.resolveProductCode(productId, name, _productsMap);

  Future<void> _loadStores() async {
    try {
      // Chỉ chi nhánh có quyền xem báo cáo THEO VAI TRÒ Ở CHI NHÁNH ĐÓ
      final list = await _fb.getReportableStores();
      if (mounted && list.isNotEmpty) {
        setState(() => _stores = list);
      }
    } catch (_) {}
  }

  Future<void> _refreshData() async {
    await _loadProducts();
    _loadData(forceRefresh: true);
  }

  ({DateTime? start, DateTime? end}) _resolveRangeDates() {
    final now = BusinessDay.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (_selectedDateRange) {
      case 'TODAY':
        return (start: today, end: today);
      case 'YESTERDAY':
        final y = today.subtract(const Duration(days: 1));
        return (start: y, end: y);
      case '7DAYS':
        return (start: today.subtract(const Duration(days: 7)), end: today);
      case 'THIS_MONTH':
        return (start: DateTime(now.year, now.month, 1), end: today);
      case 'LAST_MONTH':
        final lastMonthEnd = DateTime(now.year, now.month, 0);
        return (
          start: DateTime(lastMonthEnd.year, lastMonthEnd.month, 1),
          end: lastMonthEnd,
        );
      case 'CUSTOM':
        if (_customStartDate == null) return (start: null, end: null);
        final s = DateTime(_customStartDate!.year, _customStartDate!.month, _customStartDate!.day);
        final e = _customEndDate != null
            ? DateTime(_customEndDate!.year, _customEndDate!.month, _customEndDate!.day)
            : s;
        return (start: s, end: e);
      default:
        return (start: today, end: today);
    }
  }

  void _loadData({bool forceRefresh = false}) {
    _safetyTimeoutTimer?.cancel();
    _billsSub?.cancel();
    _tablesSub?.cancel();
    _shiftsSub?.cancel();
    _billsSub = null;
    _shiftsSub = null;

    _tablesSub = _fb.tablesStream().listen(
      (t) {
        if (mounted) setState(() => _tables = t);
      },
      onError: (Object e) => debugPrint('Lỗi tải danh sách bàn: $e'),
    );

    final targetStore = _selectedStoreCode.isNotEmpty ? _selectedStoreCode : _auth.currentStoreCode;
    final isLiveToday = _selectedDateRange == 'TODAY' && targetStore == _auth.currentStoreCode;

    if (isLiveToday) {
      _fetchSeq++;
      setState(() {
        _loading = _bills.isEmpty;
        _errorMessage = null;
      });
      _safetyTimeoutTimer = Timer(const Duration(seconds: 6), () {
        if (mounted && _loading) setState(() => _loading = false);
      });

      _billsSub = _fb.myTodayBillsStream(storeCode: targetStore).listen(
        (b) {
          _safetyTimeoutTimer?.cancel();
          if (mounted) {
            setState(() {
              _bills = b;
              _loading = false;
              _errorMessage = null;
            });
          }
        },
        onError: (Object e) {
          debugPrint('Lỗi tải hóa đơn: $e');
          if (mounted) {
            setState(() {
              _loading = false;
              if (_bills.isEmpty) {
                _errorMessage = 'Không thể tải dữ liệu tự động. Vui lòng bấm làm mới để thử lại.';
              }
            });
          }
        },
      );

      _shiftsSub = _fb.cashShiftsStream().listen(
        (s) {
          if (mounted) setState(() => _shifts = s);
        },
        onError: (Object e) => debugPrint('Lỗi tải ca làm việc: $e'),
      );
      return;
    }

    _fetchRangeData(targetStore: targetStore, forceRefresh: forceRefresh);
  }

  Future<void> _fetchRangeData({required String targetStore, bool forceRefresh = false}) async {
    final range = _resolveRangeDates();
    final seq = ++_fetchSeq;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final billsFuture = _fb.getStoreBills(
        storeCode: targetStore,
        startDate: range.start,
        endDate: range.end,
        forceRefresh: forceRefresh,
      );
      final shiftsFuture = (range.start != null && range.end != null)
          ? _fb.getCashShiftsInRange(
              storeCode: targetStore,
              startDate: range.start!,
              endDate: range.end!,
            )
          : _fb.getRecentCashShifts(forceRefresh: forceRefresh);

      final results = await Future.wait<dynamic>([billsFuture, shiftsFuture]);
      if (!mounted || seq != _fetchSeq) return;
      final fetchedBills = results[0] as List<BillModel>;
      final fetchedShifts = results[1] as List<CashShiftModel>;
      setState(() {
        _bills = _fb.scopeVisibleBills(fetchedBills);
        _shifts = fetchedShifts;
        _loading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (mounted && seq == _fetchSeq) {
        setState(() {
          _loading = false;
          if (_bills.isEmpty) {
            _errorMessage = 'Không thể tải dữ liệu tự động. Vui lòng bấm làm mới để thử lại.';
          }
        });
      }
    }
  }

  // Date range filter helper
  bool _isWithinRange(int timestamp) {
    // Ngày kinh doanh: lùi mốc hóa đơn và "bây giờ" theo giờ bắt đầu ngày của cửa hàng
    final dt = DateTime.fromMillisecondsSinceEpoch(BusinessDay.shiftMs(timestamp));
    final now = BusinessDay.now();
    final today = DateTime(now.year, now.month, now.day);

    switch (_selectedDateRange) {
      case 'TODAY':
        return dt.year == now.year && dt.month == now.month && dt.day == now.day;
      case 'YESTERDAY':
        final yesterday = today.subtract(const Duration(days: 1));
        return dt.year == yesterday.year && dt.month == yesterday.month && dt.day == yesterday.day;
      case '7DAYS':
        final sevenDaysAgo = today.subtract(const Duration(days: 7));
        return dt.isAfter(sevenDaysAgo) && dt.isBefore(now.add(const Duration(days: 1)));
      case 'THIS_MONTH':
        return dt.year == now.year && dt.month == now.month;
      case 'LAST_MONTH':
        final lastMonth = DateTime(now.year, now.month - 1, 1);
        return dt.year == lastMonth.year && dt.month == lastMonth.month;
      case 'CUSTOM':
        if (_customStartDate == null) return true;
        final start = DateTime(_customStartDate!.year, _customStartDate!.month, _customStartDate!.day);
        final end = _customEndDate != null
            ? DateTime(_customEndDate!.year, _customEndDate!.month, _customEndDate!.day, 23, 59, 59)
            : DateTime(start.year, start.month, start.day, 23, 59, 59);
        return dt.isAfter(start.subtract(const Duration(seconds: 1))) &&
            dt.isBefore(end.add(const Duration(seconds: 1)));
      default:
        return true;
    }
  }

  String get _dateRangeLabel {
    switch (_selectedDateRange) {
      case 'TODAY':
        return 'Hôm nay';
      case 'YESTERDAY':
        return 'Hôm qua';
      case '7DAYS':
        return '7 ngày qua';
      case 'THIS_MONTH':
        return 'Tháng này';
      case 'LAST_MONTH':
        return 'Tháng trước';
      case 'CUSTOM':
        if (_customStartDate != null) {
          final s = DateFormat('dd/MM').format(_customStartDate!);
          final e = _customEndDate != null ? DateFormat('dd/MM').format(_customEndDate!) : s;
          return '$s - $e';
        }
        return 'Tùy chọn';
      default:
        return 'Hôm nay';
    }
  }

  void _ensureReportCache() {
    final dayKey = '${BusinessDay.dateOf(DateTime.now().millisecondsSinceEpoch, BusinessDay.startMinutes)}|${BusinessDay.startMinutes}';
    if (identical(_memoBills, _bills) &&
        identical(_memoTables, _tables) &&
        identical(_memoProductsMap, _productsMap) &&
        identical(_memoActiveStaffNames, _activeStaffNames) &&
        _memoRange == _selectedDateRange &&
        _memoCustomStart == _customStartDate &&
        _memoCustomEnd == _customEndDate &&
        _memoDayKey == dayKey) {
      return;
    }
    _memoBills = _bills;
    _memoTables = _tables;
    _memoProductsMap = _productsMap;
    _memoActiveStaffNames = _activeStaffNames;
    _memoRange = _selectedDateRange;
    _memoCustomStart = _customStartDate;
    _memoCustomEnd = _customEndDate;
    _memoDayKey = dayKey;

    final rangeBills = _bills.where((b) => _isWithinRange(b.reportTimeMs)).toList();
    final deduped = ReportCalculator.deduplicateBills(rangeBills);
    _cachedRangeBills = rangeBills;
    _cachedPaidBills = deduped.where((b) => b.status == 'PAID').toList();
    _cachedCancelledBills = deduped.where((b) => b.isPaidCancel).toList();
    _cachedOverview = ReportCalculator.calculateOverviewReport(rangeBills);

    final serving = _tables.where((t) => t.inUse).toList();
    _cachedServingTables = serving;
    int itemsCnt = 0;
    int estRev = 0;
    for (final t in serving) {
      estRev += t.payableTotal;
      if (t.currentOrderJson.isNotEmpty) {
        try {
          final list = jsonDecode(t.currentOrderJson);
          if (list is List) {
            for (final it in list) {
              itemsCnt += (it['quantity'] as num?)?.toInt() ?? 1;
            }
          }
        } catch (_) {}
      }
    }
    _cachedServingItemsCount = itemsCnt;
    _cachedServingEstimatedRevenue = estRev;

    final Set<String> staffSet = {};
    for (final b in _bills) {
      final billStaff = b.staffFullName.isNotEmpty
          ? b.staffFullName
          : (b.orderStaffSummary.isNotEmpty ? b.orderStaffSummary : b.staffUsername);
      if (billStaff.isNotEmpty) staffSet.add(billStaff);
      for (final it in b.items) {
        if (it.orderedByName.isNotEmpty) staffSet.add(it.orderedByName);
      }
    }
    final active = _activeStaffNames;
    final staffList = staffSet
        .where((n) => active == null || active.contains(n.trim().toLowerCase()))
        .toList();
    staffList.sort();
    _cachedStaffList = staffList;
  }

  void _ensureProductListsCache() {
    _ensureReportCache();
    if (identical(_memoProdPaidBills, _cachedPaidBills) &&
        identical(_memoProdServingTables, _cachedServingTables) &&
        identical(_memoProdProductsMap, _productsMap) &&
        _memoProdStaff == _selectedStaff &&
        _memoProdSearch == _productSearch &&
        _memoProdSortBy == _sortBy &&
        _memoProdViewMode == _productViewMode) {
      return;
    }
    _memoProdPaidBills = _cachedPaidBills;
    _memoProdServingTables = _cachedServingTables;
    _memoProdProductsMap = _productsMap;
    _memoProdStaff = _selectedStaff;
    _memoProdSearch = _productSearch;
    _memoProdSortBy = _sortBy;
    _memoProdViewMode = _productViewMode;

    _cachedProductSalesList = _computeProductSalesList();
    _cachedServingProductList = _computeServingProductList();
  }

  // Filtered bills
  List<BillModel> get _rangeBills {
    _ensureReportCache();
    return _cachedRangeBills;
  }

  List<BillModel> get _paidBills {
    _ensureReportCache();
    return _cachedPaidBills;
  }

  /// Hóa đơn ĐÃ thanh toán rồi bị hủy (hủy đơn trên bàn khi chưa thanh toán tính vào số món hủy)
  List<BillModel> get _cancelledBills {
    _ensureReportCache();
    return _cachedCancelledBills;
  }

  // Serving tables (current active state)
  List<TableModel> get _servingTables {
    _ensureReportCache();
    return _cachedServingTables;
  }

  int get _servingItemsCount {
    _ensureReportCache();
    return _cachedServingItemsCount;
  }

  int get _servingGuestsCount {
    return _servingTables.fold(0, (s, t) => s + (t.guestCount ?? 1));
  }

  /// Tiền bàn đang phục vụ SAU khuyến mãi (size + topping − giảm giá món − khuyến mãi / giảm đơn đang áp)
  int get _servingEstimatedRevenue {
    _ensureReportCache();
    return _cachedServingEstimatedRevenue;
  }

  // ==================== TAB 1: TỔNG HỢP CALCULATIONS ====================
  OverviewReportResult get _overview {
    _ensureReportCache();
    return _cachedOverview!;
  }

  int get _grossRevenue => _overview.grossRevenue;
  int get _itemDiscounts => _overview.itemDiscounts;
  int get _billDiscounts => _overview.billDiscounts + _overview.pointsDiscounts;
  int get _totalDiscount => _overview.totalDiscount;
  int get _afterDiscount => _overview.afterDiscount;
  int get _netRevenue => _overview.netRevenue;
  int get _vatTotal => _overview.vatTotal;
  int get _otherIncome => 0; // Thu khác
  int get _refundAmount => _overview.refundAmount;
  int get _netRevenueWithoutRefund => _overview.netRevenueWithoutRefund;
  int get _netRevenueWithOther => _netRevenueWithoutRefund + _otherIncome;
  int get _netRevenueWithoutOther => _netRevenueWithoutRefund;

  /// Tổng số khách THẬT ghi trên các hóa đơn đã thanh toán (trước đây = số hóa đơn)
  int get _totalPaidGuests => _overview.totalGuests;

  int get _avgRevenuePerBill => _overview.avgRevenuePerPaidBill;

  // ==================== TAB 2: THU CHI CALCULATIONS ====================
  // Hóa đơn hỗn hợp (tiền mặt + QR) chia đúng phần từng phương thức → TM + QR + Thẻ = Tổng thực thu
  int get _cashSales => _paidBills.fold(0, (s, b) => s + b.paymentPortions['CASH']!);

  int get _qrSales => _paidBills.fold(0, (s, b) => s + b.paymentPortions['TRANSFER_QR']!);

  int get _cardSales => _paidBills.fold(0, (s, b) => s + b.paymentPortions['CARD']!);

  // Cash shift adjustments within range
  int get _totalCashIn {
    return _shifts
        .where((s) => _isWithinRange(s.openedAt))
        .fold(0, (sum, s) => sum + s.cashIn);
  }

  int get _totalCashOut {
    return _shifts
        .where((s) => _isWithinRange(s.openedAt))
        .fold(0, (sum, s) => sum + s.cashOut);
  }

  // Available staff list
  List<String> get _staffList {
    _ensureReportCache();
    return _cachedStaffList;
  }

  /// Chủ/quản lý: chi tiết ca/két theo từng tài khoản trong kỳ báo cáo (ngoài số gộp ở trên).
  List<Widget> _buildPerAccountShiftSection() {
    final rows = summarizeShiftsByOwner(_shifts.where((s) => _isWithinRange(s.openedAt)));
    if (rows.isEmpty) return const [];
    final showHandover = _auth.canViewShiftHandover;
    return [
      const SizedBox(height: 12),
      _buildSectionCard(
        title: 'CA / KÉT THEO TỪNG TÀI KHOẢN',
        rows: [
          for (final r in rows)
            _buildReportRow(
              r.staffFullName.isNotEmpty ? r.staffFullName : r.staffUsername,
              FormatUtils.vnd(r.totalRevenue),
              subtitle: '${r.shiftCount} ca • TM ${FormatUtils.vnd(r.cashSales)} • QR ${FormatUtils.vnd(r.qrSales)}'
                  '${showHandover ? " • Lệch ${r.difference >= 0 ? "+" : ""}${FormatUtils.vnd(r.difference)}" : ""}',
              isBold: true,
            ),
        ],
      ),
    ];
  }

  // ==================== TAB 3: HÀNG HÓA CALCULATIONS ====================
  List<Map<String, dynamic>> get _productSalesList {
    _ensureProductListsCache();
    return _cachedProductSalesList;
  }

  List<Map<String, dynamic>> _computeProductSalesList() {
    final Map<String, Map<String, dynamic>> productMap = {};

    for (final bill in _paidBills) {
      final billStaff = bill.staffFullName.isNotEmpty
          ? bill.staffFullName
          : (bill.orderStaffSummary.isNotEmpty
              ? bill.orderStaffSummary
              : (bill.staffUsername.isNotEmpty ? bill.staffUsername : 'Nhân viên chung'));

      // Giảm giá đơn (voucher, giảm % hóa đơn, đổi điểm…) chia về từng món → doanh thu = doanh thu thuần
      final lines = splitBillLines(bill.items, bill.reportTotalDiscount,
          (it) => splitLineParts(it, mainKey: it.name.trim(), mainUnitCost: 0, productsMap: _productsMap));
      for (final line in lines) {
        final item = line.item;
        final itemStaff = item.orderedByName.isNotEmpty ? item.orderedByName : billStaff;
        if (_selectedStaff != 'ALL' && itemStaff != _selectedStaff) {
          continue;
        }

        // Topping tách thành dòng riêng (số bán + doanh thu), không gộp vào món gốc
        for (final part in line.parts) {
          // Gom theo mã món: Thạch dừa gọi riêng và gọi làm topping cùng một dòng
          final key = part.isTopping ? productMergeKey(part.code, part.name) : productMergeKey(_codeOf(item.productId, item.name.trim()), item.name.trim());
          final entry = productMap.putIfAbsent(key, () => {
                // Tên / mã hiển thị lấy từ món (khóa gom 'code:…' chỉ dùng để gộp dòng)
                'name': part.isTopping ? part.name : item.name.trim(),
                'code': part.isTopping ? part.code : _codeOf(item.productId, item.name.trim()),
                'productId': part.isTopping ? part.productId : item.productId,
                'quantity': 0,
                'revenue': 0,
                'unitPrice': part.quantity > 0 ? (part.grossRevenue / part.quantity).round() : 0,
                'category': part.isTopping ? 'Topping' : 'Đồ uống & Món ăn',
                'staffSales': <String, int>{},
              });
          entry['quantity'] = (entry['quantity'] as int) + part.quantity;
          entry['revenue'] = (entry['revenue'] as int) + part.netRevenue;
          final staffMap = entry['staffSales'] as Map<String, int>;
          staffMap[itemStaff] = (staffMap[itemStaff] ?? 0) + part.quantity;
        }
      }
    }

    var list = productMap.values.toList();

    // Filter by search query
    if (_productSearch.isNotEmpty) {
      final q = _productSearch.toLowerCase();
      list = list.where((p) => (p['name'] as String).toLowerCase().contains(q) || (p['code'] as String? ?? '').toLowerCase().contains(q)).toList();
    }

    // Sort
    if (_sortBy == 'QTY_DESC') {
      list.sort((a, b) => (b['quantity'] as int).compareTo(a['quantity'] as int));
    } else if (_sortBy == 'REV_DESC') {
      list.sort((a, b) => (b['revenue'] as int).compareTo(a['revenue'] as int));
    } else if (_sortBy == 'NAME_ASC') {
      list.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    } else {
      if (_productViewMode == 'AMOUNT') {
        list.sort((a, b) => (b['revenue'] as int).compareTo(a['revenue'] as int));
      } else {
        list.sort((a, b) => (b['quantity'] as int).compareTo(a['quantity'] as int));
      }
    }

    return list;
  }

  List<Map<String, dynamic>> get _servingProductList {
    _ensureProductListsCache();
    return _cachedServingProductList;
  }

  List<Map<String, dynamic>> _computeServingProductList() {
    final Map<String, Map<String, dynamic>> productMap = {};

    for (final table in _servingTables) {
      if (table.currentOrderJson.isEmpty) continue;
      try {
        final raw = jsonDecode(table.currentOrderJson);
        if (raw is! List) continue;
        for (final it in raw) {
          if (it is! Map) continue;
          final name = (it['name'] as String? ?? '').trim();
          if (name.isEmpty) continue;
          final productId = (it['id'] ?? it['productId'] ?? 0) as int? ?? 0;
          final price = (it['price'] as num?)?.toInt() ?? 0;
          final qty = (it['quantity'] as num?)?.toInt() ?? 1;
          final isSentKitchen = it['isSentKitchen'] == true;

          int toppingSum = 0;
          if (it['selectedToppings'] is List) {
            for (final tp in it['selectedToppings']) {
              if (tp is Map && tp['price'] != null) {
                toppingSum += (tp['price'] as num).toInt();
              }
            }
          }
          final itemTotal = (price + toppingSum) * qty;
          // Bàn tự tách ('Bàn 01 (2)') gộp vào bàn gốc
          final baseName = BillModel.baseTableName(table.name);
          final tableName = table.zone.isNotEmpty ? '$baseName (${table.zone})' : baseName;

          if (!productMap.containsKey(name)) {
            productMap[name] = {
              'name': name,
              'code': _codeOf(productId, name),
              'productId': productId,
              'unitPrice': price,
              'quantity': 0,
              'revenue': 0,
              'sentKitchenQty': 0,
              'unsentKitchenQty': 0,
              'tables': <String, int>{},
            };
          }

          productMap[name]!['quantity'] = (productMap[name]!['quantity'] as int) + qty;
          productMap[name]!['revenue'] = (productMap[name]!['revenue'] as int) + itemTotal;
          if (isSentKitchen) {
            productMap[name]!['sentKitchenQty'] = (productMap[name]!['sentKitchenQty'] as int) + qty;
          } else {
            productMap[name]!['unsentKitchenQty'] = (productMap[name]!['unsentKitchenQty'] as int) + qty;
          }

          final tblMap = productMap[name]!['tables'] as Map<String, int>;
          tblMap[tableName] = (tblMap[tableName] ?? 0) + qty;
        }
      } catch (_) {}
    }

    var list = productMap.values.toList();

    // Filter by search query
    if (_productSearch.isNotEmpty) {
      final q = _productSearch.toLowerCase();
      list = list.where((p) =>
        (p['name'] as String).toLowerCase().contains(q) ||
        (p['code'] as String? ?? '').toLowerCase().contains(q)
      ).toList();
    }

    // Sort
    if (_sortBy == 'QTY_DESC') {
      list.sort((a, b) => (b['quantity'] as int).compareTo(a['quantity'] as int));
    } else if (_sortBy == 'REV_DESC') {
      list.sort((a, b) => (b['revenue'] as int).compareTo(a['revenue'] as int));
    } else if (_sortBy == 'NAME_ASC') {
      list.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    } else {
      list.sort((a, b) => (b['revenue'] as int).compareTo(a['revenue'] as int));
    }

    return list;
  }
  List<Map<String, dynamic>> get _tableSalesList {
    final Map<String, Map<String, dynamic>> tableMap = {};

    for (final bill in _paidBills) {
      final key = '${bill.zone}_${bill.tableName}';
      if (!tableMap.containsKey(key)) {
        tableMap[key] = {
          'zone': bill.zone,
          'tableName': bill.tableName,
          'orderCount': 0,
          'revenue': 0,
        };
      }
      tableMap[key]!['orderCount'] = (tableMap[key]!['orderCount'] as int) + 1;
      tableMap[key]!['revenue'] = (tableMap[key]!['revenue'] as int) + bill.finalAmount;
    }

    final list = tableMap.values.toList();
    list.sort((a, b) => (b['revenue'] as int).compareTo(a['revenue'] as int));
    return list;
  }

  // Dialog to select Date Range
  void _showDateRangePicker() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Chọn thời gian báo cáo', style: GoogleFonts.beVietnamPro(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              _buildDateOption('Hôm nay', 'TODAY', ctx),
              _buildDateOption('Hôm qua', 'YESTERDAY', ctx),
              _buildDateOption('7 ngày qua', '7DAYS', ctx),
              _buildDateOption('Tháng này', 'THIS_MONTH', ctx),
              _buildDateOption('Tháng trước', 'LAST_MONTH', ctx),
              ListTile(
                leading: Icon(LucideIcons.calendarRange, color: context.tc.primary),
                title: const Text('Tùy chọn ngày...'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final picked = await showDateRangePicker(
                    context: context,
                    firstDate: DateTime(2024),
                    lastDate: DateTime(2030),
                    initialDateRange: _customStartDate != null && _customEndDate != null
                        ? DateTimeRange(start: _customStartDate!, end: _customEndDate!)
                        : DateTimeRange(start: DateTime.now().subtract(const Duration(days: 1)), end: DateTime.now()),
                  );
                  if (picked != null) {
                    setState(() {
                      _selectedDateRange = 'CUSTOM';
                      _customStartDate = picked.start;
                      _customEndDate = picked.end;
                    });
                    _loadData();
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDateOption(String title, String val, BuildContext ctx) {
    final isSelected = _selectedDateRange == val;
    return ListTile(
      leading: Icon(
        isSelected ? LucideIcons.circleCheck : LucideIcons.circle,
        color: isSelected ? context.tc.primary : context.tc.textHint,
      ),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
          color: isSelected ? context.tc.primary : context.tc.textPrimary,
        ),
      ),
      onTap: () {
        setState(() => _selectedDateRange = val);
        Navigator.pop(ctx);
        _loadData();
      },
    );
  }

  // Dialog to select Store
  void _showStorePicker() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Chọn chi nhánh xem báo cáo', style: GoogleFonts.beVietnamPro(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              ListTile(
                leading: Icon(
                  _selectedStoreCode.isEmpty ? LucideIcons.circleCheck : LucideIcons.store,
                  color: _selectedStoreCode.isEmpty ? context.tc.primary : context.tc.textHint,
                ),
                title: Text('${_auth.currentStoreInfo?.storeName ?? _auth.currentStoreCode} (Hiện tại)'),
                onTap: () {
                  final newCode = _auth.currentStoreCode;
                  if (_selectedStoreCode != newCode) {
                    setState(() {
                      _selectedStoreCode = newCode;
                      _loading = true;
                    });
                    _loadProducts();
                    _loadData();
                  }
                  Navigator.pop(ctx);
                },
              ),
              ..._stores.map((s) {
                final isSelected = _selectedStoreCode == s.storeCode;
                return ListTile(
                  leading: Icon(
                    isSelected ? LucideIcons.circleCheck : LucideIcons.store,
                    color: isSelected ? context.tc.primary : context.tc.textHint,
                  ),
                  title: Text(s.storeName),
                  subtitle: Text('Mã: ${s.storeCode}'),
                  onTap: () {
                    final newCode = s.storeCode;
                    if (_selectedStoreCode != newCode) {
                      setState(() {
                        _selectedStoreCode = newCode;
                        _loading = true;
                        _activeStaffNames = null;
                      });
                      _loadProducts();
                      _loadActiveStaff();
                      _loadData();
                    }
                    Navigator.pop(ctx);
                  },
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  // Dialog to select Staff
  void _showStaffPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Lọc hàng hóa theo nhân viên', style: GoogleFonts.beVietnamPro(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
              ListTile(
                leading: Icon(
                  _selectedStaff == 'ALL' ? LucideIcons.circleCheck : LucideIcons.circle,
                  color: _selectedStaff == 'ALL' ? context.tc.primary : context.tc.textHint,
                ),
                title: Text(
                  'Tất cả nhân viên (${_staffList.length})',
                  style: TextStyle(
                    fontWeight: _selectedStaff == 'ALL' ? FontWeight.bold : FontWeight.normal,
                    color: _selectedStaff == 'ALL' ? context.tc.primary : context.tc.textPrimary,
                  ),
                ),
                onTap: () {
                  setState(() => _selectedStaff = 'ALL');
                  Navigator.pop(ctx);
                },
              ),
              ..._staffList.map((staff) {
                final isSelected = _selectedStaff == staff;
                return ListTile(
                  leading: Icon(
                    isSelected ? LucideIcons.circleCheck : LucideIcons.user,
                    color: isSelected ? context.tc.primary : context.tc.textHint,
                  ),
                  title: Text(
                    staff,
                    style: TextStyle(
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                      color: isSelected ? context.tc.primary : context.tc.textPrimary,
                    ),
                  ),
                  onTap: () {
                    setState(() => _selectedStaff = staff);
                    Navigator.pop(ctx);
                  },
                );
              }),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Export Product Sales Report to Excel
  Future<void> _exportHangHoaExcel() async {
    try {
      final excel = Excel.createExcel();
      const sheetName = 'HangHoaBanRa';
      final sheet = excel[sheetName];
      excel.setDefaultSheet(sheetName);

      final currentStoreName = _stores.firstWhere(
        (s) => s.storeCode == _selectedStoreCode,
        orElse: () => _auth.currentStoreInfo ?? StoreInfoModel(storeCode: _auth.currentStoreCode, storeName: 'POS Trạm - ${_auth.currentStoreCode}'),
      ).storeName;

      // Header Info
      sheet.appendRow([TextCellValue('BÁO CÁO HÀNG HÓA BÁN RA THEO NHÂN VIÊN')]);
      sheet.appendRow([TextCellValue('Chi nhánh: $currentStoreName')]);
      sheet.appendRow([TextCellValue('Thời gian: $_dateRangeLabel')]);
      sheet.appendRow([TextCellValue('Nhân viên: ${_selectedStaff == 'ALL' ? 'Tất cả nhân viên' : _selectedStaff}')]);
      final nowStr = DateFormat('HH:mm - dd/MM/yyyy').format(DateTime.now());
      sheet.appendRow([TextCellValue('Thời điểm xuất file: $nowStr')]);
      sheet.appendRow([]);

      // Table Headers
      final isAmt = _productViewMode == 'AMOUNT';
      sheet.appendRow([
        TextCellValue('Xếp hạng'),
        TextCellValue('Mã món'),
        TextCellValue('Tên món ăn / Đồ uống'),
        TextCellValue('Nhân viên bán'),
        TextCellValue('Đơn giá (VNĐ)'),
        TextCellValue('Số lượng bán'),
        TextCellValue('Doanh thu món (VNĐ)'),
        TextCellValue('Tỷ trọng ${isAmt ? "doanh thu" : "số lượng"} (%)'),
      ]);

      final list = _productSalesList;
      final totalQty = list.fold<int>(0, (s, it) => s + (it['quantity'] as int));
      final totalRev = list.fold<int>(0, (s, it) => s + (it['revenue'] as int));

      for (int i = 0; i < list.length; i++) {
        final item = list[i];
        final qty = item['quantity'] as int;
        final rev = item['revenue'] as int;
        final double pctNum = isAmt
            ? (totalRev > 0 ? (rev / totalRev * 100) : 0.0)
            : (totalQty > 0 ? (qty / totalQty * 100) : 0.0);
        final pct = pctNum.toStringAsFixed(1);

        String staffStr = '';
        if (_selectedStaff != 'ALL') {
          staffStr = _selectedStaff;
        } else {
          final staffSales = item['staffSales'] as Map<String, int>? ?? {};
          staffStr = staffSales.entries.map((e) => '${e.key} (${e.value})').join('; ');
          if (staffStr.isEmpty) staffStr = 'Nhân viên chung';
        }

        sheet.appendRow([
          DoubleCellValue((i + 1).toDouble()),
          TextCellValue(item['code'] as String? ?? ''),
          TextCellValue(item['name'] as String),
          TextCellValue(staffStr),
          DoubleCellValue((item['unitPrice'] as int).toDouble()),
          DoubleCellValue(qty.toDouble()),
          DoubleCellValue(rev.toDouble()),
          TextCellValue('$pct%'),
        ]);
      }

      // Sheet 2: Hàng hóa đang phục vụ trên bàn
      final servingSheet = excel['HangHoaDangPhucVu'];
      servingSheet.appendRow([TextCellValue('BÁO CÁO HÀNG HÓA ĐANG PHỤC VỤ TRÊN BÀN')]);
      servingSheet.appendRow([TextCellValue('Chi nhánh: $currentStoreName')]);
      servingSheet.appendRow([TextCellValue('Thời điểm xuất file: $nowStr')]);
      servingSheet.appendRow([]);
      servingSheet.appendRow([
        TextCellValue('Xếp hạng'),
        TextCellValue('Mã món'),
        TextCellValue('Tên món ăn / Đồ uống'),
        TextCellValue('Đơn giá (VNĐ)'),
        TextCellValue('Đang phục vụ (phần)'),
        TextCellValue('Đã gửi bếp (phần)'),
        TextCellValue('Chưa gửi bếp (phần)'),
        TextCellValue('Doanh thu ước tính (VNĐ)'),
        TextCellValue('Bàn đang gọi món'),
      ]);

      final sList = _servingProductList;
      for (int i = 0; i < sList.length; i++) {
        final item = sList[i];
        final tablesMap = item['tables'] as Map<String, int>? ?? {};
        final tablesStr = tablesMap.entries.map((e) => '${e.key}: ${e.value}').join('; ');
        servingSheet.appendRow([
          DoubleCellValue((i + 1).toDouble()),
          TextCellValue(item['code'] as String? ?? ''),
          TextCellValue(item['name'] as String),
          DoubleCellValue((item['unitPrice'] as int).toDouble()),
          DoubleCellValue((item['quantity'] as int).toDouble()),
          DoubleCellValue((item['sentKitchenQty'] as int).toDouble()),
          DoubleCellValue((item['unsentKitchenQty'] as int).toDouble()),
          DoubleCellValue((item['revenue'] as int).toDouble()),
          TextCellValue(tablesStr),
        ]);
      }

      // Sheet 3: Chi tiết theo từng nhân viên nếu chọn Tất cả nhân viên
      if (_selectedStaff == 'ALL') {
        final staffSheet = excel['ChiTietTheoNhanVien'];
        staffSheet.appendRow([TextCellValue('CHI TIẾT MÓN BÁN CỦA TỪNG NHÂN VIÊN')]);
        staffSheet.appendRow([TextCellValue('Thời gian: $_dateRangeLabel')]);
        staffSheet.appendRow([]);
        staffSheet.appendRow([
          TextCellValue('Nhân viên'),
          TextCellValue('Mã món'),
          TextCellValue('Tên món'),
          TextCellValue('Đơn giá (VNĐ)'),
          TextCellValue('Số lượng bán'),
          TextCellValue('Doanh thu (VNĐ)'),
        ]);

        final Map<String, Map<String, Map<String, dynamic>>> staffMap = {};
        for (final bill in _paidBills) {
          final billStaff = bill.staffFullName.isNotEmpty
              ? bill.staffFullName
              : (bill.orderStaffSummary.isNotEmpty
                  ? bill.orderStaffSummary
                  : (bill.staffUsername.isNotEmpty ? bill.staffUsername : 'Nhân viên chung'));
          // Doanh thu thuần đã trừ cả giảm giá đơn chia về món
          final lines = splitBillLines(bill.items, bill.reportTotalDiscount,
              (it) => splitLineParts(it, mainKey: it.name.trim(), mainUnitCost: 0, productsMap: _productsMap));
          for (final line in lines) {
            final item = line.item;
            final itemStaff = item.orderedByName.isNotEmpty ? item.orderedByName : billStaff;
            if (!staffMap.containsKey(itemStaff)) {
              staffMap[itemStaff] = {};
            }
            final pMap = staffMap[itemStaff]!;
            // Topping tách thành dòng riêng
            for (final part in line.parts) {
              // Gom theo mã món: Thạch dừa gọi riêng và gọi làm topping cùng một dòng
              final key = part.isTopping ? productMergeKey(part.code, part.name) : productMergeKey(_codeOf(item.productId, item.name.trim()), item.name.trim());
              final e = pMap.putIfAbsent(key, () => {
                    'name': part.isTopping ? '${part.name} (topping)' : item.name.trim(),
                    'code': part.isTopping ? part.code : _codeOf(item.productId, item.name.trim()),
                    'unitPrice': part.quantity > 0 ? (part.grossRevenue / part.quantity).round() : 0,
                    'quantity': 0,
                    'revenue': 0,
                  });
              e['quantity'] = (e['quantity'] as int) + part.quantity;
              e['revenue'] = (e['revenue'] as int) + part.netRevenue;
            }
          }
        }

        for (final entry in staffMap.entries) {
          final sName = entry.key;
          for (final p in entry.value.values) {
            staffSheet.appendRow([
              TextCellValue(sName),
              TextCellValue(p['code'] as String? ?? ''),
              TextCellValue(p['name'] as String),
              DoubleCellValue((p['unitPrice'] as int).toDouble()),
              DoubleCellValue((p['quantity'] as int).toDouble()),
              DoubleCellValue((p['revenue'] as int).toDouble()),
            ]);
          }
        }
      }

      final safeStaff = _selectedStaff == 'ALL' ? 'Tat_Ca_NV' : FirebaseService.sanitizeFileName(_selectedStaff);
      final dateStr = DateFormat('yyyyMMdd').format(DateTime.now());
      final fileName = 'BaoCao_HangHoa_${safeStaff}_${_selectedDateRange}_$dateStr.xlsx';

      final dir = await getApplicationDocumentsDirectory();
      final filePath = '${dir.path}/$fileName';
      final fileBytes = excel.save();
      if (fileBytes != null) {
        final file = File(filePath);
        await file.writeAsBytes(fileBytes);
        await shareFilesSafe(
          [XFile(filePath)],
          text: 'Báo cáo hàng hóa bán ra - $currentStoreName (${_selectedStaff == 'ALL' ? 'Tất cả NV' : _selectedStaff})',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi khi xuất file Excel: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  // Active serving tables modal sheet
  void _showServingTablesSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: context.tc.card,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: context.tc.border, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Chi Tiết Bàn Đang Phục Vụ',
                  style: GoogleFonts.beVietnamPro(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: context.tc.warningLight, borderRadius: BorderRadius.circular(16)),
                  child: Text(
                    '${_servingTables.length} BÀN',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: context.tc.warningInk),
                  ),
                ),
              ],
            ),
            const Divider(height: 20),
            if (_servingTables.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Center(
                  child: Text('Hiện tại không có bàn nào đang phục vụ',
                      style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary)),
                ),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.5),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _servingTables.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (ctx, i) {
                    final t = _servingTables[i];
                    final itemsCount = t.currentItems.fold<int>(0, (s, it) => s + it.quantity);
                    // Sau khuyến mãi (giảm giá món + khuyến mãi / giảm đơn đang áp)
                    final estTotal = t.payableTotal;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: context.tc.warningLight,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(LucideIcons.armchair, color: context.tc.warningInk),
                      ),
                      title: Text('${t.name} • ${t.zone}', style: const TextStyle(fontWeight: FontWeight.bold)),
                      subtitle: Text('${t.guestCount ?? 1} khách • $itemsCount món đang phục vụ',
                          style: TextStyle(fontSize: 12, color: context.tc.textSecondary)),
                      trailing: Text(
                        FormatUtils.vnd(estTotal),
                        style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold, color: context.tc.primary),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentStoreName = _stores.firstWhere(
      (s) => s.storeCode == _selectedStoreCode,
      orElse: () => _auth.currentStoreInfo ?? StoreInfoModel(storeCode: _auth.currentStoreCode, storeName: 'POS Trạm - ${_auth.currentStoreCode}'),
    ).storeName;

    return Scaffold(
      backgroundColor: context.bg(const Color(0xFFF6F7F9)),
      appBar: AppBar(
        backgroundColor: context.tc.card,
        foregroundColor: context.tc.textPrimary, // nền sáng => icon/chữ tối (tránh trắng trên nền kem)
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: Icon(LucideIcons.chevronLeft, size: 18, color: context.tc.textPrimary),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          'Báo cáo cuối ngày',
          style: GoogleFonts.beVietnamPro(fontSize: 18, fontWeight: FontWeight.bold, color: context.tc.textPrimary),
        ),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: 'Làm mới',
            onPressed: _refreshData,
          ),
          IconButton(
            icon: Icon(LucideIcons.chartColumn, color: context.tc.primary),
            tooltip: 'Trung tâm Báo cáo Quản trị',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ReportsHubScreen(initialReport: ReportKind.endOfDay)),
              );
            },
          ),
          PopupMenuButton<String>(
            icon: Icon(LucideIcons.download, color: context.tc.textPrimary),
            tooltip: 'Xuất báo cáo',
            onSelected: (val) {
              if (val == 'EXCEL_Z') _exportZReportExcel();
              if (val == 'PDF_Z') _exportZReportPdf();
              if (val == 'EXCEL_PROD') _exportHangHoaExcel();
            },
            itemBuilder: (ctx) => const [
              PopupMenuItem(
                value: 'EXCEL_Z',
                child: Row(
                  children: [
                    Icon(LucideIcons.table, color: Colors.green, size: 18),
                    SizedBox(width: 8),
                    Text('Xuất Excel (Z-Report)'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'PDF_Z',
                child: Row(
                  children: [
                    Icon(LucideIcons.fileText, color: Colors.red, size: 18),
                    SizedBox(width: 8),
                    Text('Xuất PDF (Z-Report)'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'EXCEL_PROD',
                child: Row(
                  children: [
                    Icon(LucideIcons.package, color: Colors.blue, size: 18),
                    SizedBox(width: 8),
                    Text('Xuất Excel (Hàng hóa)'),
                  ],
                ),
              ),
            ],
          ),
          IconButton(
            icon: Icon(LucideIcons.circleHelp, color: context.tc.textPrimary),
            tooltip: 'Giải thích chỉ số',
            onPressed: () {
              showDialog(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Quy ước tính toán Báo Cáo Cuối Ngày'),
                  content: const SingleChildScrollView(
                    child: Text(
                      '• Doanh thu tổng (thực nhận): Số tiền thực tế thu của khách, đã trừ mọi giảm giá / khuyến mãi (gồm thuế GTGT).\n'
                      '• Tổng tiền hàng: Tiền hàng theo giá bán trước khi áp dụng chiết khấu/khuyến mãi.\n'
                      '• Giảm giá món: Giảm trên từng món (giảm tay, combo, tặng / giảm món, đồng giá).\n'
                      '• Giảm giá hóa đơn: Giảm cả hóa đơn, voucher, trừ điểm.\n'
                      '• Đang phục vụ: Thống kê tức thời các bàn đang có khách ngồi tại quán.\n'
                      '• Doanh thu thuần: Doanh thu bán hàng trừ chi phí hoàn trả hàng.',
                    ),
                  ),
                  actions: [
                    ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Đã hiểu')),
                  ],
                ),
              );
            },
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(88),
          child: Column(
            children: [
              // Filter chips bar matching screenshot exactly
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                child: Row(
                  children: [
                    InkWell(
                      onTap: _showDateRangePicker,
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: context.tc.cardElevated,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(LucideIcons.slidersHorizontal, size: 18, color: context.tc.textPrimary),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Date chip dropdown
                    InkWell(
                      onTap: _showDateRangePicker,
                      borderRadius: BorderRadius.circular(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: context.tc.cardElevated,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _dateRangeLabel,
                              style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.w500, color: context.tc.textPrimary),
                            ),
                            const SizedBox(width: 4),
                            Icon(LucideIcons.chevronDown, size: 18, color: context.tc.textSecondary),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Branch chip dropdown
                    Expanded(
                      child: InkWell(
                        onTap: _showStorePicker,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: context.tc.cardElevated,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  currentStoreName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.w500, color: context.tc.textPrimary),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(LucideIcons.chevronDown, size: 18, color: context.tc.textSecondary),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // 4 Tabs matching exact screenshot: Tổng hợp, Thu chi, Hàng hóa, Phòng bàn
              TabBar(
                controller: _tabController,
                indicatorColor: context.tc.primary,
                indicatorWeight: 3,
                labelColor: context.tc.primary,
                unselectedLabelColor: context.tc.textSecondary,
                labelStyle: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold),
                unselectedLabelStyle: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.normal),
                tabs: const [
                  Tab(text: 'Tổng hợp'),
                  Tab(text: 'Thu chi'),
                  Tab(text: 'Hàng hóa'),
                  Tab(text: 'Phòng bàn'),
                ],
              ),
            ],
          ),
        ),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: context.tc.primary))
          : _errorMessage != null && _bills.isEmpty && _tables.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(LucideIcons.cloudOff, size: 48, color: context.tc.danger),
                        const SizedBox(height: 12),
                        Text(
                          _errorMessage!,
                          textAlign: TextAlign.center,
                          style: GoogleFonts.beVietnamPro(fontSize: 14, color: context.tc.textSecondary),
                        ),
                        const SizedBox(height: 16),
                        ElevatedButton.icon(
                          onPressed: _refreshData,
                          icon: const Icon(LucideIcons.refreshCw, size: 18),
                          label: const Text('Thử lại ngay'),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  color: context.tc.primary,
                  onRefresh: _refreshData,
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildTongHopTab(),
                      _buildThuChiTab(),
                      _buildHangHoaTab(),
                      _buildPhongBanTab(),
                    ],
                  ),
                ),
    );
  }

  Future<void> _exportZReportExcel() async {
    try {
      final store = _stores.firstWhere(
        (s) => s.storeCode == _selectedStoreCode,
        orElse: () => _auth.currentStoreInfo ?? StoreInfoModel(storeCode: _auth.currentStoreCode, storeName: 'POS Trạm - ${_auth.currentStoreCode}'),
      );
      final z = ReportCalculator.generateEndOfDayZReport(
        bills: _rangeBills,
        shifts: _shifts,
        tables: _tables,
        storeCode: store.storeCode,
        storeName: store.storeName,
      );
      final t1 = z.tab1TongHop;
      final t2 = z.tab2ThuChi;
      final rows = [
        ['Tổng doanh thu (Gross sale)', ReportExportService.formatCurrency(t1.grossRevenue), 'VND'],
        ['Tổng giảm giá món', ReportExportService.formatCurrency(t1.itemDiscounts), 'VND'],
        ['Tổng giảm giá hóa đơn', ReportExportService.formatCurrency(t1.billDiscounts), 'VND'],
        ['Tổng chiết khấu / Giảm giá', ReportExportService.formatCurrency(t1.totalDiscount), 'VND'],
        ['Doanh thu sau chiết khấu', ReportExportService.formatCurrency(t1.afterDiscount), 'VND'],
        ['Tiền thuế GTGT (VAT)', ReportExportService.formatCurrency(t1.vatTotal), 'VND'],
        ['Doanh thu thuần (Net sale)', ReportExportService.formatCurrency(t1.netRevenue), 'VND'],
        ['Tiền hoàn trả hàng', ReportExportService.formatCurrency(t1.refundAmount), 'VND'],
        ['Doanh thu thực thu cuối ngày', ReportExportService.formatCurrency(t1.netRevenueWithoutRefund), 'VND'],
        ['Số hóa đơn đã thanh toán', t1.paidBillsCount, 'Đơn'],
        ['Doanh thu trung bình / đơn', ReportExportService.formatCurrency(t1.avgRevenuePerBill), 'VND/đơn'],
        ['Tổng số lượng khách', t1.totalGuests, 'Khách'],
        ['Bán hàng thu tiền mặt', ReportExportService.formatCurrency(t2.cashSales), 'VND'],
        ['Bán hàng chuyển khoản QR', ReportExportService.formatCurrency(t2.transferSales), 'VND'],
        ['Bán hàng qua thẻ / POS', ReportExportService.formatCurrency(t2.cardSales), 'VND'],
        ['Tổng tiền thu bán hàng', ReportExportService.formatCurrency(t2.totalRevenue), 'VND'],
        ['Tổng thu nộp tiền vào quỹ', ReportExportService.formatCurrency(t2.cashInTotal), 'VND'],
        ['Tổng chi rút tiền quỹ', ReportExportService.formatCurrency(t2.cashOutTotal), 'VND'],
        ['Tổng tiền hoàn trả khách', ReportExportService.formatCurrency(t2.refundTotal), 'VND'],
        ['Số hóa đơn đã hủy', t1.cancelledBillsCount, 'Đơn'],
        ['Giá trị hóa đơn hủy', ReportExportService.formatCurrency(t1.cancelledBillsAmount), 'VND'],
        ['Số món xóa / hủy', t1.deletedItemsCount, 'Món'],
        ['Tổng tiền xóa / hủy món', ReportExportService.formatCurrency(t1.deletedItemsAmount), 'VND'],
      ];
      final now = DateTime.now();
      final start = _customStartDate ?? DateTime(now.year, now.month, now.day);
      final end = _customEndDate ?? start;
      final path = await ReportExportService.exportToExcel(
        reportCode: 'BC_CUOINGAY_Z',
        reportTitle: 'BÁO CÁO CUỐI NGÀY (Z-REPORT)',
        storeCode: store.storeCode,
        storeName: store.storeName,
        storeAddress: store.address,
        storePhone: store.phone,
        startDate: start,
        endDate: end,
        headers: ['Chỉ tiêu đối soát cuối ngày', 'Giá trị', 'Đơn vị tính'],
        rows: rows,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã xuất Excel: ${path.split("/").last}'), backgroundColor: AppColors.success),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất Excel: $e'), backgroundColor: AppColors.danger),
        );
      }
    }
  }

  Future<void> _exportZReportPdf() async {
    try {
      final store = _stores.firstWhere(
        (s) => s.storeCode == _selectedStoreCode,
        orElse: () => _auth.currentStoreInfo ?? StoreInfoModel(storeCode: _auth.currentStoreCode, storeName: 'POS Trạm - ${_auth.currentStoreCode}'),
      );
      final z = ReportCalculator.generateEndOfDayZReport(
        bills: _rangeBills,
        shifts: _shifts,
        tables: _tables,
        storeCode: store.storeCode,
        storeName: store.storeName,
      );
      final t1 = z.tab1TongHop;
      final t2 = z.tab2ThuChi;
      final rows = [
        ['Tổng doanh thu (Gross sale)', ReportExportService.formatCurrency(t1.grossRevenue), 'VND'],
        ['Tổng giảm giá món', ReportExportService.formatCurrency(t1.itemDiscounts), 'VND'],
        ['Tổng giảm giá hóa đơn', ReportExportService.formatCurrency(t1.billDiscounts), 'VND'],
        ['Tổng chiết khấu / Giảm giá', ReportExportService.formatCurrency(t1.totalDiscount), 'VND'],
        ['Doanh thu sau chiết khấu', ReportExportService.formatCurrency(t1.afterDiscount), 'VND'],
        ['Tiền thuế GTGT (VAT)', ReportExportService.formatCurrency(t1.vatTotal), 'VND'],
        ['Doanh thu thuần (Net sale)', ReportExportService.formatCurrency(t1.netRevenue), 'VND'],
        ['Tiền hoàn trả hàng', ReportExportService.formatCurrency(t1.refundAmount), 'VND'],
        ['Doanh thu thực thu cuối ngày', ReportExportService.formatCurrency(t1.netRevenueWithoutRefund), 'VND'],
        ['Số hóa đơn đã thanh toán', t1.paidBillsCount, 'Đơn'],
        ['Doanh thu trung bình / đơn', ReportExportService.formatCurrency(t1.avgRevenuePerBill), 'VND/đơn'],
        ['Tổng số lượng khách', t1.totalGuests, 'Khách'],
        ['Bán hàng thu tiền mặt', ReportExportService.formatCurrency(t2.cashSales), 'VND'],
        ['Bán hàng chuyển khoản QR', ReportExportService.formatCurrency(t2.transferSales), 'VND'],
        ['Bán hàng qua thẻ / POS', ReportExportService.formatCurrency(t2.cardSales), 'VND'],
        ['Tổng tiền thu bán hàng', ReportExportService.formatCurrency(t2.totalRevenue), 'VND'],
        ['Tổng thu nộp tiền vào quỹ', ReportExportService.formatCurrency(t2.cashInTotal), 'VND'],
        ['Tổng chi rút tiền quỹ', ReportExportService.formatCurrency(t2.cashOutTotal), 'VND'],
        ['Tổng tiền hoàn trả khách', ReportExportService.formatCurrency(t2.refundTotal), 'VND'],
        ['Số hóa đơn đã hủy', t1.cancelledBillsCount, 'Đơn'],
        ['Giá trị hóa đơn hủy', ReportExportService.formatCurrency(t1.cancelledBillsAmount), 'VND'],
        ['Số món xóa / hủy', t1.deletedItemsCount, 'Món'],
        ['Tổng tiền xóa / hủy món', ReportExportService.formatCurrency(t1.deletedItemsAmount), 'VND'],
      ];
      final now = DateTime.now();
      final start = _customStartDate ?? DateTime(now.year, now.month, now.day);
      final end = _customEndDate ?? start;
      final path = await ReportExportService.exportToPdf(
        reportCode: 'BC_CUOINGAY_Z',
        reportTitle: 'BÁO CÁO CUỐI NGÀY (Z-REPORT)',
        storeCode: store.storeCode,
        storeName: store.storeName,
        storeAddress: store.address,
        storePhone: store.phone,
        startDate: start,
        endDate: end,
        headers: ['Chỉ tiêu đối soát cuối ngày', 'Giá trị', 'Đơn vị tính'],
        rows: rows,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã xuất PDF: ${path.split("/").last}'), backgroundColor: AppColors.success),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Lỗi xuất PDF: $e'), backgroundColor: AppColors.danger),
        );
      }
    }
  }

  // ==================== TAB 1: TỔNG HỢP ====================
  Widget _buildTongHopTab() {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        // Ô DOANH THU ƯỚC TÍNH NGÀY = TỔNG DOANH THU + ĐƠN ĐANG PHỤC VỤ
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.tc.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.tc.primary, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: context.tc.primary.withValues(alpha: 0.08),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: context.tc.primary,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'KPI TRỌNG TÂM',
                          style: GoogleFonts.beVietnamPro(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Doanh thu ước tính ngày',
                        style: GoogleFonts.beVietnamPro(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: context.tc.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  Icon(LucideIcons.calculator, color: context.tc.primary, size: 20),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                FormatUtils.vnd(_netRevenue + _servingEstimatedRevenue),
                style: GoogleFonts.beVietnamPro(
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                  color: context.tc.primary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Công thức: Tổng doanh thu (${FormatUtils.vnd(_netRevenue)}) + Đang phục vụ (${FormatUtils.vnd(_servingEstimatedRevenue)} từ ${_servingTables.length} bàn)',
                style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
              ),
            ],
          ),
        ),

        const SizedBox(height: 8),

        // 1. TỔNG KẾT BÁN HÀNG
        _buildSectionCard(
          title: 'TỔNG KẾT BÁN HÀNG',
          rows: [
            _buildReportRow(
              'Doanh thu tổng (thực nhận)',
              FormatUtils.vnd(_netRevenue),
              subtitle: 'Đã trừ mọi giảm giá / khuyến mãi • gồm ${FormatUtils.vnd(_vatTotal)} tiền thuế VAT',
              isBold: true,
              color: const Color(0xFF7E2930),
            ),
            _buildReportRow('Tổng tiền hàng (trước giảm giá)', FormatUtils.vnd(_grossRevenue)),
            _buildReportRow('Tổng giảm giá món', FormatUtils.vnd(_itemDiscounts)),
            _buildReportRow('Tổng giảm giá hóa đơn / Điểm', FormatUtils.vnd(_billDiscounts)),
            _buildReportRow(
              'Tổng tiền giảm giá',
              FormatUtils.vnd(_totalDiscount),
              isBold: true,
              color: const Color(0xFFC93B2B),
            ),
            _buildReportRow('Doanh thu sau giảm giá (Pre-VAT)', FormatUtils.vnd(_afterDiscount)),
            _buildReportRow(
              'Doanh thu ước tính cả ngày',
              FormatUtils.vnd(_netRevenue + _servingEstimatedRevenue),
              subtitle: 'Tổng doanh thu + Đơn đang phục vụ',
              isBold: true,
              color: const Color(0xFFC47820),
            ),
            _buildReportRow('Thu khác', '0 đ'),
            _buildReportRow(
              'Trả hàng / Hoàn tiền',
              FormatUtils.vnd(_refundAmount),
              color: const Color(0xFFC93B2B),
            ),
            _buildReportRow(
              'Doanh thu thực thu cuối ngày',
              FormatUtils.vnd(_netRevenueWithoutRefund),
              subtitle: 'Doanh thu thuần trừ tiền hoàn trả',
              isBold: true,
              color: const Color(0xFF146A65),
            ),
          ],
        ),

        const SizedBox(height: 12),

        // 2. ĐANG PHỤC VỤ >
        _buildSectionCard(
          title: 'ĐANG PHỤC VỤ',
          trailingIcon: LucideIcons.chevronRight,
          onTitleTap: _showServingTablesSheet,
          rows: [
            _buildReportRow('Đơn đang phục vụ', '${_servingTables.length} bàn'),
            _buildReportRow('Số lượng sản phẩm', '$_servingItemsCount món'),
            _buildReportRow('Số khách', '$_servingGuestsCount người'),
            _buildReportRow(
              'Doanh thu ước tính',
              FormatUtils.vnd(_servingEstimatedRevenue),
              isBold: true,
              color: const Color(0xFFC47820),
            ),
          ],
        ),

        const SizedBox(height: 12),

        // 3. HÓA ĐƠN
        _buildSectionCard(
          title: 'HÓA ĐƠN',
          trailingIcon: LucideIcons.chevronRight,
          onTitleTap: _openBillHistory,
          rows: [
            _buildReportRow('Số hóa đơn hoàn tất', '${_paidBills.length} đơn', isBold: true),
            _buildReportRow('Số khách phục vụ', '$_totalPaidGuests người'),
            _buildReportRow('Doanh thu TB / Đơn', FormatUtils.vnd(_avgRevenuePerBill), isBold: true),
          ],
        ),

        const SizedBox(height: 12),

        // 4. HỦY ĐƠN & XÓA MÓN (KIỂM TOÁN THẤT THOÁT)
        Builder(builder: (context) {
          final deleted = ReportCalculator.calculateDeletedItems(_rangeBills);
          final cancelLoss = _cancelledBills.fold(0, (s, b) => s + ReportCalculator.cancelledBillValue(b));
          return _buildSectionCard(
            title: 'HỦY ĐƠN & XÓA MÓN (KIỂM TOÁN THẤT THOÁT)',
            rows: [
              _buildReportRow('Số lượng đơn hủy', '${_cancelledBills.length} đơn'),
              _buildReportRow(
                'Giá trị đơn hủy',
                FormatUtils.vnd(cancelLoss),
                color: cancelLoss > 0 ? const Color(0xFFC93B2B) : null,
                isBold: true,
              ),
              _buildReportRow('Số món xóa / hủy', '${deleted.count} món'),
              _buildReportRow(
                'Tổng tiền xóa / hủy món',
                FormatUtils.vnd(deleted.amount),
                color: deleted.amount > 0 ? const Color(0xFFC93B2B) : null,
                isBold: true,
              ),
            ],
          );
        }),

        const SizedBox(height: 24),
      ],
    );
  }

  // ==================== TAB 2: THU CHI ====================
  Widget _buildThuChiTab() {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        _buildSectionCard(
          title: 'PHƯƠNG THỨC THANH TOÁN BÁN HÀNG',
          rows: [
            _buildReportRow('Tiền mặt (CASH)', FormatUtils.vnd(_cashSales), isBold: true, color: const Color(0xFF146A65)),
            _buildReportRow('Chuyển khoản VietQR', FormatUtils.vnd(_qrSales), isBold: true, color: const Color(0xFF1877F2)),
            if (_cardSales > 0)
              _buildReportRow('Thẻ ngân hàng / POS', FormatUtils.vnd(_cardSales), isBold: true, color: const Color(0xFFD97706)),
            const Divider(height: 16),
            _buildReportRow(
              'TỔNG THỰC THU BÁN HÀNG',
              FormatUtils.vnd(_netRevenue),
              isBold: true,
              color: const Color(0xFF7E2930),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _buildSectionCard(
          title: 'DÒNG TIỀN KÉT & THUẾ',
          rows: [
            _buildReportRow('Tiền nộp thêm vào két (Cash In)', FormatUtils.vnd(_totalCashIn)),
            _buildReportRow('Tiền chi vặt từ két (Cash Out)', FormatUtils.vnd(_totalCashOut), color: const Color(0xFFC93B2B)),
            _buildReportRow('Tổng tiền hoàn lại khách (Refund)', FormatUtils.vnd(_refundAmount), color: const Color(0xFFC93B2B)),
            _buildReportRow('Tiền thuế GTGT (VAT) chốt trên bill', FormatUtils.vnd(_vatTotal)),
            _buildReportRow('Tổng chiết khấu / Khuyến mãi', FormatUtils.vnd(_totalDiscount), color: const Color(0xFFC93B2B)),
          ],
        ),
        if (_auth.canViewAllShifts) ..._buildPerAccountShiftSection(),
        const SizedBox(height: 24),
      ],
    );
  }

  // ==================== TAB 3: HÀNG HÓA (ĐANG PHỤC VỤ & ĐÃ BÁN RA) ====================
  Widget _buildHangHoaTab() {
    final servingList = _servingProductList;
    final totalServingQty = servingList.fold<int>(0, (s, it) => s + (it['quantity'] as int));
    final totalServingRev = servingList.fold<int>(0, (s, it) => s + (it['revenue'] as int));

    final soldList = _productSalesList;
    final totalSoldQty = soldList.fold<int>(0, (s, it) => s + (it['quantity'] as int));
    final totalSoldRev = soldList.fold<int>(0, (s, it) => s + (it['revenue'] as int));

    return Column(
      children: [
        // Section Pills Header: [ Đang phục vụ ] vs [ Đã bán ra ]
        Container(
          color: context.tc.card,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          child: Container(
            decoration: BoxDecoration(
              color: context.tc.cardElevated,
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.all(4),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () {
                      if (_productSection != 'SERVING') {
                        setState(() => _productSection = 'SERVING');
                      }
                    },
                    borderRadius: BorderRadius.circular(9),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      decoration: BoxDecoration(
                        color: _productSection == 'SERVING' ? context.tc.card : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: _productSection == 'SERVING'
                            ? const [BoxShadow(color: Color(0x12000000), blurRadius: 4, offset: Offset(0, 1))]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            LucideIcons.utensilsCrossed,
                            size: 16,
                            color: _productSection == 'SERVING' ? context.tc.primary : context.tc.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Flexible(child: Text(
                            'Đang phục vụ ($totalServingQty)',
                            style: GoogleFonts.beVietnamPro(
                              fontSize: 13,
                              fontWeight: _productSection == 'SERVING' ? FontWeight.bold : FontWeight.w600,
                              color: _productSection == 'SERVING' ? context.tc.primary : context.tc.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: InkWell(
                    onTap: () {
                      if (_productSection != 'SOLD') {
                        setState(() => _productSection = 'SOLD');
                      }
                    },
                    borderRadius: BorderRadius.circular(9),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      decoration: BoxDecoration(
                        color: _productSection == 'SOLD' ? context.tc.card : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: _productSection == 'SOLD'
                            ? const [BoxShadow(color: Color(0x12000000), blurRadius: 4, offset: Offset(0, 1))]
                            : null,
                      ),
                      alignment: Alignment.center,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            LucideIcons.package,
                            size: 16,
                            color: _productSection == 'SOLD' ? context.tc.primary : context.tc.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Flexible(child: Text(
                            'Đã bán ra ($totalSoldQty)',
                            style: GoogleFonts.beVietnamPro(
                              fontSize: 13,
                              fontWeight: _productSection == 'SOLD' ? FontWeight.bold : FontWeight.w600,
                              color: _productSection == 'SOLD' ? context.tc.primary : context.tc.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // Section Content
        if (_productSection == 'SERVING')
          Expanded(child: _buildServingProductSection(servingList, totalServingQty, totalServingRev))
        else
          Expanded(child: _buildSoldProductSection(soldList, totalSoldQty, totalSoldRev)),
      ],
    );
  }

  Widget _buildServingProductSection(List<Map<String, dynamic>> list, int totalQty, int totalRev) {
    return Column(
      children: [
        // Search & Filter header for Serving
        Container(
          color: context.tc.card,
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: 'Tìm món đang phục vụ...',
                        prefixIcon: const Icon(LucideIcons.search, size: 20),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        filled: true,
                        fillColor: context.tc.cardElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onChanged: (v) => setState(() => _productSearch = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PopupMenuButton<String>(
                    initialValue: _sortBy,
                    tooltip: 'Sắp xếp',
                    icon: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: context.tc.cardElevated,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(LucideIcons.arrowDownWideNarrow, color: context.tc.primary),
                    ),
                    onSelected: (val) => setState(() => _sortBy = val),
                    itemBuilder: (ctx) => const [
                      PopupMenuItem(value: 'QTY_DESC', child: Text('Số lượng nhiều nhất')),
                      PopupMenuItem(value: 'REV_DESC', child: Text('Ước tính doanh thu cao nhất')),
                      PopupMenuItem(value: 'NAME_ASC', child: Text('Tên món A-Z')),
                    ],
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: _exportHangHoaExcel,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: context.bg(const Color(0xFFE8F5E9)),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.green.shade300),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(LucideIcons.download, size: 16, color: Colors.green),
                          const SizedBox(width: 4),
                          Text(
                            'Excel',
                            style: GoogleFonts.beVietnamPro(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: context.ink(Colors.green.shade800),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Summary stats row
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      '${list.length} món • ${_servingTables.length} bàn đang gọi',
                      style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary, fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    'Tổng: $totalQty phần • ${FormatUtils.vnd(totalRev)}',
                    style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: context.tc.primary),
                  ),
                ],
              ),
            ],
          ),
        ),
        const Divider(height: 1),

        // Serving Product List
        Expanded(
          child: list.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.utensilsCrossed, size: 50, color: context.tc.textHint),
                      const SizedBox(height: 10),
                      Text(
                        'Hiện không có món nào đang phục vụ trên bàn',
                        style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary),
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) {
                    final item = list[i];
                    final qty = item['quantity'] as int;
                    final rev = item['revenue'] as int;
                    final sentKitchen = item['sentKitchenQty'] as int;
                    final unsentKitchen = item['unsentKitchenQty'] as int;
                    final tablesMap = item['tables'] as Map<String, int>? ?? {};

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.tc.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.tc.borderLight),
                        boxShadow: const [
                          BoxShadow(color: Color(0x04000000), blurRadius: 4, offset: Offset(0, 1)),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: i < 3 ? context.tc.primary : context.tc.borderLight,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                    color: i < 3 ? Colors.white : context.tc.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item['name'] as String? ?? '',
                                      style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold),
                                    ),
                                    Text(
                                      'Đơn giá: ${FormatUtils.vnd(item['unitPrice'])} • Đang phục vụ: $qty phần',
                                      style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '$qty phần',
                                    style: GoogleFonts.beVietnamPro(
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                      color: context.tc.primary,
                                    ),
                                  ),
                                  Text(
                                    'Ước tính: ${FormatUtils.vnd(rev)}',
                                    style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                                  ),
                                ],
                              ),
                            ],
                          ),

                          // Kitchen status badges & Tables breakdown chips
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              if (sentKitchen > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: context.bg(const Color(0xFFE8F5E9)),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: Colors.green.shade200),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(LucideIcons.circleCheck, size: 12, color: Colors.green),
                                      const SizedBox(width: 4),
                                      Flexible(child: Text(
                                        'Đã gửi bếp: $sentKitchen',
                                        style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.w600, color: context.ink(Colors.green.shade800)),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      )),
                                    ],
                                  ),
                                ),
                              if (unsentKitchen > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: context.bg(const Color(0xFFFFF3E0)),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: Colors.orange.shade200),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(LucideIcons.hourglass, size: 12, color: Colors.orange),
                                      const SizedBox(width: 4),
                                      Flexible(child: Text(
                                        'Chưa gửi bếp: $unsentKitchen',
                                        style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.w600, color: context.ink(Colors.orange.shade900)),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      )),
                                    ],
                                  ),
                                ),
                              for (final e in tablesMap.entries)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: context.tc.cardElevated,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '${e.key}: ${e.value} phần',
                                    style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textPrimary, fontWeight: FontWeight.w500),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildSoldProductSection(List<Map<String, dynamic>> list, int totalQty, int totalRev) {
    return Column(
      children: [
        // Search & Filter header
        Container(
          color: context.tc.card,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      decoration: InputDecoration(
                        hintText: 'Tìm theo tên hoặc mã món...',
                        prefixIcon: const Icon(LucideIcons.search, size: 20),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        filled: true,
                        fillColor: context.tc.cardElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onChanged: (v) => setState(() => _productSearch = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PopupMenuButton<String>(
                    initialValue: _sortBy,
                    tooltip: 'Sắp xếp',
                    icon: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: context.tc.cardElevated,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(LucideIcons.arrowDownWideNarrow, color: context.tc.primary),
                    ),
                    onSelected: (val) => setState(() => _sortBy = val),
                    itemBuilder: (ctx) => [
                      PopupMenuItem(
                        value: _productViewMode == 'AMOUNT' ? 'REV_DESC' : 'QTY_DESC',
                        child: Text(_productViewMode == 'AMOUNT' ? 'Doanh thu cao nhất' : 'Số lượng bán nhiều nhất'),
                      ),
                      PopupMenuItem(
                        value: _productViewMode == 'AMOUNT' ? 'QTY_DESC' : 'REV_DESC',
                        child: Text(_productViewMode == 'AMOUNT' ? 'Số lượng bán nhiều nhất' : 'Doanh thu cao nhất'),
                      ),
                      const PopupMenuItem(value: 'NAME_ASC', child: Text('Tên món A-Z')),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Staff filter chip & Export Excel row
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: _showStaffPicker,
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: _selectedStaff != 'ALL' ? context.bg(const Color(0xFFFBECEE)) : context.tc.cardElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _selectedStaff != 'ALL' ? context.tc.primary : Colors.transparent,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.user,
                              size: 16,
                              color: _selectedStaff != 'ALL' ? context.tc.primary : context.tc.textPrimary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _selectedStaff == 'ALL' ? 'Tất cả nhân viên (${_staffList.length})' : _selectedStaff,
                                style: GoogleFonts.beVietnamPro(
                                  fontSize: 12,
                                  fontWeight: _selectedStaff != 'ALL' ? FontWeight.bold : FontWeight.w500,
                                  color: _selectedStaff != 'ALL' ? context.tc.primary : context.tc.textPrimary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Icon(LucideIcons.chevronDown, size: 18, color: context.tc.textSecondary),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: _exportHangHoaExcel,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: context.bg(const Color(0xFFE8F5E9)),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.green.shade300),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(LucideIcons.download, size: 16, color: Colors.green),
                          const SizedBox(width: 4),
                          Text(
                            'Xuất Excel',
                            style: GoogleFonts.beVietnamPro(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: context.ink(Colors.green.shade800),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Segmented Toggle: [Số tiền bán] vs [Số lượng bán]
              Container(
                decoration: BoxDecoration(
                  color: context.tc.cardElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: const EdgeInsets.all(3),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () {
                          if (_productViewMode != 'AMOUNT') {
                            setState(() {
                              _productViewMode = 'AMOUNT';
                              _sortBy = 'REV_DESC';
                            });
                          }
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: _productViewMode == 'AMOUNT' ? context.tc.card : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: _productViewMode == 'AMOUNT'
                                ? const [BoxShadow(color: Color(0x12000000), blurRadius: 4, offset: Offset(0, 1))]
                                : null,
                          ),
                          alignment: Alignment.center,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                LucideIcons.circleDollarSign,
                                size: 16,
                                color: _productViewMode == 'AMOUNT' ? context.tc.primary : context.tc.textPrimary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Số tiền bán',
                                style: GoogleFonts.beVietnamPro(
                                  fontSize: 13,
                                  fontWeight: _productViewMode == 'AMOUNT' ? FontWeight.bold : FontWeight.w500,
                                  color: _productViewMode == 'AMOUNT' ? context.tc.primary : context.tc.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () {
                          if (_productViewMode != 'QUANTITY') {
                            setState(() {
                              _productViewMode = 'QUANTITY';
                              _sortBy = 'QTY_DESC';
                            });
                          }
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: _productViewMode == 'QUANTITY' ? context.tc.card : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: _productViewMode == 'QUANTITY'
                                ? const [BoxShadow(color: Color(0x12000000), blurRadius: 4, offset: Offset(0, 1))]
                                : null,
                          ),
                          alignment: Alignment.center,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                LucideIcons.package,
                                size: 16,
                                color: _productViewMode == 'QUANTITY' ? context.tc.primary : context.tc.textPrimary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Số lượng bán',
                                style: GoogleFonts.beVietnamPro(
                                  fontSize: 13,
                                  fontWeight: _productViewMode == 'QUANTITY' ? FontWeight.bold : FontWeight.w500,
                                  color: _productViewMode == 'QUANTITY' ? context.tc.primary : context.tc.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 10),
              // Summary stats row
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(child: Text(
                    _productViewMode == 'AMOUNT'
                        ? '${list.length} món • Tổng: $totalQty phần'
                        : '${list.length} món • Doanh số: ${FormatUtils.vnd(totalRev)}',
                    style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Text(
                    _productViewMode == 'AMOUNT'
                        ? 'Doanh số: ${FormatUtils.vnd(totalRev)}'
                        : 'Tổng bán: $totalQty phần',
                    style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: context.tc.primary),
                  ),
                ],
              ),
            ],
          ),
        ),
        const Divider(height: 1),

        // Product list
        Expanded(
          child: list.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.package, size: 50, color: context.tc.textHint),
                      const SizedBox(height: 10),
                      Text(
                        'Không có dữ liệu hàng hóa bán ra trong kỳ',
                        style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary),
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) {
                    final item = list[i];
                    final qty = item['quantity'] as int;
                    final rev = item['revenue'] as int;

                    // Calculate percentage based on active view mode
                    final double pctNum = _productViewMode == 'AMOUNT'
                        ? (totalRev > 0 ? (rev / totalRev * 100) : 0.0)
                        : (totalQty > 0 ? (qty / totalQty * 100) : 0.0);
                    final pct = pctNum.toStringAsFixed(1);

                    final staffSales = item['staffSales'] as Map<String, int>? ?? {};
                    String staffLabel = '';
                    if (_selectedStaff != 'ALL') {
                      staffLabel = 'NV bán: $_selectedStaff';
                    } else if (staffSales.isNotEmpty) {
                      staffLabel = 'NV: ${staffSales.entries.map((e) => "${e.key} (${e.value})").join(", ")}';
                    }

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.tc.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.tc.borderLight),
                        boxShadow: const [
                          BoxShadow(color: Color(0x04000000), blurRadius: 4, offset: Offset(0, 1)),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: i < 3 ? context.tc.primary : context.tc.borderLight,
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${i + 1}',
                              style: TextStyle(
                                color: i < 3 ? Colors.white : context.tc.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item['name'] as String? ?? '',
                                  style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  _productViewMode == 'AMOUNT'
                                      ? 'Đơn giá: ${FormatUtils.vnd(item['unitPrice'])} • $qty phần bán ra'
                                      : 'Đơn giá: ${FormatUtils.vnd(item['unitPrice'])} • Doanh thu: ${FormatUtils.vnd(rev)}',
                                  style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
                                ),
                                if (staffLabel.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      staffLabel,
                                      style: GoogleFonts.beVietnamPro(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: context.tc.primary,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                _productViewMode == 'AMOUNT' ? FormatUtils.vnd(rev) : '$qty phần',
                                style: GoogleFonts.beVietnamPro(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: context.tc.primary,
                                ),
                              ),
                              Text(
                                'Tỷ trọng: $pct%',
                                style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ==================== TAB 4: PHÒNG BÀN ====================
  Widget _buildPhongBanTab() {
    final list = _tableSalesList;
    final totalRev = list.fold<int>(0, (s, it) => s + (it['revenue'] as int));

    return list.isEmpty
        ? Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(LucideIcons.armchair, size: 50, color: context.tc.textHint),
                const SizedBox(height: 10),
                Text('Chưa có dữ liệu bàn nào trong kỳ', style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary)),
              ],
            ),
          )
        : ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (ctx, i) {
              final t = list[i];
              final orders = t['orderCount'] as int;
              final rev = t['revenue'] as int;
              final pct = totalRev > 0 ? (rev / totalRev * 100).toStringAsFixed(1) : '0.0';

              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: context.tc.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: context.tc.borderLight),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: context.tc.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(LucideIcons.armchair, color: context.tc.primary, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${t['tableName']} (${t['zone']})',
                              style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold)),
                          Text('$orders lượt khách hoàn tất',
                              style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary)),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(FormatUtils.vnd(rev),
                            style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold, color: context.tc.primary)),
                        Text('Tỷ trọng: $pct%', style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary)),
                      ],
                    ),
                  ],
                ),
              );
            },
          );
  }

  // ==================== REUSABLE CARD & ROW BUILDERS ====================
  /// Chuyển sang trang Hóa đơn của màn Quản lý (tab "Hóa đơn"); tài khoản không vào được màn Quản lý → Lịch sử hóa đơn.
  /// Giống mục "Lịch sử hóa đơn đã thanh toán" ở menu Phòng bàn.
  void _openBillHistory() {
    if (_auth.canAccessManagerHub) {
      context.go(ManagerHubScreen.location(3));
    } else {
      context.push('/history');
    }
  }

  Widget _buildSectionCard({
    required String title,
    IconData? trailingIcon,
    VoidCallback? onTitleTap,
    required List<Widget> rows,
  }) {
    return Container(
      color: context.tc.card,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: onTitleTap,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  title,
                  style: GoogleFonts.beVietnamPro(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.tc.textSecondary,
                    letterSpacing: 0.3,
                  ),
                ),
                if (trailingIcon != null)
                  Icon(trailingIcon, size: 14, color: context.tc.textSecondary),
              ],
            ),
          ),
          const SizedBox(height: 6),
          ...rows,
        ],
      ),
    );
  }

  Widget _buildReportRow(
    String label,
    String value, {
    String? subtitle,
    bool isBold = false,
    Color? color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.tc.cardElevated, width: 1)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: GoogleFonts.beVietnamPro(
                  fontSize: 14,
                  fontWeight: isBold ? FontWeight.bold : FontWeight.w500,
                  color: context.tc.textPrimary,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                ),
              ],
            ],
          ),
          Flexible(child: Text(
            value,
            style: GoogleFonts.beVietnamPro(
              fontSize: 14,
              fontWeight: isBold ? FontWeight.bold : FontWeight.w600,
              color: color ?? context.tc.textPrimary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )),
        ],
      ),
    );
  }
}
