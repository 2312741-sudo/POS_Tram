// lib/features/reports/goods_check_screen.dart
//
// Đối chiếu RA / VỀ hàng (vd. trà chanh nhận đầu ca, trả lại cuối ca) — Chủ / Quản lý nhập số, chênh lệch so với số bán
// trên POS hiện ngay khi gõ. Lưu ở stores/{code}/goods_checks (cùng chỗ với web), KHÔNG đụng tồn kho.
import 'dart:async';

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'dart:convert';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/domain/business_day.dart';
import '../../core/domain/goods_check.dart';
import '../../core/reports/report_date_utils.dart';
import '../../core/services/auth_service.dart';
import '../../core/theme/app_theme.dart';
import '../../data/models/app_models.dart';
import '../../data/services/firebase_service.dart';

class GoodsCheckScreen extends StatefulWidget {
  const GoodsCheckScreen({super.key});

  @override
  State<GoodsCheckScreen> createState() => _GoodsCheckScreenState();
}

class _SavedCheck {
  final String id;
  final String businessDate;
  final String? shiftId;
  final String shiftLabel;
  final double totalDiff;
  final int? mismatchCount;
  final int updatedAt;
  final int createdAt;
  final String updatedByName;
  final String note;
  final List<GoodsCheckLine> lines;
  _SavedCheck({
    required this.id,
    required this.businessDate,
    required this.shiftId,
    required this.shiftLabel,
    required this.totalDiff,
    required this.mismatchCount,
    required this.updatedAt,
    required this.createdAt,
    required this.updatedByName,
    required this.note,
    required this.lines,
  });

  static _SavedCheck fromRaw(String id, Map raw) => _SavedCheck(
        id: id,
        businessDate: (raw['businessDate'] ?? '').toString(),
        shiftId: (raw['shiftId']?.toString().isNotEmpty ?? false) ? raw['shiftId'].toString() : null,
        shiftLabel: (raw['shiftLabel'] ?? 'Cả ngày').toString(),
        totalDiff: (raw['totalDiff'] as num?)?.toDouble() ?? 0,
        mismatchCount: (raw['mismatchCount'] as num?)?.toInt(),
        updatedAt: (raw['updatedAt'] as num?)?.toInt() ?? 0,
        createdAt: (raw['createdAt'] as num?)?.toInt() ?? 0,
        updatedByName: (raw['updatedByName'] ?? '').toString(),
        note: (raw['note'] ?? '').toString(),
        lines: goodsLinesFromRaw(raw['lines']),
      );
}

class _GoodsCheckScreenState extends State<GoodsCheckScreen> {
  final _fb = FirebaseService();
  final _auth = AuthService();

  late DateTime _date;
  String _shiftId = '';
  List<CashShiftModel> _dayShifts = const [];
  List<BillModel> _bills = const [];
  Map<int, ProductModel> _products = const {};
  bool _loadingBills = false;
  String? _loadError;

  List<GoodsCheckLine> _lines = [];
  int _linesGen = 0; // đổi khi nạp lại phiếu → ô nhập dựng lại với số mới
  final _noteCtrl = TextEditingController();
  bool _dirty = false;
  bool _saving = false;

  _SavedCheck? _saved;
  List<_SavedCheck> _recent = const [];
  StreamSubscription<DatabaseEvent>? _docSub;
  StreamSubscription<DatabaseEvent>? _recentSub;
  StreamSubscription<DatabaseEvent>? _convSub;
  StreamSubscription<DatabaseEvent>? _itemsSub;
  List<GoodsConversion> _conversions = const [];
  List<GoodsItem> _items = const [];
  int _loadSeq = 0;

  // Lọc danh sách món
  String _rowFilter = '';
  String _catFilter = ''; // '' = tất cả, '__other' = ngoài thực đơn / topping
  bool _onlyEntered = false;

  // Bản nháp lưu tạm trên máy (thoát app / mất mạng không mất số đang gõ)
  SharedPreferences? _prefs;
  Timer? _draftTimer;
  int _draftAt = 0; // >0: đang dùng bản nháp
  String get _draftKey => 'goodsCheckDraft:${_auth.currentStoreCode}:$_checkId';

