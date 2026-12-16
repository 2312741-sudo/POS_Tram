// lib/features/manager/tabs/bills_tab.dart
import 'dart:async';
import '../../../core/permissions/app_permissions.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/format_utils.dart';
import '../../../data/models/app_models.dart';
import '../../../data/services/firebase_service.dart';
import '../widgets/bill_detail_sheet.dart';
import '../../../core/utils/share_utils.dart';
import '../../../core/domain/business_day.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class BillsTab extends StatefulWidget {
  final List<BillModel>? sharedBills;
  final bool? sharedBillsLoading;
  final List<TableModel>? sharedTables;
  final Future<void> Function()? onRefresh;

  const BillsTab({
    super.key,
    this.sharedBills,
    this.sharedBillsLoading,
    this.sharedTables,
    this.onRefresh,
  });

  @override
  State<BillsTab> createState() => _BillsTabState();
}

class _BillsTabState extends State<BillsTab> {
  final _fb = FirebaseService();
  final _auth = AuthService();

  List<BillModel> _allBills = [];
  List<BillModel> _liveBills = [];
  List<BillModel> _rangeFetchedBills = [];
  List<TableModel> _tables = [];
  bool _loading = true;
  bool _rangeLoading = false;
  int _fetchSeq = 0;
  Timer? _safetyTimer;
  StreamSubscription<List<BillModel>>? _billsSub;
  StreamSubscription<List<TableModel>>? _tablesSub;

  String _search = '';
  String _dateFilter = 'TODAY'; // 'TODAY', 'YESTERDAY', 'WEEK', 'THIS_MONTH', 'LAST_MONTH', 'ALL', 'CUSTOM'
  DateTime? _customDate;
  String _statusFilter = 'ALL'; // 'ALL', 'PAID', 'CANCELLED'
  String _paymentFilter = 'ALL'; // 'ALL', 'CASH', 'TRANSFER'
  String _zoneFilter = 'ALL'; // 'ALL', 'MANG_VE', or specific zone name
  String _tableFilter = 'ALL'; // 'ALL' or specific table name
  String _cashierFilter = 'ALL'; // 'ALL' or tên nhân viên thu ngân (người cash đơn)

  void _applyActiveBillsFromSource() {
    if (_dateFilter == 'TODAY') {
      _allBills = _liveBills;
      return;
    }
    if (_liveBills.isEmpty || _dateFilter == 'YESTERDAY' || _dateFilter == 'LAST_MONTH') {
      _allBills = _rangeFetchedBills;
      return;
    }
    final byId = <String, BillModel>{for (final b in _rangeFetchedBills) b.id: b};
    for (final b in _liveBills) {
      byId[b.id] = b;
    }
    _allBills = byId.values.toList();
  }

  @override
  void initState() {
    super.initState();
    _syncFromShared();
    _loadData();
  }

  void _syncFromShared() {
    if (widget.sharedBills != null) {
      _liveBills = widget.sharedBills!;
      _applyActiveBillsFromSource();
      _loading = widget.sharedBillsLoading ?? false;
    }
    if (widget.sharedTables != null) {
      _tables = widget.sharedTables!;
    }
  }

  @override
  void didUpdateWidget(BillsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sharedBills != null &&
        (!identical(oldWidget.sharedBills, widget.sharedBills) ||
            oldWidget.sharedBillsLoading != widget.sharedBillsLoading)) {
      _liveBills = widget.sharedBills!;
      _applyActiveBillsFromSource();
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
    super.dispose();
  }

  void _loadData() {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    _tablesSub?.cancel();
    if (widget.sharedBills == null) {
      _safetyTimer = Timer(const Duration(seconds: 8), () {
        if (mounted && _loading) setState(() => _loading = false);
      });

      _billsSub = _fb.myTodayBillsStream().listen((b) {
        _safetyTimer?.cancel();
        if (mounted) {
          setState(() {
            _liveBills = b;
            _applyActiveBillsFromSource();
            _loading = false;
          });
        }
      }, onError: (_) {
        if (mounted) setState(() => _loading = false);
      });
    }

    if (widget.sharedTables == null) {
      _tablesSub = _fb.tablesStream().listen((t) {
        if (mounted) {
          setState(() {
            _tables = t;
          });
        }
      }, onError: (Object e) => debugPrint('Lỗi tải danh sách bàn: $e'));
    }
  }

