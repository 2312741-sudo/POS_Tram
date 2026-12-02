// lib/features/manager/manager_hub_screen.dart
import 'dart:async';
import '../../core/permissions/app_permissions.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/services/auth_service.dart';
import '../auth/delete_account_dialog.dart';
import '../../widgets/theme_mode_selector.dart';
import '../../widgets/manager_pin_dialogs.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/app_models.dart';
import '../../data/services/firebase_service.dart';
import 'tabs/overview_tab.dart';
import 'tabs/revenue_tab.dart';
import 'tabs/analytics_tab.dart';
import 'tabs/bills_tab.dart';
import 'tabs/audit_tab.dart';
import '../reports/reports_hub_screen.dart';
import '../crm/customer_management_screen.dart';
import '../chamcong/chamcong_link_screen.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class ManagerHubScreen extends StatefulWidget {
  final int initialTab;
  /// Mã lần yêu cầu mở tab (đổi mỗi lần điều hướng) → bấm lại cùng một lối tắt vẫn chuyển đúng tab
  final String? tabRequest;

  const ManagerHubScreen({super.key, this.initialTab = 0, this.tabRequest});

  /// Đường dẫn mở màn Quản lý ở tab [tab]; luôn kèm mã mới để màn đang mở cũng chuyển tab
  static String location(int tab) => '/manager-hub?tab=$tab&r=${DateTime.now().microsecondsSinceEpoch}';

  @override
  State<ManagerHubScreen> createState() => _ManagerHubScreenState();
}

class _ManagerHubScreenState extends State<ManagerHubScreen> {
  final _auth = AuthService();
  final _fb = FirebaseService();
  late int _currentIndex;
  late Set<int> _visitedTabs;
  String _activeStoreCode = '';
  // Danh sách chi nhánh nạp từ Firebase; khởi tạo bằng chi nhánh đang đăng nhập
  List<StoreInfoModel> _stores = [];

