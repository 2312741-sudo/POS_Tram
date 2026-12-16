// lib/features/manager/tabs/analytics_tab.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/format_utils.dart';
import '../../../data/models/app_models.dart';
import '../../../data/services/firebase_service.dart';
import '../../../core/domain/business_day.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../../core/reports/topping_split.dart';

class AnalyticsTab extends StatefulWidget {
  final List<BillModel>? sharedBills;
  final bool? sharedBillsLoading;
  final Future<void> Function()? onRefresh;

  const AnalyticsTab({
    super.key,
    this.sharedBills,
    this.sharedBillsLoading,
    this.onRefresh,
  });

  @override
  State<AnalyticsTab> createState() => _AnalyticsTabState();
}

class _AnalyticsTabState extends State<AnalyticsTab> {
  final _fb = FirebaseService();
  List<BillModel> _bills = [];
  List<BillModel> _livePaidBills = [];
  List<BillModel> _rangeFetchedPaidBills = [];
  bool _loading = true;
  bool _rangeLoading = false;
  int _fetchSeq = 0;
  Timer? _safetyTimer;
  StreamSubscription<List<BillModel>>? _billsSub;
  int _touchedPieIndex = -1;
  String _period = 'THIS_MONTH'; // 'TODAY', 'YESTERDAY', '7DAYS', 'THIS_MONTH', 'LAST_MONTH', 'ALL'

  void _applyActiveBillsFromSource() {
    if (_period == 'TODAY') {
      _bills = _livePaidBills;
      return;
    }
    if (_livePaidBills.isEmpty || _period == 'YESTERDAY' || _period == 'LAST_MONTH') {
      _bills = _rangeFetchedPaidBills;
      return;
    }
    final byId = <String, BillModel>{for (final b in _rangeFetchedPaidBills) b.id: b};
    for (final b in _livePaidBills) {
      byId[b.id] = b;
    }
    _bills = byId.values.toList();
  }

  @override
  void initState() {
    super.initState();
    _syncFromShared();
    _loadBills();
    _loadRangeBills();
  }

  void _syncFromShared() {
    if (widget.sharedBills != null) {
      _livePaidBills = widget.sharedBills!.where((e) => e.status == 'PAID').toList();
      _applyActiveBillsFromSource();
      _loading = widget.sharedBillsLoading ?? false;
    }
  }

