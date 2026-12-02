// lib/widgets/clear_cache_section.dart
// Mục "Xóa bộ nhớ tạm" trong Cài đặt ứng dụng:
// - Chỉ hiển thị cho Chủ quán / Quản lý.
// - Chỉ cho bấm khi đang kết nối mạng (.info/connected).
// - Cảnh báo rõ nên làm sau khi chốt ca và hướng dẫn tắt hẳn app rồi mở lại.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../core/services/auth_service.dart';
import '../core/services/local_cache_reset_service.dart';
import '../core/theme/app_theme.dart';
import '../data/services/firebase_service.dart';

class ClearCacheSection extends StatefulWidget {
  final bool? isOwnerOrManagerOverride;
  final Stream<bool>? connectionStreamOverride;
  final Future<void> Function()? onScheduleOverride;
  final Future<bool> Function()? isScheduledOverride;

  const ClearCacheSection({
    super.key,
    this.isOwnerOrManagerOverride,
    this.connectionStreamOverride,
    this.onScheduleOverride,
    this.isScheduledOverride,
  });

  @override
  State<ClearCacheSection> createState() => _ClearCacheSectionState();
}

class _ClearCacheSectionState extends State<ClearCacheSection> {
  final _auth = AuthService();
  final _fb = FirebaseService();

  StreamSubscription<bool>? _connSub;
  bool _isOnline = false;
  bool _scheduled = false;
  bool _busy = false;

  bool get _canSee => widget.isOwnerOrManagerOverride ?? (_auth.isOwner || _auth.isManager);

  @override
  void initState() {
    super.initState();
    if (_canSee) {
      _subscribeConnection();
      _loadScheduledState();
    }
  }

  @override
  void didUpdateWidget(ClearCacheSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldCanSee = oldWidget.isOwnerOrManagerOverride ?? (_auth.isOwner || _auth.isManager);
    final streamChanged = !identical(oldWidget.connectionStreamOverride, widget.connectionStreamOverride);
    if (_canSee && (!oldCanSee || streamChanged)) {
      _connSub?.cancel();
      _subscribeConnection();
      _loadScheduledState();
    } else if (!_canSee && oldCanSee) {
      _connSub?.cancel();
      _connSub = null;
    }
  }

  void _subscribeConnection() {
    _connSub = (widget.connectionStreamOverride ?? _fb.connectionStream()).listen((online) {
      if (mounted) setState(() => _isOnline = online);
    }, onError: (_) {
      if (mounted) setState(() => _isOnline = false);
    });
  }

  Future<void> _loadScheduledState() async {
    final s = widget.isScheduledOverride != null
        ? await widget.isScheduledOverride!()
        : await LocalCacheResetService.isCacheClearScheduled();
    if (mounted) setState(() => _scheduled = s);
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }

  Future<void> _confirmAndSchedule() async {
    if (!_isOnline || _busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa bộ nhớ tạm ứng dụng?'),
        content: const Text(
          'Khuyến nghị chỉ thực hiện SAU KHI ĐÃ CHỐT CA.\n\n'
          '• Mọi dữ liệu hoặc thao tác lúc mất mạng chưa kịp gửi lên máy chủ sẽ bị mất.\n'
          '• Thông tin đăng nhập và cài đặt máy in (LAN / Bluetooth) được giữ nguyên.\n'
          '• Sau khi xác nhận, hãy tắt hẳn ứng dụng (vuốt đóng khỏi màn hình đa nhiệm) rồi mở lại để hoàn tất xóa bộ nhớ tạm Realtime Database và ảnh đệm.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Hủy'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.tc.warning,
              foregroundColor: Colors.white,
            ),
            child: const Text('Xác nhận xóa bộ nhớ tạm'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || !_isOnline) return;

    setState(() => _busy = true);
    try {
      if (widget.onScheduleOverride != null) {
        await widget.onScheduleOverride!();
      } else {
        await LocalCacheResetService.scheduleCacheClear();
      }
      if (!mounted) return;
      setState(() {
        _scheduled = true;
        _busy = false;
      });
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Đã đánh dấu xóa bộ nhớ tạm'),
          content: const Text(
            'Để hoàn tất dọn bộ nhớ tạm của cơ sở dữ liệu và ảnh đệm:\n\n'
            '1. Tắt hẳn ứng dụng POS Trạm (đóng khỏi màn hình đa nhiệm).\n'
            '2. Mở lại ứng dụng để dữ liệu được nạp mới hoàn toàn.',
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Đã hiểu'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_canSee) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.tc.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.tc.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.databaseBackup, size: 18, color: context.tc.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Bộ nhớ tạm & hiệu năng',
                  style: GoogleFonts.beVietnamPro(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: context.tc.textPrimary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (_isOnline ? context.tc.success : context.tc.danger).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _isOnline ? 'Đang có mạng' : 'Đang mất mạng',
                  style: GoogleFonts.beVietnamPro(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _isOnline ? context.tc.success : context.tc.danger,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Dùng khi app trên máy POS mở chậm sau thời gian dài sử dụng. '
            'Nên thực hiện sau khi chốt ca; thông tin đăng nhập và cài đặt máy in không bị xóa.',
            style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary, height: 1.4),
          ),
          if (_scheduled) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: context.tc.warningLight,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: context.tc.warning.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.rotateCw, size: 16, color: context.tc.warningInk),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Đã đánh dấu xóa bộ nhớ tạm. Hãy tắt hẳn ứng dụng rồi mở lại để hoàn tất.',
                      style: GoogleFonts.beVietnamPro(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: context.tc.warningInk,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _isOnline && !_busy ? _confirmAndSchedule : null,
              icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(LucideIcons.trash2, size: 16),
              label: Text(
                _isOnline ? 'Xóa bộ nhớ tạm' : 'Xóa bộ nhớ tạm (cần có mạng)',
              ),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(64, AppSpacing.minTapTarget),
                foregroundColor: context.tc.warningInk,
                side: BorderSide(
                  color: _isOnline ? context.tc.warning : context.tc.border,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
