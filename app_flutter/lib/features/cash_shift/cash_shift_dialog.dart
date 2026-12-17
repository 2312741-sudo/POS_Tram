// lib/features/cash_shift/cash_shift_dialog.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import '../../core/domain/shift_scope.dart';
import '../../core/permissions/app_permissions.dart';
import '../../core/services/auth_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format_utils.dart';
import '../../core/utils/text_formatters.dart';
import '../../data/models/app_models.dart';
import '../../data/services/firebase_service.dart';
import 'cash_shifts_screen.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class CashShiftDialog extends StatefulWidget {
  const CashShiftDialog({super.key});

  static Future<bool?> show(BuildContext context) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 640),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const CashShiftDialog(),
    );
  }

  @override
  State<CashShiftDialog> createState() => _CashShiftDialogState();
}

class _CashShiftDialogState extends State<CashShiftDialog> with SingleTickerProviderStateMixin {
  final _fb = FirebaseService();
  final _auth = AuthService();

  CashShiftModel? _currentShift;
  bool _isLoading = true;
  bool _isSubmitting = false;
  late TabController _tabController;
  StreamSubscription<List<CashShiftModel>>? _shiftSub;
  StreamSubscription<List<BillModel>>? _billsSub;
  int? _subscribedBillsSinceMs;
  List<BillModel> _shiftBills = [];

  final _initialCashCtrl = TextEditingController(text: '250,000');
  final _adjustAmountCtrl = TextEditingController();
  final _adjustReasonCtrl = TextEditingController();
  final _actualCashCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  /// Số kỳ vọng / chênh lệch / phiếu bàn giao chỉ dành cho người có VIEW_SHIFT_HANDOVER (chủ, quản lý).
  /// Nhân viên chốt ca theo kiểm đếm mù: tự đếm và nhập số tiền thực tế.
  bool get _canViewDifference => _auth.canViewShiftHandover;

  /// Ca đang mở với doanh số tính lại từ hóa đơn của ca (giống web) — xem shiftWithBillTotals.
  CashShiftModel? get _shownShift {
    final s = _currentShift;
    return s == null ? null : shiftWithBillTotals(s, _shiftBills);
  }

  /// Ô "tiền kiểm đếm" đang chứa đúng số kỳ vọng tự điền (chưa sửa tay) → cập nhật khi số kỳ vọng tính lại thay đổi.
  void _refreshPrefilledActual(int oldExpected) {
    if (!_canViewDifference) return;
    final shown = _shownShift;
    if (shown == null) return;
    if (_actualCashCtrl.text.isEmpty || _actualCashCtrl.text == moneyInputText(oldExpected)) {
      _actualCashCtrl.text = moneyInputText(shown.expectedCash);
    }
  }

  Map<String, dynamic> _computeShiftPromoStats() {
    if (_currentShift == null) return {};
    final shift = _currentShift!;
    final bills = _shiftBills.where((b) => b.status == 'PAID' && billBelongsToShift(b, shift)).toList();

    int discountedItemsCount = 0;
    int discountedItemsTotal = 0;
    int voucherCount = 0;
    int voucherTotal = 0;
    int pointsUsedTotal = 0;
    int pointsDiscountTotal = 0;

    for (final b in bills) {
      for (final it in b.items) {
        if (it.lineDiscountTotal > 0) {
          // Chỉ đếm số phần được giảm; tổng giảm là tổng CẢ DÒNG đã lưu
          discountedItemsCount += it.discountedQuantity;
          discountedItemsTotal += it.lineDiscountTotal;
        }
      }
      for (final d in b.discounts) {
        voucherCount += 1;
        voucherTotal += d.amount;
      }
      if (b.pointsDiscount > 0 || b.pointsUsed > 0) {
        pointsUsedTotal += b.pointsUsed;
        pointsDiscountTotal += b.pointsDiscount;
      }
    }

    final totalPromoDiscount = discountedItemsTotal + voucherTotal + pointsDiscountTotal;
    return {
      'discountedItemsCount': discountedItemsCount,
      'discountedItemsTotal': discountedItemsTotal,
      'voucherCount': voucherCount,
      'voucherTotal': voucherTotal,
      'pointsUsedTotal': pointsUsedTotal,
      'pointsDiscountTotal': pointsDiscountTotal,
      'totalPromoDiscount': totalPromoDiscount,
    };
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _canViewDifference ? 3 : 2, vsync: this);
    // Instant cache-first initialization to prevent UI lag
    final cached = _fb.activeShiftCache;
    if (cached != null && cached.isOpen && (cached.storeCode.isEmpty || cached.storeCode == _auth.currentStoreCode)) {
      _currentShift = cached;
      _isLoading = false;
      if (_canViewDifference) {
        _actualCashCtrl.text = moneyInputText(cached.expectedCash);
      }
    } else {
      _currentShift = null;
      _isLoading = true;
    }