  void _scheduleDraft() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () {
      final prefs = _prefs;
      if (prefs == null || !_dirty) return;
      final keep = _lines.where((l) => _entered(l) || !_isMenuLine(l));
      prefs.setString(
          _draftKey,
          jsonEncode({
            'at': DateTime.now().millisecondsSinceEpoch,
            'note': _noteCtrl.text,
            'lines': [for (final l in keep) l.toMap()],
          }));
    });
  }

  ({int at, String note, List<GoodsCheckLine> lines})? _readDraft() {
    try {
      final raw = _prefs?.getString(_draftKey);
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final lines = [
        for (final v in (m['lines'] as List? ?? const []))
          if (v is Map)
            GoodsCheckLine(
              productId: '${v['productId'] ?? ''}',
              productName: '${v['productName'] ?? ''}',
              unit: v['unit'] as String?,
              outQty: (v['outQty'] as num?)?.toDouble() ?? 0,
              returnQty: (v['returnQty'] as num?)?.toDouble() ?? 0,
            ),
      ];
      return (at: (m['at'] as num?)?.toInt() ?? 0, note: '${m['note'] ?? ''}', lines: lines);
    } catch (_) {
      return null;
    }
  }

  void _clearDraft() {
    _draftTimer?.cancel();
    _prefs?.remove(_draftKey);
    _draftAt = 0;
  }

  String get _ymd => ReportDateUtils.formatYmd(_date);
  String get _checkId => goodsCheckId(_ymd, _shiftId.isEmpty ? null : _shiftId);
  DatabaseReference get _node => _fb.storeRef.child(kGoodsCheckNode);
  bool get _allowed => _auth.isOwner || _auth.isManager;

  @override
  void initState() {
    super.initState();
    final n = BusinessDay.now();
    _date = DateTime(n.year, n.month, n.day);
    if (!_allowed) return;
    SharedPreferences.getInstance().then((p) {
      _prefs = p;
      if (mounted && !_dirty) _applySaved(_saved);
    }).catchError((_) {});
    _fb.getProductsMap().then((m) {
      if (mounted) {
        setState(() {
          _products = m;
          _lines = _withMenu(_lines);
        });
      }
    }).catchError((_) {});
    _convSub = _fb.storeRef.child(kGoodsConversionNode).onValue.listen((ev) {
      if (mounted) setState(() => _conversions = conversionsFromRaw(ev.snapshot.value));
    }, onError: (_) {});
    _itemsSub = _fb.storeRef.child(kGoodsItemNode).onValue.listen((ev) {
      if (mounted) setState(() => _items = goodsItemsFromRaw(ev.snapshot.value));
    }, onError: (_) {});
    _recentSub = _node.orderByChild('businessDate').limitToLast(30).onValue.listen((ev) {
      final v = ev.snapshot.value;
      final list = <_SavedCheck>[];
      if (v is Map) {
        v.forEach((k, raw) {
          if (raw is Map) list.add(_SavedCheck.fromRaw(k.toString(), raw));
        });
      }
      list.sort((a, b) {
        final c = b.businessDate.compareTo(a.businessDate);
        return c != 0 ? c : b.updatedAt.compareTo(a.updatedAt);
      });
      if (mounted) setState(() => _recent = list);
    }, onError: (_) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadDay();
    });
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _docSub?.cancel();
    _recentSub?.cancel();
    _convSub?.cancel();
    _itemsSub?.cancel();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDay() async {
    final seq = ++_loadSeq;
    _listenDoc();
    setState(() {
      _loadingBills = true;
      _loadError = null;
    });
    try {
      final results = await Future.wait([
        _fb.getCashShiftsInRange(startDate: _date, endDate: _date),
        _fb.getStoreBills(startDate: _date, endDate: _date.add(const Duration(days: 1))),
      ]);
      if (!mounted || seq != _loadSeq) return;
      final shifts = (results[0] as List<CashShiftModel>).where((s) => _bizYmd(s.openedAt) == _ymd).toList()
        ..sort((a, b) => a.openedAt.compareTo(b.openedAt));
      setState(() {
        _dayShifts = shifts;
        _bills = results[1] as List<BillModel>;
        _loadingBills = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loadingBills = false;
        _loadError = 'Không tải được số bán. Kéo xuống hoặc đổi ngày để thử lại.';
      });
    }
  }

  void _listenDoc() {
    _docSub?.cancel();
    final id = _checkId;
    _saved = null;
    _applySaved(null, force: true);
    _docSub = _node.child(id).onValue.listen((ev) {
      final v = ev.snapshot.value;
      final saved = v is Map ? _SavedCheck.fromRaw(id, v) : null;
      if (!mounted || id != _checkId) return;
      setState(() => _saved = saved);
      _applySaved(saved);
    }, onError: (_) {});
  }

  String _productKey(ProductModel p) => '${p.id > 0 ? p.id : p.effectiveId}';

  /// Phiếu luôn liệt kê TOÀN BỘ món trong thực đơn (theo danh mục): chỉ cần nhập Ra / Về; món không nhập thì không lưu.
  List<GoodsCheckLine> _withMenu(List<GoodsCheckLine> base) {
    final ids = base.map((l) => l.productId).where((x) => x.isNotEmpty).toSet();
    final names = base.map((l) => normalizeGoodsName(l.productName)).toSet();
    final extra = _products.values
        .where((p) => !ids.contains(_productKey(p)) && !names.contains(normalizeGoodsName(p.name)))
        .toList()
      ..sort((a, b) {
        final c = a.category.compareTo(b.category);
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    return [
      ...base,
      for (final p in extra) GoodsCheckLine(productId: _productKey(p), productName: p.name, unit: p.unit),
    ];
  }

  bool _isMenuLine(GoodsCheckLine l) => _products.values.any((p) => _productKey(p) == l.productId);

  static bool _entered(GoodsCheckLine l) => l.outQty > 0 || l.returnQty > 0;

  /// Nạp phiếu đã lưu vào màn nhập. Đang gõ dở (máy khác vừa lưu cùng phiếu) → giữ phần đang gõ.
  void _applySaved(_SavedCheck? s, {bool force = false}) {
    if (_dirty && !force) return;
    final draft = force ? null : _readDraft();
    if (draft != null && draft.at > (s?.updatedAt ?? 0)) {
      setState(() {
        _lines = _withMenu(draft.lines);
        _noteCtrl.text = draft.note;
        _dirty = true;
        _draftAt = draft.at;
        _linesGen++;
      });
      return;
    }
    setState(() {
      _draftAt = 0;
      _lines = _withMenu(s == null
          ? []
          : [
              for (final l in s.lines)
                GoodsCheckLine(
                  productId: l.productId,
                  productName: l.productName,
                  unit: l.unit,
                  outQty: l.outQty,
                  returnQty: l.returnQty,
                ),
            ]);
      _noteCtrl.text = s?.note ?? '';
      _dirty = false;
      _linesGen++;
    });
  }

  String _bizYmd(int ms) => ReportDateUtils.formatYmd(ReportDateUtils.toUtc7(BusinessDay.shiftMs(ms)));

  String _hhmm(int? ms) => ms == null || ms <= 0 ? '' : DateFormat('HH:mm').format(ReportDateUtils.toUtc7(ms));

  String _shiftLabel(CashShiftModel s) {
    final who = s.staffFullName.isNotEmpty ? s.staffFullName : s.staffUsername;
    final end = s.closedAt != null ? '–${_hhmm(s.closedAt)}' : ' (đang mở)';
    return '${s.shiftCode.isNotEmpty ? s.shiftCode : 'Ca'} · $who · ${_hhmm(s.openedAt)}$end';
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bỏ thay đổi?'),
        content: const Text('Phiếu đang sửa chưa lưu.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ở lại')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Bỏ thay đổi')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked == null || !mounted) return;
    if (!await _confirmDiscard()) return;
    setState(() {
      _date = DateTime(picked.year, picked.month, picked.day);
      _shiftId = '';
      _dirty = false;
    });
    _loadDay();
  }

  Future<void> _selectShift(String id) async {
    if (id == _shiftId) return;
    if (!await _confirmDiscard()) return;
    setState(() {
      _shiftId = id;
      _dirty = false;
    });
    _listenDoc();
  }

  Future<void> _openSaved(_SavedCheck s) async {
    if (!await _confirmDiscard()) return;
    final d = DateTime.tryParse(s.businessDate);
    if (d == null) return;
    final sameDay = ReportDateUtils.formatYmd(d) == _ymd;
    setState(() {
      _date = DateTime(d.year, d.month, d.day);
      _shiftId = s.shiftId ?? '';
      _dirty = false;
    });
    if (sameDay) {
      _listenDoc();
    } else {
      _loadDay();
    }
  }

  void _addPick(_Pick p) {
    final nm = normalizeGoodsName(p.name);
    if (_lines.any((l) => (p.id.isNotEmpty && l.productId == p.id) || normalizeGoodsName(l.productName) == nm)) return;
    setState(() {
      final item = _items.where((it) => normalizeGoodsName(it.name) == nm).firstOrNull;
      final unit = item != null && item.unit.isNotEmpty ? item.unit : p.unit;
      _lines = [..._lines, GoodsCheckLine(productId: p.id, productName: p.name, unit: unit)];
      _dirty = true;
    });
  }

  void _copyFromLatest() {
    final src = _recent.where((r) => r.id != _checkId && r.lines.isNotEmpty).firstOrNull;
    if (src == null) return;
    setState(() {
      _lines = _withMenu([
        for (final l in src.lines) GoodsCheckLine(productId: l.productId, productName: l.productName, unit: l.unit),
      ]);
      _dirty = true;
      _linesGen++;
    });
  }

  Future<void> _save(GoodsCheckResult result) async {
    if (result.rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nhập số Ra / Về cho ít nhất 1 món trước khi lưu.')),
      );
      return;
    }
    final user = _auth.currentUser;
    setState(() => _saving = true);
    final now = DateTime.now().millisecondsSinceEpoch;
    final shift = _dayShifts.where((s) => s.id == _shiftId).firstOrNull;
    try {
      await _node.child(_checkId).set({
        'businessDate': _ymd,
        'shiftId': _shiftId.isEmpty ? null : _shiftId,
        'shiftLabel': shift != null ? _shiftLabel(shift) : 'Cả ngày',
        'lines': [
          for (final r in result.rows) {...r.line.toMap(unit: r.unit), 'soldQty': r.soldQty, 'diff': r.diff},
        ],
        'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
        'totalDiff': null, // phiếu cũ — không cộng chênh lệch khác đơn vị nữa
        'mismatchCount': result.mismatchCount,
        'updatedAt': now,
        'updatedByUid': user?.uid ?? '',
        'updatedByName': (user?.fullName.isNotEmpty ?? false) ? user!.fullName : (user?.username ?? ''),
        'createdAt': (_saved?.createdAt ?? 0) > 0 ? _saved!.createdAt : now,
      }).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() {
        _dirty = false;
        _saving = false;
        _clearDraft();
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Đã lưu phiếu ra / về hàng')));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không lưu được (mạng chậm hoặc không có quyền): $e')),
      );
    }
  }

  Color _diffColor(num d) => d.abs() < 0.0005 ? context.tc.success : (d > 0 ? context.tc.danger : context.tc.warning);

  @override
  Widget build(BuildContext context) {
    if (!_allowed) {
      return Scaffold(
        appBar: AppBar(title: const Text('Đối chiếu ra / về hàng')),
        body: const Center(child: Text('Chỉ Chủ quán / Quản lý dùng được màn này.')),
      );
    }
    // Cả ngày: chỉ hóa đơn của đúng ngày (đã tải thêm 1 ngày cho ca qua đêm); theo ca: hóa đơn thuộc ca đó
    final sold = _shiftId.isEmpty
        ? soldQtyLookup(_bills.where((b) => _bizYmd(b.reportTimeMs) == _ymd),
            conversions: _conversions, items: _items)
        : soldQtyLookup(_bills, shiftId: _shiftId, shifts: _dayShifts, conversions: _conversions, items: _items);
    final result = evaluateGoodsCheck(_lines, sold);
    // Chỉ món đã nhập Ra / Về mới lưu và tính lệch
    final entered = evaluateGoodsCheck(_lines.where(_entered).toList(), sold);
    if (_dirty) _scheduleDraft();

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (await _confirmDiscard()) {
          _dirty = false;
          nav.pop();
        }
      },
      child: Scaffold(
        backgroundColor: context.tc.background,
        appBar: AppBar(
          title: const Text('Đối chiếu ra / về hàng'),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Cài đặt đối chiếu',
              icon: const Icon(LucideIcons.settings2),
              onSelected: (v) {
                final products = _products.values.toList();
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => v == 'items'
                      ? GoodsItemsScreen(products: products, conversions: _conversions)
                      : GoodsConversionsScreen(products: products, items: _items),
                ));
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'items',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(LucideIcons.scale, size: 18),
                    title: Text('Định lượng hàng / topping (${_items.length})'),
                  ),
                ),
                PopupMenuItem(
                  value: 'conv',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(LucideIcons.shuffle, size: 18),
                    title: Text('Bộ quy đổi món gộp (${_conversions.length})'),
                  ),
                ),
              ],
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _loadDay,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
            children: [
              Text(
                'Nhập số ra đầu ca và số về lại cuối ca — chênh lệch với số bán trên POS hiện ngay. Không ảnh hưởng tồn kho.',
                style: GoogleFonts.beVietnamPro(fontSize: 12, color: context.tc.textSecondary),
              ),
              const SizedBox(height: 12),
              _buildScopeCard(),
              const SizedBox(height: 12),
              _buildAddProduct(),
              if (_lines.isEmpty && _recent.any((r) => r.id != _checkId && r.lines.isNotEmpty)) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _copyFromLatest,
                  icon: const Icon(LucideIcons.copy, size: 16),
                  label: const Text('Lấy danh sách món từ phiếu gần nhất'),
                ),
              ],
              if (_draftAt > 0) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text('Đang dùng bản nháp lưu tạm trên máy lúc ${_hhmm(_draftAt)} (chưa lưu phiếu).',
                          style: TextStyle(fontSize: 12, color: context.tc.warning)),
                    ),
                    TextButton(
                      onPressed: () {
                        _clearDraft();
                        _dirty = false;
                        _applySaved(_saved, force: true);
                      },
                      child: const Text('Bỏ nháp'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              if (_loadError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_loadError!, style: TextStyle(color: context.tc.danger, fontSize: 13)),
                ),
              if (_lines.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text('Thực đơn chi nhánh chưa có món. Gõ tên hàng ở ô trên để thêm.',
                        style: TextStyle(color: context.tc.textSecondary)),
                  ),
                )
              else ...[
                _buildFilterBar(),
                for (var i = 0; i < result.rows.length; i++)
                  if (_rowVisible(_lines[i])) _buildLineCard(i, result.rows[i], sold),
                _buildSummaryCard(entered),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _noteCtrl,
                decoration: const InputDecoration(labelText: 'Ghi chú (không bắt buộc)', border: OutlineInputBorder()),
                onChanged: (_) => setState(() => _dirty = true),
              ),
              const SizedBox(height: 8),
              Text(
                'Món không nhập Ra / Về thì bỏ qua (không lưu, không tính lệch). Đã dùng = Ra − Về. Chênh lệch = Đã dùng − Bán trên POS: Thiếu là ra nhiều hơn số bán (mất, hỏng, bán không '
                'bấm bill); Dư là bán nhiều hơn số đã ra.',
                style: TextStyle(fontSize: 11, color: context.tc.textSecondary),
              ),
              const SizedBox(height: 20),
              _buildRecent(),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _dirty
                        ? 'Có thay đổi chưa lưu'
                        : (_saved != null && _saved!.updatedAt > 0
                            ? 'Đã lưu ${_hhmm(_saved!.updatedAt)} · ${_saved!.updatedByName}'
                            : ''),
                    style: TextStyle(fontSize: 12, color: _dirty ? context.tc.warning : context.tc.textSecondary),
                  ),
                ),
                FilledButton.icon(
                  onPressed: _saving || entered.rows.isEmpty ? null : () => _save(entered),
                  icon: _saving
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(LucideIcons.save, size: 18),
                  label: const Text('Lưu phiếu'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _rowVisible(GoodsCheckLine l) {
    if (_onlyEntered && !_entered(l)) return false;
    final p = _products.values.where((p) => _productKey(p) == l.productId).firstOrNull;
    if (_catFilter == '__other' && p != null) return false;
    if (_catFilter.isNotEmpty && _catFilter != '__other' && p?.category != _catFilter) return false;
    final q = normalizeGoodsName(_rowFilter);
    return q.isEmpty || normalizeGoodsName(l.productName).contains(q);
  }

  Widget _buildFilterBar() {
    final cats = {for (final p in _products.values) if (p.category.isNotEmpty) p.category}.toList()..sort();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(LucideIcons.listFilter, size: 18),
              hintText: 'Lọc món trong phiếu…',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _rowFilter = v),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _catFilter,
                  isExpanded: true,
                  decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Tất cả danh mục')),
                    for (final c in cats) DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis)),
                    const DropdownMenuItem(value: '__other', child: Text('Ngoài thực đơn / topping')),
                  ],
                  onChanged: (v) => setState(() => _catFilter = v ?? ''),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('Đã nhập'),
                selected: _onlyEntered,
                onSelected: (v) => setState(() => _onlyEntered = v),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets padding = const EdgeInsets.all(12)}) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: padding,
        decoration: BoxDecoration(
          color: context.tc.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.tc.borderLight),
        ),
        child: child,
      );

  Widget _buildScopeCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: _pickDate,
            child: Row(
              children: [
                Icon(LucideIcons.calendar, size: 18, color: context.tc.primary),
                const SizedBox(width: 8),
                Text('Ngày ${DateFormat('dd/MM/yyyy').format(_date)}',
                    style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w700, fontSize: 15)),
                const Spacer(),
                if (_loadingBills)
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 4),
                Icon(LucideIcons.chevronDown, size: 18, color: context.tc.textSecondary),
              ],
            ),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('shift_${_ymd}_${_shiftId}_${_dayShifts.length}'),
            initialValue: _dayShifts.any((s) => s.id == _shiftId) ? _shiftId : '',
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Ca', border: OutlineInputBorder(), isDense: true),
            items: [
              const DropdownMenuItem(value: '', child: Text('Cả ngày')),
              for (final s in _dayShifts)
                DropdownMenuItem(value: s.id, child: Text(_shiftLabel(s), overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => _selectShift(v ?? ''),
          ),
        ],
      ),
    );
  }

  /// Gợi ý: hàng quy đổi ngoài thực đơn (vd. Túi chanh tươi) + món trong thực đơn + "Thêm '…'" (hàng tự gõ).
  Widget _buildAddProduct() {
    final takenIds = _lines.map((l) => l.productId).where((x) => x.isNotEmpty).toSet();
    final takenNames = _lines.map((l) => normalizeGoodsName(l.productName)).toSet();
    final base = <_Pick>[];
    final seen = <String>{};
    for (final it in _items) {
      if (seen.add(normalizeGoodsName(it.name))) base.add(_Pick('', it.name, it.unit, 'Định lượng · ${it.unit}'));
    }
    for (final c in _conversions) {
      for (final comp in c.components) {
        final nm = normalizeGoodsName(comp.name);
        if (seen.add(nm)) base.add(_Pick(comp.productId, comp.name, null, 'Hàng quy đổi'));
      }
    }
    final prods = _products.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    for (final p in prods) {
      final nm = normalizeGoodsName(p.name);
      if (seen.add(nm)) base.add(_Pick('${p.id > 0 ? p.id : p.effectiveId}', p.name, p.unit, p.category));
    }
    return Autocomplete<_Pick>(
      key: ValueKey('add_${_linesGen}_${_lines.length}'),
      displayStringForOption: (p) => p.name,
      optionsBuilder: (v) {
        final q = normalizeGoodsName(v.text);
        if (q.isEmpty) return const Iterable<_Pick>.empty();
        final list = base
            .where((p) =>
                normalizeGoodsName(p.name).contains(q) &&
                !(p.id.isNotEmpty && takenIds.contains(p.id)) &&
                !takenNames.contains(normalizeGoodsName(p.name)))
            .take(10)
            .toList();
        final exact = base.any((p) => normalizeGoodsName(p.name) == q) || takenNames.contains(q);
        if (!exact) {
          final typed = v.text.trim().replaceAll(RegExp(r'\s+'), ' ');
          list.add(_Pick('', typed, null, 'hàng ngoài thực đơn', custom: true));
        }
        return list;
      },
      optionsViewBuilder: (context, onSelected, options) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 4,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280, maxWidth: 520),
            child: ListView(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              children: [
                for (final o in options)
                  ListTile(
                    dense: true,
                    leading: const Icon(LucideIcons.plus, size: 16),
                    title: Text(o.custom ? 'Thêm "${o.name}"' : o.name),
                    trailing: Text(o.hint ?? '', style: TextStyle(fontSize: 11, color: context.tc.textSecondary)),
                    onTap: () => onSelected(o),
                  ),
              ],
            ),
          ),
        ),
      ),
      onSelected: _addPick,
      fieldViewBuilder: (context, ctrl, focus, onSubmit) => TextField(
        controller: ctrl,
        focusNode: focus,
        decoration: const InputDecoration(
          prefixIcon: Icon(LucideIcons.search, size: 18),
          hintText: 'Thêm hàng ngoài thực đơn / topping: gõ tên (vd. trân châu)',
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _buildLineCard(int i, GoodsCheckRow r, SoldLookup sold) {
    final sources = soldSourcesFor(r.line, sold);
    final l = _lines[i];
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: l.productName),
                    if (r.unit.isNotEmpty)
                      TextSpan(
                        text: '  theo ${r.unit}',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w400, color: context.tc.textSecondary),
                      ),
                  ]),
                  style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w700, fontSize: 15),
                ),
              ),
              if (_entered(l))
                Text(goodsDiffLabel(r.diff, r.unit),
                    style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w800, color: _diffColor(r.diff)))
              else
                Text('—', style: TextStyle(color: context.tc.textSecondary)),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: _isMenuLine(l) ? 'Xóa số đã nhập' : 'Bỏ món',
                icon: Icon(LucideIcons.trash2, size: 18, color: context.tc.textSecondary),
                onPressed: () => setState(() {
                  // Món thực đơn: chỉ xóa số; hàng ngoài thực đơn: bỏ dòng
                  if (_isMenuLine(l)) {
                    l.outQty = 0;
                    l.returnQty = 0;
                  } else {
                    _lines = [..._lines]..removeAt(i);
                  }
                  _dirty = true;
                  _linesGen++;
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: GoodsQtyField(
                  key: ValueKey('out_${_linesGen}_${l.productId}_$i'),
                  label: r.unit.isEmpty ? 'Ra (đầu ca)' : 'Ra (${r.unit})',
                  initial: l.outQty,
                  onChanged: (v) => setState(() {
                    l.outQty = v;
                    _dirty = true;
                  }),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: GoodsQtyField(
                  key: ValueKey('ret_${_linesGen}_${l.productId}_$i'),
                  label: r.unit.isEmpty ? 'Về (trả lại)' : 'Về (${r.unit})',
                  initial: l.returnQty,
                  onChanged: (v) => setState(() {
                    l.returnQty = v;
                    _dirty = true;
                  }),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _metric('Đã dùng', fmtGoodsQty(r.usedQty)),
              _metric('Bán trên POS', fmtGoodsQty(r.soldQty)),
              _metric('Chênh lệch', _entered(l) ? goodsDiffLabel(r.diff, r.unit) : '—',
                  color: _entered(l) ? _diffColor(r.diff) : null),
            ],
          ),
          if (sources.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Bán gồm ${sources.map((x) => x.label).join(' + ')}',
                style: TextStyle(fontSize: 11, color: context.tc.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value, {Color? color}) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: context.tc.textSecondary)),
            Text(value,
                style: GoogleFonts.beVietnamPro(
                    fontWeight: FontWeight.w700, fontSize: 14, color: color ?? context.tc.textPrimary)),
          ],
        ),
      );

  Widget _buildSummaryCard(GoodsCheckResult r) => _card(
        child: Row(
          children: [
            _metric('Món đã nhập', '${r.rows.length}'),
            _metric('Kết quả', r.rows.isEmpty ? '—' : goodsCheckSummaryLabel(r.mismatchCount),
                color: r.rows.isEmpty ? null : (r.mismatchCount == 0 ? context.tc.success : context.tc.danger)),
          ],
        ),
      );

  Widget _buildRecent() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.history, size: 16, color: context.tc.textSecondary),
            const SizedBox(width: 6),
            Text('Phiếu gần đây', style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: 6),
        if (_recent.isEmpty)
          Text('Chưa có phiếu nào.', style: TextStyle(color: context.tc.textSecondary, fontSize: 13))
        else
          for (final s in _recent)
            _card(
              padding: EdgeInsets.zero,
              child: ListTile(
                dense: true,
                selected: s.id == _checkId,
                title: Text(s.businessDate.split('-').reversed.join('/'),
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${s.shiftLabel} · ${s.lines.length} món', maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Text(goodsCheckSummaryLabel(s.mismatchCount, s.totalDiff),
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: s.mismatchCount == null
                            ? _diffColor(s.totalDiff)
                            : (s.mismatchCount == 0 ? context.tc.success : context.tc.danger))),
                onTap: () => _openSaved(s),
              ),
            ),
      ],
    );
  }
}

