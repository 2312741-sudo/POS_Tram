// lib/features/manager/tabs/overview_tab.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import '../../../core/permissions/app_permissions.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/format_utils.dart';
import '../../../data/models/app_models.dart';
import '../../../data/services/firebase_service.dart';
import '../../cash_shift/cash_shift_dialog.dart';
import '../../reports/reports_hub_screen.dart';
import '../../../core/domain/business_day.dart';
import '../../../core/reports/daily_sales_cache.dart';
import '../../../core/reports/report_date_utils.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../../core/reports/topping_split.dart';

class OverviewTab extends StatefulWidget {
  final VoidCallback onGoToPOS;
  final VoidCallback onGoToRevenue;
  final VoidCallback onGoToAnalytics;
  final VoidCallback onGoToBills;
  final VoidCallback onGoToAudit;
  final List<BillModel>? sharedBills;
  final bool? sharedBillsLoading;
  final List<TableModel>? sharedTables;
  final Future<void> Function()? onRefresh;

  const OverviewTab({
    super.key,
    required this.onGoToPOS,
    required this.onGoToRevenue,
    required this.onGoToAnalytics,
    required this.onGoToBills,
    required this.onGoToAudit,
    this.sharedBills,
    this.sharedBillsLoading,
    this.sharedTables,
    this.onRefresh,
  });

  @override
  State<OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<OverviewTab> {
  final _fb = FirebaseService();

  List<BillModel> _bills = [];
  List<DailySalesSummary> _pastSixDaysSummaries = const [];
  List<TableModel> _tables = [];
  List<OnlineOrderModel> _onlineOrders = [];
  List<AuditLogModel> _auditLogs = [];
  bool _loading = true;
  int _pastFetchSeq = 0;
  String? _pastLoadedDayKey;
  // Đang tải / vừa lỗi cho khóa ngày nào: build() gọi _ensureMetricsCache rất thường xuyên (mỗi lần bàn / hóa đơn
  // cập nhật) — trước đây MỖI lần đó lại mở thêm 1 lượt tải 6 ngày khi lượt trước chưa xong / bị lỗi → hàng chục lượt
  // tải chồng nhau làm nghẽn mạng, app đứng, sơ đồ bàn không mở được.
  String? _pastInFlightKey;
  String? _pastFailedKey;
  DateTime? _pastFailedAt;
  Timer? _safetyTimer;
  StreamSubscription<List<BillModel>>? _billsSub;
  StreamSubscription<List<TableModel>>? _tablesSub;
  StreamSubscription<List<OnlineOrderModel>>? _onlineOrdersSub;
  StreamSubscription<List<AuditLogModel>>? _auditLogsSub;

  // Memoization cache để build() không tính lại nhiều lần khi dữ liệu không đổi
  List<BillModel>? _memoBills;
  List<DailySalesSummary>? _memoPastSummaries;
  List<TableModel>? _memoTables;
  List<OnlineOrderModel>? _memoOnlineOrders;
  List<AuditLogModel>? _memoAuditLogs;
  String? _memoDayKey;
  List<BillModel> _cachedTodayPaidBills = const [];
  int _cachedTodayRevenue = 0;
  int _cachedTodayServingTotal = 0;
  int _cachedTodayDiscounts = 0;
  int _cachedOccupiedTables = 0;
  int _cachedPendingOnlineOrders = 0;
  int _cachedTodaySuspiciousCount = 0;
  List<Map<String, dynamic>> _cachedSevenDayTrend = const [];
  Map<String, int> _cachedTopProductsToday = const {};

  @override
  void initState() {
    super.initState();
    _syncFromShared();
    _loadData();
    _loadPastSixDaysSummaries();
  }

  void _syncFromShared() {
    if (widget.sharedBills != null) {
      _bills = widget.sharedBills!;
      _loading = widget.sharedBillsLoading ?? false;
    }
    if (widget.sharedTables != null) {
      _tables = widget.sharedTables!;
    }
  }

  @override
  void didUpdateWidget(OverviewTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sharedBills != null &&
        (!identical(oldWidget.sharedBills, widget.sharedBills) ||
            oldWidget.sharedBillsLoading != widget.sharedBillsLoading)) {
      _bills = widget.sharedBills!;
      _loading = widget.sharedBillsLoading ?? false;
    }
    if (widget.sharedTables != null && !identical(oldWidget.sharedTables, widget.sharedTables)) {
      _tables = widget.sharedTables!;
    }
    if (oldWidget.sharedBills == null && widget.sharedBills != null) {
      _safetyTimer?.cancel();
      _billsSub?.cancel();
      _billsSub = null;
    }
    if (oldWidget.sharedTables == null && widget.sharedTables != null) {
      _tablesSub?.cancel();
      _tablesSub = null;
    }
  }

