// lib/features/online_orders/online_order_screen.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/services/auth_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/format_utils.dart';
import '../../data/models/app_models.dart';
import '../../data/services/firebase_service.dart';
import '../../widgets/common_widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class OnlineOrderScreen extends StatefulWidget {
  const OnlineOrderScreen({super.key});

  @override
  State<OnlineOrderScreen> createState() => _OnlineOrderScreenState();
}

class _OnlineOrderScreenState extends State<OnlineOrderScreen> with SingleTickerProviderStateMixin {
  final _fb = FirebaseService();
  List<OnlineOrderModel> _orders = [];
  late TabController _tabCtrl;
  StreamSubscription<List<OnlineOrderModel>>? _ordersSub;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _ordersSub = _fb.onlineOrdersStream().listen((orders) {
      if (mounted) {
        final hadPending = _orders.where((o) => o.isPending).length;
        setState(() => _orders = orders);
        final hasPending = orders.where((o) => o.isPending).length;
        if (hasPending > hadPending) {
          HapticFeedback.heavyImpact();
        }
      }
    });
  }

  @override
  void dispose() {
    _ordersSub?.cancel();
    _tabCtrl.dispose();
    super.dispose();
  }

  List<OnlineOrderModel> get _pending => _orders.where((o) => o.status == 'PENDING').toList();
  List<OnlineOrderModel> get _confirmed => _orders.where((o) => o.status == 'CONFIRMED').toList();
  List<OnlineOrderModel> get _cancelled => _orders.where((o) => o.status == 'CANCELLED').toList();

  Future<void> _updateStatus(OnlineOrderModel order, String status) async {
    if (order.firebaseKey == null) return;
    await _fb.updateOnlineOrderStatus(order.firebaseKey!, status);
  }

  Future<void> _handleConfirm(OnlineOrderModel order) async {
    final user = AuthService().currentUser;
    if (order.isCallWaiter) {
      await _updateStatus(order, 'CONFIRMED');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: context.tc.success,
            content: Row(
              children: [
                const Icon(LucideIcons.circleCheck, color: Colors.white, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Đã tiếp nhận yêu cầu gọi phục vụ tại bàn ${order.tableName}!',
                    style: GoogleFonts.beVietnamPro(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      return;
    }

    final success = await _fb.confirmOnlineOrderAndAddToTable(
      order,
      staffUsername: user?.username,
      staffFullName: user?.fullName,
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: success ? context.tc.success : context.tc.danger,
          content: Row(
            children: [
              Icon(
                success ? LucideIcons.circleCheck : LucideIcons.circleAlert,
                color: Colors.white,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  success
                      ? 'Đã duyệt đơn và thêm món vào bàn ${order.tableName}!'
                      : 'Lỗi duyệt đơn, vui lòng kiểm tra lại bàn',
                  style: GoogleFonts.beVietnamPro(color: Colors.white, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      );
    }
  }

  Future<void> _handleCancel(OnlineOrderModel order) async {
    await _updateStatus(order, 'CANCELLED');
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: context.tc.danger,
          content: Row(
            children: [
              const Icon(LucideIcons.circleX, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  order.isCallWaiter
                      ? 'Đã hủy yêu cầu gọi phục vụ tại bàn ${order.tableName}'
                      : 'Đã từ chối đơn hàng online tại bàn ${order.tableName}',
                  style: GoogleFonts.beVietnamPro(color: Colors.white, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final pendingCount = _pending.length;
    return Scaffold(
      backgroundColor: context.tc.background,
      appBar: AppBar(
        backgroundColor: context.tc.surface,
        foregroundColor: context.tc.textPrimary, // nền sáng => icon/chữ tối (tránh trắng trên nền kem)
        title: Row(
          children: [
            Text('Đơn hàng online', style: GoogleFonts.beVietnamPro(
              color: context.tc.textPrimary, fontWeight: FontWeight.w700)),
            if (pendingCount > 0) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: context.tc.danger,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text('$pendingCount', style: GoogleFonts.beVietnamPro(
                  color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12)),
              ).animate(onPlay: (c) => c.repeat(reverse: true))
                .scale(begin: const Offset(0.95, 0.95), end: const Offset(1.05, 1.05), duration: 1.seconds),
            ],
          ],
        ),
        bottom: TabBar(
          controller: _tabCtrl,
          tabs: [
            Tab(text: pendingCount > 0 ? 'Chờ ($pendingCount)' : 'Chờ'),
            Tab(text: 'Đã duyệt (${_confirmed.length})'),
            Tab(text: 'Đã hủy (${_cancelled.length})'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildOrderList(_pending, showActions: true),
          _buildOrderList(_confirmed, showActions: false),
          _buildOrderList(_cancelled, showActions: false),
        ],
      ),
    );
  }

  Widget _buildOrderList(List<OnlineOrderModel> orders, {required bool showActions}) {
    if (orders.isEmpty) {
      return const EmptyState(
        icon: LucideIcons.smartphone,
        title: 'Không có đơn nào',
        subtitle: 'Các đơn hàng online sẽ hiển thị ở đây',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: orders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, i) => _OnlineOrderCard(
        order: orders[i],
        showActions: showActions,
        onConfirm: () => _handleConfirm(orders[i]),
        onCancel: () => _handleCancel(orders[i]),
        onTap: () => context.push('/online-order-detail', extra: orders[i]),
      ).animate(delay: (i * 50).ms).fadeIn(duration: 250.ms),
    );
  }
}

class _OnlineOrderCard extends StatelessWidget {
  final OnlineOrderModel order;
  final bool showActions;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;
  final VoidCallback onTap;

  const _OnlineOrderCard({
    required this.order,
    required this.showActions,
    required this.onConfirm,
    required this.onCancel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isCallWaiter = order.isCallWaiter;
    final items = order.items;
    final total = items.fold<int>(0, (s, p) => s + p.itemTotal);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: context.tc.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isCallWaiter ? context.tc.warning.withAlpha(120) : context.tc.border,
            width: isCallWaiter ? 2 : 1,
          ),
          boxShadow: isCallWaiter ? [
            BoxShadow(color: context.tc.warning.withAlpha(50), blurRadius: 12),
          ] : null,
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: isCallWaiter ? context.tc.warningLight : context.tc.primaryLight,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isCallWaiter ? context.tc.warning.withAlpha(90) : context.tc.primary.withAlpha(80),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isCallWaiter ? LucideIcons.megaphone : LucideIcons.utensilsCrossed,
                          color: isCallWaiter ? context.tc.warningInk : context.tc.primary,
                          size: 14,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isCallWaiter ? 'Gọi nhân viên' : 'Đặt món',
                          style: GoogleFonts.beVietnamPro(
                            color: isCallWaiter ? context.tc.warningInk : context.tc.primary,
                            fontWeight: FontWeight.w700, fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'Bàn ${order.tableName}',
                              style: GoogleFonts.beVietnamPro(
                                color: context.tc.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            if (order.tableZone.isNotEmpty)
                              TextSpan(
                                text: ' • ${order.tableZone}',
                                style: GoogleFonts.beVietnamPro(
                                  color: context.tc.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (!isCallWaiter && items.isNotEmpty) ...[
                Text(
                  items.map((p) => '${p.name} x${p.quantity}').join(', '),
                  style: GoogleFonts.beVietnamPro(color: context.tc.textSecondary, fontSize: 12),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(FormatUtils.currency(total), style: GoogleFonts.beVietnamPro(
                  color: context.tc.primary, fontWeight: FontWeight.w700, fontSize: 15)),
              ] else if (isCallWaiter)
                Text('Khách đang chờ nhân viên phục vụ', style: GoogleFonts.beVietnamPro(
                  color: context.tc.textSecondary, fontSize: 13)),
              const SizedBox(height: 4),
              Text(FormatUtils.dateTime(order.timestamp), style: GoogleFonts.beVietnamPro(
                color: context.tc.textHint, fontSize: 11)),
              if (showActions) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: onCancel,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: context.tc.danger,
                          side: BorderSide(color: context.tc.danger),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        child: Text('Từ chối', style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w600)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed: onConfirm,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: context.tc.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        child: Text(
                          isCallWaiter ? 'Tiếp nhận' : 'Xác nhận',
                          style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
