// Đối chiếu RA / VỀ hàng theo ca hoặc cả ngày (vd. trà chanh nhận đầu ca, trả lại cuối ca).
// Đã dùng = Ra − Về; Bán POS = số món đã thanh toán trên POS; Chênh lệch = Đã dùng − Bán POS
//   > 0: THIẾU (ra nhiều hơn số bán — mất / hỏng / bán không bấm bill)
//   < 0: DƯ (bán nhiều hơn số đã ra)
// KHÔNG đụng tồn kho. Bản Dart song song: app_flutter lib/core/domain/goods_check.dart.
import { deduplicateBills, extractBillItems, billStatusOf, type HistoryOrder } from "./reports";
import { findBillShift, type ShiftBillLike, type ShiftLike } from "./cash-shift";

export const GOODS_CHECK_NODE = "goods_checks";
export const GOODS_CHECK_DAY_SCOPE = "DAY";

export interface GoodsCheckLine {
  productId: string;
  productName: string;
  unit?: string;
  outQty: number;
  returnQty: number;
}

export interface GoodsCheckRow extends GoodsCheckLine {
  usedQty: number;
  soldQty: number;
  diff: number;
}

export interface GoodsCheckDoc {
  businessDate: string;
  shiftId: string | null;
  shiftLabel?: string | null;
  lines: GoodsCheckLine[] | Record<string, GoodsCheckLine>;
  note?: string;
  totalDiff?: number;
  updatedAt?: number;
  updatedByUid?: string;
  updatedByName?: string;
  createdAt?: number;
  createdByName?: string;
}

