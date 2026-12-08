// Đối chiếu RA / VỀ hàng theo ca hoặc cả ngày (vd. trà chanh nhận đầu ca, trả lại cuối ca; trân châu ra / về theo kg).
// Đã dùng = Ra − Về; Bán POS = lượng đã bán trên hóa đơn đã thanh toán; Chênh lệch = Đã dùng − Bán POS (> 0 thiếu, < 0 dư).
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
  double outQty;
  double returnQty;

  GoodsCheckLine({
    required this.productId,
    required this.productName,
    this.unit,
    this.outQty = 0,
    this.returnQty = 0,
  });

  Map<String, dynamic> toMap({String? unit}) {
    final u = unit ?? this.unit;
    return {
      'productId': productId,
      'productName': productName,
      if (u != null && u.isNotEmpty) 'unit': u,
      'outQty': _num(outQty),
      'returnQty': _num(returnQty),
    };
  }
}

/// Số nguyên lưu dạng int (giống web), số lẻ giữ double
num _num(double v) => v == v.truncateToDouble() ? v.toInt() : v;

class GoodsCheckRow {
  final GoodsCheckLine line;

  /// Đơn vị Ra / Về đã xác định (theo định lượng hàng, không có thì theo dòng)
  final String unit;
  final double usedQty;
  final double soldQty;
  final double diff;
  const GoodsCheckRow(this.line, this.unit, this.usedQty, this.soldQty, this.diff);
}

class GoodsCheckResult {
  final List<GoodsCheckRow> rows;

  /// Số dòng lệch (không cộng chênh lệch các dòng với nhau vì khác đơn vị: kg, túi…)
  final int mismatchCount;
  const GoodsCheckResult(this.rows, this.mismatchCount);
}

// ==================== ĐƠN VỊ ====================
// Khối lượng (g, kg) và thể tích (ml, l) đổi qua lại được; đơn vị khác (túi, ly, cái, phần…) là "đếm".
enum GoodsUnitCat { mass, volume, count }

const List<String> kGoodsMeasureUnits = ['kg', 'g', 'l', 'ml'];

({GoodsUnitCat cat, double factor}) goodsUnitInfo(Object? unit) {
  final u = (unit ?? '').toString().trim().toLowerCase();
  if (u == 'g' || u == 'gr' || u == 'gram') return (cat: GoodsUnitCat.mass, factor: 1);
  if (u == 'kg') return (cat: GoodsUnitCat.mass, factor: 1000);
  if (u == 'ml') return (cat: GoodsUnitCat.volume, factor: 1);
  if (u == 'l' || u == 'lít' || u == 'lit') return (cat: GoodsUnitCat.volume, factor: 1000);
  return (cat: GoodsUnitCat.count, factor: 1);
}

/// Lượng dùng tích lũy theo hàng: khối lượng (g), thể tích (ml), số đếm
class GoodsAmount {
  final double mass, volume, count;
  const GoodsAmount([this.mass = 0, this.volume = 0, this.count = 0]);

  factory GoodsAmount.of(double qty, Object? unit) {
    final u = goodsUnitInfo(unit);
    final v = qty * u.factor;
    switch (u.cat) {
      case GoodsUnitCat.mass:
        return GoodsAmount(v, 0, 0);
      case GoodsUnitCat.volume:
        return GoodsAmount(0, v, 0);
      case GoodsUnitCat.count:
        return GoodsAmount(0, 0, v);
    }
  }

  GoodsAmount operator +(GoodsAmount o) =>
      GoodsAmount(_round3(mass + o.mass), _round3(volume + o.volume), _round3(count + o.count));

  /// Đổi sang [unit] của dòng đối chiếu (kg → chia 1000…); khác nhóm đơn vị thì = 0
  double inUnit(Object? unit) {
    final u = goodsUnitInfo(unit);
    final base = switch (u.cat) {
      GoodsUnitCat.mass => mass,
      GoodsUnitCat.volume => volume,
      GoodsUnitCat.count => count,
    };
    return _round3(base / u.factor);
  }
}