  @override
  void dispose() {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    _tablesSub?.cancel();
    _onlineOrdersSub?.cancel();
    _auditLogsSub?.cancel();
    super.dispose();
  }

  bool get _canViewAudit {
    final auth = AuthService();
    return auth.isRootOwner || auth.can(AppPermissions.viewAuditLogs);
  }

  void _loadData() {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    _tablesSub?.cancel();
    _onlineOrdersSub?.cancel();
    _auditLogsSub?.cancel();

    if (widget.sharedBills == null) {
      _safetyTimer = Timer(const Duration(seconds: 8), () {
        if (mounted && _loading) setState(() => _loading = false);
      });
      _billsSub = _fb.myBillsStream().listen((b) {
        _safetyTimer?.cancel();
        if (mounted) setState(() { _bills = b; _loading = false; });
      }, onError: (_) {
        if (mounted) setState(() => _loading = false);
      });
    }

    if (widget.sharedTables == null) {
      _tablesSub = _fb.tablesStream().listen((t) {
        if (mounted) setState(() => _tables = t);
      }, onError: (Object e) => debugPrint('Lỗi tải danh sách bàn: $e'));
    }

    _onlineOrdersSub = _fb.onlineOrdersStream().listen((o) {
      if (mounted) setState(() => _onlineOrders = o);
    });
    // Nhật ký thao tác chỉ đọc được khi có quyền VIEW_AUDIT_LOGS (rules cũng chặn).
    if (_canViewAudit) {
      _auditLogsSub = _fb.auditLogsStream().listen((a) {
        if (mounted) setState(() => _auditLogs = a);
      }, onError: (Object e) => debugPrint('Không tải được nhật ký thao tác: $e'));
    }
  }

  Future<void> _loadPastSixDaysSummaries({bool forceRefresh = false}) async {
    final now = BusinessDay.now();
    final today = DateTime(now.year, now.month, now.day);
    final sixDaysAgo = today.subtract(const Duration(days: 6));
    final yesterday = today.subtract(const Duration(days: 1));
    final dayKey =
        '${AuthService().currentStoreCode}|${BusinessDay.dateOf(DateTime.now().millisecondsSinceEpoch, BusinessDay.startMinutes)}|${BusinessDay.startMinutes}';
    if (!forceRefresh && _pastLoadedDayKey == dayKey && _pastSixDaysSummaries.isNotEmpty) {
      return;
    }
    final seq = ++_pastFetchSeq;
    _pastInFlightKey = dayKey;
    // Ưu tiên số HÔM NAY: chờ luồng hóa đơn hôm nay về (tối đa 3 giây) rồi mới tải 6 ngày trước cho biểu đồ
    for (var i = 0; i < 30 && _loading && mounted && !forceRefresh; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!mounted || seq != _pastFetchSeq) return;
    try {
      final summaries = await _fb.getDailySalesRange(
        startDate: sixDaysAgo,
        endDate: yesterday,
        forceRefresh: forceRefresh,
        // Hiện ngay số đã lưu lần trước, vài giây sau thay bằng số vừa tính lại
        onCached: (cached) {
          if (mounted && seq == _pastFetchSeq) setState(() => _pastSixDaysSummaries = cached);
        },
      );
      if (!mounted || seq != _pastFetchSeq) return;
      setState(() {
        _pastLoadedDayKey = dayKey;
        _pastSixDaysSummaries = summaries;
      });
    } catch (_) {
      // Lỗi (mạng chậm…): giữ số đang có, không tự thử lại liên tục — chờ 60 giây hoặc kéo làm mới
      if (seq == _pastFetchSeq) {
        _pastFailedKey = dayKey;
        _pastFailedAt = DateTime.now();
      }
    } finally {
      if (seq == _pastFetchSeq) _pastInFlightKey = null;
    }
  }

  bool _shouldAutoLoadPast(String dayKey) {
    if (_pastLoadedDayKey == dayKey || _pastInFlightKey == dayKey) return false;
    final failedAt = _pastFailedAt;
    if (_pastFailedKey == dayKey && failedAt != null && DateTime.now().difference(failedAt).inSeconds < 60) {
      return false;
    }
    return true;
  }

