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

export interface SoldLookup {
  byId: Map<string, number>;
  byName: Map<string, number>;
}

/**
 * Số đã bán theo món từ hóa đơn ĐÃ THANH TOÁN. [shiftId] có giá trị → chỉ hóa đơn thuộc ca đó (theo shiftId, hóa đơn
 * cũ không ghi ca thì theo người thu tiền + giờ thanh toán — cùng cách tính tiền ca két).
 */
export function soldQtyLookup<S extends ShiftLike>(
  bills: readonly HistoryOrder[],
  opts?: { shiftId?: string | null; shifts?: readonly S[] },
): SoldLookup {
  const byId = new Map<string, number>();
  const byName = new Map<string, number>();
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
      const id = it.productId != null && String(it.productId).trim() !== "" && String(it.productId) !== "0"
        ? String(it.productId).trim()
        : "";
      if (id) byId.set(id, (byId.get(id) || 0) + q);
      const nm = normalizeName(it.name);
      if (nm) byName.set(nm, (byName.get(nm) || 0) + q);
    }
  }
  return { byId, byName };
}

export function soldQtyFor(line: Pick<GoodsCheckLine, "productId" | "productName">, sold: SoldLookup): number {
  const id = String(line.productId ?? "").trim();
  if (id && sold.byId.has(id)) return sold.byId.get(id) || 0;
  return sold.byName.get(normalizeName(line.productName)) || 0;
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
    return { ...l, outQty, returnQty, usedQty, soldQty, diff: usedQty - soldQty };
  });
  const sum = (f: (r: GoodsCheckRow) => number) => rows.reduce((s, r) => s + f(r), 0);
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
  if (diff === 0) return "Khớp";
  return diff > 0 ? `Thiếu ${diff}` : `Dư ${-diff}`;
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