// ==================== HÀNG THEO DÕI (định lượng) ====================
/// Hàng ra / về (topping, nguyên liệu…): [unit] = đơn vị nhập Ra / Về (vd. kg);
/// 1 phần bán = [portionQty] [portionUnit] (vd. 35 g). Thiếu → 1 phần = 1 [unit].
class GoodsItem {
  final String name;
  final String unit;
  final double portionQty;
  final String portionUnit;
  /// Định lượng mặc định khi topping CÓ SẴN trong trà (cùng đơn vị phần). 0 → bằng 1 phần thêm.
  final double inDrinkQty;
  /// Các món có sẵn topping này; [InDrinkProduct.qty] riêng từng món, 0 → [inDrinkQty]
  final List<InDrinkProduct> inDrinkProducts;
  const GoodsItem({
    required this.name,
    required this.unit,
    this.portionQty = 1,
    String? portionUnit,
    this.inDrinkQty = 0,
    this.inDrinkProducts = const [],
  }) : portionUnit = portionUnit ?? unit;

  /// Lượng có sẵn trong 1 ly của món [p] (đơn vị phần): riêng của món → mặc định có sẵn → 1 phần
  double inDrinkQtyFor(InDrinkProduct p) => p.qty > 0 ? p.qty : inDrinkOrPortion;

  /// Lượng 1 phần có sẵn trong trà (chưa khai → bằng 1 phần thêm)
  double get inDrinkOrPortion => inDrinkQty > 0 ? inDrinkQty : portionQty;

  Map<String, dynamic> toMap() => {
        'name': name,
        'unit': unit,
        'portionQty': _num(portionQty),
        'portionUnit': portionUnit.isEmpty ? unit : portionUnit,
        if (inDrinkQty > 0) 'inDrinkQty': _num(inDrinkQty),
        if (inDrinkProducts.isNotEmpty) 'inDrinkProducts': [for (final p in inDrinkProducts) p.toMap()],
      };
}

/// Món có sẵn 1 topping (chọn ở định lượng): [qty] riêng (cùng đơn vị phần), 0 → mặc định của topping
class InDrinkProduct {
  final String productId;
  final String name;
  final double qty;
  const InDrinkProduct({required this.productId, required this.name, this.qty = 0});

  Map<String, dynamic> toMap() => {
        'productId': productId,
        'name': name,
        if (qty > 0) 'qty': _num(qty),
      };
}

List<InDrinkProduct> _inDrinkProductsFromRaw(Object? raw) {
  final Iterable<Object?> list = raw is List ? raw : (raw is Map ? raw.values : const []);
  final out = <InDrinkProduct>[];
  for (final v in list) {
    if (v is! Map) continue;
    final name = (v['name'] ?? '').toString().trim();
    final id = _cleanId(v['productId']);
    if (name.isEmpty && id.isEmpty) continue;
    final qRaw = v['qty'];
    final q = qRaw is num ? qRaw.toDouble() : double.tryParse('${qRaw ?? ''}') ?? 0;
    out.add(InDrinkProduct(productId: id, name: name, qty: q.isFinite && q > 0 ? q : 0));
  }
  return out;
}

const String kGoodsItemNode = 'goods_items';

String goodsItemKey(String name) => 'n_${normalizeGoodsName(name)}'.replaceAll(RegExp(r'[.#$/\[\]]'), '_');