/** Khóa phiếu: 1 phiếu cho mỗi (ngày kinh doanh, ca) — mở lại cùng ngày + ca là sửa tiếp phiếu đó. */
export function goodsCheckId(businessDate: string, shiftId?: string | null): string {
  const scope = (shiftId || GOODS_CHECK_DAY_SCOPE).replace(/[.#$/[\]]/g, "_");
  return `${businessDate}_${scope}`;
}

/**
 * Số nhập (được số lẻ, vd. 2,5 kg): dấu phẩy là phần lẻ; "1.200" (nhóm 3 số) là nghìn; rỗng / sai = 0.
 */
export function parseQty(input: unknown): number {
  let t = String(input ?? "").trim().replace(/\s/g, "");
  if (!t) return 0;
  if (/^[1-9]\d{0,2}(\.\d{3})+$/.test(t)) t = t.replace(/\./g, "");
  else t = t.replace(/\./g, ",");
  const parts = t.replace(/[^0-9,]/g, "").split(",");
  const n = Number(parts.length > 1 ? `${parts[0] || "0"}.${parts.slice(1).join("")}` : parts[0]);
  return Number.isFinite(n) && n > 0 ? Math.round(n * 1000) / 1000 : 0;
}

// ==================== Ô NHẬP CÓ PHÉP TÍNH ====================
// Gõ "2,5+1,2", "3x0,5", "10-2*3", "(1+2):3" → ra số cuối. Số theo cách gõ của parseQty (2,5 = hai phẩy năm).
// Phép: + − (- hoặc −), nhân (* x × ·), chia (/ : ÷), ngoặc ( ).
const EXPR_OP_RE = /[+\-−*x×·/:÷()]/;

/** Ô nhập có phép tính (không chỉ là 1 số) */
export function isQtyExpr(input: unknown): boolean {
  return EXPR_OP_RE.test(String(input ?? "").trim().toLowerCase());
}

/** Tính ô nhập: số hoặc phép tính → kết quả (làm tròn 3 số lẻ); rỗng = 0; sai / chia 0 = null */
export function evalQtyExpr(input: unknown): number | null {
  const src = String(input ?? "").replace(/\s/g, "").toLowerCase();
  if (!src) return 0;
  const toks: string[] = [];
  for (let i = 0; i < src.length; ) {
    const m = /^[0-9.,]+/.exec(src.slice(i));
    if (m) {
      toks.push(m[0]);
      i += m[0].length;
      continue;
    }
    const c = src[i];
    if ("+-−".includes(c)) toks.push(c === "+" ? "+" : "-");
    else if ("*x×·".includes(c)) toks.push("*");
    else if ("/:÷".includes(c)) toks.push("/");
    else if (c === "(" || c === ")") toks.push(c);
    else return null;
    i++;
  }
  let pos = 0;
  const num = (t: string): number | null => {
    if (!/[0-9]/.test(t)) return null;
    return parseQty(t);
  };
  const factor = (): number | null => {
    const t = toks[pos];
    if (t === "-" || t === "+") {
      pos++;
      const v = factor();
      return v == null ? null : t === "-" ? -v : v;
    }
    if (t === "(") {
      pos++;
      const v = expr();
      if (v == null || toks[pos] !== ")") return null;
      pos++;
      return v;
    }
    if (t == null || "+-*/()".includes(t)) return null;
    pos++;
    return num(t);
  };
  const term = (): number | null => {
    let v = factor();
    while (v != null && (toks[pos] === "*" || toks[pos] === "/")) {
      const op = toks[pos++];
      const r = factor();
      if (r == null) return null;
      if (op === "/" && r === 0) return null;
      v = op === "*" ? v * r : v / r;
    }
    return v;
  };
  const expr = (): number | null => {
    let v = term();
    while (v != null && (toks[pos] === "+" || toks[pos] === "-")) {
      const op = toks[pos++];
      const r = term();
      if (r == null) return null;
      v = op === "+" ? v + r : v - r;
    }
    return v;
  };
  const v = expr();
  if (v == null || pos !== toks.length || !Number.isFinite(v)) return null;
  return Math.round(v * 1000) / 1000;
}

/** Số từ ô nhập (được phép tính); sai hoặc âm = 0 */
export function parseQtyInput(input: unknown): number {
  const v = evalQtyExpr(input);
  return v != null && v > 0 ? v : 0;
}

export function normalizeName(s: unknown): string {
  return String(s ?? "")
    .normalize("NFC")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
}

// ==================== ĐƠN VỊ ====================
// Khối lượng (g, kg) và thể tích (ml, l) đổi qua lại được; đơn vị khác (túi, ly, cái, phần…) là "đếm".
export type UnitCategory = "mass" | "volume" | "count";
export const MEASURE_UNITS = ["kg", "g", "l", "ml"] as const;

export function unitInfo(unit: unknown): { cat: UnitCategory; factor: number } {
  const u = String(unit ?? "").trim().toLowerCase();
  if (u === "g" || u === "gr" || u === "gram") return { cat: "mass", factor: 1 };
  if (u === "kg") return { cat: "mass", factor: 1000 };
  if (u === "ml") return { cat: "volume", factor: 1 };
  if (u === "l" || u === "lít" || u === "lit") return { cat: "volume", factor: 1000 };
  return { cat: "count", factor: 1 };
}

/** Lượng dùng tích lũy theo hàng: khối lượng (g), thể tích (ml), số đếm */
export interface Amount {
  mass: number;
  volume: number;
  count: number;
}
const zeroAmount = (): Amount => ({ mass: 0, volume: 0, count: 0 });

function amountOf(qty: number, unit: unknown): Amount {
  const u = unitInfo(unit);
  const a = zeroAmount();
  a[u.cat] = qty * u.factor;
  return a;
}

/** Đổi lượng tích lũy sang [unit] của dòng đối chiếu (kg → chia 1000…); khác nhóm đơn vị thì không đổi được = 0 */
export function amountIn(a: Amount, unit: unknown): number {
  const u = unitInfo(unit);
  const v = a[u.cat] / u.factor;
  return Math.round(v * 1000) / 1000;
}

// ==================== HÀNG THEO DÕI (định lượng) ====================
/**
 * Hàng ra / về (topping, nguyên liệu…): [unit] = đơn vị nhập Ra / Về (vd. kg);
 * 1 phần bán = [portionQty] [portionUnit] (vd. 35 g). Thiếu → 1 phần = 1 [unit].
 */
export interface GoodsItem {
  name: string;
  unit: string;
  portionQty: number;
  portionUnit: string;
  /** Định lượng mặc định khi topping CÓ SẴN trong trà (cùng đơn vị phần). Thiếu → bằng 1 phần thêm. */
  inDrinkQty?: number;
  /** Các món có sẵn topping này; [qty] riêng từng món (cùng đơn vị phần), thiếu → [inDrinkQty] */
  inDrinkProducts?: InDrinkProduct[];
}
export interface InDrinkProduct {
  productId: string;
  name: string;
  qty?: number;
}

/** Lượng có sẵn trong 1 ly của món [p] (đơn vị phần): riêng của món → mặc định có sẵn → 1 phần */
export function inDrinkQtyFor(it: GoodsItem, p: InDrinkProduct): number {
  if (p.qty && p.qty > 0) return p.qty;
  return it.inDrinkQty && it.inDrinkQty > 0 ? it.inDrinkQty : it.portionQty;
}

function inDrinkProductsFromRaw(raw: unknown): InDrinkProduct[] {
  const list = Array.isArray(raw) ? raw : raw && typeof raw === "object" ? Object.values(raw as Record<string, unknown>) : [];
  const out: InDrinkProduct[] = [];
  for (const v of list) {
    if (!v || typeof v !== "object") continue;
    const r = v as Record<string, unknown>;
    const name = String(r.name ?? "").trim();
    const productId = cleanId(r.productId);
    if (!name && !productId) continue;
    const q = Number(r.qty);
    out.push({ productId, name, ...(Number.isFinite(q) && q > 0 ? { qty: q } : {}) });
  }
  return out;
}
export const GOODS_ITEM_NODE = "goods_items";

export function goodsItemKey(name: string): string {
  return `n_${normalizeName(name)}`.replace(/[.#$/[\]]/g, "_");
}

export function goodsItemsFromRaw(raw: unknown): GoodsItem[] {
  const list = Array.isArray(raw) ? raw : raw && typeof raw === "object" ? Object.values(raw as Record<string, unknown>) : [];
  const out: GoodsItem[] = [];
  for (const v of list) {
    if (!v || typeof v !== "object") continue;
    const r = v as Record<string, unknown>;
    const name = String(r.name ?? "").trim();
    if (!name) continue;
    const unit = String(r.unit ?? "").trim();
    const pq = Number(r.portionQty);
    const dq = Number(r.inDrinkQty);
    out.push({
      name,
      unit,
      portionQty: Number.isFinite(pq) && pq > 0 ? pq : 1,
      portionUnit: String(r.portionUnit ?? "").trim() || unit,
      ...(Number.isFinite(dq) && dq > 0 ? { inDrinkQty: dq } : {}),
      ...(r.inDrinkProducts ? { inDrinkProducts: inDrinkProductsFromRaw(r.inDrinkProducts) } : {}),
    });
  }
  return out;
}

/** Mô tả định lượng: "1 phần = 35 g · ra / về theo kg" */
export function goodsItemLabel(it: GoodsItem): string {
  const unit = it.unit || "phần";
  const pu = it.portionUnit || unit;
  const inDrink = it.inDrinkQty && it.inDrinkQty > 0 ? ` · có sẵn trong trà = ${fmtQty(it.inDrinkQty)} ${pu}` : "";
  const n = it.inDrinkProducts?.length ?? 0;
  const prods = n > 0 ? ` · có sẵn trong ${n} món` : "";
  return `1 phần = ${fmtQty(it.portionQty)} ${pu}${inDrink}${prods} · ra / về theo ${unit}`;
}

// ==================== QUY ĐỔI MÓN ====================
/**
 * Bán 1 [productName] dùng thêm Σ thành phần (vd. Chanh 1L3 = 2 phần Túi chanh tươi; Trà chanh có sẵn 20 g Trân châu).
 * Thành phần [unit]: g / kg / ml / l = lượng cụ thể; trống / "phần" = số PHẦN của hàng đó (× định lượng 1 phần).
 * Chính món bán vẫn được tính số bán của nó.
 */
export interface GoodsConversionComponent {
  name: string;
  productId?: string;
  qty: number;
  unit?: string;
}
export interface GoodsConversion {
  productId: string;
  productName: string;
  components: GoodsConversionComponent[];
}
export const GOODS_CONVERSION_NODE = "goods_conversions";

/** Nguồn tạo nên số bán của 1 hàng (để hiện "gồm 4 Chanh 1L3 × 2 phần + 10 phần topping × 35 g") */
export interface SoldSource {
  label: string;
  plain: boolean;
}

export interface SoldLookup {
  byId: Map<string, Amount>;
  byName: Map<string, Amount>;
  sourcesById: Map<string, SoldSource[]>;
  sourcesByName: Map<string, SoldSource[]>;
  items: Map<string, GoodsItem>;
}

const round3 = (x: number) => Math.round(x * 1000) / 1000;
const cleanId = (v: unknown) => {
  const s = v == null ? "" : String(v).trim();
  return s && s !== "0" ? s : "";
};

/** Khóa lưu bộ quy đổi theo món bán */
export function conversionKey(productId: string, productName: string): string {
  const id = cleanId(productId);
  return (id ? `p_${id}` : `n_${normalizeName(productName)}`).replace(/[.#$/[\]]/g, "_");
}

export function conversionsFromRaw(raw: unknown): GoodsConversion[] {
  const list = Array.isArray(raw) ? raw : raw && typeof raw === "object" ? Object.values(raw as Record<string, unknown>) : [];
  const out: GoodsConversion[] = [];
  for (const v of list) {
    if (!v || typeof v !== "object") continue;
    const r = v as Record<string, unknown>;
    const productName = String(r.productName ?? "").trim();
    if (!productName) continue;
    const compsRaw = Array.isArray(r.components)
      ? r.components
      : r.components && typeof r.components === "object"
        ? Object.values(r.components as Record<string, unknown>)
        : [];
    const components: GoodsConversionComponent[] = [];
    for (const c of compsRaw) {
      if (!c || typeof c !== "object") continue;
      const cr = c as Record<string, unknown>;
      const name = String(cr.name ?? "").trim();
      const qty = Number(cr.qty);
      if (!name || !Number.isFinite(qty) || qty <= 0) continue;
      const unit = String(cr.unit ?? "").trim();
      components.push({
        name,
        ...(cleanId(cr.productId) ? { productId: cleanId(cr.productId) } : {}),
        qty,
        ...(unit ? { unit } : {}),
      });
    }
    if (components.length === 0) continue;
    out.push({ productId: cleanId(r.productId), productName, components });
  }
  return out;
}

/** Số thập phân dương (vd. 0,5 / 35, được phép tính) — 0 nếu sai */
export function parseFactor(input: unknown): number {
  return parseQtyInput(input);
}

/** Hiển thị số lượng: số nguyên giữ nguyên, số lẻ tối đa 3 chữ số (dấu phẩy) */
export function fmtQty(n: number): string {
  const r = Math.round(n * 1000) / 1000;
  return Number.isInteger(r) ? String(r) : r.toFixed(3).replace(/0+$/, "").replace(".", ",");
}

/** Lượng dùng cho [portions] phần của hàng [name] theo định lượng (không khai → [portions] đếm) */
function portionAmount(items: Map<string, GoodsItem>, name: string, portions: number): Amount {
  const it = items.get(normalizeName(name));
  if (!it) return amountOf(portions, "");
  return amountOf(portions * it.portionQty, it.portionUnit || it.unit);
}

/** Lượng dùng cho [portions] phần topping CÓ SẴN trong món (bộ quy đổi): theo định lượng "có sẵn trong trà" nếu đã khai */
function inDrinkAmount(items: Map<string, GoodsItem>, name: string, portions: number): Amount {
  const it = items.get(normalizeName(name));
  if (!it) return amountOf(portions, "");
  return amountOf(portions * (it.inDrinkQty && it.inDrinkQty > 0 ? it.inDrinkQty : it.portionQty), it.portionUnit || it.unit);
}

/** Tên topping khách chọn trong dòng món (mỗi lần xuất hiện = 1 phần / 1 món) */
function toppingNames(it: Record<string, unknown>): string[] {
  const raw = it.selectedToppings ?? it.toppings;
  const list = Array.isArray(raw) ? raw : raw && typeof raw === "object" ? Object.values(raw as Record<string, unknown>) : [];
  const out: string[] = [];
  for (const e of list) {
    if (e == null) continue;
    const name = typeof e === "object" ? String((e as { name?: unknown }).name ?? "").trim() : String(e).trim();
    if (name) out.push(name);
  }
  return out;
}

/**
 * Lượng đã bán theo hàng từ hóa đơn ĐÃ THANH TOÁN. [shiftId] có giá trị → chỉ hóa đơn thuộc ca đó (theo shiftId, hóa
 * đơn cũ không ghi ca thì theo người thu tiền + giờ thanh toán — cùng cách tính tiền ca két). Gồm:
 *  - món bán (× định lượng nếu món đó có khai định lượng),
 *  - topping khách chọn thêm (số phần × định lượng),
 *  - thành phần theo bộ quy đổi của món (vd. topping có sẵn trong trà).
 */
export function soldQtyLookup<S extends ShiftLike>(
  bills: readonly HistoryOrder[],
  opts?: {
    shiftId?: string | null;
    shifts?: readonly S[];
    conversions?: readonly GoodsConversion[];
    items?: readonly GoodsItem[];
  },
): SoldLookup {
  // 1. Gom số bán theo món + số phần topping
  const raw = new Map<string, { id: string; name: string; qty: number }>();
  const toppings = new Map<string, { name: string; qty: number }>();
  const shiftId = opts?.shiftId || "";
  for (const b of deduplicateBills([...bills])) {
    if (billStatusOf(b) !== "PAID") continue;
    if (shiftId) {
      const s = findBillShift(b as unknown as ShiftBillLike, opts?.shifts ?? []);
      if (!s || (s.id !== shiftId && s.shiftCode !== shiftId)) continue;
    }
    for (const it of extractBillItems(b)) {
      const q = Number(it.quantity ?? it.count ?? 1);
      if (!Number.isFinite(q) || q <= 0) continue;
      const id = cleanId(it.productId);
      const name = String(it.name ?? "").trim();
      const key = id ? `id:${id}` : `nm:${normalizeName(name)}`;
      const cur = raw.get(key);
      if (cur) cur.qty += q;
      else raw.set(key, { id, name, qty: q });
      for (const t of toppingNames(it as Record<string, unknown>)) {
        const tk = normalizeName(t);
        const tc = toppings.get(tk);
        if (tc) tc.qty += q;
        else toppings.set(tk, { name: t, qty: q });
      }
    }
  }

  const items = new Map<string, GoodsItem>();
  for (const it of opts?.items ?? []) items.set(normalizeName(it.name), it);
  // Topping / thành phần không ghi mã → lấy mã của món cùng tên đã bán (để dòng có mã vẫn cộng đủ)
  const idByName = new Map<string, string>();
  for (const r of raw.values()) if (r.id && r.name) idByName.set(normalizeName(r.name), r.id);
  const convById = new Map<string, GoodsConversion>();
  const convByName = new Map<string, GoodsConversion>();
  for (const c of opts?.conversions ?? []) {
    if (c.productId) convById.set(c.productId, c);
    convByName.set(normalizeName(c.productName), c);
  }

  const out: SoldLookup = { byId: new Map(), byName: new Map(), sourcesById: new Map(), sourcesByName: new Map(), items };
  const addTo = (map: Map<string, Amount>, key: string, a: Amount) => {
    const cur = map.get(key) || zeroAmount();
    map.set(key, { mass: round3(cur.mass + a.mass), volume: round3(cur.volume + a.volume), count: round3(cur.count + a.count) });
  };
  const add = (rawId: string, name: string, a: Amount, src: SoldSource) => {
    // Ưu tiên mã món THEO HÓA ĐƠN (cùng tên): bộ quy đổi / thực đơn web có thể ghi mã khóa khác mã số trên hóa đơn
    // → bán lẻ + quy đổi của cùng món phải dồn về một chỗ
    const id = idByName.get(normalizeName(name)) || rawId || "";
    if (id) {
      addTo(out.byId, id, a);
      out.sourcesById.set(id, [...(out.sourcesById.get(id) || []), src]);
    }
    const nm = normalizeName(name);
    if (nm) {
      addTo(out.byName, nm, a);
      out.sourcesByName.set(nm, [...(out.sourcesByName.get(nm) || []), src]);
    }
  };
  const portionLabel = (name: string) => {
    const it = items.get(normalizeName(name));
    return it ? ` × ${fmtQty(it.portionQty)} ${it.portionUnit || it.unit}` : "";
  };
  const inDrinkLabel = (name: string) => {
    const it = items.get(normalizeName(name));
    if (!it) return "";
    const q = it.inDrinkQty && it.inDrinkQty > 0 ? it.inDrinkQty : it.portionQty;
    return ` × ${fmtQty(q)} ${it.portionUnit || it.unit}`;
  };

  for (const r of raw.values()) {
    // Chính món bán
    const self = portionAmount(items, r.name, r.qty);
    const selfLabel = portionLabel(r.name);
    add(r.id, r.name, self, { label: `${fmtQty(r.qty)} ${r.name}${selfLabel}`, plain: !selfLabel });
    // Thành phần theo bộ quy đổi
    const conv = (r.id && convById.get(r.id)) || convByName.get(normalizeName(r.name));
    // Topping có sẵn khai ở định lượng (chọn món). Món đã khai topping đó ở bộ quy đổi → theo bộ quy đổi (không tính trùng)
    const inConv = new Set((conv?.components ?? []).map((c) => normalizeName(c.name)));
    for (const it of items.values()) {
      const p = (it.inDrinkProducts ?? []).find(
        (x) => (r.id && x.productId === r.id) || (!!x.name && normalizeName(x.name) === normalizeName(r.name)),
      );
      if (!p || inConv.has(normalizeName(it.name))) continue;
      const q = inDrinkQtyFor(it, p);
      const pu = it.portionUnit || it.unit;
      add("", it.name, amountOf(r.qty * q, pu), { label: `${fmtQty(r.qty)} ${r.name} × ${fmtQty(q)} ${pu} có sẵn`, plain: false });
    }
    if (!conv) continue;
    for (const c of conv.components) {
      const measured = unitInfo(c.unit).cat !== "count";
      const a = measured ? amountOf(r.qty * c.qty, c.unit) : inDrinkAmount(items, c.name, r.qty * c.qty);
      const label = measured
        ? `${fmtQty(r.qty)} ${r.name} × ${fmtQty(c.qty)} ${c.unit}`
        : `${fmtQty(r.qty)} ${r.name} × ${fmtQty(c.qty)} phần${inDrinkLabel(c.name)}`;
      add(c.productId || "", c.name, a, { label, plain: false });
    }
  }
  for (const t of toppings.values()) {
    add("", t.name, portionAmount(items, t.name, t.qty), {
      label: `${fmtQty(t.qty)} phần topping${portionLabel(t.name)}`,
      plain: false,
    });
  }
  return out;
}

/** Đơn vị Ra / Về của dòng: theo định lượng đã khai, không có thì theo dòng */
export function lineUnit(line: Pick<GoodsCheckLine, "productName" | "unit">, sold: Pick<SoldLookup, "items">): string {
  return sold.items.get(normalizeName(line.productName))?.unit || line.unit || "";
}

export function soldQtyFor(line: Pick<GoodsCheckLine, "productId" | "productName" | "unit">, sold: SoldLookup): number {
  const id = cleanId(line.productId);
  const a = (id && sold.byId.get(id)) || sold.byName.get(normalizeName(line.productName));
  return a ? amountIn(a, lineUnit(line, sold)) : 0;
}

/** Nguồn số bán của 1 hàng — chỉ trả khi không phải toàn bán thẳng chính nó */
export function soldSourcesFor(line: Pick<GoodsCheckLine, "productId" | "productName">, sold: SoldLookup): SoldSource[] {
  const id = cleanId(line.productId);
  const list = id && sold.sourcesById.has(id) ? sold.sourcesById.get(id)! : sold.sourcesByName.get(normalizeName(line.productName)) || [];
  return list.some((s) => !s.plain) ? list : [];
}

export function evaluateGoodsCheck(
  lines: readonly GoodsCheckLine[],
  sold: SoldLookup,
): { rows: GoodsCheckRow[]; mismatchCount: number } {
  const rows = lines.map((l) => {
    const outQty = Math.max(0, Number(l.outQty) || 0);
    const returnQty = Math.max(0, Number(l.returnQty) || 0);
    const usedQty = round3(outQty - returnQty);
    const soldQty = soldQtyFor(l, sold);
    return { ...l, unit: lineUnit(l, sold) || undefined, outQty, returnQty, usedQty, soldQty, diff: round3(usedQty - soldQty) };
  });
  // Không cộng chênh lệch các dòng với nhau (khác đơn vị: kg, túi…) — đếm số dòng lệch
  return { rows, mismatchCount: rows.filter((r) => Math.abs(r.diff) >= 0.0005).length };
}

/** Nhãn chênh lệch: "Khớp" / "Thiếu 3" / "Dư 2" */
export function diffLabel(diff: number, unit?: string): string {
  if (Math.abs(diff) < 0.0005) return "Khớp";
  const u = unit ? ` ${unit}` : "";
  return diff > 0 ? `Thiếu ${fmtQty(diff)}${u}` : `Dư ${fmtQty(-diff)}${u}`;
}

/** Tóm tắt phiếu: "Khớp" / "2 món lệch" (phiếu cũ chỉ có totalDiff) */
export function checkSummaryLabel(mismatchCount: number | undefined, totalDiff?: number): string {
  if (mismatchCount == null) return diffLabel(totalDiff || 0);
  return mismatchCount === 0 ? "Khớp" : `${mismatchCount} món lệch`;
}

/** Đọc lines từ RTDB (mảng hoặc object) */
export function linesFromDoc(raw: unknown): GoodsCheckLine[] {
  const list = Array.isArray(raw) ? raw : raw && typeof raw === "object" ? Object.values(raw as Record<string, unknown>) : [];
  const out: GoodsCheckLine[] = [];
  for (const v of list) {
    if (!v || typeof v !== "object") continue;
    const r = v as Record<string, unknown>;
    const name = String(r.productName ?? "").trim();
    if (!name) continue;
    out.push({
      productId: String(r.productId ?? ""),
      productName: name,
      unit: r.unit ? String(r.unit) : undefined,
      outQty: Math.max(0, Number(r.outQty) || 0),
      returnQty: Math.max(0, Number(r.returnQty) || 0),
    });
  }
  return out;
}
