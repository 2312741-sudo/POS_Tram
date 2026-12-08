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
import 'package:lucide_icons_flutter/lucide_icons.dart';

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
  final int totalDiff;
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
        totalDiff: (raw['totalDiff'] as num?)?.toInt() ?? 0,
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
  int _loadSeq = 0;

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
    _fb.getProductsMap().then((m) {
      if (mounted) setState(() => _products = m);
    }).catchError((_) {});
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
    _docSub?.cancel();
    _recentSub?.cancel();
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
      final shifts = (results[0] as List<CashShiftModel>)
          .where((s) => _bizYmd(s.openedAt) == _ymd)
          .toList()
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

  /// Nạp phiếu đã lưu vào màn nhập. Đang gõ dở (máy khác vừa lưu cùng phiếu) → giữ phần đang gõ.
  void _applySaved(_SavedCheck? s, {bool force = false}) {
    if (_dirty && !force) return;
    setState(() {
      _lines = s == null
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
            ];
      _noteCtrl.text = s?.note ?? '';
      _dirty = false;
      _linesGen++;
    });
  }

  String _bizYmd(int ms) => ReportDateUtils.formatYmd(ReportDateUtils.toUtc7(BusinessDay.shiftMs(ms)));

  String _hhmm(int? ms) => ms == null || ms <= 0
      ? ''
      : DateFormat('HH:mm').format(ReportDateUtils.toUtc7(ms));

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

  void _addProduct(ProductModel p) {
    final id = '${p.id > 0 ? p.id : p.effectiveId}';
    if (_lines.any((l) => l.productId == id)) return;
    setState(() {
      _lines = [..._lines, GoodsCheckLine(productId: id, productName: p.name, unit: p.unit)];
      _dirty = true;
    });
  }

  void _copyFromLatest() {
    final src = _recent.where((r) => r.id != _checkId && r.lines.isNotEmpty).firstOrNull;
    if (src == null) return;
    setState(() {
      _lines = [
        for (final l in src.lines) GoodsCheckLine(productId: l.productId, productName: l.productName, unit: l.unit),
      ];
      _dirty = true;
      _linesGen++;
    });
  }

  Future<void> _save(GoodsCheckResult result) async {
    if (_lines.isEmpty) return;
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
          for (final r in result.rows)
            {...r.line.toMap(), 'soldQty': r.soldQty, 'diff': r.diff},
        ],
        'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
        'totalDiff': result.totalDiff,
        'updatedAt': now,
        'updatedByUid': user?.uid ?? '',
        'updatedByName': (user?.fullName.isNotEmpty ?? false) ? user!.fullName : (user?.username ?? ''),
        'createdAt': (_saved?.createdAt ?? 0) > 0 ? _saved!.createdAt : now,
      }).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() {
        _dirty = false;
        _saving = false;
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

  Color _diffColor(int d) => d == 0 ? context.tc.success : (d > 0 ? context.tc.danger : context.tc.warning);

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
        ? soldQtyLookup(_bills.where((b) => _bizYmd(b.reportTimeMs) == _ymd))
        : soldQtyLookup(_bills, shiftId: _shiftId, shifts: _dayShifts);
    final result = evaluateGoodsCheck(_lines, sold);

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
        appBar: AppBar(title: const Text('Đối chiếu ra / về hàng')),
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
                    child: Text('Chưa có món nào. Gõ tên món ở ô trên để thêm.',
                        style: TextStyle(color: context.tc.textSecondary)),
                  ),
                )
              else ...[
                for (var i = 0; i < result.rows.length; i++) _buildLineCard(i, result.rows[i]),
                _buildTotalCard(result),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _noteCtrl,
                decoration: const InputDecoration(labelText: 'Ghi chú (không bắt buộc)', border: OutlineInputBorder()),
                onChanged: (_) => setState(() => _dirty = true),
              ),
              const SizedBox(height: 8),
              Text(
                'Đã dùng = Ra − Về. Chênh lệch = Đã dùng − Bán trên POS: Thiếu là ra nhiều hơn số bán (mất, hỏng, bán không '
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
                  onPressed: _saving || _lines.isEmpty ? null : () => _save(result),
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
                if (_loadingBills) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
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

  Widget _buildAddProduct() {
    final taken = _lines.map((l) => l.productId).toSet();
    final options = _products.values.where((p) => !taken.contains('${p.id > 0 ? p.id : p.effectiveId}')).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return Autocomplete<ProductModel>(
      key: ValueKey('add_${_linesGen}_${_lines.length}'),
      displayStringForOption: (p) => p.name,
      optionsBuilder: (v) {
        final q = normalizeGoodsName(v.text);
        if (q.isEmpty) return const Iterable<ProductModel>.empty();
        return options.where((p) => normalizeGoodsName(p.name).contains(q)).take(10);
      },
      onSelected: _addProduct,
      fieldViewBuilder: (context, ctrl, focus, onSubmit) => TextField(
        controller: ctrl,
        focusNode: focus,
        decoration: const InputDecoration(
          prefixIcon: Icon(LucideIcons.search, size: 18),
          hintText: 'Thêm món: gõ tên (vd. trà chanh)',
          border: OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _buildLineCard(int i, GoodsCheckRow r) {
    final l = _lines[i];
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(l.productName,
                    style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
              Text(goodsDiffLabel(r.diff),
                  style: GoogleFonts.beVietnamPro(fontWeight: FontWeight.w800, color: _diffColor(r.diff))),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Bỏ món',
                icon: Icon(LucideIcons.trash2, size: 18, color: context.tc.textSecondary),
                onPressed: () => setState(() {
                  _lines = [..._lines]..removeAt(i);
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
                child: _QtyField(
                  key: ValueKey('out_${_linesGen}_${l.productId}_$i'),
                  label: 'Ra (đầu ca)',
                  initial: l.outQty,
                  onChanged: (v) => setState(() {
                    l.outQty = v;
                    _dirty = true;
                  }),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _QtyField(
                  key: ValueKey('ret_${_linesGen}_${l.productId}_$i'),
                  label: 'Về (trả lại)',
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
              _metric('Đã dùng', '${r.usedQty}'),
              _metric('Bán trên POS', '${r.soldQty}'),
              _metric('Chênh lệch', goodsDiffLabel(r.diff), color: _diffColor(r.diff)),
            ],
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

  Widget _buildTotalCard(GoodsCheckResult r) => _card(
        child: Row(
          children: [
            _metric('Tổng ra', '${r.totalOut}'),
            _metric('Tổng về', '${r.totalReturn}'),
            _metric('Bán POS', '${r.totalSold}'),
            _metric('Chênh lệch', goodsDiffLabel(r.totalDiff), color: _diffColor(r.totalDiff)),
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
                trailing: Text(goodsDiffLabel(s.totalDiff),
                    style: TextStyle(fontWeight: FontWeight.w700, color: _diffColor(s.totalDiff))),
                onTap: () => _openSaved(s),
              ),
            ),
      ],
    );
  }
}

class _QtyField extends StatefulWidget {
  final String label;
  final int initial;
  final ValueChanged<int> onChanged;
  const _QtyField({super.key, required this.label, required this.initial, required this.onChanged});

  @override
  State<_QtyField> createState() => _QtyFieldState();
}

class _QtyFieldState extends State<_QtyField> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial > 0 ? '${widget.initial}' : '');

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(7)],
      textAlign: TextAlign.right,
      decoration: InputDecoration(labelText: widget.label, hintText: '0', border: const OutlineInputBorder(), isDense: true),
      onChanged: (v) => widget.onChanged(parseGoodsQty(v)),
    );
  }
}