  Future<void> _loadRangeBills({bool forceRefresh = false}) async {
    if (_dateFilter == 'TODAY') {
      _fetchSeq++;
      setState(() {
        _rangeLoading = false;
        _applyActiveBillsFromSource();
      });
      return;
    }
    final now = BusinessDay.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? start;
    DateTime? end;
    switch (_dateFilter) {
      case 'YESTERDAY':
        final y = today.subtract(const Duration(days: 1));
        start = y;
        end = y;
        break;
      case 'WEEK':
        start = today.subtract(Duration(days: today.weekday - 1));
        end = today;
        break;
      case 'THIS_MONTH':
        start = DateTime(today.year, today.month, 1);
        end = today;
        break;
      case 'LAST_MONTH':
        final lmEnd = DateTime(today.year, today.month, 0);
        start = DateTime(lmEnd.year, lmEnd.month, 1);
        end = lmEnd;
        break;
      case 'CUSTOM':
        if (_customDate != null) {
          start = DateTime(_customDate!.year, _customDate!.month, _customDate!.day);
          end = start;
        }
        break;
      case 'ALL':
      default:
        start = null;
        end = null;
        break;
    }
    final seq = ++_fetchSeq;
    setState(() => _rangeLoading = true);
    try {
      final raw = await _fb.getStoreBills(startDate: start, endDate: end, forceRefresh: forceRefresh);
      if (!mounted || seq != _fetchSeq) return;
      setState(() {
        _rangeFetchedBills = _fb.scopeVisibleBills(raw);
        _rangeLoading = false;
        _applyActiveBillsFromSource();
      });
    } catch (_) {
      if (mounted && seq == _fetchSeq) {
        setState(() => _rangeLoading = false);
      }
    }
  }

  bool _isTakeaway(BillModel b) {
    final t = b.tableName.toLowerCase();
    final z = b.zone.toLowerCase();
    return t.contains('mang về') || t.contains('mang ve') || z.contains('mang về') || z.contains('mang ve');
  }

  List<String> get _availableZones {
    final set = <String>{};
    for (final t in _tables) {
      if (t.zone.isNotEmpty && !t.zone.toLowerCase().contains('mang về') && !t.zone.toLowerCase().contains('mang ve')) {
        set.add(t.zone);
      }
    }
    for (final b in _allBills) {
      if (b.zone.isNotEmpty && !b.zone.toLowerCase().contains('mang về') && !b.zone.toLowerCase().contains('mang ve')) {
        set.add(b.zone);
      }
    }
    return set.toList()..sort();
  }

  List<String> get _availableTables {
    final set = <String>{};
    for (final t in _tables) {
      if (_zoneFilter == 'ALL' || t.zone.toLowerCase() == _zoneFilter.toLowerCase()) {
        if (t.name.isNotEmpty && !t.name.toLowerCase().contains('mang về') && !t.name.toLowerCase().contains('mang ve')) {
          set.add(t.name);
        }
      }
    }
    for (final b in _allBills) {
      if (_zoneFilter == 'ALL' || b.zone.toLowerCase() == _zoneFilter.toLowerCase()) {
        if (b.tableName.isNotEmpty && !b.tableName.toLowerCase().contains('mang về') && !b.tableName.toLowerCase().contains('mang ve')) {
          set.add(b.tableName);
        }
      }
    }
    return set.toList()..sort();
  }

  /// Nhân viên thu ngân (người cash / đóng đơn) của một hóa đơn.
  static String _cashierOf(BillModel b) {
    final full = b.staffFullName.trim();
    return full.isNotEmpty ? full : b.staffUsername.trim();
  }