List<GoodsItem> goodsItemsFromRaw(Object? raw) {
  final Iterable<Object?> list = raw is List ? raw : (raw is Map ? raw.values : const []);
  final out = <GoodsItem>[];
  for (final v in list) {
    if (v is! Map) continue;
    final name = (v['name'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    final unit = (v['unit'] ?? '').toString().trim();
    final pqRaw = v['portionQty'];
    final pq = pqRaw is num ? pqRaw.toDouble() : double.tryParse('${pqRaw ?? ''}') ?? 0;
    final pu = (v['portionUnit'] ?? '').toString().trim();
    final dqRaw = v['inDrinkQty'];
    final dq = dqRaw is num ? dqRaw.toDouble() : double.tryParse('${dqRaw ?? ''}') ?? 0;
    out.add(GoodsItem(
      name: name,
      unit: unit,
      portionQty: pq.isFinite && pq > 0 ? pq : 1,
      portionUnit: pu.isEmpty ? unit : pu,
      inDrinkQty: dq.isFinite && dq > 0 ? dq : 0,
      inDrinkProducts: _inDrinkProductsFromRaw(v['inDrinkProducts']),
    ));
  }
  return out;
}

/// Mô tả định lượng: "1 phần = 35 g · ra / về theo kg"
String goodsItemLabel(GoodsItem it) {
  final unit = it.unit.isEmpty ? 'phần' : it.unit;
  final pu = it.portionUnit.isEmpty ? unit : it.portionUnit;
  final inDrink = it.inDrinkQty > 0 ? ' · có sẵn trong trà = ${fmtGoodsQty(it.inDrinkQty)} $pu' : '';
  final prods = it.inDrinkProducts.isNotEmpty ? ' · có sẵn trong ${it.inDrinkProducts.length} món' : '';
  return '1 phần = ${fmtGoodsQty(it.portionQty)} $pu$inDrink$prods · ra / về theo $unit';
}

// ==================== BỘ QUY ĐỔI ====================
/// Thành phần của món gộp: bán 1 món = [qty] [unit] [name].
/// [unit]: g / kg / ml / l = lượng cụ thể; trống = số PHẦN của hàng đó (× định lượng 1 phần).
class GoodsConversionComponent {
  final String name;
  final String productId;
  final double qty;
  final String unit;
  const GoodsConversionComponent({required this.name, this.productId = '', required this.qty, this.unit = ''});
  Map<String, dynamic> toMap() => {
        'name': name,
        if (productId.isNotEmpty) 'productId': productId,
        'qty': _num(qty),
        if (unit.isNotEmpty) 'unit': unit,
      };
}

class GoodsConversion {
  final String productId;
  final String productName;
  final List<GoodsConversionComponent> components;
  const GoodsConversion({required this.productId, required this.productName, required this.components});
}

const String kGoodsConversionNode = 'goods_conversions';

/// Một nguồn tạo nên số bán của hàng, vd. "4 Chanh 1L3 × 2 phần", "14 phần topping × 35 g".
/// [plain] = bán thẳng chính món đó, không quy đổi.
class SoldSource {
  final String label;
  final bool plain;
  const SoldSource(this.label, this.plain);
}

class SoldLookup {
  final Map<String, GoodsAmount> byId;
  final Map<String, GoodsAmount> byName;
  final Map<String, List<SoldSource>> sourcesById;
  final Map<String, List<SoldSource>> sourcesByName;
  final Map<String, GoodsItem> items;
  const SoldLookup(this.byId, this.byName, this.sourcesById, this.sourcesByName, this.items);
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
      comps.add(GoodsConversionComponent(
        name: cn,
        productId: _cleanId(c['productId']),
        qty: q,
        unit: (c['unit'] ?? '').toString().trim(),
      ));
    }
    if (comps.isEmpty) continue;
    out.add(GoodsConversion(productId: _cleanId(v['productId']), productName: name, components: comps));
  }
  return out;
}

