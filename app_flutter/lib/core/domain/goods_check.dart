// Đối chiếu RA / VỀ hàng theo ca hoặc cả ngày (vd. trà chanh nhận đầu ca, trả lại cuối ca).
// Đã dùng = Ra − Về; Bán POS = số món đã thanh toán; Chênh lệch = Đã dùng − Bán POS (> 0 thiếu, < 0 dư).
// KHÔNG đụng tồn kho. Bản web song song: web/lib/goods-check.ts.
import '../../data/models/app_models.dart';
import '../reports/report_calculator.dart';
import 'shift_scope.dart';

const String kGoodsCheckNode = 'goods_checks';
const String kGoodsCheckDayScope = 'DAY';

class GoodsCheckLine {
  final String productId;
  final String productName;
  final String? unit;
  int outQty;
  int returnQty;

  GoodsCheckLine({
    required this.productId,
    required this.productName,
    this.unit,
    this.outQty = 0,
    this.returnQty = 0,
  });

  Map<String, dynamic> toMap() => {
        'productId': productId,
        'productName': productName,
        if (unit != null && unit!.isNotEmpty) 'unit': unit,
        'outQty': outQty,
        'returnQty': returnQty,
      };
}

class GoodsCheckRow {
  final GoodsCheckLine line;
  final int usedQty;
  final double soldQty;
  final double diff;
  const GoodsCheckRow(this.line, this.usedQty, this.soldQty, this.diff);
}

class GoodsCheckResult {
  final List<GoodsCheckRow> rows;
  final int totalOut, totalReturn, totalUsed;
  final double totalSold, totalDiff;
  const GoodsCheckResult(this.rows, this.totalOut, this.totalReturn, this.totalUsed, this.totalSold, this.totalDiff);
}

/// Thành phần của món gộp: bán 1 món = [qty] × [name] (vd. Chanh 1L3 = 2 Túi chanh tươi).
class GoodsConversionComponent {
  final String name;
  final String productId;
  final double qty;
  const GoodsConversionComponent({required this.name, this.productId = '', required this.qty});
  Map<String, dynamic> toMap() => {'name': name, if (productId.isNotEmpty) 'productId': productId, 'qty': qty};
}

class GoodsConversion {
  final String productId;
  final String productName;
  final List<GoodsConversionComponent> components;
  const GoodsConversion({required this.productId, required this.productName, required this.components});
}

const String kGoodsConversionNode = 'goods_conversions';

/// Nguồn tạo nên số bán của 1 hàng theo dõi: [qty] phần [name] × [factor].
class SoldSource {
  final String name;
  final double qty;
  final double factor;
  const SoldSource(this.name, this.qty, this.factor);
}

class SoldLookup {
  final Map<String, double> byId;
  final Map<String, double> byName;
  final Map<String, List<SoldSource>> sourcesById;
  final Map<String, List<SoldSource>> sourcesByName;
  const SoldLookup(this.byId, this.byName, this.sourcesById, this.sourcesByName);
}

double _round3(double x) => (x * 1000).roundToDouble() / 1000;

String _cleanId(Object? v) {
  final s = (v ?? '').toString().trim();
  return s.isEmpty || s == '0' ? '' : s;
}

String conversionKey(String productId, String productName) {
  final id = _cleanId(productId);
  return (id.isNotEmpty ? 'p_$id' : 'n_${normalizeGoodsName(productName)}').replaceAll(RegExp(r'[.#$/\[\]]'), '_');
}