  List<String> get _availableCashiers {
    final set = <String>{};
    for (final b in _allBills) {
      final name = _cashierOf(b);
      if (name.isNotEmpty) set.add(name);
    }
    if (_cashierFilter != 'ALL') set.add(_cashierFilter);
    return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  List<BillModel> get _filteredBills {
    final now = BusinessDay.now(); // ngày kinh doanh
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final weekStart = today.subtract(Duration(days: today.weekday - 1));

    return _allBills.where((b) {
      // 1. Status Filter
      if (_statusFilter == 'PAID' && b.status != 'PAID') return false;
      if (_statusFilter == 'CANCELLED' && b.status != 'CANCELLED') return false;
      if (_statusFilter == 'ALL' && b.status != 'PAID' && b.status != 'CANCELLED') return false;

      // 2. Date Filter
      final dt = DateTime.fromMillisecondsSinceEpoch(b.businessTimeMs);
      final billDay = DateTime(dt.year, dt.month, dt.day);

      if (_dateFilter == 'TODAY') {
        if (billDay != today) return false;
      } else if (_dateFilter == 'YESTERDAY') {
        if (billDay != yesterday) return false;
      } else if (_dateFilter == 'WEEK') {
        if (billDay.isBefore(weekStart)) return false;
      } else if (_dateFilter == 'THIS_MONTH') {
        if (dt.year != now.year || dt.month != now.month) return false;
      } else if (_dateFilter == 'LAST_MONTH') {
        final lastMonth = DateTime(now.year, now.month - 1, 1);
        if (dt.year != lastMonth.year || dt.month != lastMonth.month) return false;
      } else if (_dateFilter == 'CUSTOM' && _customDate != null) {
        final cDay = DateTime(_customDate!.year, _customDate!.month, _customDate!.day);
        if (billDay != cDay) return false;
      }

      // 3. Zone and Table Filter
      if (_zoneFilter != 'ALL') {
        if (_zoneFilter == 'MANG_VE') {
          if (!_isTakeaway(b)) return false;
        } else {
          if (b.zone.toLowerCase() != _zoneFilter.toLowerCase()) return false;
        }
      }
      if (_tableFilter != 'ALL') {
        if (b.tableName.toLowerCase() != _tableFilter.toLowerCase()) return false;
      }

      // 3b. Cashier Filter (nhân viên cash đơn)
      if (_cashierFilter != 'ALL' && _cashierOf(b) != _cashierFilter) return false;

      // 4. Payment Filter
      if (_paymentFilter == 'CASH') {
        final m = b.paymentMethod.toLowerCase();
        if (!m.contains('cash') && !m.contains('tiền mặt')) return false;
      } else if (_paymentFilter == 'TRANSFER') {
        final m = b.paymentMethod.toLowerCase();
        if (!m.contains('transfer') && !m.contains('chuyển') && !m.contains('qr')) return false;
      }

      // 5. Search Filter
      if (_search.isNotEmpty) {
        final q = _search.toLowerCase();
        final matchCode = b.billCode.toLowerCase().contains(q) || (b.orderCode != null && b.orderCode!.toLowerCase().contains(q));
        final matchTable = b.tableName.toLowerCase().contains(q);
        final matchZone = b.zone.toLowerCase().contains(q);
        final matchStaff = b.staffFullName.toLowerCase().contains(q) || b.staffUsername.toLowerCase().contains(q);
        final matchOrderStaff = b.orderStaffSummary.toLowerCase().contains(q);
        final matchCustomer = (b.customerName ?? '').toLowerCase().contains(q) || (b.customerPhone ?? '').contains(q);

        if (!matchCode && !matchTable && !matchZone && !matchStaff && !matchOrderStaff && !matchCustomer) {
          return false;
        }
      }

      return true;
    }).toList();
  }

  void _pickCustomDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _customDate ?? DateTime.now(),
      firstDate: DateTime(2022),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      setState(() {
        _dateFilter = 'CUSTOM';
        _customDate = picked;
      });
      _loadRangeBills();
    }
  }

  Future<void> _exportFilteredExcel() async {
    final bills = _filteredBills;
    if (bills.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Không có hóa đơn nào để xuất!')),
      );
      return;
    }
    if (!_auth.can(AppPermissions.exportReports)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Bạn không có quyền xuất báo cáo (EXPORT_REPORTS).')),
      );
      return;
    }
    final storeName = _auth.currentStoreInfo?.storeName ?? 'TramFnB';
    final path = await _fb.exportReportExcel(
      storeName: storeName,
      reportType: 'HoaDon_$_dateFilter',
      bills: bills,
    );
    if (path != null) {
      await shareFilesSafe([XFile(path)], text: 'Báo cáo danh sách hóa đơn - $storeName');
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Xuất báo cáo thất bại!')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _allBills.isEmpty) {
      return Center(child: CircularProgressIndicator(color: context.tc.primary));
    }

    final filtered = _filteredBills;
    final paidBills = filtered.where((b) => b.status != 'CANCELLED').toList();
    final cancelledBills = filtered.where((b) => b.status == 'CANCELLED').toList();
    final totalAmount = paidBills.fold(0, (s, b) => s + b.finalAmount);
    final takeawayBills = paidBills.where(_isTakeaway).toList();
    final takeawayCount = takeawayBills.length;
    final takeawayRevenue = takeawayBills.fold(0, (s, b) => s + b.finalAmount);

    return RefreshIndicator(
      color: context.tc.primary,
      onRefresh: () async {
        await _loadRangeBills(forceRefresh: true);
        if (widget.onRefresh != null) {
          await widget.onRefresh!();
        }
      },
      child: Column(
        children: [
          if (_rangeLoading) const LinearProgressIndicator(minHeight: 2),
          // Filter & Search Header Box
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            color: context.tc.card,
            child: Column(
              children: [
                // Search Input
                TextField(
                  decoration: InputDecoration(
                    hintText: 'Tìm theo mã bill, bàn, thu ngân, người order...',
                    hintStyle: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textHint),
                    prefixIcon: Icon(LucideIcons.search, size: 20, color: context.tc.primary),
                    suffixIcon: _search.isNotEmpty
                        ? IconButton(
                            icon: const Icon(LucideIcons.x, size: 18),
                            onPressed: () => setState(() => _search = ''),
                          )
                        : null,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    filled: true,
                    fillColor: context.tc.background,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: context.tc.borderLight),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: context.tc.borderLight),
                    ),
                  ),
                  onChanged: (val) => setState(() => _search = val.trim()),
                ),
                const SizedBox(height: 10),

                // Date Filters Chips
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildDateChip('Hôm nay', 'TODAY'),
                      const SizedBox(width: 8),
                      _buildDateChip('Hôm qua', 'YESTERDAY'),
                      const SizedBox(width: 8),
                      _buildDateChip('Tuần này', 'WEEK'),
                      const SizedBox(width: 8),
                      _buildDateChip('Tháng này', 'THIS_MONTH'),
                      const SizedBox(width: 8),
                      _buildDateChip('Tháng trước', 'LAST_MONTH'),
                      const SizedBox(width: 8),
                      _buildDateChip('Tất cả', 'ALL'),
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: _pickCustomDate,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: _dateFilter == 'CUSTOM' ? context.tc.primary : context.tc.cardElevated,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: _dateFilter == 'CUSTOM' ? context.tc.primary : context.tc.border,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.calendarDays,
                                size: 14,
                                color: _dateFilter == 'CUSTOM' ? Colors.white : context.tc.textPrimary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _dateFilter == 'CUSTOM' && _customDate != null
                                    ? DateFormat('dd/MM').format(_customDate!)
                                    : 'Chọn ngày',
                                style: GoogleFonts.beVietnamPro(
                                  fontSize: 12,
                                  fontWeight: _dateFilter == 'CUSTOM' ? FontWeight.bold : FontWeight.normal,
                                  color: _dateFilter == 'CUSTOM' ? Colors.white : context.tc.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Room / Table Filters Chips
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildZoneChip('Tất cả phòng/bàn', 'ALL'),
                      const SizedBox(width: 8),
                      _buildZoneChip('Mang về', 'MANG_VE'),
                      ..._availableZones.map((z) => Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: _buildZoneChip(z, z),
                      )),
                      if (_availableTables.isNotEmpty && _zoneFilter != 'MANG_VE') ...[
                        const SizedBox(width: 8),
                        PopupMenuButton<String>(
                          tooltip: 'Lọc theo bàn',
                          initialValue: _tableFilter,
                          onSelected: (val) => setState(() => _tableFilter = val),
                          itemBuilder: (context) => [
                            const PopupMenuItem(
                              value: 'ALL',
                              child: Text('Tất cả bàn'),
                            ),
                            ..._availableTables.map((t) => PopupMenuItem(
                              value: t,
                              child: Text(t),
                            )),
                          ],
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: _tableFilter != 'ALL' ? context.tc.primary : context.tc.cardElevated,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: _tableFilter != 'ALL' ? context.tc.primary : context.tc.border,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  LucideIcons.armchair,
                                  size: 14,
                                  color: _tableFilter != 'ALL' ? Colors.white : context.tc.textPrimary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  _tableFilter != 'ALL' ? 'Bàn: $_tableFilter' : 'Chọn bàn',
                                  style: GoogleFonts.beVietnamPro(
                                    fontSize: 12,
                                    fontWeight: _tableFilter != 'ALL' ? FontWeight.bold : FontWeight.normal,
                                    color: _tableFilter != 'ALL' ? Colors.white : context.tc.textPrimary,
                                  ),
                                ),
                                Icon(
                                  LucideIcons.chevronDown,
                                  size: 16,
                                  color: _tableFilter != 'ALL' ? Colors.white : context.tc.textPrimary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Status & Payment Filters & Export Bar in a single neat row
                Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _buildStatusChip('Tất cả', 'ALL'),
                            const SizedBox(width: 6),
                            _buildStatusChip('Hoàn thành', 'PAID'),
                            const SizedBox(width: 6),
                            _buildStatusChip('Đã hủy', 'CANCELLED'),
                            const SizedBox(width: 8),
                            Container(width: 1, height: 16, color: context.tc.border),
                            const SizedBox(width: 8),
                            _buildPaymentChip('Tất cả HTTT', 'ALL'),
                            const SizedBox(width: 6),
                            _buildPaymentChip('Tiền mặt', 'CASH'),
                            const SizedBox(width: 6),
                            _buildPaymentChip('VietQR', 'TRANSFER'),
                            const SizedBox(width: 8),
                            Container(width: 1, height: 16, color: context.tc.border),
                            const SizedBox(width: 8),
                            _buildCashierFilter(),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: Icon(LucideIcons.download, color: context.tc.primary),
                      tooltip: 'Xuất file Excel',
                      visualDensity: VisualDensity.compact,
                      onPressed: _exportFilteredExcel,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // Total Bar with Takeaway Metrics
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: context.tc.cardElevated,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(child: Row(
                      children: [
                        Icon(LucideIcons.receiptText, size: 16, color: context.tc.textSecondary),
                        const SizedBox(width: 4),
                        Flexible(child: Text(
                          cancelledBills.isEmpty
                              ? 'Tổng: ${paidBills.length} hóa đơn'
                              : 'Tổng: ${paidBills.length} h/đơn (${cancelledBills.length} đã hủy)',
                          style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                    )),
                    Text(
                      FormatUtils.vnd(totalAmount),
                      style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.w800, color: context.tc.primary),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(child: Row(
                      children: [
                        const Icon(LucideIcons.shoppingBag, size: 15, color: Color(0xFF8B5CF6)),
                        const SizedBox(width: 4),
                        Flexible(child: Text(
                          'Mang về: $takeawayCount đơn',
                          style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.w600, color: const Color(0xFF8B5CF6)), maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ],
                    )),
                    Text(
                      FormatUtils.vnd(takeawayRevenue),
                      style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: const Color(0xFF8B5CF6)),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // List of bills
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(LucideIcons.receiptText, size: 56, color: context.tc.textHint),
                        const SizedBox(height: 10),
                        Text(
                          'Không tìm thấy hóa đơn nào phù hợp bộ lọc',
                          style: GoogleFonts.beVietnamPro(fontSize: 13, color: context.tc.textSecondary),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final bill = filtered[index];
                      return _buildBillCard(bill);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildZoneChip(String label, String key) {
    final isSelected = _zoneFilter == key;
    return InkWell(
      onTap: () => setState(() {
        _zoneFilter = key;
        _tableFilter = 'ALL';
      }),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? context.tc.primary : context.tc.cardElevated,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? context.tc.primary : context.tc.border,
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.beVietnamPro(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? Colors.white : context.tc.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildDateChip(String label, String key) {
    final isSelected = _dateFilter == key;
    return InkWell(
      onTap: () {
        setState(() => _dateFilter = key);
        _loadRangeBills();
      },
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? context.tc.primary : context.tc.cardElevated,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? context.tc.primary : context.tc.border,
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.beVietnamPro(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? Colors.white : context.tc.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildCashierFilter() {
    final active = _cashierFilter != 'ALL';
    final fg = active ? Colors.white : context.tc.textPrimary;
    return PopupMenuButton<String>(
      tooltip: 'Lọc theo nhân viên thu ngân (người cash đơn)',
      initialValue: _cashierFilter,
      onSelected: (val) => setState(() => _cashierFilter = val),
      itemBuilder: (context) => [
        const PopupMenuItem(value: 'ALL', child: Text('Tất cả thu ngân')),
        ..._availableCashiers.map((n) => PopupMenuItem(value: n, child: Text(n))),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active ? context.tc.primary : context.tc.cardElevated,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? context.tc.primary : context.tc.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.userCheck, size: 14, color: fg),
            const SizedBox(width: 4),
            Text(
              active ? 'Thu ngân: $_cashierFilter' : 'Thu ngân',
              style: GoogleFonts.beVietnamPro(
                fontSize: 12,
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
                color: fg,
              ),
            ),
            Icon(LucideIcons.chevronDown, size: 16, color: fg),
          ],
        ),
      ),
    );
  }

  Widget _buildPaymentChip(String label, String key) {
    final isSelected = _paymentFilter == key;
    return InkWell(
      onTap: () => setState(() => _paymentFilter = key),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? context.tc.primary.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? context.tc.primary : context.tc.border,
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.beVietnamPro(
            fontSize: 11,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? context.tc.primary : context.tc.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildStatusChip(String label, String key) {
    final isSelected = _statusFilter == key;
    final isDanger = key == 'CANCELLED';
    return InkWell(
      onTap: () => setState(() => _statusFilter = key),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? (isDanger ? context.tc.danger : context.tc.primary)
              : context.tc.cardElevated,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected
                ? (isDanger ? context.tc.danger : context.tc.primary)
                : context.tc.border,
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.beVietnamPro(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? Colors.white : context.tc.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildBillCard(BillModel bill) {
    final isCash = bill.paymentMethod.toLowerCase().contains('cash') || bill.paymentMethod.toLowerCase().contains('tiền mặt');
    final isCancelled = bill.status == 'CANCELLED';
    final timeStr = FormatUtils.dateTime(bill.reportTimeMs);

    final tableName = bill.tableName.trim();
    final zone = bill.zone.trim();
    final hasTable = tableName.isNotEmpty || zone.isNotEmpty;
    final tableDisplay = tableName.isNotEmpty
        ? (zone.isNotEmpty ? '$tableName ($zone)' : tableName)
        : zone;

    // Only show orderCode chip if distinct from billCode
    final showOrderCode = bill.orderCode != null &&
        bill.orderCode!.trim().isNotEmpty &&
        bill.orderCode!.trim() != bill.billCode.trim();

    return InkWell(
      onTap: () => BillDetailSheet.show(context, bill),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isCancelled ? context.bg(Colors.red.shade50).withValues(alpha: 0.3) : context.tc.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isCancelled ? context.tc.danger.withValues(alpha: 0.3) : context.tc.borderLight,
          ),
          boxShadow: const [
            BoxShadow(color: Color(0x06000000), blurRadius: 6, offset: Offset(0, 2)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Row 1: Bill code + Order code on Left, Final Amount on Right
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(child: Text(
                        bill.billCode,
                        style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold, fontSize: 14, color: context.tc.textPrimary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )),
                      if (showOrderCode) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: Colors.blueGrey.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '#${bill.orderCode}',
                            style: GoogleFonts.beVietnamPro(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: context.ink(Colors.blueGrey.shade700),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Text(
                  FormatUtils.vnd(bill.finalAmount),
                  style: GoogleFonts.beVietnamPro(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: isCancelled ? context.tc.danger : context.tc.primary,
                    decoration: isCancelled ? TextDecoration.lineThrough : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),

            // Row 2: Table / Room Badge + Cancelled status badge (if any)
            if (hasTable || isCancelled) ...[
              Row(
                children: [
                  if (hasTable)
                    Flexible(child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: context.tc.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _isTakeaway(bill) ? LucideIcons.shoppingBag : LucideIcons.armchair,
                            size: 13,
                            color: context.tc.primary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              tableDisplay,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: context.tc.primary),
                            ),
                          ),
                        ],
                      ),
                    )),
                  if (isCancelled) ...[
                    if (hasTable) const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: context.tc.danger.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: context.tc.danger.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        'ĐÃ HỦY',
                        style: GoogleFonts.beVietnamPro(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: context.tc.danger,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
            ],

            // Row 3: Items preview
            Text(
              bill.items.map((i) => '${i.quantity}x ${i.name}').join(', '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
            ),
            if (isCancelled && bill.note.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Lý do hủy: ${bill.note}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.beVietnamPro(fontSize: 11, fontStyle: FontStyle.italic, color: context.tc.danger),
              ),
            ],
            const SizedBox(height: 8),

            // Row 4: Meta & Staff & Payment Method Badge
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(LucideIcons.clock, size: 13, color: context.tc.textHint),
                    const SizedBox(width: 4),
                    Text(
                      timeStr,
                      style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: (isCancelled
                            ? context.tc.danger
                            : (isCash ? context.tc.success : context.tc.info)).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        isCancelled
                            ? 'Đã hủy'
                            : (isCash ? 'Tiền mặt' : 'VietQR'),
                        style: GoogleFonts.beVietnamPro(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: isCancelled
                              ? context.tc.danger
                              : (isCash ? context.tc.success : context.tc.info),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(LucideIcons.chevronRight, size: 16, color: context.tc.textHint),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
