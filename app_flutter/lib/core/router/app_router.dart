// lib/core/router/app_router.dart
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../core/permissions/route_permissions.dart';
import '../../core/services/auth_service.dart';
import '../../data/models/app_models.dart';
import '../../data/models/campaign_models.dart';
import '../../features/auth/login_screen.dart';
import '../../features/tables/table_list_screen.dart';
import '../../features/orders/order_list_screen.dart';
import '../../features/orders/order_cart_screen.dart';
import '../../features/kitchen/kitchen_screen.dart';
import '../../features/history/history_screen.dart';
import '../../features/audit_logs/audit_logs_screen.dart';
import '../../features/permissions/permissions_matrix_screen.dart';
import '../../features/menu_management/menu_management_screen.dart';
import '../../features/category_management/category_management_screen.dart';
import '../../features/zone_management/zone_management_screen.dart';
import '../../features/store_settings/store_settings_screen.dart';
import '../../features/user_management/user_management_screen.dart';
import '../../features/online_orders/online_order_screen.dart';
import '../../features/online_orders/online_order_detail_screen.dart';
import '../../features/qr_code/qr_code_screen.dart';
import '../../features/dashboard/dashboard_screen.dart';
import '../../features/manager/manager_hub_screen.dart';
import '../../features/cash_shift/cash_shifts_screen.dart';
import '../../features/reports/end_of_day_report_screen.dart';
import '../../features/reports/goods_check_screen.dart';
import '../../features/inventory/inventory_screen.dart';
import '../../features/inventory/purchase_receipt_screen.dart';
import '../../features/inventory/stock_card_screen.dart';
import '../../features/promotions/campaign_list_screen.dart';
import '../../features/promotions/campaign_form_screen.dart';
import '../../features/promotions/voucher_management_screen.dart';
import '../../features/reports/inventory_report_screen.dart';
import '../../features/reports/promotion_report_screen.dart';
import '../../features/reports/reports_hub_screen.dart';
import '../../features/reports/kitchen_sla_screen.dart';
import '../../features/printer/printer_settings_screen.dart';
import '../../features/crm/customer_management_screen.dart';
import '../../features/about/about_app_screen.dart';
import '../../features/splash/splash_screen.dart';