/// Số nhập (được số lẻ, vd. 2,5 kg): dấu phẩy là phần lẻ; "1.200" (nhóm 3 số) là nghìn; rỗng / sai = 0. Khớp web parseQty.
double parseGoodsQty(Object? input) {
  var t = (input ?? '').toString().trim().replaceAll(RegExp(r'\s'), '');
  if (t.isEmpty) return 0;
  if (RegExp(r'^[1-9]\d{0,2}(\.\d{3})+$').hasMatch(t)) {
    t = t.replaceAll('.', '');
  } else {
    t = t.replaceAll('.', ',');
  }
  final parts = t.replaceAll(RegExp(r'[^0-9,]'), '').split(',');
  final s = parts.length > 1 ? '${parts[0].isEmpty ? '0' : parts[0]}.${parts.sublist(1).join()}' : parts[0];
  final n = double.tryParse(s) ?? 0;
  return n.isFinite && n > 0 ? _round3(n) : 0;
}

/// Hệ số / định lượng (vd. 0,5 / 35, được phép tính) — 0 nếu sai
double parseGoodsFactor(Object? input) => parseGoodsQtyInput(input);

// ==================== Ô NHẬP CÓ PHÉP TÍNH ====================
// Gõ "2,5+1,2", "3x0,5", "10-2*3", "(1+2):3" → ra số cuối. Số theo cách gõ của parseGoodsQty (2,5 = hai phẩy năm).
// Phép: + − (- hoặc −), nhân (* x × ·), chia (/ : ÷), ngoặc ( ). Khớp web evalQtyExpr.
final RegExp _exprOpRe = RegExp(r'[+\-−*x×·/:÷()]');

/// Ô nhập có phép tính (không chỉ là 1 số)
bool isGoodsQtyExpr(Object? input) => _exprOpRe.hasMatch((input ?? '').toString().trim().toLowerCase());

/// Tính ô nhập: số hoặc phép tính → kết quả (làm tròn 3 số lẻ); rỗng = 0; sai / chia 0 = null
double? evalGoodsQtyExpr(Object? input) {
  final src = (input ?? '').toString().replaceAll(RegExp(r'\s'), '').toLowerCase();
  if (src.isEmpty) return 0;
  final toks = <String>[];
  final numRe = RegExp(r'^[0-9.,]+');
  var i = 0;
  while (i < src.length) {
    final m = numRe.firstMatch(src.substring(i));
    if (m != null) {
      toks.add(m.group(0)!);
      i += m.group(0)!.length;
      continue;
    }
    final c = src[i];
    if ('+-−'.contains(c)) {
      toks.add(c == '+' ? '+' : '-');
    } else if ('*x×·'.contains(c)) {
      toks.add('*');
    } else if ('/:÷'.contains(c)) {
      toks.add('/');
    } else if (c == '(' || c == ')') {
      toks.add(c);
    } else {
      return null;
    }
    i++;
  }
  var pos = 0;
  String? peek() => pos < toks.length ? toks[pos] : null;
  late double? Function() expr;
  double? factor() {
    final t = peek();
    if (t == '-' || t == '+') {
      pos++;
      final v = factor();
      return v == null ? null : (t == '-' ? -v : v);
    }
    if (t == '(') {
      pos++;
      final v = expr();
      if (v == null || peek() != ')') return null;
      pos++;
      return v;
    }
    if (t == null || '+-*/()'.contains(t)) return null;
    pos++;
    if (!RegExp(r'[0-9]').hasMatch(t)) return null;
    return parseGoodsQty(t);
  }

  double? term() {
    var v = factor();
    while (v != null && (peek() == '*' || peek() == '/')) {
      final op = toks[pos++];
      final r = factor();
      if (r == null) return null;
      if (op == '/' && r == 0) return null;
      v = op == '*' ? v * r : v / r;
    }
    return v;
  }

  expr = () {
    var v = term();
    while (v != null && (peek() == '+' || peek() == '-')) {
      final op = toks[pos++];
      final r = term();
      if (r == null) return null;
      v = op == '+' ? v + r : v - r;
    }
    return v;
  };
  final v = expr();
  if (v == null || pos != toks.length || !v.isFinite) return null;
  return _round3(v);
}

/// Số từ ô nhập (được phép tính); sai hoặc âm = 0
double parseGoodsQtyInput(Object? input) {
  final v = evalGoodsQtyExpr(input);
  return v != null && v > 0 ? v : 0;
}