/// Ô nhập số: được số lẻ (2,5) và phép tính (2,5+1,2 · 3x0,5 · 10-2 · 12:4). Đang gõ thì hiện hàng nút + − × ÷
/// (bàn phím số trên điện thoại không có) và "= kết quả"; rời ô thì thay phép tính bằng số cuối.
class GoodsQtyField extends StatefulWidget {
  final String label;
  final double initial;
  final ValueChanged<double> onChanged;
  @visibleForTesting
  const GoodsQtyField({super.key, required this.label, required this.initial, required this.onChanged});

  @override
  State<GoodsQtyField> createState() => _GoodsQtyFieldState();
}

class _GoodsQtyFieldState extends State<GoodsQtyField> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial > 0 ? fmtGoodsQty(widget.initial) : '');
  final FocusNode _focus = FocusNode();

  static const _ops = [('+', '+'), ('−', '-'), ('×', 'x'), ('÷', ':'), ('(', '('), (')', ')')];

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!_focus.hasFocus) _commit();
    if (mounted) setState(() {});
  }

  /// Rời ô: phép tính đúng → thay bằng số cuối
  void _commit() {
    if (!isGoodsQtyExpr(_c.text)) return;
    final v = evalGoodsQtyExpr(_c.text);
    if (v == null) return;
    final n = v < 0 ? 0.0 : v;
    _c.text = n > 0 ? fmtGoodsQty(n) : '';
    widget.onChanged(n);
  }

  void _changed(String v) {
    setState(() {});
    widget.onChanged(parseGoodsQtyInput(v));
  }

  void _insert(String op) {
    final t = _c.text;
    final sel = _c.selection;
    final start = sel.isValid ? sel.start : t.length;
    final end = sel.isValid ? sel.end : t.length;
    final nt = t.replaceRange(start, end, op);
    _c.value = TextEditingValue(text: nt, selection: TextSelection.collapsed(offset: start + op.length));
    _changed(nt);
  }

  @override
  Widget build(BuildContext context) {
    final isExpr = isGoodsQtyExpr(_c.text);
    final res = isExpr ? evalGoodsQtyExpr(_c.text) : null;
    final bad = isExpr && res == null;
    return TextFieldTapRegion(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _c,
            focusNode: _focus,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.,+\-−*xX×·/:÷() ]')),
              LengthLimitingTextInputFormatter(40),
            ],
            textAlign: TextAlign.right,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: widget.label,
              hintText: '0',
              border: const OutlineInputBorder(),
              isDense: true,
              helperText: !isExpr || bad ? null : (res! < 0 ? '= ${fmtGoodsQty(res)} (âm → 0)' : '= ${fmtGoodsQty(res)}'),
              errorText: bad ? 'Phép tính chưa đúng' : null,
            ),
            onChanged: _changed,
            onSubmitted: (_) => _focus.unfocus(),
          ),
          if (_focus.hasFocus)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  for (final o in _ops)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: Material(
                          color: context.tc.background,
                          borderRadius: BorderRadius.circular(6),
                          child: InkWell(
                            canRequestFocus: false,
                            borderRadius: BorderRadius.circular(6),
                            onTap: () => _insert(o.$2),
                            child: SizedBox(
                              height: 30,
                              child: Center(
                                child: Text(o.$1,
                                    style: TextStyle(fontWeight: FontWeight.w700, color: context.tc.primary)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Pick {
  final String id;
  final String name;
  final String? unit;
  final String? hint;
  final bool custom;
  const _Pick(this.id, this.name, this.unit, this.hint, {this.custom = false});
}

/// Bộ quy đổi món gộp: bán 1 món = N × hàng theo dõi (vd. Chanh 1L3 = 2 Túi chanh tươi; Trà sữa = 20 g Trân châu).
/// Lưu stores/{code}/goods_conversions (cùng chỗ với web). Đối chiếu ra / về nhân số bán sang từng thành phần.
class GoodsConversionsScreen extends StatefulWidget {
  final List<ProductModel> products;
  final List<GoodsItem> items;
  const GoodsConversionsScreen({super.key, required this.products, this.items = const []});

  @override
  State<GoodsConversionsScreen> createState() => _GoodsConversionsScreenState();
}

class _GoodsConversionsScreenState extends State<GoodsConversionsScreen> {
  final _fb = FirebaseService();
  StreamSubscription<DatabaseEvent>? _sub;
  List<GoodsConversion> _list = const [];
  bool _loaded = false;

  DatabaseReference get _node => _fb.storeRef.child(kGoodsConversionNode);

  @override
  void initState() {
    super.initState();
    _sub = _node.onValue.listen((ev) {
      if (!mounted) return;
      setState(() {
        _list = conversionsFromRaw(ev.snapshot.value)
          ..sort((a, b) => a.productName.toLowerCase().compareTo(b.productName.toLowerCase()));
        _loaded = true;
      });
    }, onError: (_) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _delete(GoodsConversion c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa quy đổi?'),
        content: Text('Xóa bộ quy đổi của "${c.productName}".'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Xóa')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _node.child(conversionKey(c.productId, c.productName)).remove().timeout(const Duration(seconds: 15));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Không xóa được: $e')));
      }
    }
  }

  Future<void> _edit([GoodsConversion? c]) async {
    final suggestions = <String>{
      for (final x in _list)
        for (final comp in x.components) comp.name,
      for (final p in widget.products) p.name,
      for (final it in widget.items) it.name,
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ConversionEditor(
        initial: c,
        products: widget.products,
        suggestions: suggestions,
        items: widget.items,
        node: _node,
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Đã lưu bộ quy đổi')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.tc.background,
      appBar: AppBar(title: const Text('Bộ quy đổi món gộp')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(LucideIcons.plus),
        label: const Text('Thêm quy đổi'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          Text(
            'Món bán là gộp của hàng ra / về, vd. bán 1 Chanh 1L3 = 2 Túi chanh tươi; hoặc trà có sẵn topping, vd. 1 Trà sữa '
            'trân châu = 20 g Trân châu (hoặc 1 phần). Khi đối chiếu, số bán được nhân sang từng thành phần; món gộp vẫn được '
            'tính cho chính nó nếu có dòng đối chiếu riêng.',
            style: TextStyle(fontSize: 12, color: context.tc.textSecondary),
          ),
          const SizedBox(height: 12),
          if (!_loaded)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else if (_list.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text('Chưa có quy đổi nào.', style: TextStyle(color: context.tc.textSecondary))),
            )
          else
            for (final c in _list)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text('1 ${c.productName}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('= ${c.components.map((x) => '${_compQtyLabel(x.qty, x.unit)} ${x.name}').join(' + ')}'),
                  onTap: () => _edit(c),
                  trailing: IconButton(
                    tooltip: 'Xóa',
                    icon: Icon(LucideIcons.trash2, size: 18, color: context.tc.textSecondary),
                    onPressed: () => _delete(c),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

String _compQtyLabel(double qty, String unit) => unit.isEmpty ? fmtGoodsQty(qty) : '${fmtGoodsQty(qty)} $unit';

/// Đơn vị thành phần: trống = phần / cái (theo định lượng của hàng); g / kg / ml / l = lượng cụ thể
const List<(String, String)> _kCompUnits = [('', 'phần'), ('g', 'g'), ('kg', 'kg'), ('ml', 'ml'), ('l', 'l')];

class _CompDraft {
  final TextEditingController qty;
  final TextEditingController name;
  final FocusNode nameFocus = FocusNode();
  String unit;
  _CompDraft(String q, String n, [this.unit = ''])
      : qty = TextEditingController(text: q),
        name = TextEditingController(text: n);
  void dispose() {
    qty.dispose();
    name.dispose();
    nameFocus.dispose();
  }
}

class _ConversionEditor extends StatefulWidget {
  final GoodsConversion? initial;
  final List<ProductModel> products;
  final List<String> suggestions;
  final List<GoodsItem> items;
  final DatabaseReference node;
  const _ConversionEditor({
    required this.initial,
    required this.products,
    required this.suggestions,
    required this.node,
    this.items = const [],
  });

  @override
  State<_ConversionEditor> createState() => _ConversionEditorState();
}

class _ConversionEditorState extends State<_ConversionEditor> {
  late final TextEditingController _product = TextEditingController(text: widget.initial?.productName ?? '');
  final FocusNode _productFocus = FocusNode();
  late final List<_CompDraft> _comps = widget.initial == null
      ? [_CompDraft('', '')]
      : [
          for (final c in widget.initial!.components)
            _CompDraft(fmtGoodsQty(c.qty), c.name, _kCompUnits.any((u) => u.$1 == c.unit) ? c.unit : ''),
        ];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _product.dispose();
    _productFocus.dispose();
    for (final c in _comps) {
      c.dispose();
    }
    super.dispose();
  }

  ProductModel? _menu(String name) {
    final n = normalizeGoodsName(name);
    for (final p in widget.products) {
      if (normalizeGoodsName(p.name) == n) return p;
    }
    return null;
  }

  String _idOf(ProductModel p) => '${p.id > 0 ? p.id : p.effectiveId}';

  Future<void> _save() async {
    final prod = _menu(_product.text);
    if (prod == null) {
      setState(() => _error = 'Chọn món bán có trong thực đơn (gõ đúng tên món).');
      return;
    }
    final comps = <GoodsConversionComponent>[];
    for (final c in _comps) {
      final name = c.name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      final q = parseGoodsFactor(c.qty.text);
      if (name.isEmpty || q <= 0) continue;
      final m = _menu(name);
      comps.add(GoodsConversionComponent(name: name, productId: m == null ? '' : _idOf(m), qty: q, unit: c.unit));
    }
    if (comps.isEmpty) {
      setState(() => _error = 'Thêm ít nhất 1 thành phần có số lượng > 0.');
      return;
    }
    if (comps.any((c) => normalizeGoodsName(c.name) == normalizeGoodsName(prod.name))) {
      setState(() => _error = 'Thành phần không được trùng chính món bán.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    try {
      final key = conversionKey(_idOf(prod), prod.name);
      final old = widget.initial == null ? null : conversionKey(widget.initial!.productId, widget.initial!.productName);
      if (old != null && old != key) await widget.node.child(old).remove().timeout(const Duration(seconds: 15));
      await widget.node.child(key).set({
        'productId': _idOf(prod),
        'productName': prod.name,
        'components': [for (final c in comps) c.toMap()],
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }).timeout(const Duration(seconds: 15));
      nav.pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Không lưu được (mạng chậm hoặc không có quyền): $e';
        });
      }
    }
  }

  Widget _suggestField(
      TextEditingController ctrl, FocusNode focusNode, List<String> options, String label, String hint) {
    return RawAutocomplete<String>(
      textEditingController: ctrl,
      focusNode: focusNode,
      optionsBuilder: (v) {
        final q = normalizeGoodsName(v.text);
        if (q.isEmpty) return const Iterable<String>.empty();
        return options.where((o) => normalizeGoodsName(o).contains(q) && normalizeGoodsName(o) != q).take(8);
      },
      fieldViewBuilder: (context, c, focus, _) => TextField(
        controller: c,
        focusNode: focus,
        decoration:
            InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder(), isDense: true),
      ),
      optionsViewBuilder: (context, onSelected, opts) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 4,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240, maxWidth: 420),
            child: ListView(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              children: [for (final o in opts) ListTile(dense: true, title: Text(o), onTap: () => onSelected(o))],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final productNames = widget.products.map((p) => p.name).toSet().toList()..sort();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.initial == null ? 'Thêm quy đổi' : 'Sửa quy đổi',
                  style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 12),
              _suggestField(_product, _productFocus, productNames, 'Món bán (trong thực đơn)', 'vd. Chanh 1L3'),
              const SizedBox(height: 12),
              Text('Bằng', style: TextStyle(color: context.tc.textSecondary)),
              const SizedBox(height: 6),
              for (var i = 0; i < _comps.length; i++)
                Padding(
                  key: ObjectKey(_comps[i]),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 68,
                        child: TextField(
                          controller: _comps[i].qty,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          textAlign: TextAlign.right,
                          decoration:
                              const InputDecoration(labelText: 'SL', border: OutlineInputBorder(), isDense: true),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 78,
                        child: DropdownButtonFormField<String>(
                          initialValue: _comps[i].unit,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Đơn vị',
                            border: OutlineInputBorder(),
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                          ),
                          items: [for (final u in _kCompUnits) DropdownMenuItem(value: u.$1, child: Text(u.$2))],
                          onChanged: (v) => setState(() => _comps[i].unit = v ?? ''),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _suggestField(_comps[i].name, _comps[i].nameFocus, widget.suggestions, 'Hàng theo dõi',
                            'vd. Túi chanh tươi / Trân châu'),
                      ),
                      if (_comps.length > 1)
                        IconButton(
                          icon: const Icon(LucideIcons.trash2, size: 18),
                          onPressed: () {
                            final removed = _comps[i];
                            setState(() => _comps.removeAt(i));
                            // Bỏ ô sau khi khung hình đã gỡ TextField (dùng controller đã hủy sẽ lỗi)
                            WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
                          },
                        ),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _comps.add(_CompDraft('', ''))),
                  icon: const Icon(LucideIcons.plus, size: 16),
                  label: const Text('Thêm thành phần'),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: TextStyle(color: context.tc.danger, fontSize: 13)),
                ),
              FilledButton.icon(
                onPressed: _busy ? null : _save,
                icon: _busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(LucideIcons.save, size: 18),
                label: const Text('Lưu quy đổi'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Định lượng hàng ra / về (topping, nguyên liệu): ra / về theo [unit] (vd. kg), 1 phần bán = [portionQty] [portionUnit]
/// (vd. 35 g). Lưu stores/{code}/goods_items (cùng chỗ với web).
class GoodsItemsScreen extends StatefulWidget {
  final List<ProductModel> products;
  final List<GoodsConversion> conversions;
  const GoodsItemsScreen({super.key, required this.products, this.conversions = const []});

  @override
  State<GoodsItemsScreen> createState() => _GoodsItemsScreenState();
}

class _GoodsItemsScreenState extends State<GoodsItemsScreen> {
  final _fb = FirebaseService();
  StreamSubscription<DatabaseEvent>? _sub;
  List<GoodsItem> _list = const [];
  bool _loaded = false;

  DatabaseReference get _node => _fb.storeRef.child(kGoodsItemNode);

  @override
  void initState() {
    super.initState();
    _sub = _node.onValue.listen((ev) {
      if (!mounted) return;
      setState(() {
        _list = goodsItemsFromRaw(ev.snapshot.value)..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        _loaded = true;
      });
    }, onError: (_) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _delete(GoodsItem it) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xóa định lượng?'),
        content: Text('Xóa định lượng của "${it.name}".'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Xóa')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _node.child(goodsItemKey(it.name)).remove().timeout(const Duration(seconds: 15));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Không xóa được: $e')));
      }
    }
  }

  Future<void> _edit([GoodsItem? it]) async {
    final suggestions = <String>{
      for (final c in widget.conversions)
        for (final comp in c.components) comp.name,
      for (final p in widget.products) p.name,
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _GoodsItemEditor(initial: it, suggestions: suggestions, node: _node, products: widget.products),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Đã lưu định lượng')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.tc.background,
      appBar: AppBar(title: const Text('Định lượng hàng / topping')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(LucideIcons.plus),
        label: const Text('Thêm định lượng'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          Text(
            'Hàng ra / về theo cân, vd. Trân châu ra / về theo kg, 1 phần = 35 g. Mỗi phần topping khách chọn thêm và mỗi '
            'phần có sẵn trong trà (khai ở Bộ quy đổi) được đổi ra kg để so với số cân ra − về.',
            style: TextStyle(fontSize: 12, color: context.tc.textSecondary),
          ),
          const SizedBox(height: 12),
          if (!_loaded)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else if (_list.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text('Chưa có định lượng nào.', style: TextStyle(color: context.tc.textSecondary))),
            )
          else
            for (final it in _list)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text(it.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(goodsItemLabel(it)),
                  onTap: () => _edit(it),
                  trailing: IconButton(
                    tooltip: 'Xóa',
                    icon: Icon(LucideIcons.trash2, size: 18, color: context.tc.textSecondary),
                    onPressed: () => _delete(it),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

const List<String> _kItemUnits = ['kg', 'g', 'l', 'ml', 'túi', 'phần', 'hộp', 'chai', 'cái'];

class _GoodsItemEditor extends StatefulWidget {
  final GoodsItem? initial;
  final List<String> suggestions;
  final DatabaseReference node;
  final List<ProductModel> products;
  const _GoodsItemEditor({required this.initial, required this.suggestions, required this.node, this.products = const []});

  @override
  State<_GoodsItemEditor> createState() => _GoodsItemEditorState();
}

class _GoodsItemEditorState extends State<_GoodsItemEditor> {
  late final TextEditingController _name = TextEditingController(text: widget.initial?.name ?? '');
  final FocusNode _nameFocus = FocusNode();
  late final TextEditingController _portion =
      TextEditingController(text: widget.initial == null ? '' : fmtGoodsQty(widget.initial!.portionQty));
  late String _unit = widget.initial?.unit.isNotEmpty == true ? widget.initial!.unit : 'kg';
  late String _portionUnit = widget.initial?.portionUnit.isNotEmpty == true ? widget.initial!.portionUnit : 'g';
  late final TextEditingController _inDrink = TextEditingController(
      text: (widget.initial?.inDrinkQty ?? 0) > 0 ? fmtGoodsQty(widget.initial!.inDrinkQty) : '');
  // Món có sẵn topping này: (mã, tên, ô gram riêng)
  late final List<({String id, String name, TextEditingController qty})> _prods = [
    for (final p in widget.initial?.inDrinkProducts ?? const <InDrinkProduct>[])
      (id: p.productId, name: p.name, qty: TextEditingController(text: p.qty > 0 ? fmtGoodsQty(p.qty) : '')),
  ];

  String _pid(ProductModel p) => '${p.id > 0 ? p.id : p.effectiveId}';

  Future<void> _pickProducts() async {
    final picked = {for (final p in _prods) p.id};
    final all = [...widget.products]..sort((a, b) {
        final c = a.category.compareTo(b.category);
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) {
        final sel = {...picked};
        var q = '';
        return StatefulBuilder(
          builder: (ctx, setD) {
            final shown = all.where((p) => q.isEmpty || normalizeGoodsName(p.name).contains(q)).toList();
            return AlertDialog(
              title: const Text('Món có sẵn topping này'),
              content: SizedBox(
                width: double.maxFinite,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                          prefixIcon: Icon(LucideIcons.search, size: 18), hintText: 'Tìm món', isDense: true),
                      onChanged: (v) => setD(() => q = normalizeGoodsName(v)),
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final p in shown)
                            CheckboxListTile(
                              dense: true,
                              value: sel.contains(_pid(p)),
                              title: Text(p.name),
                              subtitle: Text(p.category, style: const TextStyle(fontSize: 11)),
                              onChanged: (v) => setD(() => v == true ? sel.add(_pid(p)) : sel.remove(_pid(p))),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Hủy')),
                FilledButton(onPressed: () => Navigator.pop(ctx, sel), child: Text('Chọn (${sel.length})')),
              ],
            );
          },
        );
      },
    );
    if (result == null || !mounted) return;
    setState(() {
      for (final p in _prods.where((p) => !result.contains(p.id)).toList()) {
        p.qty.dispose();
        _prods.remove(p);
      }
      for (final p in all) {
        final id = _pid(p);
        if (result.contains(id) && !_prods.any((x) => x.id == id)) {
          _prods.add((id: id, name: p.name, qty: TextEditingController()));
        }
      }
    });
  }
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    _portion.dispose();
    _inDrink.dispose();
    for (final p in _prods) {
      p.qty.dispose();
    }
    super.dispose();
  }

  List<String> _unitsWith(String cur) => [..._kItemUnits, if (cur.isNotEmpty && !_kItemUnits.contains(cur)) cur];

  Future<void> _save() async {
    final name = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) {
      setState(() => _error = 'Nhập tên hàng, vd. Trân châu.');
      return;
    }
    final uc = goodsUnitInfo(_unit).cat;
    final pc = goodsUnitInfo(_portionUnit).cat;
    if (uc != GoodsUnitCat.count && pc != uc) {
      setState(() => _error = 'Ra / về theo $_unit thì 1 phần phải ghi theo '
          '${uc == GoodsUnitCat.mass ? 'g / kg' : 'ml / l'}.');
      return;
    }
    if (uc == GoodsUnitCat.count && pc != GoodsUnitCat.count) {
      setState(() => _error = 'Đơn vị 1 phần ($_portionUnit) không đổi được sang $_unit.');
      return;
    }
    final pq = parseGoodsQtyInput(_portion.text);
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    try {
      final key = goodsItemKey(name);
      final old = widget.initial == null ? null : goodsItemKey(widget.initial!.name);
      if (old != null && old != key) await widget.node.child(old).remove().timeout(const Duration(seconds: 15));
      await widget.node.child(key).set({
        ...GoodsItem(
          name: name,
          unit: _unit,
          portionQty: pq > 0 ? pq : 1,
          portionUnit: _portionUnit,
          inDrinkQty: parseGoodsQtyInput(_inDrink.text) > 0 ? parseGoodsQtyInput(_inDrink.text) : 0,
          inDrinkProducts: [
            for (final p in _prods)
              InDrinkProduct(
                productId: p.id,
                name: p.name,
                qty: parseGoodsQtyInput(p.qty.text) > 0 ? parseGoodsQtyInput(p.qty.text) : 0,
              ),
          ],
        ).toMap(),
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }).timeout(const Duration(seconds: 15));
      nav.pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Không lưu được (mạng chậm hoặc không có quyền): $e';
        });
      }
    }
  }

  Widget _unitDropdown(String label, String value, ValueChanged<String> onChanged) => DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
        items: [for (final u in _unitsWith(value)) DropdownMenuItem(value: u, child: Text(u))],
        onChanged: (v) => onChanged(v ?? value),
      );

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.initial == null ? 'Thêm định lượng' : 'Sửa định lượng',
                  style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 12),
              RawAutocomplete<String>(
                textEditingController: _name,
                focusNode: _nameFocus,
                optionsBuilder: (v) {
                  final q = normalizeGoodsName(v.text);
                  if (q.isEmpty) return const Iterable<String>.empty();
                  return widget.suggestions
                      .where((o) => normalizeGoodsName(o).contains(q) && normalizeGoodsName(o) != q)
                      .take(8);
                },
                fieldViewBuilder: (context, c, focus, _) => TextField(
                  controller: c,
                  focusNode: focus,
                  decoration: const InputDecoration(
                    labelText: 'Tên hàng (đúng tên topping / món trên POS)',
                    hintText: 'vd. Trân châu',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                optionsViewBuilder: (context, onSelected, opts) => Align(
                  alignment: Alignment.topLeft,
                  child: Material(
                    elevation: 4,
                    borderRadius: BorderRadius.circular(8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240, maxWidth: 420),
                      child: ListView(
                        padding: EdgeInsets.zero,
                        shrinkWrap: true,
                        children: [
                          for (final o in opts) ListTile(dense: true, title: Text(o), onTap: () => onSelected(o)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _unitDropdown('Ra / về theo', _unit, (v) => setState(() => _unit = v)),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _portion,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,+\-−*xX×·/:÷() ]'))],
                      textAlign: TextAlign.right,
                      decoration: const InputDecoration(
                          labelText: '1 phần =', hintText: '35', border: OutlineInputBorder(), isDense: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: _unitDropdown('Đơn vị phần', _portionUnit, (v) => setState(() => _portionUnit = v))),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _inDrink,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,+\-−*xX×·/:÷() ]'))],
                textAlign: TextAlign.right,
                decoration: InputDecoration(
                  labelText: 'Có sẵn trong trà = ($_portionUnit)',
                  hintText: 'để trống = bằng 1 phần',
                  helperText: 'Lượng mặc định có sẵn trong 1 ly, vd. 20',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text('Món có sẵn topping này (${_prods.length})',
                        style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w600)),
                  ),
                  TextButton.icon(
                    onPressed: _pickProducts,
                    icon: const Icon(LucideIcons.listChecks, size: 16),
                    label: const Text('Chọn món'),
                  ),
                ],
              ),
              for (final p in _prods)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(child: Text(p.name)),
                      SizedBox(
                        width: 90,
                        child: TextField(
                          controller: p.qty,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          textAlign: TextAlign.right,
                          decoration: InputDecoration(
                            hintText: _inDrink.text.trim().isNotEmpty
                                ? _inDrink.text.trim()
                                : (_portion.text.trim().isNotEmpty ? _portion.text.trim() : 'mặc định'),
                            suffixText: _portionUnit,
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Bỏ món',
                        icon: const Icon(LucideIcons.x, size: 16),
                        onPressed: () => setState(() {
                          p.qty.dispose();
                          _prods.remove(p);
                        }),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: TextStyle(color: context.tc.danger, fontSize: 13)),
                ),
              FilledButton.icon(
                onPressed: _busy ? null : _save,
                icon: _busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(LucideIcons.save, size: 18),
                label: const Text('Lưu định lượng'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
