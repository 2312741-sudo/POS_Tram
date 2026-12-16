// lib/features/reports/reports_hub_screen.dart
// Trung tâm Báo cáo Tài chính & Vận hành Chuẩn mực POS Trạm
// Tuân thủ 100% đặc tả REPORT_SPEC.md (12 Báo cáo, lọc đa chiều, biểu đồ fl_chart, xuất Excel/PDF)

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/reports/bill_report_rows.dart';
import '../../core/reports/report_calculator.dart';
import '../../core/reports/promo_attribution.dart';
import '../../core/reports/report_date_utils.dart';
import '../../core/reports/report_export_service.dart';
import '../../core/reports/report_models.dart';
import '../../core/services/auth_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format_utils.dart';
import '../../data/models/app_models.dart';
import '../../data/models/user_model.dart';
import '../../data/services/firebase_service.dart';
import '../../core/domain/business_day.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

enum ReportKind {
  overview('BC_TONGHOP', 'Tổng quan Quản trị', LucideIcons.layoutDashboard),
  periodRevenue('BC_DOANHTHU_KY', 'Doanh thu theo kỳ', LucideIcons.chartLine),
  category('BC_NHOMHANG', 'Nhóm hàng / Danh mục', LucideIcons.shapes),
  product('BC_HANGHOA', 'Hiệu suất Món ăn', LucideIcons.utensils),
  staff('BC_NHANVIEN', 'Năng suất Nhân viên', LucideIcons.users),
  hourly('BC_KHUNGGIO', 'Khung giờ bán hàng', LucideIcons.clock),
  paymentMethods('BC_PTTT', 'Hình thức thanh toán', LucideIcons.creditCard),
  promotions('BC_KHUYENMAI', 'Khuyến mãi & Voucher', LucideIcons.badgePercent),
  campaigns('BC_CTKM', 'Theo chương trình KM', LucideIcons.megaphone),
  bills('BC_HOADON', 'Danh sách hóa đơn', LucideIcons.receiptText),
  billItems('BC_CHITIET_MON', 'Chi tiết món theo HĐ', LucideIcons.list),
  deletedItems('BC_XOAMON', 'Món bị xóa', LucideIcons.shoppingCart),
  cancellations('BC_HUYMON', 'Hủy món & Hủy đơn', LucideIcons.monitorX),
  cashShifts('BC_CAKET', 'Ca két & Chênh lệch', LucideIcons.wallet),
  grossProfit('BC_LOINHUAN', 'Lợi nhuận gộp & COGS', LucideIcons.trendingUp),
  endOfDay('BC_CUOINGAY_Z', 'Cuối ngày (Z-Report)', LucideIcons.fileText);

  final String code;
  final String title;
  final IconData icon;
  const ReportKind(this.code, this.title, this.icon);
}

enum DateRangeFilter {
  today('Hôm nay'),
  yesterday('Hôm qua'),
  last7Days('7 ngày qua'),
  thisMonth('Tháng này'),
  lastMonth('Tháng trước'),
  custom('Tùy chọn');

  final String label;
  const DateRangeFilter(this.label);
}

class ReportsHubScreen extends StatefulWidget {
  final ReportKind initialReport;

  const ReportsHubScreen({
    super.key,
    this.initialReport = ReportKind.overview,
  });

  @override
  State<ReportsHubScreen> createState() => _ReportsHubScreenState();
}

class StaffFilterOption {
  final String id;
  final String displayName;
  final Set<String> aliases;

  const StaffFilterOption({
    required this.id,
    required this.displayName,
    required this.aliases,
  });
}

class _StaffOptionBuilder {
  final String label;
  final Set<String> aliases = {};

  _StaffOptionBuilder({required this.label});
}

class _ReportsHubScreenState extends State<ReportsHubScreen> {
  final _fb = FirebaseService();
  final _auth = AuthService();

  late ReportKind _selectedKind;
  DateRangeFilter _dateFilter = DateRangeFilter.today;
  DateTime _startDate = DateTime.now();
  DateTime _endDate = DateTime.now();

  String _selectedStoreCode = '';
  String _selectedShiftId = 'ALL';
  String _selectedStaff = 'ALL';
  bool _comparePreviousPeriod = false;

  bool _loading = true;
  bool _exporting = false;
  int _fetchSeq = 0;
  String? _errorMessage;
  Timer? _safetyTimer;
  StreamSubscription<List<BillModel>>? _billsSub;
  StreamSubscription<List<CashShiftModel>>? _shiftsSub;
  StreamSubscription<List<TableModel>>? _tablesSub;
  StreamSubscription<List<ProductModel>>? _productsSub;
  StreamSubscription<List<UserModel>>? _usersSub;

  List<BillModel> _allBills = [];
  List<CashShiftModel> _allShifts = [];
  List<TableModel> _tables = [];
  Map<int, ProductModel> _productsMap = {};
  List<StoreInfoModel> _stores = [];
  List<UserModel> _userList = [];

  // Sort & search for product report
  String _productSearchQuery = '';
  String _productSort = 'REV_DESC'; // REV_DESC, QTY_DESC, NAME_ASC

  // Lọc trạng thái cho báo cáo hóa đơn: ALL | PAID (Hoàn thành) | CANCELLED (Đã hủy)
  String _billStatusFilter = 'ALL';

  // Memoization cache để build() không duyệt lại toàn bộ hóa đơn nhiều lần
  List<BillModel>? _memoStaffBills;
  List<CashShiftModel>? _memoStaffShifts;
  List<UserModel>? _memoStaffUsers;
  List<StaffFilterOption> _cachedStaffFilterOptions = const [];

  List<BillModel>? _memoFilterBills;
  List<StaffFilterOption>? _memoFilterStaffOpts;
  ReportKind? _memoFilterKind;
  DateTime? _memoFilterStart;
  DateTime? _memoFilterEnd;
  String? _memoFilterShiftId;
  String? _memoFilterStaff;
  List<BillModel> _cachedCurrentBills = const [];

  List<BillModel>? _memoPrevBills;
  List<StaffFilterOption>? _memoPrevStaffOpts;
  ReportKind? _memoPrevKind;
  DateTime? _memoPrevStart;
  DateTime? _memoPrevEnd;
  String? _memoPrevShiftId;
  String? _memoPrevStaff;
  List<BillModel> _cachedPreviousBills = const [];

  @override
  void initState() {
    super.initState();
    _selectedKind = widget.initialReport;
    _selectedStoreCode = _auth.currentStoreCode.isNotEmpty ? _auth.currentStoreCode : _fb.currentStoreCode;
    _applyDateRange(DateRangeFilter.today, reload: false);
    _loadInitialData();
  }

  @override
  void dispose() {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    _shiftsSub?.cancel();
    _tablesSub?.cancel();
    _productsSub?.cancel();
    _usersSub?.cancel();
    super.dispose();
  }