List<GoodsConversion> conversionsFromRaw(Object? raw) {
  final Iterable<Object?> list = raw is List ? raw : (raw is Map ? raw.values : const []);
  final out = <GoodsConversion>[];
  for (final v in list) {
    if (v is! Map) continue;
    final name = (v['productName'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    final cr = v['components'];
    final Iterable<Object?> cl = cr is List ? cr : (cr is Map ? cr.values : const []);
    final comps = <GoodsConversionComponent>[];
    for (final c in cl) {
      if (c is! Map) continue;
      final cn = (c['name'] ?? '').toString().trim();
      final q = c['qty'] is num ? (c['qty'] as num).toDouble() : double.tryParse('${c['qty'] ?? ''}') ?? 0;
      if (cn.isEmpty || !q.isFinite || q <= 0) continue;
      comps.add(GoodsConversionComponent(name: cn, productId: _cleanId(c['productId']), qty: q));
    }
    if (comps.isEmpty) continue;
    out.add(GoodsConversion(productId: _cleanId(v['productId']), productName: name, components: comps));
  }
  return out;
}

/// Số thập phân (vd. 0,5) — dấu phẩy hoặc chấm; tối đa 3 số lẻ.
double parseGoodsFactor(Object? input) {
  final s = (input ?? '').toString().trim().replaceFirst(',', '.').replaceAll(RegExp(r'[^0-9.]'), '');
  final n = double.tryParse(s) ?? 0;
  return n.isFinite && n > 0 ? _round3(n) : 0;
}

/// Hiển thị số lượng: số nguyên giữ nguyên, số lẻ tối đa 2 chữ số (dấu phẩy) — khớp web fmtQty.
String fmtGoodsQty(num n) {
  final r = (n * 100).roundToDouble() / 100;
  if (r == r.truncateToDouble()) return r.toInt().toString();
  var t = r.toStringAsFixed(2);
  t = t.replaceFirst(RegExp(r'0+$'), '');
  return t.replaceFirst('.', ',');
}

String goodsCheckId(String businessDate, String? shiftId) {
  final scope =
      (shiftId == null || shiftId.isEmpty ? kGoodsCheckDayScope : shiftId).replaceAll(RegExp(r'[.#$/\[\]]'), '_');
  return '${businessDate}_$scope';
}

int parseGoodsQty(Object? input) {
  final digits = (input ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty) return 0;
  return int.tryParse(digits.length > 9 ? digits.substring(0, 9) : digits) ?? 0;
}

String normalizeGoodsName(Object? s) => (s ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

/// Số đã bán theo hàng từ hóa đơn ĐÃ THANH TOÁN; [shiftId] → chỉ hóa đơn thuộc ca đó (cùng cách tính tiền ca két).
/// Món có bộ quy đổi → số bán tính cho TỪNG THÀNH PHẦN (× hệ số), không tính cho chính món đó.
SoldLookup soldQtyLookup(
  Iterable<BillModel> bills, {
  String? shiftId,
  Iterable<CashShiftModel> shifts = const [],
  Iterable<GoodsConversion> conversions = const [],
}) {
  final raw = <String, ({String id, String name, double qty})>{};
  final sid = shiftId ?? '';
  for (final b in ReportCalculator.deduplicateBills(bills.toList())) {
    if (b.status != 'PAID') continue;
    if (sid.isNotEmpty) {
      final s = findBillShift(b, shifts);
      if (s == null || (s.id != sid && s.shiftCode != sid)) continue;
    }
    for (final it in b.items) {
      final q = it.quantity;
      if (q <= 0) continue;
      final id = it.productId > 0 ? '${it.productId}' : '';
      final name = it.name.trim();
      final key = id.isNotEmpty ? 'id:$id' : 'nm:${normalizeGoodsName(name)}';
      final cur = raw[key];
      raw[key] = (id: id, name: cur?.name ?? name, qty: (cur?.qty ?? 0) + q);
    }
  }

  final convById = <String, GoodsConversion>{};
  final convByName = <String, GoodsConversion>{};
  for (final c in conversions) {
    if (c.productId.isNotEmpty) convById[c.productId] = c;
    convByName[normalizeGoodsName(c.productName)] = c;
  }

  final out = SoldLookup({}, {}, {}, {});
  void add(String id, String name, double amount, SoldSource src) {
    if (id.isNotEmpty) {
      out.byId[id] = _round3((out.byId[id] ?? 0) + amount);
      (out.sourcesById[id] ??= []).add(src);
    }
    final nm = normalizeGoodsName(name);
    if (nm.isNotEmpty) {
      out.byName[nm] = _round3((out.byName[nm] ?? 0) + amount);
      (out.sourcesByName[nm] ??= []).add(src);
    }
  }

  for (final r in raw.values) {
    final conv = (r.id.isNotEmpty ? convById[r.id] : null) ?? convByName[normalizeGoodsName(r.name)];
    if (conv != null) {
      for (final c in conv.components) {
        add(c.productId, c.name, r.qty * c.qty, SoldSource(r.name, r.qty, c.qty));
      }
    } else {
      add(r.id, r.name, r.qty, SoldSource(r.name, r.qty, 1));
    }
  }
  return out;
}

double soldQtyFor(GoodsCheckLine line, SoldLookup sold) {
  final id = _cleanId(line.productId);
  if (id.isNotEmpty && sold.byId.containsKey(id)) return sold.byId[id]!;
  return sold.byName[normalizeGoodsName(line.productName)] ?? 0;
}

/// Nguồn số bán của 1 hàng — chỉ trả khi có món GỘP góp vào (để hiện "gồm 4 Chanh 1L3 × 2").
List<SoldSource> soldSourcesFor(GoodsCheckLine line, SoldLookup sold) {
  final id = _cleanId(line.productId);
  final list = id.isNotEmpty && sold.sourcesById.containsKey(id)
      ? sold.sourcesById[id]!
      : (sold.sourcesByName[normalizeGoodsName(line.productName)] ?? const <SoldSource>[]);
  final self = normalizeGoodsName(line.productName);
  return list.any((s) => s.factor != 1 || normalizeGoodsName(s.name) != self) ? list : const [];
}

GoodsCheckResult evaluateGoodsCheck(List<GoodsCheckLine> lines, SoldLookup sold) {
  final rows = <GoodsCheckRow>[];
  var tOut = 0, tRet = 0, tUsed = 0;
  var tSold = 0.0, tDiff = 0.0;
  for (final l in lines) {
    final out = l.outQty < 0 ? 0 : l.outQty;
    final ret = l.returnQty < 0 ? 0 : l.returnQty;
    final used = out - ret;
    final s = soldQtyFor(l, sold);
    final d = _round3(used - s);
    rows.add(GoodsCheckRow(l, used, s, d));
    tOut += out;
    tRet += ret;
    tUsed += used;
    tSold += s;
    tDiff += d;
  }
  return GoodsCheckResult(rows, tOut, tRet, tUsed, _round3(tSold), _round3(tDiff));
}

String goodsDiffLabel(num diff) =>
    diff.abs() < 0.005 ? 'Khớp' : (diff > 0 ? 'Thiếu ${fmtGoodsQty(diff)}' : 'Dư ${fmtGoodsQty(-diff)}');

List<GoodsCheckLine> goodsLinesFromRaw(Object? raw) {
  final Iterable<Object?> list = raw is List ? raw : (raw is Map ? raw.values : const []);
  final out = <GoodsCheckLine>[];
  for (final v in list) {
    if (v is! Map) continue;
    final name = (v['productName'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    int n(Object? x) {
      final i = x is num ? x.toInt() : int.tryParse('${x ?? ''}') ?? 0;
      return i < 0 ? 0 : i;
    }

    out.add(GoodsCheckLine(
      productId: (v['productId'] ?? '').toString(),
      productName: name,
      unit: v['unit']?.toString(),
      outQty: n(v['outQty']),
      returnQty: n(v['returnQty']),
    ));
  }
  return out;
}