  // Một luồng hóa đơn & bàn dùng chung cho cả 4 tab (tránh mỗi tab tự mở listener riêng)
  List<BillModel> _sharedBills = const [];
  bool _sharedBillsLoading = true;
  List<TableModel> _sharedTables = const [];
  StreamSubscription<List<BillModel>>? _sharedBillsSub;
  StreamSubscription<List<TableModel>>? _sharedTablesSub;
  Timer? _sharedSafetyTimer;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialTab;
    _visitedTabs = {_currentIndex};
    _activeStoreCode = _auth.currentStoreCode;
    final current = _auth.currentStoreInfo;
    if (current != null) _stores = [current];
    _auth.addListener(_onAuthChanged);
    _loadStores();
    _startSharedStreams();
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthChanged);
    _sharedSafetyTimer?.cancel();
    _sharedBillsSub?.cancel();
    _sharedTablesSub?.cancel();
    super.dispose();
  }

  void _onAuthChanged() {
    final code = _auth.currentStoreCode;
    if (code != _activeStoreCode) {
      _activeStoreCode = code;
      if (mounted) {
        setState(() {
          _visitedTabs = {_currentIndex};
          _sharedBills = const [];
          _sharedBillsLoading = true;
          _sharedTables = const [];
        });
      }
      _startSharedStreams();
    }
  }

  void _startSharedStreams() {
    _sharedSafetyTimer?.cancel();
    _sharedBillsSub?.cancel();
    _sharedTablesSub?.cancel();
    if (_sharedBills.isEmpty && mounted) {
      setState(() => _sharedBillsLoading = true);
    }
    _sharedSafetyTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && _sharedBillsLoading) {
        setState(() => _sharedBillsLoading = false);
      }
    });
    _sharedBillsSub = _fb.myBillsStream().listen((b) {
      _sharedSafetyTimer?.cancel();
      if (mounted) {
        setState(() {
          _sharedBills = b;
          _sharedBillsLoading = false;
        });
      }
    }, onError: (_) {
      if (mounted) setState(() => _sharedBillsLoading = false);
    });
    _sharedTablesSub = _fb.tablesStream().listen((t) {
      if (mounted) setState(() => _sharedTables = t);
    }, onError: (Object e) => debugPrint('Lỗi tải danh sách bàn: $e'));
  }

  Future<void> _refreshSharedData() async {
    _startSharedStreams();
  }

  void _selectTab(int index) {
    setState(() {
      _currentIndex = index;
      _visitedTabs.add(index);
    });
  }

  @override
  void didUpdateWidget(ManagerHubScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab || oldWidget.tabRequest != widget.tabRequest) {
      setState(() {
        _currentIndex = widget.initialTab;
        _visitedTabs.add(_currentIndex);
      });
    }
  }

  Future<void> _loadStores() async {
    try {
      final list = await _fb.getAllStores();
      if (mounted && list.isNotEmpty) {
        setState(() => _stores = list);
      }
    } catch (_) {}
  }

  void _showStoreSwitcherDialog() {
    _loadStores();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(LucideIcons.store, color: context.tc.primary),
            const SizedBox(width: 8),
            Text(
              'Chọn Chi Nhánh',
              style: GoogleFonts.beVietnamPro(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: _stores.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: _stores.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final s = _stores[index];
                    final isCurrent = s.storeCode == _auth.currentStoreCode;
                    return ListTile(
                      leading: Icon(
                        isCurrent ? LucideIcons.circleCheck : LucideIcons.store,
                        color: isCurrent ? context.tc.primary : context.tc.textHint,
                      ),
                      title: Text(
                        s.storeName,
                        style: GoogleFonts.beVietnamPro(
                          fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                          color: isCurrent ? context.tc.primary : context.tc.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        'Mã CH: ${s.storeCode} ${s.address.isNotEmpty ? "• ${s.address}" : ""}',
                        style: GoogleFonts.beVietnamPro(fontSize: 11, color: context.tc.textSecondary),
                      ),
                      onTap: () async {
                        final sName = s.storeName;
                        final sCode = s.storeCode;
                        final sm = ScaffoldMessenger.of(context);
                        Navigator.pop(ctx);
                        if (!isCurrent) {
                          final nav = Navigator.of(context, rootNavigator: true);
                          showDialog(
                            context: context,
                            barrierDismissible: false,
                            builder: (_) => const PopScope(canPop: false, child: Center(child: CircularProgressIndicator())),
                          );
                          String? switchError;
                          try {
                            await _auth.switchStore(sCode);
                          } on AuthException catch (e) {
                            switchError = e.message;
                          } catch (_) {
                            switchError = 'Không chuyển được chi nhánh. Vui lòng thử lại.';
                          }
                          nav.pop();
                          if (switchError != null) {
                            if (mounted) sm.showSnackBar(SnackBar(content: Text(switchError), backgroundColor: Colors.red));
                            return;
                          }
                          if (!mounted) return;
                          // Ở chi nhánh mới không có quyền màn Quản lý (vd chỉ là nhân viên) → về màn bán hàng
                          if (!_auth.canAccessManagerHub) {
                            sm.showSnackBar(SnackBar(
                              content: Text('Đã chuyển sang $sName ($sCode). Bạn không có quyền xem màn Quản lý ở chi nhánh này.'),
                            ));
                            context.go('/tables');
                            return;
                          }
                          sm.showSnackBar(
                            SnackBar(
                              content: Text('Đã chuyển sang chi nhánh: $sName ($sCode)'),
                              backgroundColor: AppColors.success,
                            ),
                          );
                          setState(() {});
                        }
                      },
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _auth,
      builder: (context, _) {
        final currentStore = _auth.currentStoreInfo;
        final storeName = currentStore?.storeName ?? 'POS Trạm';
        final storeCode = _auth.currentStoreCode;
        // Tab "Giám sát" (nhật ký thao tác) chỉ hiện khi có VIEW_AUDIT_LOGS — Quản lý mặc định KHÔNG có.
        final canAudit = _auth.isRootOwner || _auth.can(AppPermissions.viewAuditLogs);
        final tabCount = canAudit ? 5 : 4;
        final tabIndex = _currentIndex >= tabCount ? 0 : _currentIndex;
        _visitedTabs.add(tabIndex);
        final roleName = _auth.isOwner ? 'CHỦ QUÁN' : 'QUẢN LÝ';

        return Scaffold(
          backgroundColor: context.tc.background,
          appBar: AppBar(
            backgroundColor: context.tc.card,
            foregroundColor: context.tc.textPrimary, // nền sáng => icon/chữ tối (tránh trắng trên nền kem)
            elevation: 0.5,
            scrolledUnderElevation: 0,
            automaticallyImplyLeading: false,
            titleSpacing: 16,
            title: InkWell(
              onTap: _auth.canAccessManagerHub ? _showStoreSwitcherDialog : null,
              borderRadius: BorderRadius.circular(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          storeName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.beVietnamPro(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: context.tc.textPrimary,
                          ),
                        ),
                      ),
                      if (_auth.canAccessManagerHub) ...[
                        const SizedBox(width: 4),
                        Icon(LucideIcons.chevronDown, size: 20, color: context.tc.primary),
                      ],
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: _auth.isOwner ? (context.isDarkMode ? context.tc.border : Colors.black) : TramColors.accent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          roleName,
                          style: GoogleFonts.beVietnamPro(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'CH: $storeCode • ${_auth.currentUser?.fullName ?? ""}',
                          style: GoogleFonts.beVietnamPro(fontSize: 10, color: context.tc.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              // Nút chuyển sang chế độ Bán Hàng (Full POS nghiệp vụ nhân viên)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.tc.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                    minimumSize: const Size(0, 32),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    elevation: 0,
                  ),
                  icon: const Icon(LucideIcons.calculator, size: 14),
                  label: Text(
                    'Bán Hàng',
                    style: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                  onPressed: () {
                    context.go('/tables');
                  },
                ),
              ),
              if (MediaQuery.of(context).size.width >= 600)
                IconButton(
                  icon: Icon(LucideIcons.chartColumn, color: context.tc.primary, size: 20),
                  tooltip: 'Trung tâm Báo cáo',
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ReportsHubScreen()),
                    );
                  },
                ),
              IconButton(
                icon: Icon(LucideIcons.refreshCw, color: context.tc.textPrimary, size: 20),
                tooltip: 'Làm mới',
                visualDensity: VisualDensity.compact,
                onPressed: _startSharedStreams,
              ),
              PopupMenuButton<String>(
                icon: Icon(LucideIcons.ellipsisVertical, color: context.tc.textPrimary, size: 20),
                tooltip: 'Tuỳ chọn',
                onSelected: (val) async {
                  if (val == 'REPORTS') {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ReportsHubScreen()),
                    );
                  } else if (val == 'CUSTOMERS') {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const CustomerManagementScreen()),
                    );
                  } else if (val == 'ZONES') {
                    context.push('/zone-management');
                  } else if (val == 'STORE_SETTINGS') {
                    context.push('/store-settings');
                  } else if (val == 'STORE') {
                    _showStoreSwitcherDialog();
                  } else if (val == 'CHAMCONG_LINK') {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ChamCongLinkScreen()),
                    );
                  } else if (val == 'APPROVAL_PIN') {
                    showSetApprovalPinDialog(context);
                  } else if (val == 'PRINTER') {
                    context.push('/printer-settings');
                  } else if (val == 'THEME') {
                    showThemeModeDialog(context);
                  } else if (val == 'ABOUT_APP') {
                    context.push('/about-app');
                  } else if (val == 'DELETE_ACCOUNT') {
                    await DeleteAccountDialog.start(context);
                  } else if (val == 'LOGOUT') {
                    await _auth.logout();
                    if (context.mounted) context.go('/login');
                  }
                },
                itemBuilder: (ctx) => [
                  PopupMenuItem(
                    value: 'PRINTER',
                    child: Row(
                      children: [
                        Icon(LucideIcons.printer, size: 18, color: context.tc.primary),
                        const SizedBox(width: 8),
                        const Text('Cài đặt máy in (LAN & Bluetooth)'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'REPORTS',
                    child: Row(
                      children: [
                        Icon(LucideIcons.chartColumn, size: 18, color: context.tc.primary),
                        const SizedBox(width: 8),
                        const Text('Trung tâm Báo cáo (12 BC)'),
                      ],
                    ),
                  ),
                  if (_auth.can(AppPermissions.viewCustomers) || _auth.can(AppPermissions.viewReports))
                  PopupMenuItem(
                    value: 'CUSTOMERS',
                    child: Row(
                      children: [
                        Icon(LucideIcons.users, size: 18, color: context.tc.primary),
                        const SizedBox(width: 8),
                        const Text('Khách hàng & Tích điểm KMT'),
                      ],
                    ),
                  ),
                  if (_auth.isRootOwner || _auth.can(AppPermissions.manageTables))
                    PopupMenuItem(
                      value: 'ZONES',
                      child: Row(
                        children: [
                          Icon(LucideIcons.map, size: 18, color: context.tc.primary),
                          const SizedBox(width: 8),
                          const Text('Khu vực & bàn'),
                        ],
                      ),
                    ),
                  if (_auth.isRootOwner || _auth.can(AppPermissions.manageStoreSettings))
                    PopupMenuItem(
                      value: 'STORE_SETTINGS',
                      child: Row(
                        children: [
                          Icon(LucideIcons.settings, size: 18, color: context.tc.primary),
                          const SizedBox(width: 8),
                          const Text('Cài đặt cửa hàng'),
                        ],
                      ),
                    ),
                  if (_auth.canAccessManagerHub)
                    PopupMenuItem(
                      value: 'STORE',
                      child: Row(
                        children: [
                          Icon(LucideIcons.store, size: 18, color: context.tc.primary),
                          const SizedBox(width: 8),
                          const Text('Đổi chi nhánh'),
                        ],
                      ),
                    ),
                  // Chỉ Chủ quán / Quản lý được đặt PIN duyệt (máy chủ kiểm tra lại)
                  if (_auth.isOwner || (_auth.isManager && _auth.can(AppPermissions.manageManagerPin)))
                    PopupMenuItem(
                      value: 'APPROVAL_PIN',
                      child: Row(
                        children: [
                          Icon(LucideIcons.keyRound, size: 18, color: context.tc.primary),
                          const SizedBox(width: 8),
                          const Text('PIN duyệt của tôi'),
                        ],
                      ),
                    ),
                  // Chỉ Chủ quán được liên kết cửa hàng với ứng dụng Chấm Công Trạm
                  if (_auth.isOwner || _auth.can(AppPermissions.manageChamcongLink))
                    PopupMenuItem(
                      value: 'CHAMCONG_LINK',
                      child: Row(
                        children: [
                          Icon(LucideIcons.idCard, size: 18, color: context.tc.primary),
                          const SizedBox(width: 8),
                          const Text('Liên kết Chấm Công Trạm'),
                        ],
                      ),
                    ),
                  PopupMenuItem(
                    value: 'THEME',
                    child: Row(
                      children: [
                        Icon(LucideIcons.palette, size: 18, color: context.tc.primary),
                        const SizedBox(width: 8),
                        const Text('Giao diện (Sáng/Tối)'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'ABOUT_APP',
                    child: Row(
                      children: [
                        Icon(LucideIcons.info, size: 18, color: context.tc.primary),
                        const SizedBox(width: 8),
                        const Text('Thông tin ứng dụng'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'DELETE_ACCOUNT',
                    child: Row(
                      children: [
                        Icon(LucideIcons.userX, size: 18, color: context.tc.danger),
                        const SizedBox(width: 8),
                        Text('Xóa tài khoản của tôi', style: TextStyle(color: context.tc.danger)),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'LOGOUT',
                    child: Row(
                      children: [
                        Icon(LucideIcons.logOut, size: 18, color: context.tc.danger),
                        const SizedBox(width: 8),
                        Text('Đăng xuất', style: TextStyle(color: context.tc.danger)),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: IndexedStack(
            key: ValueKey('hub_body_${_auth.currentStoreCode}'),
            index: tabIndex,
            children: [
              _visitedTabs.contains(0)
                  ? OverviewTab(
                      key: ValueKey('overview_${_auth.currentStoreCode}'),
                      onGoToPOS: () => context.go('/tables'),
                      onGoToRevenue: () => _selectTab(1),
                      onGoToAnalytics: () => _selectTab(2),
                      onGoToBills: () => _selectTab(3),
                      onGoToAudit: () => _selectTab(4),
                      sharedBills: _sharedBills,
                      sharedBillsLoading: _sharedBillsLoading,
                      sharedTables: _sharedTables,
                      onRefresh: _refreshSharedData,
                    )
                  : const SizedBox.shrink(),
              _visitedTabs.contains(1)
                  ? RevenueTab(
                      key: ValueKey('revenue_${_auth.currentStoreCode}'),
                      sharedBills: _sharedBills,
                      sharedBillsLoading: _sharedBillsLoading,
                      sharedTables: _sharedTables,
                      onRefresh: _refreshSharedData,
                    )
                  : const SizedBox.shrink(),
              _visitedTabs.contains(2)
                  ? AnalyticsTab(
                      key: ValueKey('analytics_${_auth.currentStoreCode}'),
                      sharedBills: _sharedBills,
                      sharedBillsLoading: _sharedBillsLoading,
                      onRefresh: _refreshSharedData,
                    )
                  : const SizedBox.shrink(),
              _visitedTabs.contains(3)
                  ? BillsTab(
                      key: ValueKey('bills_${_auth.currentStoreCode}'),
                      sharedBills: _sharedBills,
                      sharedBillsLoading: _sharedBillsLoading,
                      sharedTables: _sharedTables,
                      onRefresh: _refreshSharedData,
                    )
                  : const SizedBox.shrink(),
              if (canAudit)
                _visitedTabs.contains(4)
                    ? AuditTab(key: ValueKey('audit_${_auth.currentStoreCode}'))
                    : const SizedBox.shrink(),
            ],
          ),
          bottomNavigationBar: Container(
            decoration: BoxDecoration(
              color: context.tc.card,
              border: Border(top: BorderSide(color: context.tc.borderLight, width: 1)),
              boxShadow: const [
                BoxShadow(color: Color(0x0A000000), blurRadius: 10, offset: Offset(0, -2)),
              ],
            ),
            child: BottomNavigationBar(
              currentIndex: tabIndex,
              onTap: _selectTab,
              type: BottomNavigationBarType.fixed,
              backgroundColor: context.tc.card,
              selectedItemColor: context.tc.primary,
              unselectedItemColor: context.tc.textSecondary,
              selectedLabelStyle: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.bold),
              unselectedLabelStyle: GoogleFonts.beVietnamPro(fontSize: 11, fontWeight: FontWeight.normal),
              elevation: 0,
              items: [
                const BottomNavigationBarItem(
                  icon: Icon(LucideIcons.layoutDashboard),
                  activeIcon: Icon(LucideIcons.layoutDashboard),
                  label: 'Tổng quan',
                ),
                const BottomNavigationBarItem(
                  icon: Icon(LucideIcons.circleDollarSign),
                  activeIcon: Icon(LucideIcons.circleDollarSign),
                  label: 'Doanh thu',
                ),
                const BottomNavigationBarItem(
                  icon: Icon(LucideIcons.chartColumn),
                  activeIcon: Icon(LucideIcons.chartColumn),
                  label: 'Phân tích',
                ),
                const BottomNavigationBarItem(
                  icon: Icon(LucideIcons.receiptText),
                  activeIcon: Icon(LucideIcons.receiptText),
                  label: 'Hóa đơn',
                ),
                if (canAudit)
                const BottomNavigationBarItem(
                  icon: Icon(LucideIcons.shield),
                  activeIcon: Icon(LucideIcons.shield),
                  label: 'Giám sát',
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