class AppRouter {
  static final GoRouter router = GoRouter(
    initialLocation: '/splash',
    redirect: (context, state) {
      final auth = AuthService();
      final isSplash = state.uri.path == '/splash';
      if (isSplash) return null;
      final isLoggingIn = state.uri.path == '/login';
      if (!auth.isLoggedIn && !isLoggingIn) return '/login';
      if (auth.isLoggedIn && isLoggingIn) {
        if (auth.isKitchen) return '/kitchen';
        if (auth.canAccessManagerHub) return '/manager-hub';
        return '/tables';
      }
      // Phân quyền theo màn hình: thiếu quyền → về màn hình chính của vai trò (không cho vào bằng đường dẫn trực tiếp)
      if (auth.isLoggedIn && !isLoggingIn && !auth.isRootOwner && !auth.isOwner) {
        if (!RoutePermissions.allowed(state.uri.path, auth.can)) {
          return auth.isKitchen ? '/kitchen' : '/tables';
        }
      }
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, __) => const SplashScreen()),
      GoRoute(path: '/login', builder: (_, __) => const LoginScreen()),
      GoRoute(
        path: '/manager-hub',
        builder: (_, state) {
          final tabStr = state.uri.queryParameters['tab'];
          final initialTab = int.tryParse(tabStr ?? '0') ?? 0;
          return ManagerHubScreen(initialTab: initialTab, tabRequest: state.uri.queryParameters['r']);
        },
      ),
      GoRoute(path: '/tables', builder: (_, __) => const TableListScreen()),
      GoRoute(
        path: '/order-list',
        builder: (_, state) {
          if (state.extra is Map) {
            final map = state.extra as Map;
            return OrderListScreen(
              table: map['table'] as TableModel,
              isAddingMore: map['isAddingMore'] == true,
            );
          }
          final table = state.extra as TableModel;
          return OrderListScreen(table: table);
        },
      ),
      GoRoute(
        path: '/order-cart',
        builder: (_, state) {
          final extra = state.extra as Map;
          final table = extra['table'] as TableModel;
          return OrderCartScreen(
            key: ValueKey('${table.firebaseKey}_${table.currentBillId ?? ""}'),
            table: table,
            initialProducts: (extra['products'] as List?)?.cast<OrderItemModel>() ?? const [],
            autoOpenCheckout: extra['autoOpenCheckout'] == true,
            returnToParentOnPay: extra['returnToParentOnPay'] == true,
          );
        },
      ),
      GoRoute(path: '/kitchen', builder: (_, __) => const KitchenScreen()),
      GoRoute(path: '/history', builder: (_, __) => const HistoryScreen()),
      GoRoute(path: '/promotions', builder: (_, __) => const CampaignListScreen()),
      GoRoute(path: '/audit-logs', builder: (_, __) => const AuditLogsScreen()),
      GoRoute(path: '/permissions-matrix', builder: (_, __) => const PermissionsMatrixScreen()),
      GoRoute(path: '/menu-management', builder: (_, __) => const MenuManagementScreen()),
      GoRoute(path: '/category-management', builder: (_, state) => CategoryManagementScreen(initialStoreCode: state.extra as String?)),
      GoRoute(path: '/zone-management', builder: (_, __) => const ZoneManagementScreen()),
      GoRoute(path: '/store-settings', builder: (_, __) => const StoreSettingsScreen()),
      GoRoute(path: '/user-management', builder: (_, __) => const UserManagementScreen()),
      GoRoute(path: '/online-orders', builder: (_, __) => const OnlineOrderScreen()),
      GoRoute(
        path: '/online-order-detail',
        builder: (_, state) => OnlineOrderDetailScreen(order: state.extra as OnlineOrderModel),
      ),
      GoRoute(
        path: '/qr-code',
        builder: (_, state) {
          final extra = state.extra as Map;
          return QRCodeScreen(tableName: extra['tableName'], tableZone: extra['tableZone']);
        },
      ),
      GoRoute(path: '/dashboard', builder: (_, __) => const DashboardScreen()),
      GoRoute(path: '/cash-shifts', builder: (_, __) => const CashShiftsScreen()),
      GoRoute(path: '/customers', builder: (_, __) => const CustomerManagementScreen()),
      GoRoute(path: '/end-of-day-report', builder: (_, __) => const EndOfDayReportScreen()),
      GoRoute(path: '/goods-check', builder: (_, __) => const GoodsCheckScreen()),
      GoRoute(
        path: '/inventory',
        builder: (context, state) => const InventoryScreen(),
      ),
      GoRoute(
        path: '/purchase-receipt',
        builder: (context, state) {
          final docId = state.extra as String?;
          return PurchaseReceiptScreen(documentId: docId);
        },
      ),
      GoRoute(
        path: '/stock-card',
        builder: (context, state) {
          final itemId = state.uri.queryParameters['itemId'] ?? '';
          final branchId = state.uri.queryParameters['branchId'] ?? '';
          return StockCardScreen(itemId: itemId, branchId: branchId);
        },
      ),
      GoRoute(
        path: '/campaigns',
        builder: (context, state) => const CampaignListScreen(),
      ),
      GoRoute(
        path: '/campaign-form',
        builder: (context, state) {
          final campaign = state.extra as CampaignModel?;
          return CampaignFormScreen(campaign: campaign);
        },
      ),
      GoRoute(
        path: '/voucher-management',
        builder: (context, state) {
          final campaign = state.extra as CampaignModel;
          return VoucherManagementScreen(campaign: campaign);
        },
      ),
      GoRoute(
        path: '/inventory-report',
        builder: (context, state) => const InventoryReportScreen(),
      ),
      GoRoute(
        path: '/promotion-report',
        builder: (context, state) => const PromotionReportScreen(),
      ),
      GoRoute(
        path: '/printer-settings',
        builder: (context, state) => const PrinterSettingsScreen(),
      ),
      GoRoute(
        path: '/reports-hub',
        builder: (context, state) => const ReportsHubScreen(),
      ),
      GoRoute(
        path: '/kitchen-sla',
        builder: (context, state) => const KitchenSlaScreen(),
      ),
      GoRoute(
        path: '/about-app',
        builder: (context, state) => const AboutAppScreen(),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(child: Text('Không tìm thấy trang: ${state.error}')),
    ),
  );
}
