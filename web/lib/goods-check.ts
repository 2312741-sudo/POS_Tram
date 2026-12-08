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

/** Số nhập: chỉ lấy chữ số, rỗng = 0 */
export function parseQty(input: unknown): number {
  const digits = String(input ?? "").replace(/[^0-9]/g, "");
  if (!digits) return 0;
  const n = Number(digits.slice(0, 9));
  return Number.isFinite(n) ? n : 0;
}

export function normalizeName(s: unknown): string {
  return String(s ?? "")
    .normalize("NFC")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
}

/** Món bán là GỘP của hàng theo dõi: bán 1 [productName] = Σ qty × từng thành phần (vd. Chanh 1L3 = 2 Túi chanh tươi). */
export interface GoodsConversionComponent {
  name: string;
  productId?: string;
  qty: number;
}
export interface GoodsConversion {
  productId: string;
  productName: string;
  components: GoodsConversionComponent[];
}
export const GOODS_CONVERSION_NODE = "goods_conversions";

/** Nguồn tạo nên số bán của 1 hàng theo dõi: [qty] phần [name] × [factor] */
export interface SoldSource {
  name: string;
  qty: number;
  factor: number;
}

export interface SoldLookup {
  byId: Map<string, number>;
  byName: Map<string, number>;
  sourcesById: Map<string, SoldSource[]>;
  sourcesByName: Map<string, SoldSource[]>;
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
      components.push({ name, ...(cleanId(cr.productId) ? { productId: cleanId(cr.productId) } : {}), qty });
    }
    if (components.length === 0) continue;
    out.push({ productId: cleanId(r.productId), productName, components });
  }
  return out;
}

/** Số thập phân (vd. 0,5 túi) — dấu phẩy hoặc chấm; tối đa 3 số lẻ */
export function parseFactor(input: unknown): number {
  const s = String(input ?? "").trim().replace(",", ".").replace(/[^0-9.]/g, "");
  const n = Number(s);
  return Number.isFinite(n) && n > 0 ? round3(n) : 0;
}

/** Hiển thị số lượng: số nguyên giữ nguyên, số lẻ tối đa 2 chữ số (dấu phẩy) */
export function fmtQty(n: number): string {
  const r = Math.round(n * 100) / 100;
  return Number.isInteger(r) ? String(r) : r.toFixed(2).replace(/0+$/, "").replace(".", ",");
}

/**
 * Số đã bán theo hàng từ hóa đơn ĐÃ THANH TOÁN. [shiftId] có giá trị → chỉ hóa đơn thuộc ca đó (theo shiftId, hóa đơn
 * cũ không ghi ca thì theo người thu tiền + giờ thanh toán — cùng cách tính tiền ca két).
 * Món có bộ quy đổi → số bán được tính cho TỪNG THÀNH PHẦN (× hệ số), không tính cho chính món đó.
 */
export function soldQtyLookup<S extends ShiftLike>(
  bills: readonly HistoryOrder[],
  opts?: { shiftId?: string | null; shifts?: readonly S[]; conversions?: readonly GoodsConversion[] },
): SoldLookup {
  // 1. Gom số bán theo món
  const raw = new Map<string, { id: string; name: string; qty: number }>();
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
    }
  }

  // 2. Bộ quy đổi theo mã món / tên món
  const convById = new Map<string, GoodsConversion>();
  const convByName = new Map<string, GoodsConversion>();
  for (const c of opts?.conversions ?? []) {
    if (c.productId) convById.set(c.productId, c);
    convByName.set(normalizeName(c.productName), c);
  }

  const out: SoldLookup = { byId: new Map(), byName: new Map(), sourcesById: new Map(), sourcesByName: new Map() };
  const add = (id: string, name: string, amount: number, src: SoldSource) => {
    if (id) {
      out.byId.set(id, round3((out.byId.get(id) || 0) + amount));
      out.sourcesById.set(id, [...(out.sourcesById.get(id) || []), src]);
    }
    const nm = normalizeName(name);
    if (nm) {
      out.byName.set(nm, round3((out.byName.get(nm) || 0) + amount));
      out.sourcesByName.set(nm, [...(out.sourcesByName.get(nm) || []), src]);
    }
  };
  for (const r of raw.values()) {
    const conv = (r.id && convById.get(r.id)) || convByName.get(normalizeName(r.name));
    if (conv) {
      for (const c of conv.components) add(c.productId || "", c.name, r.qty * c.qty, { name: r.name, qty: r.qty, factor: c.qty });
    } else {
      add(r.id, r.name, r.qty, { name: r.name, qty: r.qty, factor: 1 });
    }
  }
  return out;
}

export function soldQtyFor(line: Pick<GoodsCheckLine, "productId" | "productName">, sold: SoldLookup): number {
  const id = cleanId(line.productId);
  if (id && sold.byId.has(id)) return sold.byId.get(id) || 0;
  return sold.byName.get(normalizeName(line.productName)) || 0;
}

/** Nguồn số bán của 1 hàng — chỉ trả khi có món GỘP góp vào (để hiện "gồm 4 Chanh 1L3 × 2") */
export function soldSourcesFor(line: Pick<GoodsCheckLine, "productId" | "productName">, sold: SoldLookup): SoldSource[] {
  const id = cleanId(line.productId);
  const list = id && sold.sourcesById.has(id) ? sold.sourcesById.get(id)! : sold.sourcesByName.get(normalizeName(line.productName)) || [];
  return list.some((s) => s.factor !== 1 || normalizeName(s.name) !== normalizeName(line.productName)) ? list : [];
}

export function evaluateGoodsCheck(
  lines: readonly GoodsCheckLine[],
  sold: SoldLookup,
): { rows: GoodsCheckRow[]; totalOut: number; totalReturn: number; totalUsed: number; totalSold: number; totalDiff: number } {
  const rows = lines.map((l) => {
    const outQty = Math.max(0, Number(l.outQty) || 0);
    const returnQty = Math.max(0, Number(l.returnQty) || 0);
    const usedQty = outQty - returnQty;
    const soldQty = soldQtyFor(l, sold);
    return { ...l, outQty, returnQty, usedQty, soldQty, diff: round3(usedQty - soldQty) };
  });
  const sum = (f: (r: GoodsCheckRow) => number) => round3(rows.reduce((s, r) => s + f(r), 0));
  return {
    rows,
    totalOut: sum((r) => r.outQty),
    totalReturn: sum((r) => r.returnQty),
    totalUsed: sum((r) => r.usedQty),
    totalSold: sum((r) => r.soldQty),
    totalDiff: sum((r) => r.diff),
  };
}

/** Nhãn chênh lệch: "Khớp" / "Thiếu 3" / "Dư 2" */
export function diffLabel(diff: number): string {
  if (Math.abs(diff) < 0.005) return "Khớp";
  return diff > 0 ? `Thiếu ${fmtQty(diff)}` : `Dư ${fmtQty(-diff)}`;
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