/// Hiển thị số lượng: số nguyên giữ nguyên, số lẻ tối đa 3 chữ số (dấu phẩy) — khớp web fmtQty.
String fmtGoodsQty(num n) {
  final r = _round3(n.toDouble());
  if (r == r.truncateToDouble()) return r.toInt().toString();
  var t = r.toStringAsFixed(3);
  t = t.replaceFirst(RegExp(r'0+$'), '');
  return t.replaceFirst('.', ',');
}

String goodsCheckId(String businessDate, String? shiftId) {
  final scope =
      (shiftId == null || shiftId.isEmpty ? kGoodsCheckDayScope : shiftId).replaceAll(RegExp(r'[.#$/\[\]]'), '_');
  return '${businessDate}_$scope';
}

String normalizeGoodsName(Object? s) => (s ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

GoodsAmount _portionAmount(Map<String, GoodsItem> items, String name, double portions) {
  final it = items[normalizeGoodsName(name)];
  if (it == null) return GoodsAmount.of(portions, '');
  return GoodsAmount.of(portions * it.portionQty, it.portionUnit.isEmpty ? it.unit : it.portionUnit);
}

/// Lượng dùng cho [portions] phần topping CÓ SẴN trong món (bộ quy đổi): theo định lượng "có sẵn trong trà" nếu đã khai
GoodsAmount _inDrinkAmount(Map<String, GoodsItem> items, String name, double portions) {
  final it = items[normalizeGoodsName(name)];
  if (it == null) return GoodsAmount.of(portions, '');
  return GoodsAmount.of(portions * it.inDrinkOrPortion, it.portionUnit.isEmpty ? it.unit : it.portionUnit);
}

/// Lượng đã bán theo hàng từ hóa đơn ĐÃ THANH TOÁN; [shiftId] → chỉ hóa đơn thuộc ca đó (cùng cách tính tiền ca két). Gồm:
///  - món bán (× định lượng nếu món đó có khai định lượng),
///  - topping khách chọn thêm (số phần × định lượng),
///  - thành phần theo bộ quy đổi của món (vd. topping có sẵn trong trà).
SoldLookup soldQtyLookup(
  Iterable<BillModel> bills, {
  String? shiftId,
  Iterable<CashShiftModel> shifts = const [],
  Iterable<GoodsConversion> conversions = const [],
  Iterable<GoodsItem> items = const [],
}) {
  final raw = <String, ({String id, String name, double qty})>{};
  final toppings = <String, ({String name, double qty})>{};
  final sid = shiftId ?? '';
  for (final b in ReportCalculator.deduplicateBills(bills.toList())) {
    if (b.status != 'PAID') continue;
    if (sid.isNotEmpty) {
      final s = findBillShift(b, shifts);
      if (s == null || (s.id != sid && s.shiftCode != sid)) continue;
    }
    for (final it in b.items) {
      final q = it.quantity.toDouble();
      if (q <= 0) continue;
      final id = it.productId > 0 ? '${it.productId}' : '';
      final name = it.name.trim();
      final key = id.isNotEmpty ? 'id:$id' : 'nm:${normalizeGoodsName(name)}';
      final cur = raw[key];
      raw[key] = (id: id, name: cur?.name ?? name, qty: (cur?.qty ?? 0) + q);
      for (final t in it.selectedToppings) {
        final tn = t.trim();
        if (tn.isEmpty) continue;
        final tk = normalizeGoodsName(tn);
        final tc = toppings[tk];
        toppings[tk] = (name: tc?.name ?? tn, qty: (tc?.qty ?? 0) + q);
      }
    }
  }

  final itemMap = <String, GoodsItem>{for (final it in items) normalizeGoodsName(it.name): it};
  // Topping / thành phần không ghi mã → lấy mã của món cùng tên đã bán (để dòng có mã vẫn cộng đủ)
  final idByName = <String, String>{
    for (final r in raw.values)
      if (r.id.isNotEmpty && r.name.isNotEmpty) normalizeGoodsName(r.name): r.id,
  };
  final convById = <String, GoodsConversion>{};
  final convByName = <String, GoodsConversion>{};
  for (final c in conversions) {
    if (c.productId.isNotEmpty) convById[c.productId] = c;
    convByName[normalizeGoodsName(c.productName)] = c;
  }

  final out = SoldLookup({}, {}, {}, {}, itemMap);
  void add(String rawId, String name, GoodsAmount a, SoldSource src) {
    final nm = normalizeGoodsName(name);
    // Ưu tiên mã món THEO HÓA ĐƠN (cùng tên): bộ quy đổi / thực đơn web có thể ghi mã khóa khác mã số trên hóa đơn
    final id = idByName[nm] ?? rawId;
    if (id.isNotEmpty) {
      out.byId[id] = (out.byId[id] ?? const GoodsAmount()) + a;
      (out.sourcesById[id] ??= []).add(src);
    }
    if (nm.isNotEmpty) {
      out.byName[nm] = (out.byName[nm] ?? const GoodsAmount()) + a;
      (out.sourcesByName[nm] ??= []).add(src);
    }
  }

  String portionLabel(String name) {
    final it = itemMap[normalizeGoodsName(name)];
    return it == null ? '' : ' × ${fmtGoodsQty(it.portionQty)} ${it.portionUnit.isEmpty ? it.unit : it.portionUnit}';
  }

  String inDrinkLabel(String name) {
    final it = itemMap[normalizeGoodsName(name)];
    return it == null ? '' : ' × ${fmtGoodsQty(it.inDrinkOrPortion)} ${it.portionUnit.isEmpty ? it.unit : it.portionUnit}';
  }

  for (final r in raw.values) {
    // Chính món bán
    final selfLabel = portionLabel(r.name);
    add(r.id, r.name, _portionAmount(itemMap, r.name, r.qty),
        SoldSource('${fmtGoodsQty(r.qty)} ${r.name}$selfLabel', selfLabel.isEmpty));
    // Thành phần theo bộ quy đổi
    final conv = (r.id.isNotEmpty ? convById[r.id] : null) ?? convByName[normalizeGoodsName(r.name)];
    // Topping có sẵn khai ở định lượng (chọn món). Món đã khai topping đó ở bộ quy đổi → theo bộ quy đổi (không tính trùng)
    final inConv = {for (final c in conv?.components ?? const <GoodsConversionComponent>[]) normalizeGoodsName(c.name)};
    for (final it in itemMap.values) {
      final p = it.inDrinkProducts
          .where((x) =>
              (r.id.isNotEmpty && x.productId == r.id) ||
              (x.name.isNotEmpty && normalizeGoodsName(x.name) == normalizeGoodsName(r.name)))
          .firstOrNull;
      if (p == null || inConv.contains(normalizeGoodsName(it.name))) continue;
      final q = it.inDrinkQtyFor(p);
      final pu = it.portionUnit.isEmpty ? it.unit : it.portionUnit;
      add('', it.name, GoodsAmount.of(r.qty * q, pu),
          SoldSource('${fmtGoodsQty(r.qty)} ${r.name} × ${fmtGoodsQty(q)} $pu có sẵn', false));
    }
    if (conv == null) continue;
    for (final c in conv.components) {
      final measured = goodsUnitInfo(c.unit).cat != GoodsUnitCat.count;
      final a = measured ? GoodsAmount.of(r.qty * c.qty, c.unit) : _inDrinkAmount(itemMap, c.name, r.qty * c.qty);
      final label = measured
          ? '${fmtGoodsQty(r.qty)} ${r.name} × ${fmtGoodsQty(c.qty)} ${c.unit}'
          : '${fmtGoodsQty(r.qty)} ${r.name} × ${fmtGoodsQty(c.qty)} phần${inDrinkLabel(c.name)}';
      add(c.productId, c.name, a, SoldSource(label, false));
    }
  }
  for (final t in toppings.values) {
    add('', t.name, _portionAmount(itemMap, t.name, t.qty),
        SoldSource('${fmtGoodsQty(t.qty)} phần topping${portionLabel(t.name)}', false));
  }
  return out;
}

/// Đơn vị Ra / Về của dòng: theo định lượng đã khai, không có thì theo dòng
String goodsLineUnit(GoodsCheckLine line, SoldLookup sold) {
  final it = sold.items[normalizeGoodsName(line.productName)];
  if (it != null && it.unit.isNotEmpty) return it.unit;
  return line.unit ?? '';
}

double soldQtyFor(GoodsCheckLine line, SoldLookup sold) {
  final id = _cleanId(line.productId);
  final a = (id.isNotEmpty ? sold.byId[id] : null) ?? sold.byName[normalizeGoodsName(line.productName)];
  return a == null ? 0 : a.inUnit(goodsLineUnit(line, sold));
}

/// Nguồn số bán của 1 hàng — chỉ trả khi không phải toàn bán thẳng chính nó.
List<SoldSource> soldSourcesFor(GoodsCheckLine line, SoldLookup sold) {
  final id = _cleanId(line.productId);
  final list = id.isNotEmpty && sold.sourcesById.containsKey(id)
      ? sold.sourcesById[id]!
      : (sold.sourcesByName[normalizeGoodsName(line.productName)] ?? const <SoldSource>[]);
  return list.any((s) => !s.plain) ? list : const [];
}

GoodsCheckResult evaluateGoodsCheck(List<GoodsCheckLine> lines, SoldLookup sold) {
  final rows = <GoodsCheckRow>[];
  for (final l in lines) {
    final out = l.outQty < 0 ? 0.0 : l.outQty;
    final ret = l.returnQty < 0 ? 0.0 : l.returnQty;
    final used = _round3(out - ret);
    final s = soldQtyFor(l, sold);
    rows.add(GoodsCheckRow(l, goodsLineUnit(l, sold), used, s, _round3(used - s)));
  }
  return GoodsCheckResult(rows, rows.where((r) => r.diff.abs() >= 0.0005).length);
}

/// Nhãn chênh lệch: "Khớp" / "Thiếu 3" / "Dư 0,2 kg"
String goodsDiffLabel(num diff, [String? unit]) {
  if (diff.abs() < 0.0005) return 'Khớp';
  final u = unit == null || unit.isEmpty ? '' : ' $unit';
  return diff > 0 ? 'Thiếu ${fmtGoodsQty(diff)}$u' : 'Dư ${fmtGoodsQty(-diff)}$u';
}

/// Tóm tắt phiếu: "Khớp" / "2 món lệch" (phiếu cũ chỉ có totalDiff)
String goodsCheckSummaryLabel(int? mismatchCount, [num? totalDiff]) {
  if (mismatchCount == null) return goodsDiffLabel(totalDiff ?? 0);
  return mismatchCount == 0 ? 'Khớp' : '$mismatchCount món lệch';
}

List<GoodsCheckLine> goodsLinesFromRaw(Object? raw) {
  final Iterable<Object?> list = raw is List ? raw : (raw is Map ? raw.values : const []);
  final out = <GoodsCheckLine>[];
  for (final v in list) {
    if (v is! Map) continue;
    final name = (v['productName'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    double n(Object? x) {
      final d = x is num ? x.toDouble() : double.tryParse('${x ?? ''}') ?? 0;
      return d.isFinite && d > 0 ? d : 0;
    }

    final unit = (v['unit'] ?? '').toString().trim();
    out.add(GoodsCheckLine(
      productId: (v['productId'] ?? '').toString(),
      productName: name,
      unit: unit.isEmpty ? null : unit,
      outQty: n(v['outQty']),
      returnQty: n(v['returnQty']),
    ));
  }
  return out;
}