  void _ensureMetricsCache() {
    final dayKey =
        '${AuthService().currentStoreCode}|${BusinessDay.dateOf(DateTime.now().millisecondsSinceEpoch, BusinessDay.startMinutes)}|${BusinessDay.startMinutes}';
    if (identical(_memoBills, _bills) &&
        identical(_memoPastSummaries, _pastSixDaysSummaries) &&
        identical(_memoTables, _tables) &&
        identical(_memoOnlineOrders, _onlineOrders) &&
        identical(_memoAuditLogs, _auditLogs) &&
        _memoDayKey == dayKey) {
      return;
    }
    _memoBills = _bills;
    _memoPastSummaries = _pastSixDaysSummaries;
    _memoTables = _tables;
    _memoOnlineOrders = _onlineOrders;
    _memoAuditLogs = _auditLogs;
    _memoDayKey = dayKey;

    if (_shouldAutoLoadPast(dayKey)) {
      _pastInFlightKey = dayKey; // chặn ngay các lần build kế tiếp trước khi microtask chạy
      Future<void>.microtask(() => _loadPastSixDaysSummaries());
    }

    final now = BusinessDay.now();
    final todayPaid = <BillModel>[];
    int todayRev = 0;
    int todayDisc = 0;
    final prodMap = <String, int>{};

    // Chuẩn bị 7 ngày gần nhất: 6 ngày trước (từ _pastSixDaysSummaries) + hôm nay realtime (từ _bills)
    final trendDays = List<DateTime>.generate(7, (i) => now.subtract(Duration(days: 6 - i)));
    final pastByYmd = <String, DailySalesSummary>{
      for (final s in _pastSixDaysSummaries) s.ymd: s,
    };

    for (final b in _bills) {
      if (b.status != 'PAID') continue;
      final dt = DateTime.fromMillisecondsSinceEpoch(b.businessTimeMs);
      if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
        todayPaid.add(b);
        todayRev += b.finalAmount;
        todayDisc += b.reportTotalDiscount;
        for (final item in b.items) {
          // Topping đếm riêng, không gộp vào món gốc
          for (final part in splitLineParts(item, mainKey: item.name, mainUnitCost: 0)) {
            prodMap[part.name] = (prodMap[part.name] ?? 0) + part.quantity;
          }
        }
      }
    }

    final trendRevs = List<int>.generate(7, (i) {
      if (i == 6) return todayRev;
      final ymd = ReportDateUtils.formatYmd(trendDays[i]);
      return pastByYmd[ymd]?.netRevenue ?? 0;
    });

    final sortedProds = prodMap.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    _cachedTodayPaidBills = todayPaid;
    _cachedTodayRevenue = todayRev;
    _cachedTodayDiscounts = todayDisc;
    _cachedTopProductsToday = Map.fromEntries(sortedProds.take(5));
    _cachedSevenDayTrend = List.generate(7, (i) => {
      'label': DateFormat('dd/MM').format(trendDays[i]),
      'revenue': trendRevs[i],
    });

    int servingTotal = 0;
    int occupied = 0;
    for (final t in _tables) {
      if (t.inUse) {
        occupied++;
        if (!t.isMerged) servingTotal += t.payableTotal;
      }
    }
    _cachedServingTablesReset(servingTotal, occupied);

    _cachedPendingOnlineOrders = _onlineOrders.where((o) => o.isPending).length;

