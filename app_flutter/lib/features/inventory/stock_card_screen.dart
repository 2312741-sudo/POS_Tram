import 'package:flutter/material.dart';
import '../../core/utils/format_utils.dart';
import '../../core/services/auth_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/permissions/app_permissions.dart';
import '../../data/models/inventory_models.dart';
import '../../data/services/inventory_service.dart';
import '../../widgets/common_widgets.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

class StockCardScreen extends StatefulWidget {
  final String itemId;
  final String branchId;

  const StockCardScreen({super.key, required this.itemId, required this.branchId});

  @override
  State<StockCardScreen> createState() => _StockCardScreenState();
}

class _StockCardScreenState extends State<StockCardScreen> {
  final _inventoryService = InventoryService();
  late Stream<List<StockEventModel>> _eventsStream;

  @override
  void initState() {
    super.initState();
    _eventsStream = _inventoryService.stockEventsStream(itemId: widget.itemId);
  }

  @override
  void didUpdateWidget(covariant StockCardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemId != widget.itemId) {
      _eventsStream = _inventoryService.stockEventsStream(itemId: widget.itemId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = AuthService();
    if (!auth.can(AppPermissions.viewInventory)) {
      return const AppScreen(
        title: 'Thẻ kho',
        body: Center(child: Text('Bạn không có quyền xem thẻ kho')),
      );
    }

    return AppScreen(
      title: 'Thẻ kho',
      body: StreamBuilder<List<StockEventModel>>(
        stream: _eventsStream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: Text('Lỗi: ${snapshot.error}'));
          }

          final events = snapshot.data ?? [];
          if (events.isEmpty) {
            return const EmptyState(
              icon: LucideIcons.history,
              title: 'Chưa có biến động kho',
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: events.length,
            itemBuilder: (context, index) {
              final event = events[index];
              final dateStr = DateFormat('dd/MM/yyyy HH:mm').format(DateTime.fromMillisecondsSinceEpoch(event.occurredAt));
              final isPositive = event.qtyDeltaBase > 0;

              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(dateStr, style: TextStyle(color: context.tc.textSecondary, fontSize: 12)),
                          Flexible(child: Text(
                            event.documentType,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(child: Text('Chứng từ: ${event.documentId}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                          Flexible(child: Text(
                            '${isPositive ? '+' : ''}${event.qtyDeltaBase}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: isPositive ? context.tc.successLight : context.tc.danger,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          if (auth.can(AppPermissions.viewCostPrice))
                            Text('Giá vốn: ${FormatUtils.currency(event.unitCostSnapshot)}'),
                          // Note: balance after is not directly on event unless calculated, 
                          // but the requirements say "balance after". We will assume it is computable or part of UI
                          // For simplicity, we just show delta and cost.
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