  @override
  void didUpdateWidget(AnalyticsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sharedBills != null &&
        (!identical(oldWidget.sharedBills, widget.sharedBills) ||
            oldWidget.sharedBillsLoading != widget.sharedBillsLoading)) {
      _livePaidBills = widget.sharedBills!.where((e) => e.status == 'PAID').toList();
      _applyActiveBillsFromSource();
      _loading = widget.sharedBillsLoading ?? false;
    }
    if (oldWidget.sharedBills == null && widget.sharedBills != null) {
      _safetyTimer?.cancel();
      _billsSub?.cancel();
      _billsSub = null;
    }
  }

  @override
  void dispose() {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    super.dispose();
  }

  void _loadBills() {
    _safetyTimer?.cancel();
    _billsSub?.cancel();
    if (widget.sharedBills != null) return;

    _safetyTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && _loading) setState(() => _loading = false);
    });

    _billsSub = _fb.myTodayBillsStream().listen((b) {
      _safetyTimer?.cancel();
      if (mounted) {
        setState(() {
          _livePaidBills = b.where((e) => e.status == 'PAID').toList();
          _applyActiveBillsFromSource();
          _loading = false;
        });
      }
    }, onError: (_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  Future<void> _loadRangeBills({bool forceRefresh = false}) async {
    if (_period == 'TODAY') {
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
    switch (_period) {
      case 'YESTERDAY':
        final y = today.subtract(const Duration(days: 1));
        start = y;
        end = y;
        break;
      case '7DAYS':
        start = today.subtract(const Duration(days: 7));
        end = today;
        break;
      case 'THIS_MONTH':
        start = DateTime(now.year, now.month, 1);
        end = today;
        break;
      case 'LAST_MONTH':
        final lastMonthEnd = DateTime(now.year, now.month, 0);
        start = DateTime(lastMonthEnd.year, lastMonthEnd.month, 1);
        end = lastMonthEnd;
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
        _rangeFetchedPaidBills =
            _fb.scopeVisibleBills(raw).where((e) => e.status == 'PAID').toList();
        _rangeLoading = false;
        _loading = false;
        _applyActiveBillsFromSource();
      });
    } catch (_) {
      if (mounted && seq == _fetchSeq) {
        setState(() {
          _rangeLoading = false;
          _loading = false;
        });
      }
    }
  }

  List<BillModel> get _filteredBills {
    if (_period == 'ALL') return _bills;
    final now = BusinessDay.now(); // ngày kinh doanh
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final sevenDaysAgo = today.subtract(const Duration(days: 7));
    final lastMonth = DateTime(now.year, now.month - 1, 1);

    return _bills.where((b) {
      final dt = DateTime.fromMillisecondsSinceEpoch(b.businessTimeMs);
      if (_period == 'TODAY') {
        return dt.year == now.year && dt.month == now.month && dt.day == now.day;
      }
      if (_period == 'YESTERDAY') {
        return dt.year == yesterday.year && dt.month == yesterday.month && dt.day == yesterday.day;
      }
      if (_period == '7DAYS') {
        return dt.isAfter(sevenDaysAgo) && dt.isBefore(now.add(const Duration(days: 1)));
      }
      if (_period == 'THIS_MONTH') {
        return dt.year == now.year && dt.month == now.month;
      }
      if (_period == 'LAST_MONTH') {
        return dt.year == lastMonth.year && dt.month == lastMonth.month;
      }
      return true;
    }).toList();
  }

  // 1. Payment Breakdown
  Map<String, dynamic> get _paymentData {
    int cash = 0;
    int cashAmount = 0;
    int transfer = 0;
    int transferAmount = 0;
    int other = 0;
    int otherAmount = 0;

    final targetList = _filteredBills;
    for (final b in targetList) {
      // Hóa đơn hỗn hợp (tiền mặt + QR) chia tiền theo phần từng phương thức
      final p = b.paymentPortions;
      if (p['CASH']! > 0) {
        cash++;
        cashAmount += p['CASH']!;
      }
      if (p['TRANSFER_QR']! > 0) {
        transfer++;
        transferAmount += p['TRANSFER_QR']!;
      }
      if (p['CARD']! > 0) {
        other++;
        otherAmount += p['CARD']!;
      }
    }

    final total = targetList.length;
    return {
      'cash': {'count': cash, 'amount': cashAmount, 'pct': total > 0 ? (cash / total * 100).toStringAsFixed(1) : '0'},
      'transfer': {'count': transfer, 'amount': transferAmount, 'pct': total > 0 ? (transfer / total * 100).toStringAsFixed(1) : '0'},
      'other': {'count': other, 'amount': otherAmount, 'pct': total > 0 ? (other / total * 100).toStringAsFixed(1) : '0'},
      'total': total,
    };
  }

  // 2. Hourly revenue across all data
  List<Map<String, dynamic>> get _hourlyData {
    final targetList = _filteredBills;
    return List.generate(24, (h) {
      final rev = targetList.where((b) {
        final dt = DateTime.fromMillisecondsSinceEpoch(b.reportTimeMs);
        return dt.hour == h;
      }).fold(0, (s, b) => s + b.finalAmount);
      return {'hour': '${h}h', 'revenue': rev};
    });
  }

  // 3. Top 10 Best Selling Items
  List<Map<String, dynamic>> get _top10Products {
    final Map<String, Map<String, dynamic>> map = {};
    for (final b in _filteredBills) {
      // Doanh thu thuần đã trừ cả giảm giá đơn chia về món
      for (final line in splitBillLines(b.items, b.reportTotalDiscount, (it) => splitLineParts(it, mainKey: it.name, mainUnitCost: 0))) {
        final item = line.item;
        // Topping đếm riêng (số bán + doanh thu), không gộp vào món gốc
        for (final part in line.parts) {
          final key = part.isTopping ? part.key : item.name;
          final e = map.putIfAbsent(key, () => {'name': part.name, 'qty': 0, 'revenue': 0});
          e['qty'] = (e['qty'] as int) + part.quantity;
          e['revenue'] = (e['revenue'] as int) + part.netRevenue;
        }
      }
    }
    final list = map.values.toList();
    list.sort((a, b) => (b['qty'] as int).compareTo(a['qty'] as int));
    return list.take(10).toList();
  }

  // 4. Revenue by Zone
  List<Map<String, dynamic>> get _zoneData {
    final Map<String, int> map = {};
    for (final b in _filteredBills) {
      final zone = b.zone.isNotEmpty ? b.zone : 'Khu vực chung';
      map[zone] = (map[zone] ?? 0) + b.finalAmount;
    }
    final list = map.entries.map((e) => {'zone': e.key, 'revenue': e.value}).toList();
    list.sort((a, b) => (b['revenue'] as int).compareTo(a['revenue'] as int));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _bills.isEmpty) {
      return Center(child: CircularProgressIndicator(color: context.tc.primary));
    }

    final pData = _paymentData;
    final top10 = _top10Products;
    final zones = _zoneData;
    final hourly = _hourlyData;

    return RefreshIndicator(
      color: context.tc.primary,
      onRefresh: () async {
        await _loadRangeBills(forceRefresh: true);
        if (widget.onRefresh != null) {
          await widget.onRefresh!();
        }
      },
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Header
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Phân Tích Chuyên Sâu',
                style: GoogleFonts.beVietnamPro(fontSize: 18, fontWeight: FontWeight.bold, color: context.tc.textPrimary),
              ),
              Text(
                'Tổng hợp ${_filteredBills.length} đơn hàng trong kỳ đã chọn',
                style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Period Filter Chips
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildPeriodFilterChip('Hôm nay', 'TODAY'),
                const SizedBox(width: 8),
                _buildPeriodFilterChip('Hôm qua', 'YESTERDAY'),
                const SizedBox(width: 8),
                _buildPeriodFilterChip('7 ngày qua', '7DAYS'),
                const SizedBox(width: 8),
                _buildPeriodFilterChip('Tháng này', 'THIS_MONTH'),
                const SizedBox(width: 8),
                _buildPeriodFilterChip('Tháng trước', 'LAST_MONTH'),
                const SizedBox(width: 8),
                _buildPeriodFilterChip('Tất cả', 'ALL'),
              ],
            ),
          ),
          if (_rangeLoading) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 2),
          ],
          const SizedBox(height: 16),

          // 1. Tỷ Lệ Phương Thức Thanh Toán (PieChart)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.tc.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.tc.borderLight),
              boxShadow: const [
                BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(LucideIcons.chartPie, size: 20, color: context.tc.primary),
                    const SizedBox(width: 8),
                    Flexible(child: Text(
                      'Tỷ Lệ Phương Thức Thanh Toán',
                      style: GoogleFonts.beVietnamPro(fontSize: 15, fontWeight: FontWeight.bold),
                    )),
                  ],
                ),
                const SizedBox(height: 16),
                if (_bills.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text('Chưa có dữ liệu thanh toán', style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary)),
                    ),
                  )
                else
                  Column(
                    children: [
                      SizedBox(
                        height: 170,
                        child: PieChart(
                          PieChartData(
                            pieTouchData: PieTouchData(
                              touchCallback: (FlTouchEvent event, pieTouchResponse) {
                                setState(() {
                                  if (!event.isInterestedForInteractions ||
                                      pieTouchResponse == null ||
                                      pieTouchResponse.touchedSection == null) {
                                    _touchedPieIndex = -1;
                                    return;
                                  }
                                  _touchedPieIndex = pieTouchResponse.touchedSection!.touchedSectionIndex;
                                });
                              },
                            ),
                            sectionsSpace: 3,
                            centerSpaceRadius: 36,
                            sections: _buildPieSections(pData),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildPaymentLegendItem(
                        label: 'Tiền mặt',
                        count: pData['cash']['count'],
                        amount: pData['cash']['amount'],
                        pct: pData['cash']['pct'],
                        color: context.tc.success,
                      ),
                      const Divider(height: 14),
                      _buildPaymentLegendItem(
                        label: 'Chuyển khoản (VietQR)',
                        count: pData['transfer']['count'],
                        amount: pData['transfer']['amount'],
                        pct: pData['transfer']['pct'],
                        color: context.tc.info,
                      ),
                      if (pData['other']['count'] > 0) ...[
                        const Divider(height: 14),
                        _buildPaymentLegendItem(
                          label: 'Khác / Thẻ',
                          count: pData['other']['count'],
                          amount: pData['other']['amount'],
                          pct: pData['other']['pct'],
                          color: context.tc.warning,
                        ),
                      ],
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // 2. Doanh Thu Theo 24 Khung Giờ (Peak Hours)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.tc.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.tc.borderLight),
              boxShadow: const [
                BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2)),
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
                        Icon(LucideIcons.clock, size: 20, color: context.tc.warning),
                        const SizedBox(width: 8),
                        Flexible(child: Text(
                          'Khung Giờ Cao Điểm (0h - 23h)',
                          style: GoogleFonts.beVietnamPro(fontSize: 15, fontWeight: FontWeight.bold),
                        )),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Phân bổ doanh thu theo từng giờ để bố trí nhân lực',
                  style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 180,
                  child: _buildHourlyChart(hourly),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // 3. Top 10 Món Bán Chạy Nhất
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.tc.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.tc.borderLight),
              boxShadow: const [
                BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(LucideIcons.trophy, size: 20, color: Color(0xFFFFB800)),
                    const SizedBox(width: 8),
                    Text(
                      'Top 10 Món Bán Chạy Nhất',
                      style: GoogleFonts.beVietnamPro(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (top10.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text('Chưa có dữ liệu món bán', style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary)),
                    ),
                  )
                else
                  Column(
                    children: [
                      for (int i = 0; i < top10.length; i++) ...[
                        _buildTopItemCard(
                          rank: i + 1,
                          name: top10[i]['name'],
                          qty: top10[i]['qty'],
                          revenue: top10[i]['revenue'],
                          maxQty: top10[0]['qty'],
                        ),
                        if (i < top10.length - 1) const Divider(height: 16),
                      ],
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // 4. Doanh Thu Theo Khu Vực
          if (zones.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: context.tc.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.tc.borderLight),
                boxShadow: const [
                  BoxShadow(color: Color(0x06000000), blurRadius: 8, offset: Offset(0, 2)),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.mapPin, size: 20, color: context.tc.info),
                      const SizedBox(width: 8),
                      Flexible(child: Text(
                        'Doanh Thu Theo Khu Vực / Tầng',
                        style: GoogleFonts.beVietnamPro(fontSize: 15, fontWeight: FontWeight.bold),
                      )),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Column(
                    children: [
                      for (int i = 0; i < zones.length; i++) ...[
                        _buildZoneRow(
                          zone: zones[i]['zone'],
                          revenue: zones[i]['revenue'],
                          totalRevenue: _bills.fold(0, (s, b) => s + b.finalAmount),
                        ),
                        if (i < zones.length - 1) const Divider(height: 14),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 30),
          ],
        ],
      ),
    );
  }

  List<PieChartSectionData> _buildPieSections(Map<String, dynamic> data) {
    final sections = <PieChartSectionData>[];
    final cashCount = (data['cash']['count'] as int).toDouble();
    final transferCount = (data['transfer']['count'] as int).toDouble();
    final otherCount = (data['other']['count'] as int).toDouble();

    if (cashCount > 0) {
      final isTouched = _touchedPieIndex == sections.length;
      sections.add(
        PieChartSectionData(
          color: context.tc.success,
          value: cashCount,
          title: '${data['cash']['pct']}%',
          radius: isTouched ? 55 : 48,
          titleStyle: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
        ),
      );
    }

    if (transferCount > 0) {
      final isTouched = _touchedPieIndex == sections.length;
      sections.add(
        PieChartSectionData(
          color: context.tc.info,
          value: transferCount,
          title: '${data['transfer']['pct']}%',
          radius: isTouched ? 55 : 48,
          titleStyle: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
        ),
      );
    }

    if (otherCount > 0) {
      final isTouched = _touchedPieIndex == sections.length;
      sections.add(
        PieChartSectionData(
          color: context.tc.warning,
          value: otherCount,
          title: '${data['other']['pct']}%',
          radius: isTouched ? 55 : 48,
          titleStyle: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
        ),
      );
    }

    return sections;
  }

  Widget _buildPaymentLegendItem({
    required String label,
    required int count,
    required int amount,
    required String pct,
    required Color color,
  }) {
    return Row(
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.w600, color: context.tc.textPrimary),
              ),
              Text(
                '$count đơn ($pct%)',
                style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
              ),
            ],
          ),
        ),
        Text(
          FormatUtils.vnd(amount),
          style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: color),
        ),
      ],
    );
  }

  Widget _buildHourlyChart(List<Map<String, dynamic>> data) {
    final maxRev = data.map((e) => (e['revenue'] as int).toDouble()).fold(0.0, (a, b) => a > b ? a : b);
    final maxY = maxRev > 0 ? maxRev * 1.25 : 100000.0;

    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: maxY,
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final item = data[group.x.toInt()];
              return BarTooltipItem(
                'Khung ${item['hour']}\n',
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
              reservedSize: 36,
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
                // Show every 3 hours (0h, 3h, 6h, 9h, 12h, 15h, 18h, 21h)
                if (idx % 3 != 0) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    data[idx]['hour'],
                    style: GoogleFonts.beVietnamPro(fontSize: 9, color: context.tc.textSecondary),
                  ),
                );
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
        barGroups: List.generate(data.length, (i) {
          final rev = (data[i]['revenue'] as int).toDouble();
          return BarChartGroupData(
            x: i,
            barRods: [
              BarChartRodData(
                toY: rev,
                color: context.tc.warning,
                width: 7,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildTopItemCard({
    required int rank,
    required String name,
    required int qty,
    required int revenue,
    required int maxQty,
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

    final ratio = maxQty > 0 ? (qty / maxQty).clamp(0.0, 1.0) : 0.0;

    return Row(
      children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: badgeColor.withValues(alpha: 0.15),
            shape: BoxShape.circle,
            border: Border.all(color: badgeColor, width: 1.5),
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
                style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: context.tc.textPrimary),
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 5,
                  backgroundColor: context.tc.cardElevated,
                  valueColor: AlwaysStoppedAnimation<Color>(rank <= 3 ? context.tc.primary : TramColors.accent),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Doanh thu: ${FormatUtils.vnd(revenue)}',
                style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '$qty ly',
          style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: FontWeight.bold, color: context.tc.primary),
        ),
      ],
    );
  }

  Widget _buildZoneRow({
    required String zone,
    required int revenue,
    required int totalRevenue,
  }) {
    final pct = totalRevenue > 0 ? (revenue / totalRevenue * 100).toStringAsFixed(1) : '0';
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(child: Row(
          children: [
            Icon(LucideIcons.armchair, size: 18, color: context.tc.primary),
            const SizedBox(width: 8),
            Flexible(child: Text(
              zone,
              style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.w600, color: context.tc.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        )),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              FormatUtils.vnd(revenue),
              style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: FontWeight.bold, color: context.tc.primary),
            ),
            Text(
              '$pct% doanh số',
              style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.textSecondary),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPeriodFilterChip(String label, String value) {
    final active = _period == value;
    return InkWell(
      onTap: () {
        setState(() => _period = value);
        _loadRangeBills();
      },
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? context.tc.primary : context.tc.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: active ? context.tc.primary : context.tc.borderLight,
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.beVietnamPro(
            fontSize: 12,
            fontWeight: active ? FontWeight.bold : FontWeight.w500,
            color: active ? Colors.white : context.tc.textPrimary,
          ),
        ),
      ),
    );
  }
}