    if (_canViewAudit) {
      int susp = 0;
      for (final l in _auditLogs) {
        if (!l.isSuspicious) continue;
        final dt = DateTime.fromMillisecondsSinceEpoch(BusinessDay.shiftMs(l.timestamp));
        if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
          susp++;
        }
      }
      _cachedTodaySuspiciousCount = susp;
    } else {
      _cachedTodaySuspiciousCount = 0;
    }
  }

  void _cachedServingTablesReset(int servingTotal, int occupied) {
    _cachedTodayServingTotal = servingTotal;
    _cachedOccupiedTables = occupied;
  }

  List<BillModel> get _todayPaidBills {
    _ensureMetricsCache();
    return _cachedTodayPaidBills;
  }

  int get _todayRevenue {
    _ensureMetricsCache();
    return _cachedTodayRevenue;
  }

  int get _todayServingTotal {
    _ensureMetricsCache();
    return _cachedTodayServingTotal;
  }

  int get _todayDiscounts {
    _ensureMetricsCache();
    return _cachedTodayDiscounts;
  }

  int get _occupiedTables {
    _ensureMetricsCache();
    return _cachedOccupiedTables;
  }

  int get _pendingOnlineOrders {
    _ensureMetricsCache();
    return _cachedPendingOnlineOrders;
  }

  int get _todaySuspiciousCount {
    _ensureMetricsCache();
    return _cachedTodaySuspiciousCount;
  }

  // 7-day revenue trend data
  List<Map<String, dynamic>> get _sevenDayTrend {
    _ensureMetricsCache();
    return _cachedSevenDayTrend;
  }

  Map<String, int> get _topProductsToday {
    _ensureMetricsCache();
    return _cachedTopProductsToday;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _bills.isEmpty) {
      return Center(child: CircularProgressIndicator(color: context.tc.primary));
    }

    _ensureMetricsCache();
    final topEntries = _topProductsToday.entries.toList();

    return RefreshIndicator(
      color: context.tc.primary,
      onRefresh: () async {
        // Làm mới hôm nay và 6 ngày trước SONG SONG (trước đây chờ xong 6 ngày mới làm mới hôm nay)
        await Future.wait<void>([
          _loadPastSixDaysSummaries(forceRefresh: true),
          if (widget.onRefresh != null) widget.onRefresh!(),
        ]);
        if (widget.onRefresh == null && mounted) setState(() {});
      },
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        children: [
          // 1. Alert Bar: Nếu có đơn online hoặc nghi vấn gian lận
          if (_pendingOnlineOrders > 0 || _todaySuspiciousCount > 0) ...[
            Row(
              children: [
                if (_pendingOnlineOrders > 0)
                  Expanded(
                    child: InkWell(
                      onTap: () => context.push('/online-orders'),
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: context.tc.warningLight,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: context.tc.warning.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          children: [
                            Icon(LucideIcons.bike, size: 20, color: context.tc.warningInk),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '$_pendingOnlineOrders đơn online cần duyệt',
                                style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.warningInk),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_pendingOnlineOrders > 0 && _todaySuspiciousCount > 0) const SizedBox(width: 8),
                if (_todaySuspiciousCount > 0)
                  Expanded(
                    child: InkWell(
                      onTap: widget.onGoToAudit,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: context.tc.dangerLight,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: context.tc.danger.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          children: [
                            Icon(LucideIcons.shield, size: 20, color: context.tc.danger),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '$_todaySuspiciousCount thao tác nghi vấn',
                                style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.danger),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],

          // Ô DOANH THU ƯỚC TÍNH NGÀY = TỔNG DOANH THU + ĐƠN ĐANG PHỤC VỤ
          _buildKpiCard(
            title: 'Doanh thu ước tính ngày (Đã thu + Phục vụ)',
            value: FormatUtils.vnd(_todayRevenue + _todayServingTotal),
            subtitle: 'Đã thu: ${FormatUtils.vnd(_todayRevenue)} + Đang phục vụ: ${FormatUtils.vnd(_todayServingTotal)}',
            icon: LucideIcons.trendingUp,
            color: const Color(0xFF059669),
            onTap: widget.onGoToRevenue,
          ),
          const SizedBox(height: 12),

          // 3. Grid 4 Thẻ KPI Hôm Nay
          Row(
            children: [
              Expanded(
                child: _buildKpiCard(
                  title: 'Doanh thu hôm nay',
                  value: FormatUtils.vnd(_todayRevenue),
                  subtitle: '${_todayPaidBills.length} đơn hoàn tất',
                  icon: LucideIcons.circleDollarSign,
                  color: context.tc.primary,
                  onTap: widget.onGoToRevenue,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildKpiCard(
                  title: 'Số đơn bán ra',
                  value: '${_todayPaidBills.length} đơn',
                  subtitle: 'Xem danh sách',
                  icon: LucideIcons.receiptText,
                  color: context.tc.success,
                  onTap: widget.onGoToBills,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildKpiCard(
                  title: 'Bàn đang phục vụ',
                  value: '$_occupiedTables/${_tables.length} bàn',
                  subtitle: '${_tables.length - _occupiedTables} bàn còn trống',
                  icon: LucideIcons.armchair,
                  color: context.tc.warning,
                  onTap: widget.onGoToPOS,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildKpiCard(
                  title: 'Tổng giảm giá',
                  value: FormatUtils.vnd(_todayDiscounts),
                  subtitle: 'Voucher & điểm',
                  icon: LucideIcons.badgePercent,
                  color: context.tc.danger,
                  onTap: widget.onGoToAnalytics,
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),

          // 4. Biểu Đồ Xu Hướng Doanh Thu 7 Ngày Qua
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.tc.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.tc.borderLight),
              boxShadow: const [
                BoxShadow(color: Color(0x08000000), blurRadius: 8, offset: Offset(0, 2)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(child: Row(
                      children: [
                        Icon(LucideIcons.trendingUp, size: 20, color: context.tc.primary),
                        const SizedBox(width: 8),
                        Flexible(child: Text(
                          'Xu Hướng 7 Ngày Qua',
                          style: GoogleFonts.beVietnamPro(fontSize: 15, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                    )),
                    TextButton(
                      onPressed: widget.onGoToRevenue,
                      child: Text(
                        'Chi tiết ›',
                        style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.primary),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 180,
                  child: _buildTrendChart(),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // 5. Top 5 Món Bán Chạy Hôm Nay
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.tc.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.tc.borderLight),
              boxShadow: const [
                BoxShadow(color: Color(0x08000000), blurRadius: 8, offset: Offset(0, 2)),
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
                        Icon(LucideIcons.flame, size: 20, color: context.tc.warning),
                        const SizedBox(width: 8),
                        Text(
                          'Top Món Bán Chạy Hôm Nay',
                          style: GoogleFonts.beVietnamPro(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    TextButton(
                      onPressed: widget.onGoToAnalytics,
                      child: Text(
                        'Top 10 ›',
                        style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.primary),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (topEntries.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text(
                        'Hôm nay chưa có món nào được thanh toán',
                        style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
                      ),
                    ),
                  )
                else
                  Column(
                    children: [
                      for (int i = 0; i < topEntries.length; i++) ...[
                        _buildTopItemRow(
                          rank: i + 1,
                          name: topEntries[i].key,
                          count: topEntries[i].value,
                          maxCount: topEntries.first.value,
                        ),
                        if (i < topEntries.length - 1) const Divider(height: 14),
                      ],
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // BANNER TRUNG TÂM BÁO CÁO TOÀN DIỆN
          InkWell(
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ReportsHubScreen()),
              );
            },
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [context.tc.primary, const Color(0xFFA03842)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: context.tc.primary.withValues(alpha: 0.25),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(LucideIcons.chartColumn, color: Colors.white, size: 26),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'TRUNG TÂM BÁO CÁO TÀI CHÍNH & VẬN HÀNH',
                          style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '12 báo cáo chuyên sâu • Biểu đồ trực quan • Xuất Excel & PDF chuẩn kiểm toán',
                          style: GoogleFonts.beVietnamPro(fontSize: 10, color: Colors.white.withValues(alpha: 0.9)),
                        ),
                      ],
                    ),
                  ),
                  const Icon(LucideIcons.chevronRight, color: Colors.white70, size: 14),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // 6. Phím Tắt Nghiệp Vụ Quản Lý
          Text(
            'Lối tắt nghiệp vụ',
            style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold, color: context.tc.textSecondary),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _buildActionShortcut(
                  label: 'Két Tiền Ca',
                  icon: LucideIcons.calculator,
                  color: context.tc.success,
                  onTap: () => CashShiftDialog.show(context),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildActionShortcut(
                  label: 'Voucher',
                  icon: LucideIcons.badgePercent,
                  color: context.tc.warning,
                  onTap: () => context.push('/promotions'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildActionShortcut(
                  label: 'Nhân Viên',
                  icon: LucideIcons.users,
                  color: context.tc.info,
                  onTap: () => context.push('/user-management'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildActionShortcut(
                  label: 'Thực Đơn',
                  icon: LucideIcons.bookOpen,
                  color: context.tc.primary,
                  onTap: () => context.push('/menu-management'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _buildActionShortcut(
                  label: 'Báo Cáo Cuối Ngày',
                  icon: LucideIcons.fileText,
                  color: context.tc.primary,
                  onTap: () => context.push('/end-of-day-report'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildActionShortcut(
                  label: 'Phiếu Giao Ca',
                  icon: LucideIcons.receiptText,
                  color: context.tc.success,
                  onTap: () => context.push('/cash-shifts'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildActionShortcut(
                  label: 'Kho Hàng',
                  icon: LucideIcons.package,
                  color: TramColors.accent,
                  onTap: () => context.push('/inventory'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildActionShortcut(
                  label: 'Đối Chiếu Ra / Về',
                  icon: LucideIcons.arrowLeftRight,
                  color: context.tc.warning,
                  onTap: () => context.push('/goods-check'),
                ),
              ),
            ],
          ),
          if (_canViewAudit) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _buildActionShortcut(
                    label: 'Giám Sát',
                    icon: LucideIcons.shield,
                    color: context.tc.danger,
                    onTap: widget.onGoToAudit,
                  ),
                ),
                // Giữ cùng bề rộng ô với các hàng trên (4 cột)
                const SizedBox(width: 10),
                const Expanded(child: SizedBox()),
                const SizedBox(width: 10),
                const Expanded(child: SizedBox()),
                const SizedBox(width: 10),
                const Expanded(child: SizedBox()),
              ],
            ),
          ],
          const SizedBox(height: 30),
        ],
      ),
    );
  }

  Widget _buildKpiCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: context.tc.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.tc.borderLight),
          boxShadow: const [
            BoxShadow(color: Color(0x06000000), blurRadius: 6, offset: Offset(0, 2)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 20, color: color),
                ),
                Icon(LucideIcons.chevronRight, size: 12, color: context.tc.textHint),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.beVietnamPro(fontSize: 16, fontWeight: FontWeight.w800, color: context.tc.textPrimary),
            ),
            const SizedBox(height: 2),
            Text(
              title,
              style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: GoogleFonts.beVietnamPro(fontSize: 10, fontWeight: FontWeight.w600, color: color),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrendChart() {
    final trend = _sevenDayTrend;
    final maxRevenue = trend.map((e) => (e['revenue'] as int).toDouble()).fold(0.0, (a, b) => a > b ? a : b);
    final maxY = maxRevenue > 0 ? maxRevenue * 1.25 : 1000000.0;

    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: maxY,
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final item = trend[group.x.toInt()];
              return BarTooltipItem(
                '${item['label']}\n',
                GoogleFonts.beVietnamPro(color: Colors.white, fontSize: 11),
                children: [
                  TextSpan(
                    text: FormatUtils.vnd(rod.toY.toInt()),
                    style: GoogleFonts.beVietnamPro(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                ],
              );
            },
          ),
        ),
        titlesData: FlTitlesData(
          show: true,
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 40,
              getTitlesWidget: (val, meta) {
                if (val == 0) return const SizedBox.shrink();
                return Text(
                  val >= 1000000 ? '${(val / 1000000).toStringAsFixed(1)}M' : '${(val / 1000).toInt()}k',
                  style: GoogleFonts.beVietnamPro(fontSize: 9, color: context.tc.textSecondary),
                );
              },
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (val, meta) {
                final idx = val.toInt();
                if (idx >= 0 && idx < trend.length) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      trend[idx]['label'],
                      style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.textSecondary),
                    ),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: maxY / 4,
          getDrawingHorizontalLine: (value) => FlLine(
            color: context.tc.borderLight,
            strokeWidth: 1,
            dashArray: [4, 4],
          ),
        ),
        borderData: FlBorderData(show: false),
        barGroups: List.generate(trend.length, (i) {
          final rev = (trend[i]['revenue'] as int).toDouble();
          final isToday = i == trend.length - 1;
          return BarChartGroupData(
            x: i,
            barRods: [
              BarChartRodData(
                toY: rev,
                color: isToday ? context.tc.primary : const Color(0xFFC76C74),
                width: 14,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(5)),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildTopItemRow({
    required int rank,
    required String name,
    required int count,
    required int maxCount,
  }) {
    Color badgeColor;
    if (rank == 1) {
      badgeColor = const Color(0xFFFFB800); // Gold
    } else if (rank == 2) {
      badgeColor = const Color(0xFF9E9E9E); // Silver
    } else if (rank == 3) {
      badgeColor = const Color(0xFFCD7F32); // Bronze
    } else {
      badgeColor = context.tc.textHint;
    }

    final ratio = maxCount > 0 ? (count / maxCount).clamp(0.0, 1.0) : 0.0;

    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: badgeColor.withValues(alpha: 0.2),
            shape: BoxShape.circle,
          ),
          child: Text(
            '$rank',
            style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: badgeColor),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.w600, color: context.tc.textPrimary),
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 5,
                  backgroundColor: context.tc.cardElevated,
                  valueColor: AlwaysStoppedAnimation<Color>(rank == 1 ? context.tc.primary : TramColors.accent),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '$count ly',
          style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: context.tc.primary),
        ),
      ],
    );
  }

  Widget _buildActionShortcut({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: context.tc.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.tc.borderLight),
        ),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.w600, color: context.tc.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}