    // Real-time synchronization with Firebase Realtime Database
    _shiftSub = _fb.cashShiftsStream().listen((shifts) {
      if (!mounted) return;
      final openShift = _fb.ownOpenShiftIn(shifts);
      setState(() {
        if (openShift != null && openShift.isOpen && (openShift.storeCode.isEmpty || openShift.storeCode == _auth.currentStoreCode)) {
          _currentShift = openShift;
          if (_actualCashCtrl.text.isEmpty && _canViewDifference) {
            _actualCashCtrl.text = moneyInputText(openShift.expectedCash);
          }
        } else {
          _currentShift = null;
        }
        _isLoading = false;
      });
      if (_currentShift != null) {
        _ensureBillsSub(minSinceMs: _currentShift!.openedAt);
      }
    });

    _ensureBillsSub(minSinceMs: _currentShift?.openedAt);

    _loadShift();
  }

  void _ensureBillsSub({int? minSinceMs}) {
    if (_billsSub != null &&
        (minSinceMs == null ||
            (_subscribedBillsSinceMs != null && _subscribedBillsSinceMs! <= minSinceMs))) {
      return;
    }
    _subscribedBillsSinceMs = minSinceMs;
    _billsSub?.cancel();
    _billsSub = _fb.myTodayBillsStream(minSinceMs: minSinceMs).listen((bills) {
      if (!mounted) return;
      final oldExpected = _shownShift?.expectedCash ?? _currentShift?.expectedCash ?? 0;
      setState(() {
        _shiftBills = bills;
        _refreshPrefilledActual(oldExpected);
      });
    });
  }

  @override
  void dispose() {
    _shiftSub?.cancel();
    _billsSub?.cancel();
    _tabController.dispose();
    _initialCashCtrl.dispose();
    _adjustAmountCtrl.dispose();
    _adjustReasonCtrl.dispose();
    _actualCashCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadShift() async {
    final shift = _fb.activeShiftCache ?? await _fb.getCurrentOpenShift();
    if (mounted) {
      setState(() {
        if (shift != null && shift.isOpen && (shift.storeCode.isEmpty || shift.storeCode == _auth.currentStoreCode)) {
          _currentShift = shift;
          if (_canViewDifference) {
            _actualCashCtrl.text = moneyInputText(shift.expectedCash);
          } else {
            _actualCashCtrl.text = '';
          }
        }
        _isLoading = false;
      });
      if (_currentShift != null) {
        _ensureBillsSub(minSinceMs: _currentShift!.openedAt);
      }
    }
  }

  /// Chặn thao tác ca/két khi thiếu quyền (MANAGE_CASH_SHIFT: mở/kết ca; ADJUST_CASH_SHIFT: thu/chi phát sinh).
  bool _requirePermission(String permission, String action) {
    if (_auth.can(permission)) return true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Bạn không có quyền $action ($permission).'), backgroundColor: AppColors.danger),
    );
    return false;
  }

  Future<void> _openShift() async {
    if (_isSubmitting) return;
    if (!_requirePermission(AppPermissions.manageCashShift, 'mở ca')) return;
    final initial = int.tryParse(_initialCashCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    final now = DateTime.now();
    final shiftCode = 'CA-${DateFormat('yyMMdd-HHmm').format(now)}';

    setState(() => _isSubmitting = true);

    final newShift = CashShiftModel(
      id: 'SHIFT_${now.millisecondsSinceEpoch}',
      shiftCode: shiftCode,
      storeCode: _auth.currentStoreCode,
      staffUid: _auth.currentUid,
      staffUsername: _auth.currentUser?.username ?? 'staff',
      staffFullName: _auth.currentUser?.fullName ?? 'Thu Ngân',
      staffEmployeeCode: _auth.currentUser?.employeeCode ?? '',
      openedAt: now.millisecondsSinceEpoch,
      initialCash: initial,
    );

    final CashShiftModel opened;
    try {
      opened = await _fb.openCashShift(newShift);
    } catch (e) {
      _showShiftError(e);
      return;
    }
    if (mounted) {
      final resumed = opened.id != newShift.id;
      setState(() {
        _isSubmitting = false;
        _currentShift = opened;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(resumed
              ? 'Bạn đang có ca ${opened.shiftCode} mở lúc ${DateFormat('HH:mm').format(DateTime.fromMillisecondsSinceEpoch(opened.openedAt))} — tiếp tục ca này (không mở ca mới).'
              : 'Đã mở ca $shiftCode thành công! Tiền két đầu ca: ${FormatUtils.vndComma(initial)}'),
          backgroundColor: AppColors.success,
        ),
      );
      Navigator.of(context).pop(true);
    }
  }

  void _showShiftError(Object e) {
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Lỗi lưu ca: $e'), backgroundColor: AppColors.danger),
    );
  }

  Future<void> _addAdjustment(bool isCashIn) async {
    if (_currentShift == null || _isSubmitting) return;
    if (!_requirePermission(AppPermissions.adjustCashShift, 'thu/chi két tiền')) return;
    final amount = int.tryParse(_adjustAmountCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    final reason = _adjustReasonCtrl.text.trim();
    if (amount <= 0 || reason.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập số tiền và lý do rõ ràng')),
      );
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      await _fb.addCashShiftAdjustment(
        shiftId: _currentShift!.id,
        amount: amount,
        isCashIn: isCashIn,
        reason: reason,
      );
    } catch (e) {
      _showShiftError(e);
      return;
    }

    _adjustAmountCtrl.clear();
    _adjustReasonCtrl.clear();
    await _loadShift();
    if (mounted) {
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${isCashIn ? "Đã nộp thêm" : "Đã chi vặt"} ${FormatUtils.vndComma(amount)}'),
          backgroundColor: isCashIn ? AppColors.success : AppColors.warningInk,
        ),
      );
    }
  }

  Future<void> _closeShift() async {
    if (_currentShift == null || _isSubmitting) return;
    if (!_requirePermission(AppPermissions.manageCashShift, 'kết ca / chốt két')) return;
    // Chốt theo doanh số tính lại từ hóa đơn (đơn hủy đã loại) — kỳ vọng / chênh lệch khớp phiếu bàn giao trên web
    final shiftToClose = _shownShift!;
    final recomputed = !identical(shiftToClose, _currentShift);
    final actual = resolveActualCash(
      input: _actualCashCtrl.text,
      expectedCash: shiftToClose.expectedCash,
      canViewHandover: _canViewDifference,
    );
    if (actual == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng nhập số tiền mặt bạn đã kiểm đếm trong két'), backgroundColor: AppColors.danger),
      );
      return;
    }
    final notes = _notesCtrl.text.trim();

    setState(() => _isSubmitting = true);

    try {
      await _fb.closeCashShift(shiftToClose, actual, notes, writeTotals: recomputed);
    } catch (e) {
      _showShiftError(e);
      return;
    }
    final diff = actual - shiftToClose.expectedCash;

    if (mounted) {
      setState(() {
        _isSubmitting = false;
        _currentShift = null;
      });
      Navigator.pop(context, false);
      if (_canViewDifference) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Đã Chốt Ca Thành Công', style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Mã ca: ${shiftToClose.shiftCode}'),
                const SizedBox(height: 6),
                Text('Doanh thu ca: ${FormatUtils.vndComma(shiftToClose.totalRevenue)}'),
                const SizedBox(height: 6),
                Text('Tiền két kỳ vọng: ${FormatUtils.vndComma(shiftToClose.expectedCash)}'),
                const SizedBox(height: 6),
                Text('Tiền kiểm đếm thực tế: ${FormatUtils.vndComma(actual)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text(
                  'Chênh lệch: ${diff >= 0 ? "+" : ""}${FormatUtils.vndComma(diff)}',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: diff == 0 ? context.tc.success : (diff > 0 ? context.tc.info : context.tc.danger),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.push(ctx, MaterialPageRoute(builder: (_) => const CashShiftsScreen()));
                },
                child: const Text('Xem phiếu bàn giao'),
              ),
              ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Đóng')),
            ],
          ),
        );
      } else {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Bàn Giao Ca Thành Công', style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Mã ca: ${shiftToClose.shiftCode}'),
                const SizedBox(height: 6),
                Text('Thu ngân: ${shiftToClose.staffFullName}'),
                const SizedBox(height: 6),
                Text('Tiền thực tế bàn giao: ${FormatUtils.vndComma(actual)}', style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: context.tc.infoLight, borderRadius: BorderRadius.circular(8)),
                  child: Text(
                    'Đã lưu thông tin bàn giao ca. Quản lý sẽ kiểm đếm đối soát số dư két.',
                    style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.info),
                  ),
                ),
              ],
            ),
            actions: [
              ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hoàn tất')),
            ],
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool hasOpenShift = _currentShift != null && _currentShift!.isOpen;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, MediaQuery.of(context).viewInsets.bottom + 20),
      child: _isLoading
          ? const SizedBox(height: 250, child: Center(child: CircularProgressIndicator()))
          : !hasOpenShift
              ? _buildOpenShiftView()
              : _buildShiftManagerView(),
    );
  }

  Widget _buildOpenShiftView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Container(width: 40, height: 4, decoration: BoxDecoration(color: context.tc.border, borderRadius: BorderRadius.circular(2))),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: context.tc.warningLight, borderRadius: BorderRadius.circular(12)),
              child: Icon(LucideIcons.lockOpen, color: context.tc.warningInk, size: 24),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Mở Ca Bán Hàng & Két Tiền', style: GoogleFonts.beVietnamPro(fontSize: 18, fontWeight: FontWeight.bold)),
                  Text(
                    'Khai báo tiền mặt đầu ca để bắt đầu nhận đơn',
                    style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _initialCashCtrl,
          keyboardType: TextInputType.number,
          inputFormatters: [
            ThousandsSeparatorInputFormatter(),
          ],
          decoration: InputDecoration(
            labelText: 'Tiền mặt đầu ca trong két (VND)',
            prefixIcon: const Icon(LucideIcons.dollarSign),
            suffixText: 'đ',
            suffixIcon: _initialCashCtrl.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(LucideIcons.x, size: 18),
                    onPressed: () {
                      setState(() {
                        _initialCashCtrl.clear();
                      });
                    },
                  )
                : null,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [0, 250000, 500000, 1000000, 2000000, 3000000].map((amt) {
            return ActionChip(
              backgroundColor: context.tc.primaryLight.withValues(alpha: 0.4),
              label: Text(
                FormatUtils.vndComma(amt),
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: context.tc.primaryDark),
              ),
              onPressed: () {
                setState(() {
                  _initialCashCtrl.text = amt == 0 ? '0' : FormatUtils.numberComma(amt);
                });
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton.icon(
            icon: _isSubmitting
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                : const Icon(LucideIcons.circleCheck),
            label: Text(_isSubmitting ? 'Đang kích hoạt ca...' : 'Bắt Đầu Ca Làm Việc'),
            style: ElevatedButton.styleFrom(backgroundColor: context.tc.primary),
            onPressed: _isSubmitting ? null : _openShift,
          ),
        ),
        const SizedBox(height: 10),
        Center(
          child: TextButton.icon(
            onPressed: () {
              final navigator = Navigator.of(context);
              navigator.pop();
              navigator.push(MaterialPageRoute(builder: (_) => const CashShiftsScreen()));
            },
            icon: Icon(LucideIcons.history, size: 16, color: context.tc.primary),
            label: Text(
              'Xem lịch sử các ca trước đó ›',
              style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.primary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildShiftManagerView() {
    // Doanh số tính lại từ hóa đơn của ca (giống web): đơn đã hủy không còn trong số, kể cả khi máy hủy không trừ được
    final shift = _shownShift!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Container(width: 40, height: 4, decoration: BoxDecoration(color: context.tc.border, borderRadius: BorderRadius.circular(2))),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: shift.isOpen ? context.tc.successLight : context.tc.cardElevated,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      LucideIcons.calculator,
                      color: shift.isOpen ? context.tc.success : context.tc.textSecondary,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          shift.shiftCode,
                          style: GoogleFonts.beVietnamPro(fontSize: 16, fontWeight: FontWeight.bold),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          'NV: ${shift.staffFullName} • Mở lúc ${DateFormat('HH:mm').format(DateTime.fromMillisecondsSinceEpoch(shift.openedAt))}',
                          style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: shift.isOpen ? context.tc.success : context.tc.textSecondary,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                shift.isOpen ? 'ĐANG MỞ' : 'ĐÃ ĐÓNG',
                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            InkWell(
              onTap: () {
                // Lấy navigator TRƯỚC khi đóng sheet: context của sheet bị huỷ sau pop
                final navigator = Navigator.of(context);
                navigator.pop();
                navigator.push(MaterialPageRoute(builder: (_) => const CashShiftsScreen()));
              },
              child: Row(
                children: [
                  Icon(LucideIcons.receiptText, size: 16, color: context.tc.primary),
                  const SizedBox(width: 4),
                  Text(
                    'Xem tất cả phiếu giao ca ›',
                    style: GoogleFonts.beVietnamPro(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: context.tc.primary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TabBar(
          controller: _tabController,
          labelColor: context.tc.primary,
          unselectedLabelColor: context.tc.textSecondary,
          indicatorColor: context.tc.primary,
          labelStyle: GoogleFonts.beVietnamPro(fontWeight: FontWeight.bold, fontSize: 13),
          tabs: [
            // Nhân viên (không có VIEW_SHIFT_HANDOVER) không thấy tab Tổng Quan
            if (_canViewDifference) const Tab(text: 'Tổng Quan'),
            const Tab(text: 'Thu / Chi Két'),
            const Tab(text: 'Chốt Ca'),
          ],
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 290,
          child: TabBarView(
            controller: _tabController,
            children: [
              // TAB 1: Tổng quan số dư két (chỉ người có VIEW_SHIFT_HANDOVER)
              if (_canViewDifference)
              SingleChildScrollView(
                child: Column(
                  children: [
                    _buildStatRow('Tiền mặt đầu ca:', FormatUtils.vndComma(shift.initialCash)),
                    _buildStatRow('+ Bán hàng tiền mặt:', FormatUtils.vndComma(shift.totalCashSales), color: context.tc.success),
                    _buildStatRow('+ Doanh thu VietQR:', FormatUtils.vndComma(shift.totalQrSales), color: context.tc.info),
                    _buildStatRow('+ Tiền nộp thêm (Cash In):', FormatUtils.vndComma(shift.cashIn)),
                    _buildStatRow('- Tiền chi vặt (Cash Out):', FormatUtils.vndComma(shift.cashOut), color: context.tc.danger),
                    const Divider(height: 20),
                    if (_canViewDifference)
                      _buildStatRow('TIỀN MẶT TRONG KÉT HIỆN TẠI:', FormatUtils.vndComma(shift.expectedCash), isBold: true, color: context.tc.primary)
                    else
                      _buildStatRow('TIỀN MẶT TRONG KÉT HIỆN TẠI:', '•••••• (Chỉ Quản lý)', isBold: true, color: context.tc.textHint),
                    _buildStatRow('TỔNG DOANH SỐ CA:', FormatUtils.vndComma(shift.totalRevenue), isBold: true),
                    Builder(
                      builder: (ctx) {
                        final promo = _computeShiftPromoStats();
                        final totalPromo = (promo['totalPromoDiscount'] as int?) ?? 0;
                        if (totalPromo <= 0) return const SizedBox.shrink();
                        final dItems = promo['discountedItemsCount'] ?? 0;
                        final dItemsTotal = promo['discountedItemsTotal'] ?? 0;
                        final vCount = promo['voucherCount'] ?? 0;
                        final pUsed = promo['pointsUsedTotal'] ?? 0;

                        return Container(
                          margin: const EdgeInsets.only(top: 10),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: context.tc.primaryLight,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: context.line(const Color(0xFFF5D5D8))),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(LucideIcons.badgePercent, size: 14, color: context.tc.primary),
                                  const SizedBox(width: 4),
                                  Text('Khuyến mãi ca:', style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.primary)),
                                  const Spacer(),
                                  Text('-${FormatUtils.vndComma(totalPromo)}', style: GoogleFonts.beVietnamPro(fontSize: 12, fontWeight: FontWeight.bold, color: context.tc.danger)),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '$dItems món giảm (-${FormatUtils.vndComma(dItemsTotal)}) • $vCount voucher • $pUsed điểm KMT',
                                style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),

              // TAB 2: Thu / Chi két tiền
              SingleChildScrollView(
                child: Column(
                  children: [
                    TextField(
                      controller: _adjustAmountCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        ThousandsSeparatorInputFormatter(),
                      ],
                      decoration: const InputDecoration(labelText: 'Số tiền (VND)', suffixText: 'đ'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _adjustReasonCtrl,
                      decoration: const InputDecoration(labelText: 'Lý do (VD: Mua đá, Trả tiền ship, Nộp thêm tiền lẻ)'),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            icon: const Icon(LucideIcons.circlePlus),
                            label: const Text('Nộp Thêm Tiền'),
                            style: ElevatedButton.styleFrom(backgroundColor: context.tc.success),
                            onPressed: _isSubmitting ? null : () => _addAdjustment(true),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton.icon(
                            icon: const Icon(LucideIcons.circleMinus),
                            label: const Text('Rút / Chi Vặt'),
                            style: ElevatedButton.styleFrom(backgroundColor: context.tc.warningInk),
                            onPressed: _isSubmitting ? null : () => _addAdjustment(false),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // TAB 3: Chốt két & Kết ca
              SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!_canViewDifference)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: context.tc.warningLight,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: context.tc.warning.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          children: [
                            Icon(LucideIcons.lockKeyhole, size: 16, color: context.tc.warningInk),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Kiểm đếm mù đang bật: Nhân viên tự đếm và khai báo toàn bộ tiền mặt trong két để quản lý đối soát.',
                                style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.warningInk),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Text('Kiểm đếm toàn bộ tiền mặt trong két và nhập số thực tế vào bên dưới:',
                          style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary)),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _actualCashCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        ThousandsSeparatorInputFormatter(),
                      ],
                      decoration: const InputDecoration(labelText: 'Tiền mặt thực tế kiểm đếm (VND)', suffixText: 'đ'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _notesCtrl,
                      decoration: const InputDecoration(labelText: 'Ghi chú bàn giao ca'),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        icon: _isSubmitting
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                            : const Icon(LucideIcons.circleCheck),
                        label: Text(_isSubmitting ? 'Đang chốt ca...' : 'Xác Nhận Chốt Két & Kết Ca'),
                        style: ElevatedButton.styleFrom(backgroundColor: context.tc.primary),
                        onPressed: _isSubmitting ? null : _closeShift,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatRow(String label, String value, {bool isBold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(label, style: GoogleFonts.beVietnamPro(fontSize: 13, fontWeight: isBold ? FontWeight.bold : FontWeight.normal)),
          ),
          const SizedBox(width: 8),
          Text(value, style: GoogleFonts.beVietnamPro(fontSize: 14, fontWeight: isBold ? FontWeight.bold : FontWeight.w600, color: color ?? context.tc.textPrimary)),
        ],
      ),
    );
  }
}