  void _applyDateRange(DateRangeFilter filter, {bool reload = true}) {
    final now = BusinessDay.now(); // ngày kinh doanh (Cài đặt cửa hàng)
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _dateFilter = filter;
      switch (filter) {
        case DateRangeFilter.today:
          _startDate = today;
          _endDate = today;
          break;
        case DateRangeFilter.yesterday:
          final y = today.subtract(const Duration(days: 1));
          _startDate = y;
          _endDate = y;
          break;
        case DateRangeFilter.last7Days:
          _startDate = today.subtract(const Duration(days: 6));
          _endDate = today;
          break;
        case DateRangeFilter.thisMonth:
          _startDate = DateTime(today.year, today.month, 1);
          _endDate = today;
          break;
        case DateRangeFilter.lastMonth:
          final lastMonthEnd = DateTime(today.year, today.month, 0);
          _startDate = DateTime(lastMonthEnd.year, lastMonthEnd.month, 1);
          _endDate = lastMonthEnd;
          break;
        case DateRangeFilter.custom:
          break;
      }
    });
    if (reload) {
      _loadRangeData();
    }
  }

  Future<void> _loadInitialData({bool forceRefresh = false}) async {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    _shiftsSub?.cancel();
    _tablesSub?.cancel();
    _productsSub?.cancel();

    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      // Chỉ chi nhánh có quyền xem báo cáo THEO VAI TRÒ Ở CHI NHÁNH ĐÓ
      final stores = await _fb.getReportableStores();
      if (mounted) {
        setState(() {
          _stores = stores;
          if (_selectedStoreCode.isEmpty && stores.isNotEmpty) {
            _selectedStoreCode = stores.first.storeCode;
          }
        });
      }

      _tablesSub = _fb.tablesStream().listen((t) {
        if (mounted) setState(() => _tables = t);
      }, onError: (Object e) => debugPrint('Lỗi tải danh sách bàn: $e'));

      _productsSub = _fb.productsStream(storeCode: _selectedStoreCode).listen((prods) {
        if (mounted) {
          final map = <int, ProductModel>{};
          for (final p in prods) {
            if (p.effectiveId > 0) map[p.effectiveId] = p;
            if (p.id > 0) map[p.id] = p;
          }
          setState(() => _productsMap = map);
        }
      });

      _usersSub?.cancel();
      _usersSub = null;
      final usersStore = _selectedStoreCode;
      if (usersStore == _auth.currentStoreCode) {
        _usersSub = _fb.usersStream().listen((users) {
          if (mounted) setState(() => _userList = users);
        }, onError: (_) {});
        _fb.getUsers().then((users) {
          if (mounted && _userList.isEmpty) setState(() => _userList = users);
        }).catchError((_) {});
      } else {
        // Chi nhánh khác chi nhánh đang đăng nhập: tải tài khoản của đúng chi nhánh đang xem
        _fb.getUsersOfStore(usersStore).then((users) {
          if (mounted && usersStore == _selectedStoreCode) setState(() => _userList = users);
        }).catchError((_) {});
      }

      await _loadRangeData(forceRefresh: forceRefresh);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _errorMessage = 'Không thể tải dữ liệu: $e';
        });
      }
    }
  }

  Future<void> _loadRangeData({bool forceRefresh = false}) async {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    _shiftsSub?.cancel();
    _billsSub = null;
    _shiftsSub = null;

    final targetStore = _selectedStoreCode.isNotEmpty ? _selectedStoreCode : _auth.currentStoreCode;
    final isLiveToday = _dateFilter == DateRangeFilter.today &&
        !_comparePreviousPeriod &&
        targetStore == _auth.currentStoreCode;

    if (isLiveToday) {
      _fetchSeq++;
      setState(() {
        _loading = _allBills.isEmpty;
        _errorMessage = null;
      });
      _safetyTimer = Timer(const Duration(seconds: 6), () {
        if (mounted && _loading) {
          setState(() => _loading = false);
        }
      });

      _billsSub = _fb.myTodayBillsStream(storeCode: targetStore).listen((bills) {
        _safetyTimer?.cancel();
        if (mounted) {
          setState(() {
            _allBills = bills;
            _loading = false;
            _errorMessage = null;
          });
        }
      }, onError: (e) {
        if (mounted) {
          setState(() {
            _errorMessage = 'Lỗi tải hóa đơn: $e';
            _loading = false;
          });
        }
      });

      _shiftsSub = _fb.cashShiftsStream().listen((shifts) {
        if (mounted) setState(() => _allShifts = shifts);
      });
      return;
    }

    final days = _endDate.difference(_startDate).inDays + 1;
    final fetchStart = _comparePreviousPeriod ? _startDate.subtract(Duration(days: days)) : _startDate;
    final fetchEnd = _endDate;
    final seq = ++_fetchSeq;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      final results = await Future.wait<dynamic>([
        _fb.getStoreBills(
          storeCode: targetStore,
          startDate: fetchStart,
          endDate: fetchEnd,
          forceRefresh: forceRefresh,
        ),
        _fb.getCashShiftsInRange(
          storeCode: targetStore,
          startDate: fetchStart,
          endDate: fetchEnd,
        ),
      ]);
      if (!mounted || seq != _fetchSeq) return;
      final bills = results[0] as List<BillModel>;
      final shifts = results[1] as List<CashShiftModel>;
      setState(() {
        _allBills = _fb.scopeVisibleBills(bills);
        _allShifts = shifts;
        _loading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (mounted && seq == _fetchSeq) {
        setState(() {
          _loading = false;
          _errorMessage = 'Lỗi tải hóa đơn: $e';
        });
      }
    }
  }

  // ==================== FILTERING LOGIC ====================

  /// Danh sách nhân viên đầy đủ và không trùng lặp (hiển thị Họ và tên thay vì username)
  List<StaffFilterOption> get _staffFilterOptions {
    if (identical(_memoStaffBills, _allBills) &&
        identical(_memoStaffShifts, _allShifts) &&
        identical(_memoStaffUsers, _userList)) {
      return _cachedStaffFilterOptions;
    }
    _memoStaffBills = _allBills;
    _memoStaffShifts = _allShifts;
    _memoStaffUsers = _userList;

    final userToFull = <String, String>{};
    final fullToUser = <String, String>{};

    for (final u in _userList) {
      final un = u.username.trim().toLowerCase();
      final fn = u.fullName.trim();
      if (un.isNotEmpty && fn.isNotEmpty) {
        userToFull[un] = fn;
        fullToUser[fn.toLowerCase()] = u.username.trim();
      }
    }

    for (final s in _allShifts) {
      final un = s.staffUsername.trim().toLowerCase();
      final fn = s.staffFullName.trim();
      if (un.isNotEmpty && fn.isNotEmpty) {
        userToFull.putIfAbsent(un, () => fn);
        fullToUser.putIfAbsent(fn.toLowerCase(), () => s.staffUsername.trim());
      }
    }

    for (final b in _allBills) {
      final un = b.staffUsername.trim().toLowerCase();
      final fn = b.staffFullName.trim();
      if (un.isNotEmpty && fn.isNotEmpty) {
        userToFull.putIfAbsent(un, () => fn);
        fullToUser.putIfAbsent(fn.toLowerCase(), () => b.staffUsername.trim());
      }
      for (final it in b.items) {
        final iun = (it.orderedBy ?? '').trim().toLowerCase();
        final ifn = it.orderedByName.trim();
        if (iun.isNotEmpty && ifn.isNotEmpty) {
          userToFull.putIfAbsent(iun, () => ifn);
          fullToUser.putIfAbsent(ifn.toLowerCase(), () => (it.orderedBy ?? '').trim());
        }
      }
    }

    final staffMap = <String, _StaffOptionBuilder>{};

    void registerPerson(String? rawUser, String? rawFull) {
      final u = (rawUser ?? '').trim();
      final f = (rawFull ?? '').trim();
      if (u.isEmpty && f.isEmpty) return;

      final resolvedFull = f.isNotEmpty ? f : (u.isNotEmpty ? (userToFull[u.toLowerCase()] ?? '') : '');
      final label = resolvedFull.isNotEmpty ? resolvedFull : u;
      final groupKey = label.toLowerCase();

      final entry = staffMap.putIfAbsent(groupKey, () => _StaffOptionBuilder(label: label));
      if (u.isNotEmpty) {
        entry.aliases.add(u);
        entry.aliases.add(u.toLowerCase());
      }
      if (f.isNotEmpty) entry.aliases.add(f);
      if (resolvedFull.isNotEmpty) entry.aliases.add(resolvedFull);
      final mappedUser = fullToUser[label.toLowerCase()];
      if (mappedUser != null && mappedUser.isNotEmpty) {
        entry.aliases.add(mappedUser);
        entry.aliases.add(mappedUser.toLowerCase());
      }
    }

    for (final b in _allBills) {
      registerPerson(b.staffUsername, b.staffFullName);
      for (final it in b.items) {
        registerPerson(it.orderedBy, it.orderedByName);
      }
    }
    for (final s in _allShifts) {
      registerPerson(s.staffUsername, s.staffFullName);
    }
    for (final u in _userList) {
      registerPerson(u.username, u.fullName);
    }

    final list = staffMap.values.map((e) => StaffFilterOption(
      id: e.label,
      displayName: e.label,
      aliases: e.aliases,
    )).toList();

    // Chỉ giữ người còn tài khoản (bỏ tài khoản đã xóa còn sót trong hóa đơn/ca cũ)
    if (_userList.isNotEmpty) {
      final active = <String>{
        for (final u in _userList) ...[
          if (u.username.trim().isNotEmpty) u.username.trim().toLowerCase(),
          if (u.fullName.trim().isNotEmpty) u.fullName.trim().toLowerCase(),
        ],
      };
      list.removeWhere((o) => !o.aliases.any((a) => active.contains(a.trim().toLowerCase())));
    }

    list.sort((a, b) => a.displayName.compareTo(b.displayName));
    _cachedStaffFilterOptions = list;
    return _cachedStaffFilterOptions;
  }

  /// Lọc danh sách hóa đơn theo Store, Ngày, Ca và Nhân viên
  List<BillModel> _filterBills(List<BillModel> bills, {DateTime? customStart, DateTime? customEnd, bool? cashierOnly}) {
    final start = customStart ?? _startDate;
    final end = customEnd ?? _endDate;

    final dateFiltered = bills.where((b) {
      final dt = ReportDateUtils.billDateTime(b);
      return ReportDateUtils.isInRange(dt, start, end);
    }).toList();

    final onlyCashier = cashierOnly ??
        (_selectedKind == ReportKind.promotions || _selectedKind == ReportKind.campaigns);

    final selectedOpt = _staffFilterOptions.firstWhere(
      (o) => o.id == _selectedStaff,
      orElse: () => StaffFilterOption(id: _selectedStaff, displayName: _selectedStaff, aliases: {_selectedStaff}),
    );

    // Báo cáo khuyến mãi / chương trình: lọc nhân viên theo NGƯỜI BẤM MÓN được ưu đãi (combo tính cho người bấm món
    // được giảm, không phải thu ngân) — mỗi hóa đơn chỉ giữ phần khuyến mãi của người đó (PromoAttribution).
    if (onlyCashier) {
      final byShift = ReportCalculator.filterHubBills(dateFiltered, shiftId: _selectedShiftId);
      if (_selectedStaff == 'ALL') return byShift;
      return PromoAttribution.attributeBillsToStaff(
        byShift,
        PromoAttribution.matcher(_selectedStaff, selectedOpt.aliases),
      );
    }

    // Báo cáo hàng hóa (nhóm hàng, món, chi tiết món): lọc nhân viên theo NGƯỜI BẤM MÓN — chỉ giữ món người đó bấm,
    // tiền hóa đơn tính lại theo các món đó (không lấy cả hóa đơn người đó thu tiền / có bấm 1 món).
    if (_selectedStaff != 'ALL' && _goodsKinds.contains(_selectedKind) && cashierOnly == null) {
      return PromoAttribution.goodsBillsForStaff(
        ReportCalculator.filterHubBills(dateFiltered, shiftId: _selectedShiftId),
        PromoAttribution.matcher(_selectedStaff, selectedOpt.aliases),
      );
    }

    return ReportCalculator.filterHubBills(
      dateFiltered,
      shiftId: _selectedShiftId,
      staff: _selectedStaff,
      staffAliases: _selectedStaff == 'ALL' ? null : selectedOpt.aliases,
    );
  }

  static const _goodsKinds = {ReportKind.category, ReportKind.product, ReportKind.billItems};

  /// Danh sách hóa đơn của kỳ hiện tại
  List<BillModel> get _currentBills {
    final opts = _staffFilterOptions;
    if (identical(_memoFilterBills, _allBills) &&
        identical(_memoFilterStaffOpts, opts) &&
        _memoFilterKind == _selectedKind &&
        _memoFilterStart == _startDate &&
        _memoFilterEnd == _endDate &&
        _memoFilterShiftId == _selectedShiftId &&
        _memoFilterStaff == _selectedStaff) {
      return _cachedCurrentBills;
    }
    _memoFilterBills = _allBills;
    _memoFilterStaffOpts = opts;
    _memoFilterKind = _selectedKind;
    _memoFilterStart = _startDate;
    _memoFilterEnd = _endDate;
    _memoFilterShiftId = _selectedShiftId;
    _memoFilterStaff = _selectedStaff;
    _cachedCurrentBills = _filterBills(_allBills);
    return _cachedCurrentBills;
  }

  /// Danh sách hóa đơn của kỳ trước (để so sánh tăng trưởng)
  List<BillModel> get _previousBills {
    final opts = _staffFilterOptions;
    if (identical(_memoPrevBills, _allBills) &&
        identical(_memoPrevStaffOpts, opts) &&
        _memoPrevKind == _selectedKind &&
        _memoPrevStart == _startDate &&
        _memoPrevEnd == _endDate &&
        _memoPrevShiftId == _selectedShiftId &&
        _memoPrevStaff == _selectedStaff) {
      return _cachedPreviousBills;
    }
    _memoPrevBills = _allBills;
    _memoPrevStaffOpts = opts;
    _memoPrevKind = _selectedKind;
    _memoPrevStart = _startDate;
    _memoPrevEnd = _endDate;
    _memoPrevShiftId = _selectedShiftId;
    _memoPrevStaff = _selectedStaff;
    final days = _endDate.difference(_startDate).inDays + 1;
    final prevEnd = _startDate.subtract(const Duration(days: 1));
    final prevStart = prevEnd.subtract(Duration(days: days - 1));
    _cachedPreviousBills = _filterBills(_allBills, customStart: prevStart, customEnd: prevEnd);
    return _cachedPreviousBills;
  }

  /// Ca làm việc trong kỳ
  List<CashShiftModel> get _currentShifts {
    return _allShifts.where((s) {
      final dt = ReportDateUtils.toUtc7(s.openedAt);
      return ReportDateUtils.isInRange(dt, _startDate, _endDate);
    }).toList();
  }

  StoreInfoModel get _currentStoreInfo {
    return _stores.firstWhere(
      (s) => s.storeCode == _selectedStoreCode,
      orElse: () => _auth.currentStoreInfo ?? StoreInfoModel(
        storeCode: _selectedStoreCode,
        storeName: 'POS Trạm',
      ),
    );
  }

  // ==================== EXPORT HANDLERS ====================

  Future<void> _handleExportExcel() async {
    setState(() => _exporting = true);
    final sm = ScaffoldMessenger.of(context);
    try {
      final store = _currentStoreInfo;
      final headers = _getReportHeaders(_selectedKind);
      final rows = _getReportRows(_selectedKind, _currentBills);
      final totalRow = _getReportTotalRow(_selectedKind, _currentBills);

      final path = await ReportExportService.exportToExcel(
        reportCode: _selectedKind.code,
        reportTitle: _selectedKind.title,
        storeCode: store.storeCode,
        storeName: store.storeName,
        storeAddress: store.address,
        storePhone: store.phone,
        startDate: _startDate,
        endDate: _endDate,
        headers: headers,
        rows: rows,
        totalRow: totalRow,
      );

      sm.showSnackBar(
        SnackBar(
          content: Text('Đã xuất Excel thành công: ${path.split("/").last}'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      sm.showSnackBar(
        SnackBar(content: Text('Lỗi xuất Excel: $e'), backgroundColor: AppColors.danger),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _handleExportPdf() async {
    setState(() => _exporting = true);
    final sm = ScaffoldMessenger.of(context);
    try {
      final store = _currentStoreInfo;
      final headers = _getReportHeaders(_selectedKind);
      final rows = _getReportRows(_selectedKind, _currentBills);
      final totalRow = _getReportTotalRow(_selectedKind, _currentBills);

      final path = await ReportExportService.exportToPdf(
        reportCode: _selectedKind.code,
        reportTitle: _selectedKind.title,
        storeCode: store.storeCode,
        storeName: store.storeName,
        storeAddress: store.address,
        storePhone: store.phone,
        startDate: _startDate,
        endDate: _endDate,
        headers: headers,
        rows: rows,
        totalRow: totalRow,
      );

      sm.showSnackBar(
        SnackBar(
          content: Text('Đã xuất PDF thành công: ${path.split("/").last}'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      sm.showSnackBar(
        SnackBar(content: Text('Lỗi xuất PDF: $e'), backgroundColor: AppColors.danger),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  List<String> _getReportHeaders(ReportKind kind) {
    switch (kind) {
      case ReportKind.overview:
        return ['Chỉ số tài chính', 'Giá trị', 'Đơn vị tính'];
      case ReportKind.periodRevenue:
        return ['Thời gian', 'Số hóa đơn', 'Tổng doanh thu', 'Giảm giá', 'Doanh thu thuần', 'Tiền mặt', 'Chuyển khoản', 'Thẻ / Ví', 'Tỷ trọng'];
      case ReportKind.category:
        return ['Nhóm hàng', 'Số lượng bán', 'Tổng doanh thu', 'Giảm giá (món + đơn)', 'Doanh thu thuần', 'Giá vốn (COGS)', 'Lợi nhuận gộp', 'Tỷ suất LN'];
      case ReportKind.product:
        return ['Mã món', 'Tên món', 'Nhóm', 'ĐVT', 'Đơn giá', 'Số lượng', 'Tổng doanh thu', 'Giảm giá (món + đơn)', 'Doanh thu thuần', 'Giá vốn', 'Lợi nhuận gộp', 'Tỷ suất LN'];
      case ReportKind.staff:
        return ['Nhân viên', 'Tài khoản', 'Số món / Đơn', 'Doanh thu nhận order', 'Doanh thu chốt thu ngân'];
      case ReportKind.hourly:
        return ['Khung giờ', 'Số đơn', 'Tổng doanh thu', 'Tổng giảm giá', 'Tiền thuế VAT', 'Doanh thu thuần'];
      case ReportKind.paymentMethods:
        return ['Hình thức thanh toán', 'Số giao dịch', 'Tổng doanh thu', 'Giảm giá', 'Tiền VAT', 'Thực thu'];
      case ReportKind.promotions:
        return ['Mã CT / Voucher', 'Tên chương trình', 'Loại hình', 'Lượt áp dụng', 'Số combo', 'Chi phí giảm giá'];
      case ReportKind.campaigns:
        return ['Tên chương trình', 'Mã CT', 'Loại', 'Số hóa đơn', 'Số combo', 'Tổng giảm giá', 'Doanh thu HĐ', 'Lượt dùng voucher', 'Điểm đã đổi'];
      case ReportKind.bills:
        return BillReportRows.summaryHeaders;
      case ReportKind.billItems:
        return BillReportRows.itemHeaders;
      case ReportKind.deletedItems:
        return BillReportRows.deletedHeaders;
      case ReportKind.cancellations:
        return ['Thời điểm hủy', 'Mã hóa đơn', 'Bàn / Khu vực', 'Nhân viên', 'Lý do hủy', 'Chi tiết món', 'Giá trị thất thoát'];
      case ReportKind.cashShifts:
        return ['Mã ca', 'Tên ca', 'Thu ngân', 'Đầu ca', 'Bán tiền mặt', 'Nộp thêm', 'Chi vặt', 'Két kỳ vọng', 'Thực kiểm', 'Chênh lệch'];
      case ReportKind.grossProfit:
        return ['Mã món', 'Tên món', 'Số lượng', 'Đơn giá bán', 'Đơn giá vốn', 'Doanh thu thuần', 'Tổng giá vốn', 'Lợi nhuận gộp', 'Tỷ suất LN'];
      case ReportKind.endOfDay:
        return ['Chỉ tiêu cuối ngày', 'Giá trị', 'Ghi chú đối soát'];
    }
  }

  List<List<dynamic>> _getReportRows(ReportKind kind, List<BillModel> bills) {
    switch (kind) {
      case ReportKind.overview:
        final o = ReportCalculator.calculateOverviewReport(bills, productsMap: _productsMap);
        return [
          ['Doanh thu thuần (Net sale)', ReportExportService.formatCurrency(o.netRevenue), 'VND'],
          ['Tổng doanh thu (Gross sale)', ReportExportService.formatCurrency(o.grossRevenue), 'VND'],
          ['Tổng chiết khấu & Giảm giá', ReportExportService.formatCurrency(o.totalDiscount), 'VND'],
          ['Tiền thuế GTGT (VAT)', ReportExportService.formatCurrency(o.vatTotal), 'VND'],
          ['Tổng giá vốn hàng bán (COGS)', ReportExportService.formatCurrency(o.totalCostPrice), 'VND'],
          ['Lợi nhuận gộp (Gross Profit)', ReportExportService.formatCurrency(o.grossProfit), 'VND'],
          ['Tỷ suất lợi nhuận gộp', '${o.grossProfitMarginPercent}%', '%'],
          ['Tổng số hóa đơn hoàn tất', o.paidBillsCount, 'Đơn'],
          ['Giá trị trung bình / đơn', ReportExportService.formatCurrency(o.avgRevenuePerPaidBill), 'VND/đơn'],
          ['Tổng số lượt khách phục vụ', o.totalGuests, 'Khách'],
          ['Hóa đơn hủy & Thất thoát', '${o.cancelledBillsCount} đơn (${ReportExportService.formatCurrency(o.cancelledTotalValue)})', 'VND'],
        ];

      case ReportKind.periodRevenue:
        final list = ReportCalculator.calculateRevenueByPeriod(bills, PeriodType.day);
        return list.map((item) => [
          item.periodKey,
          item.billCount,
          ReportExportService.formatCurrency(item.grossRevenue),
          ReportExportService.formatCurrency(item.totalDiscount),
          ReportExportService.formatCurrency(item.netRevenue),
          ReportExportService.formatCurrency(item.cashRevenue),
          ReportExportService.formatCurrency(item.transferRevenue),
          ReportExportService.formatCurrency(item.cardRevenue),
          '${item.percentage}%',
        ]).toList();

      case ReportKind.category:
        final list = ReportCalculator.calculateCategoryReport(bills, productsMap: _productsMap);
        return list.map((item) => [
          item.category,
          item.quantity,
          ReportExportService.formatCurrency(item.grossRevenue),
          ReportExportService.formatCurrency(item.totalDiscount),
          ReportExportService.formatCurrency(item.netRevenue),
          ReportExportService.formatCurrency(item.costPrice),
          ReportExportService.formatCurrency(item.grossProfit),
          '${item.grossProfitMarginPercent}%',
        ]).toList();

      case ReportKind.product:
        var list = ReportCalculator.calculateProductReport(bills, productsMap: _productsMap);
        if (_productSearchQuery.trim().isNotEmpty) {
          final q = _productSearchQuery.trim().toLowerCase();
          list = list.where((item) =>
            item.productName.toLowerCase().contains(q) ||
            item.productCode.toLowerCase().contains(q) ||
            item.category.toLowerCase().contains(q),
          ).toList();
        }
        if (_productSort == 'QTY_DESC') {
          list.sort((a, b) => b.quantity.compareTo(a.quantity));
        } else if (_productSort == 'NAME_ASC') {
          list.sort((a, b) => a.productName.compareTo(b.productName));
        } else {
          list.sort((a, b) => b.netRevenue.compareTo(a.netRevenue));
        }
        return list.map((item) => [
          item.productCode,
          item.productName,
          item.category,
          item.unit,
          ReportExportService.formatCurrency(item.basePrice),
          item.quantity,
          ReportExportService.formatCurrency(item.grossRevenue),
          ReportExportService.formatCurrency(item.totalDiscount),
          ReportExportService.formatCurrency(item.netRevenue),
          ReportExportService.formatCurrency(item.costPrice),
          ReportExportService.formatCurrency(item.grossProfit),
          '${item.grossProfitMarginPercent}%',
        ]).toList();

      case ReportKind.staff:
        final res = ReportCalculator.calculateStaffPerformance(bills);
        final rows = <List<dynamic>>[];
        for (final o in res.orderStaff) {
          rows.add([o.staffFullName, o.staffUsername, '${o.itemsCount} món', ReportExportService.formatCurrency(o.netRevenue), '-']);
        }
        for (final c in res.cashierStaff) {
          rows.add([c.staffFullName, c.staffUsername, '${c.billCount} đơn', '-', ReportExportService.formatCurrency(c.netRevenue)]);
        }
        return rows;

      case ReportKind.hourly:
        final list = ReportCalculator.calculateHourlyReport(bills);
        return list.map((item) => [
          item.hourLabel,
          item.billCount,
          ReportExportService.formatCurrency(item.grossRevenue),
          ReportExportService.formatCurrency(item.totalDiscount),
          ReportExportService.formatCurrency(item.vatAmount),
          ReportExportService.formatCurrency(item.netRevenue),
        ]).toList();

      case ReportKind.paymentMethods:
        final map = ReportCalculator.calculatePaymentMethodsReport(bills);
        return map.entries.map((e) => [
          e.key == 'CASH' ? 'Tiền mặt' : (e.key == 'TRANSFER_QR' ? 'Chuyển khoản QR' : 'Thẻ / Khác'),
          e.value.billCount,
          ReportExportService.formatCurrency(e.value.grossRevenue),
          ReportExportService.formatCurrency(e.value.totalDiscount),
          ReportExportService.formatCurrency(e.value.vatAmount),
          ReportExportService.formatCurrency(e.value.finalAmount),
        ]).toList();

      case ReportKind.promotions:
        final p = ReportCalculator.calculatePromotionsReport(bills);
        final rows = <List<dynamic>>[];
        for (final c in p.campaigns) {
          rows.add([c.promoCode, c.name, 'Voucher Bill', c.usedCount, c.comboCount > 0 ? '${c.comboCount} combo' : '—', ReportExportService.formatCurrency(c.discountAmount)]);
        }
        if (p.pointsRedemption.usedCount > 0) {
          rows.add(['KMT_POINTS', 'Đổi điểm thưởng', 'Tích điểm', p.pointsRedemption.usedCount, '—', ReportExportService.formatCurrency(p.pointsRedemption.discountAmount)]);
        }
        for (final it in p.itemDiscounts.details) {
          rows.add(['ITEM_PROMO', it.productName, 'Giảm theo món', it.quantity, '—', ReportExportService.formatCurrency(it.discountAmount)]);
        }
        return rows;

      case ReportKind.campaigns:
        return ReportCalculator.calculateCampaignReport(bills).map((c) => [
          c.name,
          c.code,
          c.type,
          c.billCount,
          c.comboCount > 0 ? '${c.comboCount} combo' : '—',
          ReportExportService.formatCurrency(c.discountAmount),
          ReportExportService.formatCurrency(c.revenue),
          c.voucherCodesUsed,
          c.pointsUsed,
        ]).toList();

      case ReportKind.bills:
        return BillReportRows.filterByStatus(bills, _billStatusFilter).map(BillReportRows.summaryRow).toList();

      case ReportKind.billItems:
        return BillReportRows.filterByStatus(bills, _billStatusFilter).expand((b) => BillReportRows.itemRows(b, productsMap: _productsMap)).toList();

      case ReportKind.deletedItems:
        return BillReportRows.filterByStatus(bills, _billStatusFilter).expand((b) => BillReportRows.deletedRows(b, productsMap: _productsMap)).toList();

      case ReportKind.cancellations:
        final c = ReportCalculator.calculateCancellationReport(bills);
        return c.bills.map((b) => [
          ReportDateUtils.formatDisplayDateTime(ReportDateUtils.toUtc7(b.cancelledAt)),
          b.billCode,
          b.tableName,
          b.staffFullName,
          b.reason,
          b.items.join(', '),
          ReportExportService.formatCurrency(b.subTotal),
        ]).toList();

      case ReportKind.cashShifts:
        final sList = ReportCalculator.calculateCashShiftReport(_currentShifts, bills);
        return sList.map((s) => [
          s.shiftCode,
          s.shiftName,
          s.staffFullName,
          ReportExportService.formatCurrency(s.initialCash),
          ReportExportService.formatCurrency(s.cashSales),
          ReportExportService.formatCurrency(s.cashIn),
          ReportExportService.formatCurrency(s.cashOut),
          ReportExportService.formatCurrency(s.expectedCash),
          ReportExportService.formatCurrency(s.actualCash),
          ReportExportService.formatCurrency(s.difference),
        ]).toList();

      case ReportKind.grossProfit:
        final gp = ReportCalculator.calculateGrossProfitReport(bills, productsMap: _productsMap);
        return gp.items.map((it) => [
          it.productCode,
          it.productName,
          it.quantity,
          ReportExportService.formatCurrency(it.basePrice),
          ReportExportService.formatCurrency(it.costPrice ~/ (it.quantity > 0 ? it.quantity : 1)),
          ReportExportService.formatCurrency(it.netRevenue),
          ReportExportService.formatCurrency(it.costPrice),
          ReportExportService.formatCurrency(it.grossProfit),
          '${it.grossProfitMarginPercent}%',
        ]).toList();

      case ReportKind.endOfDay:
        final z = ReportCalculator.generateEndOfDayZReport(
          bills: bills,
          shifts: _currentShifts,
          tables: _tables,
          productsMap: _productsMap,
          storeCode: _selectedStoreCode,
          storeName: _currentStoreInfo.storeName,
        );
        return [
          ['Doanh thu tổng (thực nhận)', ReportExportService.formatCurrency(z.tab1TongHop.netRevenue), 'Đã trừ mọi giảm giá / khuyến mãi'],
          ['Tổng tiền hàng (trước giảm giá)', ReportExportService.formatCurrency(z.tab1TongHop.grossRevenue), 'Giá bán trước giảm giá'],
          ['Tổng chiết khấu / Giảm giá', ReportExportService.formatCurrency(z.tab1TongHop.totalDiscount), 'Giảm bill + Món + Điểm'],
          ['Doanh thu sau giảm giá', ReportExportService.formatCurrency(z.tab1TongHop.afterDiscount), 'Trước thuế VAT'],
          ['Thuế GTGT (VAT)', ReportExportService.formatCurrency(z.tab1TongHop.vatTotal), 'Đã chốt trên hóa đơn'],
          ['Doanh thu thuần (Net)', ReportExportService.formatCurrency(z.tab1TongHop.netRevenue), 'Thực tế khách trả'],
          ['Hoàn trả (Refund)', ReportExportService.formatCurrency(z.tab1TongHop.refundAmount), 'Đơn trả lại tiền'],
          ['Doanh thu thực thu cuối ngày', ReportExportService.formatCurrency(z.tab1TongHop.netRevenueWithoutRefund), 'NetRevenue - Refund'],
          ['Tiền mặt thu được', ReportExportService.formatCurrency(z.tab2ThuChi.cashSales), 'Thu ngân chốt'],
          ['Chuyển khoản QR thu được', ReportExportService.formatCurrency(z.tab2ThuChi.transferSales), 'VietQR ngân hàng'],
          ['Tổng sản phẩm bán ra', z.tab3HangHoa.totalItemsSold, 'Ly / Đĩa'],
          ['Số hóa đơn đã hủy', z.tab1TongHop.cancelledBillsCount, ReportExportService.formatCurrency(z.tab1TongHop.cancelledBillsAmount)],
          ['Số món xóa / hủy', z.tab1TongHop.deletedItemsCount, 'Món đã lưu bị xóa + món của đơn hủy'],
          ['Tổng tiền xóa / hủy món', ReportExportService.formatCurrency(z.tab1TongHop.deletedItemsAmount), 'Không cộng chung với giá trị đơn hủy'],
        ];
    }
  }

  List<dynamic>? _getReportTotalRow(ReportKind kind, List<BillModel> bills) {
    if (bills.isEmpty) return null;
    final o = ReportCalculator.calculateOverviewReport(bills, productsMap: _productsMap);

    switch (kind) {
      case ReportKind.overview:
        return ['TỔNG CỘNG', ReportExportService.formatCurrency(o.netRevenue), '100% Khớp'];
      case ReportKind.periodRevenue:
        return ['TỔNG CỘNG', o.paidBillsCount, ReportExportService.formatCurrency(o.grossRevenue), ReportExportService.formatCurrency(o.totalDiscount), ReportExportService.formatCurrency(o.netRevenue), '-', '-', '-', '100%'];
      case ReportKind.category:
        return ['TỔNG CỘNG', '-', ReportExportService.formatCurrency(o.grossRevenue), ReportExportService.formatCurrency(o.itemDiscounts), ReportExportService.formatCurrency(o.afterDiscount), ReportExportService.formatCurrency(o.totalCostPrice), ReportExportService.formatCurrency(o.grossProfit), '${o.grossProfitMarginPercent}%'];
      case ReportKind.product:
        return ['TỔNG CỘNG', '', '', '', '', '-', ReportExportService.formatCurrency(o.grossRevenue), ReportExportService.formatCurrency(o.itemDiscounts), ReportExportService.formatCurrency(o.afterDiscount), ReportExportService.formatCurrency(o.totalCostPrice), ReportExportService.formatCurrency(o.grossProfit), '${o.grossProfitMarginPercent}%'];
      case ReportKind.hourly:
        return ['TỔNG CỘNG', o.paidBillsCount, ReportExportService.formatCurrency(o.grossRevenue), ReportExportService.formatCurrency(o.totalDiscount), ReportExportService.formatCurrency(o.vatTotal), ReportExportService.formatCurrency(o.netRevenue)];
      case ReportKind.paymentMethods:
        return ['TỔNG CỘNG', o.paidBillsCount, ReportExportService.formatCurrency(o.grossRevenue), ReportExportService.formatCurrency(o.totalDiscount), ReportExportService.formatCurrency(o.vatTotal), ReportExportService.formatCurrency(o.netRevenue)];
      default:
        return null;
    }
  }

  // ==================== UI BUILDERS ====================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.tc.background,
      appBar: AppBar(
        title: Text(
          'Báo Cáo & Phân Tích Tài Chính',
          style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        backgroundColor: context.tc.card,
        foregroundColor: context.tc.textPrimary,
        elevation: 0.5,
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.table, color: Colors.green),
            tooltip: 'Xuất file Excel (.xlsx)',
            onPressed: _exporting ? null : _handleExportExcel,
          ),
          IconButton(
            icon: Icon(LucideIcons.fileText, color: context.tc.primary),
            tooltip: 'Xuất file PDF (.pdf)',
            onPressed: _exporting ? null : _handleExportPdf,
          ),
          IconButton(
            icon: const Icon(LucideIcons.refreshCw, size: 20),
            tooltip: 'Tải lại',
            onPressed: () => _loadInitialData(forceRefresh: true),
          ),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: context.tc.primary))
          : _errorMessage != null
              ? _buildErrorView()
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildFiltersBar(),
                      _buildReportSelectorTabs(),
                      _buildOverviewKpiCards(),
                      if (_selectedKind == ReportKind.periodRevenue ||
                          _selectedKind == ReportKind.hourly ||
                          _selectedKind == ReportKind.category ||
                          _selectedKind == ReportKind.paymentMethods)
                        _buildChartSection(),
                      _buildReportTableSection(),
                      const SizedBox(height: 32),
                    ],
                  ),
                ),
    );
  }

  Widget _buildErrorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.circleAlert, size: 48, color: context.tc.danger),
            const SizedBox(height: 12),
            Text(
              _errorMessage ?? 'Đã xảy ra lỗi',
              textAlign: TextAlign.center,
              style: GoogleFonts.beVietnamPro(fontSize: 14, color: context.tc.textPrimary),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _loadInitialData,
              icon: const Icon(LucideIcons.refreshCw),
              label: const Text('Thử lại'),
              style: ElevatedButton.styleFrom(backgroundColor: context.tc.primary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFiltersBar() {
    return Container(
      color: context.tc.card,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: Cửa hàng & Ngày
          Row(
            children: [
              // Store Dropdown
              Expanded(
                flex: 2,
                child: Builder(
                  builder: (context) {
                    final storeOptions = <StoreInfoModel>[
                      ..._stores,
                      if (_selectedStoreCode.isNotEmpty &&
                          !_stores.any((s) => s.storeCode == _selectedStoreCode))
                        StoreInfoModel(
                          storeCode: _selectedStoreCode,
                          storeName: 'POS Trạm - $_selectedStoreCode',
                        ),
                    ];
                    final effectiveStoreValue = storeOptions.any((s) => s.storeCode == _selectedStoreCode)
                        ? _selectedStoreCode
                        : (storeOptions.isNotEmpty ? storeOptions.first.storeCode : null);
                    return DropdownButtonFormField<String>(
                      key: ValueKey<Object?>(effectiveStoreValue),
                      initialValue: effectiveStoreValue,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'Cửa hàng',
                        labelStyle: GoogleFonts.beVietnamPro(fontSize: 12),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      items: storeOptions.map((s) => DropdownMenuItem(
                        value: s.storeCode,
                        child: Text(s.storeName, style: GoogleFonts.beVietnamPro(fontSize: 12), overflow: TextOverflow.ellipsis),
                      )).toList(),
                      onChanged: (val) {
                        if (val != null && val != _selectedStoreCode) {
                          setState(() {
                            _selectedStoreCode = val;
                            _selectedShiftId = 'ALL';
                            _selectedStaff = 'ALL';
                            _userList = [];
                          });
                          _loadInitialData();
                        }
                      },
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              // Date Range Preset
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<DateRangeFilter>(
                  key: ValueKey<Object?>(_dateFilter),
                  initialValue: _dateFilter,
                  decoration: InputDecoration(
                    labelText: 'Khoảng ngày',
                    labelStyle: GoogleFonts.beVietnamPro(fontSize: 12),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  items: DateRangeFilter.values.map((f) => DropdownMenuItem(
                    value: f,
                    child: Text(f.label, style: GoogleFonts.beVietnamPro(fontSize: 12)),
                  )).toList(),
                  onChanged: (f) {
                    if (f != null) {
                      if (f == DateRangeFilter.custom) {
                        _showCustomDateRangePicker();
                      } else {
                        _applyDateRange(f);
                      }
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Row 2: Ca & Nhân viên
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey<Object?>(_selectedShiftId),
                  initialValue: _selectedShiftId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Ca làm việc',
                    labelStyle: GoogleFonts.beVietnamPro(fontSize: 11),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  items: [
                    const DropdownMenuItem(value: 'ALL', child: Text('Tất cả ca', style: TextStyle(fontSize: 11))),
                    ..._allShifts.map((s) => DropdownMenuItem(
                      value: s.id,
                      child: Text(s.shiftName.isNotEmpty ? s.shiftName : s.id, style: const TextStyle(fontSize: 11), overflow: TextOverflow.ellipsis),
                    )),
                  ],
                  onChanged: (val) {
                    if (val != null) setState(() => _selectedShiftId = val);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey<Object?>(_selectedStaff),
                  initialValue: _staffFilterOptions.any((o) => o.id == _selectedStaff) ? _selectedStaff : 'ALL',
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Nhân viên',
                    labelStyle: GoogleFonts.beVietnamPro(fontSize: 11),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  items: [
                    const DropdownMenuItem(value: 'ALL', child: Text('Tất cả nhân viên', style: TextStyle(fontSize: 11))),
                    ..._staffFilterOptions.map((opt) => DropdownMenuItem(
                      value: opt.id,
                      child: Text(opt.displayName, style: const TextStyle(fontSize: 11), overflow: TextOverflow.ellipsis),
                    )),
                  ],
                  onChanged: (val) {
                    if (val != null) setState(() => _selectedStaff = val);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Row 3: Kỳ hiển thị & So sánh kỳ trước
          Row(
            children: [
              Expanded(
                child: Text(
                  'Kỳ: ${ReportDateUtils.formatDisplayDate(_startDate)} - ${ReportDateUtils.formatDisplayDate(_endDate)}',
                  style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.w600, color: context.tc.primary),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: _comparePreviousPeriod,
                    activeColor: context.tc.primary,
                    onChanged: (v) {
                      setState(() => _comparePreviousPeriod = v ?? false);
                      _loadRangeData();
                    },
                  ),
                  Text('So sánh kỳ trước', style: GoogleFonts.beVietnamPro(fontSize: 11)),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showCustomDateRangePicker() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2025, 1, 1),
      lastDate: DateTime(2030, 12, 31),
      initialDateRange: DateTimeRange(start: _startDate, end: _endDate),
    );
    if (picked != null) {
      setState(() {
        _dateFilter = DateRangeFilter.custom;
        _startDate = picked.start;
        _endDate = picked.end;
      });
      _loadRangeData();
    }
  }

  Widget _buildReportSelectorTabs() {
    return Container(
      color: context.tc.card,
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        height: 42,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: ReportKind.values.length,
          separatorBuilder: (_, __) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            final kind = ReportKind.values[i];
            final isSelected = kind == _selectedKind;
            return ChoiceChip(
              avatar: Icon(kind.icon, size: 14, color: isSelected ? Colors.white : context.tc.primary),
              label: Text(kind.title),
              selected: isSelected,
              selectedColor: context.tc.primary,
              backgroundColor: context.bg(const Color(0xFFF7F4F2)),
              labelStyle: GoogleFonts.beVietnamPro(
                fontSize: 11,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? Colors.white : context.tc.textPrimary,
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              onSelected: (_) => setState(() => _selectedKind = kind),
            );
          },
        ),
      ),
    );
  }

  Widget _buildOverviewKpiCards() {
    final o = ReportCalculator.calculateOverviewReport(_currentBills, productsMap: _productsMap);
    final prevO = _comparePreviousPeriod
        ? ReportCalculator.calculateOverviewReport(_previousBills, productsMap: _productsMap)
        : null;

    return Container(
      margin: const EdgeInsets.all(12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.tc.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'CHỈ SỐ TÀI CHÍNH CỐT LÕI',
                style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: context.tc.textSecondary),
              ),
              if (_comparePreviousPeriod)
                Text(
                  'Đang so sánh kỳ trước',
                  style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.success, fontWeight: FontWeight.w600),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _buildKpiCard(
                'Doanh thu thuần',
                ReportExportService.formatCurrency(o.netRevenue),
                icon: LucideIcons.wallet,
                color: context.tc.primary,
                prevValue: prevO?.netRevenue,
                currentValue: o.netRevenue,
              ),
              const SizedBox(width: 8),
              _buildKpiCard(
                'Lợi nhuận gộp',
                ReportExportService.formatCurrency(o.grossProfit),
                icon: LucideIcons.trendingUp,
                color: context.ink(Colors.green.shade800),
                subText: 'Biên LN: ${o.grossProfitMarginPercent}%',
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildKpiCard(
                'Số hóa đơn',
                '${o.paidBillsCount} đơn',
                icon: LucideIcons.receiptText,
                color: context.ink(Colors.blue.shade800),
                subText: 'TB: ${ReportExportService.formatCurrency(o.avgRevenuePerPaidBill)}',
              ),
              const SizedBox(width: 8),
              _buildKpiCard(
                'Tổng giảm giá',
                ReportExportService.formatCurrency(o.totalDiscount),
                icon: LucideIcons.badgePercent,
                color: context.ink(Colors.orange.shade800),
                subText: 'VAT: ${ReportExportService.formatCurrency(o.vatTotal)}',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKpiCard(
    String title,
    String value, {
    required IconData icon,
    required Color color,
    String? subText,
    int? prevValue,
    int? currentValue,
  }) {
    String? diffText;
    Color diffColor = context.tc.textHint;
    if (prevValue != null && currentValue != null && prevValue > 0) {
      final diff = ((currentValue - prevValue) / prevValue * 100);
      final isUp = diff >= 0;
      diffText = '${isUp ? "+" : ""}${diff.toStringAsFixed(1)}%';
      diffColor = isUp ? Colors.green : Colors.red;
    }

    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.15)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    title,
                    style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.textSecondary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (diffText != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    decoration: BoxDecoration(color: diffColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(4)),
                    child: Text(diffText, style: GoogleFonts.beVietnamPro(fontSize: 9, fontWeight: FontWeight.bold, color: diffColor)),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold, color: color),
            ),
            if (subText != null) ...[
              const SizedBox(height: 2),
              Text(
                subText,
                style: GoogleFonts.beVietnamPro(fontSize: 9, color: context.tc.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ==================== BIỂU ĐỒ FL_CHART ====================

  Widget _buildChartSection() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.tc.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'BIỂU ĐỒ TRỰC QUAN',
            style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: context.tc.textSecondary),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 200,
            child: _buildChartForSelectedKind(),
          ),
        ],
      ),
    );
  }

  Widget _buildChartForSelectedKind() {
    if (_selectedKind == ReportKind.hourly) {
      final hourly = ReportCalculator.calculateHourlyReport(_currentBills);
      final maxRev = hourly.fold<int>(1, (max, h) => h.netRevenue > max ? h.netRevenue : max);

      return BarChart(
        BarChartData(
          alignment: BarChartAlignment.spaceAround,
          maxY: maxRev * 1.15,
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              getTooltipItem: (group, groupIndex, rod, rodIndex) {
                final h = hourly[group.x.toInt()];
                return BarTooltipItem(
                  '${h.hourLabel}\n${ReportExportService.formatCurrency(h.netRevenue)} (${h.billCount} đơn)',
                  GoogleFonts.beVietnamPro(color: Colors.white, fontSize: 10),
                );
              },
            ),
          ),
          titlesData: FlTitlesData(
            leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (val, meta) {
                  final h = val.toInt();
                  if (h % 3 == 0) {
                    return Text('$h h', style: GoogleFonts.beVietnamPro(fontSize: 9, color: context.tc.textHint));
                  }
                  return const SizedBox();
                },
              ),
            ),
          ),
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          barGroups: hourly.map((h) => BarChartGroupData(
            x: h.hour,
            barRods: [
              BarChartRodData(
                toY: h.netRevenue.toDouble(),
                color: context.tc.primary,
                width: 6,
                borderRadius: BorderRadius.circular(3),
              ),
            ],
          )).toList(),
        ),
      );
    } else if (_selectedKind == ReportKind.paymentMethods) {
      final payments = ReportCalculator.calculatePaymentMethodsReport(_currentBills);
      final total = payments.values.fold<int>(0, (s, p) => s + p.finalAmount);
      if (total == 0) return const Center(child: Text('Chưa có giao dịch'));

      return Row(
        children: [
          Expanded(
            child: PieChart(
              PieChartData(
                sectionsSpace: 2,
                centerSpaceRadius: 36,
                sections: [
                  if ((payments['CASH']?.finalAmount ?? 0) > 0)
                    PieChartSectionData(
                      value: payments['CASH']!.finalAmount.toDouble(),
                      title: '${(payments['CASH']!.finalAmount / total * 100).toStringAsFixed(0)}%',
                      color: Colors.green.shade700,
                      radius: 40,
                      titleStyle: GoogleFonts.beVietnamPro(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  if ((payments['TRANSFER_QR']?.finalAmount ?? 0) > 0)
                    PieChartSectionData(
                      value: payments['TRANSFER_QR']!.finalAmount.toDouble(),
                      title: '${(payments['TRANSFER_QR']!.finalAmount / total * 100).toStringAsFixed(0)}%',
                      color: Colors.blue.shade700,
                      radius: 40,
                      titleStyle: GoogleFonts.beVietnamPro(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  if ((payments['CARD']?.finalAmount ?? 0) > 0)
                    PieChartSectionData(
                      value: payments['CARD']!.finalAmount.toDouble(),
                      title: '${(payments['CARD']!.finalAmount / total * 100).toStringAsFixed(0)}%',
                      color: Colors.purple.shade700,
                      radius: 40,
                      titleStyle: GoogleFonts.beVietnamPro(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                ],
              ),
            ),
          ),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildLegendRow('Tiền mặt', Colors.green.shade700, payments['CASH']?.finalAmount ?? 0),
              const SizedBox(height: 6),
              _buildLegendRow('Chuyển khoản QR', Colors.blue.shade700, payments['TRANSFER_QR']?.finalAmount ?? 0),
              const SizedBox(height: 6),
              _buildLegendRow('Thẻ / Khác', Colors.purple.shade700, payments['CARD']?.finalAmount ?? 0),
            ],
          ),
        ],
      );
    } else {
      // Default: Period trend line
      final periodList = ReportCalculator.calculateRevenueByPeriod(_currentBills, PeriodType.day);
      if (periodList.isEmpty) return const Center(child: Text('Chưa có dữ liệu'));

      return BarChart(
        BarChartData(
          alignment: BarChartAlignment.spaceAround,
          titlesData: FlTitlesData(
            leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (val, meta) {
                  final idx = val.toInt();
                  if (idx >= 0 && idx < periodList.length) {
                    final k = periodList[idx].periodKey;
                    return Text(k.length > 5 ? k.substring(0, 5) : k, style: GoogleFonts.beVietnamPro(fontSize: 9));
                  }
                  return const SizedBox();
                },
              ),
            ),
          ),
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          barGroups: periodList.asMap().entries.map((e) => BarChartGroupData(
            x: e.key,
            barRods: [
              BarChartRodData(
                toY: e.value.netRevenue.toDouble(),
                color: context.tc.primary,
                width: 14,
                borderRadius: BorderRadius.circular(4),
              ),
            ],
          )).toList(),
        ),
      );
    }
  }

  Widget _buildLegendRow(String label, Color color, int amount) {
    return Row(
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text('$label: ', style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.textSecondary)),
        Text(ReportExportService.formatCurrency(amount), style: GoogleFonts.beVietnamPro(fontSize: 10, fontWeight: FontWeight.bold)),
      ],
    );
  }

  // ==================== BẢNG BÁO CÁO CHI TIẾT ====================

  Widget _buildReportTableSection() {
    final headers = _getReportHeaders(_selectedKind);
    final rows = _getReportRows(_selectedKind, _currentBills);
    final totalRow = _getReportTotalRow(_selectedKind, _currentBills);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.tc.card,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: Text(
                'CHI TIẾT: ${_selectedKind.title.toUpperCase()}',
                style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: context.tc.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis)),
              Text(
                '${rows.length} dòng',
                style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
              ),
            ],
          ),
          if (_selectedKind == ReportKind.product) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: 'Tìm món ăn hoặc mã món...',
                      hintStyle: GoogleFonts.beVietnamPro(fontSize: 11),
                      prefixIcon: const Icon(LucideIcons.search, size: 16),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onChanged: (v) => setState(() => _productSearchQuery = v),
                  ),
                ),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _productSort,
                  underline: const SizedBox(),
                  items: [
                    DropdownMenuItem(value: 'REV_DESC', child: Text('Doanh thu cao nhất', style: GoogleFonts.beVietnamPro(fontSize: 11))),
                    DropdownMenuItem(value: 'QTY_DESC', child: Text('Bán chạy nhất', style: GoogleFonts.beVietnamPro(fontSize: 11))),
                    DropdownMenuItem(value: 'NAME_ASC', child: Text('Tên món A-Z', style: GoogleFonts.beVietnamPro(fontSize: 11))),
                  ],
                  onChanged: (val) {
                    if (val != null) setState(() => _productSort = val);
                  },
                ),
              ],
            ),
          ],
          if (_selectedKind == ReportKind.bills || _selectedKind == ReportKind.billItems || _selectedKind == ReportKind.deletedItems) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: const [('ALL', 'Tất cả'), ('PAID', 'Hoàn thành'), ('CANCELLED', 'Đã hủy')].map((e) {
                final selected = _billStatusFilter == e.$1;
                return ChoiceChip(
                  label: Text(e.$2, style: GoogleFonts.beVietnamPro(fontSize: 11, color: selected ? Colors.white : context.tc.textPrimary)),
                  selected: selected,
                  selectedColor: e.$1 == 'CANCELLED' ? context.tc.danger : context.tc.primary,
                  onSelected: (_) => setState(() => _billStatusFilter = e.$1),
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 12),
          if (rows.isEmpty)
            _buildEmptyState()
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowColor: WidgetStateProperty.all(context.bg(const Color(0xFFF8F4EE))),
                headingTextStyle: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: context.tc.primary),
                dataTextStyle: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textPrimary),
                columnSpacing: 16,
                columns: headers.map((h) => DataColumn(
                  label: Text(h),
                  numeric: h.contains('VND') || h.contains('Giá') || h.contains('Doanh thu') || h.contains('Tiền') || h.contains('Lợi nhuận') || h.contains('%') || h.contains('Số lượng'),
                )).toList(),
                rows: [
                  ...rows.map((r) => DataRow(
                    cells: r.map((c) => DataCell(Text(c?.toString() ?? ''))).toList(),
                  )),
                  if (totalRow != null)
                    DataRow(
                      color: WidgetStateProperty.all(context.bg(const Color(0xFFFDF8F5))),
                      cells: totalRow.map((c) => DataCell(
                        Text(c?.toString() ?? '', style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold, color: context.tc.primary)),
                      )).toList(),
                    ),
                ],
              ),
            ),
          if (_selectedKind == ReportKind.campaigns && rows.isNotEmpty) _buildCampaignDrilldown(),
        ],
      ),
    );
  }

  /// Danh sách hóa đơn theo từng chương trình (bấm để mở rộng).
  Widget _buildCampaignDrilldown() {
    final campaigns = ReportCalculator.calculateCampaignReport(_currentBills);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 14),
        Text('HÓA ĐƠN THEO CHƯƠNG TRÌNH', style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: context.tc.textSecondary)),
        const SizedBox(height: 6),
        ...campaigns.map((c) => Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ExpansionTile(
                title: Text(c.name, style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold)),
                subtitle: Text(
                  '${c.code.isNotEmpty ? "${c.code} • " : ""}${c.billCount} HĐ • Giảm ${ReportExportService.formatCurrency(c.discountAmount)}',
                  style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                ),
                children: c.bills.map((b) => ListTile(
                      dense: true,
                      title: Text('${b.billCode} • ${b.tableName}', style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.w600)),
                      subtitle: Text(
                        '${FormatUtils.dateTime(b.time)}${b.voucherCode.isNotEmpty ? " • Voucher: ${b.voucherCode}" : ""}',
                        style: GoogleFonts.beVietnamPro(fontSize: 11),
                      ),
                      trailing: Text('-${ReportExportService.formatCurrency(b.discount)}',
                          style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.danger)),
                    )).toList(),
              ),
            )),
      ],
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 36),
        child: Column(
          children: [
            Icon(LucideIcons.inbox, size: 40, color: context.tc.textHint),
            const SizedBox(height: 8),
            Text(
              'Không có dữ liệu trong khoảng thời gian này',
              style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textHint),
            ),
          ],
        ),
      ),
    );
  }
}
