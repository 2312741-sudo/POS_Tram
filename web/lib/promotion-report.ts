/**
 * Báo cáo khuyến mãi theo chiến dịch — hàm thuần.
 *
 * Nguồn: bill.discounts[] của hóa đơn PAID. Mỗi phần tử (hợp đồng mới) có
 *   campaignId, campaignName, programCode, campaignType, voucherCode, amount;
 * dữ liệu cũ có thể chỉ có promoId / promoCode / promoName / name / description.
 * Nhóm theo campaignId → promoId → mã (programCode/promoCode) → tên.
 */
import { discountStaffShares, discountComboCount, discountApplier, discountCountsBill, sameStaff } from "./promo-attribution";
import { deduplicateBills, getBillTimestamp, isRevenueBill, type HistoryOrder } from "./reports";

export interface CampaignBillRow {
  billId: string;
  billCode: string;
  timestamp: number;
  tableName: string;
  voucherCode: string;
  discount: number;
  finalAmount: number;
  staff: string;
  storeCode?: string;
  /** Số điểm tích lũy khách đã đổi trên hóa đơn này (chỉ dòng "Đổi điểm tích lũy") */
  pointsUsed?: number;
  /** Số lượng combo áp dụng trên hóa đơn này */
  comboCount?: number;
  /** false = nhân viên này không bấm khuyến mãi trên hóa đơn → không tính Số HĐ / doanh thu HĐ cho họ */
  ownsBill?: boolean;
}

/** Số liệu khuyến mãi theo nhân viên (người thanh toán / áp dụng khuyến mãi trên hóa đơn) */
export interface StaffPromoRow {
  staff: string;
  billCount: number;
  comboCount: number;
  totalDiscount: number;
  revenue: number;
  vouchersUsed: number;
  pointsUsed: number;
}

export const UNKNOWN_PROMO_STAFF = "Không rõ";

/**
 * Gộp các dòng hóa đơn theo nhân viên. Tiền giảm / combo: theo người bấm món. Số HĐ và doanh thu HĐ: chỉ người BẤM
 * KHUYẾN MÃI (dòng ownsBill !== false), mỗi hóa đơn một lần.
 */
export function staffBreakdown(rows: CampaignBillRow[]): StaffPromoRow[] {
  const map = new Map<string, StaffPromoRow & { _bills: Set<string> }>();
  for (const r of rows) {
    const name = (r.staff || "").trim() || UNKNOWN_PROMO_STAFF;
    let e = map.get(name);
    if (!e) {
      e = { staff: name, billCount: 0, comboCount: 0, totalDiscount: 0, revenue: 0, vouchersUsed: 0, pointsUsed: 0, _bills: new Set() };
      map.set(name, e);
    }
    e.totalDiscount += r.discount;
    e.comboCount += r.comboCount || 0;
    e.pointsUsed += r.pointsUsed || 0;
    e.vouchersUsed += r.voucherCode ? r.voucherCode.split(", ").filter(Boolean).length : 0;
    if (r.ownsBill !== false && !e._bills.has(r.billId)) {
      e._bills.add(r.billId);
      e.billCount += 1;
      e.revenue += r.finalAmount;
    }
  }
  return Array.from(map.values())
    .map((e) => {
      const { _bills, ...rest } = e;
      void _bills;
      return rest;
    })
    .sort((a, b) => b.totalDiscount - a.totalDiscount || a.staff.localeCompare(b.staff, "vi"));
}

export interface CampaignSummary {
  key: string;
  campaignId: string;
  name: string;
  code: string;
  type: string;
  typeLabel: string;
  billCount: number;
  /** Tổng số lượng combo được áp dụng */
  comboCount: number;
  totalDiscount: number;
  /** Doanh thu (finalAmount) của các hóa đơn có áp dụng chiến dịch */
  revenue: number;
  /** Số lượt dùng voucher (dòng giảm giá có voucherCode) */
  vouchersUsed: number;
  voucherCodes: string[];
  bills: CampaignBillRow[];
  /** Số liệu theo nhân viên của riêng chương trình này */
  staffRows: StaffPromoRow[];
  /** Tổng điểm khách đã đổi (chỉ dòng "Đổi điểm tích lũy") */
  pointsUsed?: number;
}

export interface CampaignReport {
  campaigns: CampaignSummary[];
  /** Số liệu khuyến mãi theo nhân viên trên toàn báo cáo */
  staffTotals: StaffPromoRow[];
  totalDiscount: number;
  /** Số hóa đơn (không trùng) có ít nhất một khuyến mãi */
  billCount: number;
  /** Tổng số combo được áp dụng toàn kỳ */
  comboCount: number;
  revenue: number;
  vouchersUsed: number;
  /** Tổng điểm tích lũy khách đã đổi trong kỳ */
  pointsUsed: number;
}

/** Khóa dòng "Đổi điểm tích lũy" trong báo cáo khuyến mãi */
export const POINTS_ROW_KEY = "points:redeem";

const str = (v: unknown) => (v == null ? "" : String(v).trim());

export const CAMPAIGN_TYPE_LABELS: Record<string, string> = {
  BILLDISCOUNT: "Giảm giá đơn hàng",
  ORDERVALUEITEMBENEFIT: "Tặng / giảm món theo giá trị đơn",
  BUYXGETY: "Mua X tặng Y",
  ITEMPRICERULE: "Đồng giá / đồng giảm",
  POINTS: "Đổi điểm tích lũy",
};

export function campaignTypeLabel(type: string): string {
  const k = type.toUpperCase().replace(/[^A-Z]/g, "");
  if (!k) return "Khuyến mãi (dữ liệu cũ)";
  return CAMPAIGN_TYPE_LABELS[k] || type;
}

interface DiscountLike {
  campaignId?: unknown;
  campaignName?: unknown;
  programCode?: unknown;
  campaignType?: unknown;
  voucherCode?: unknown;
  promoId?: unknown;
  promoCode?: unknown;
  promoName?: unknown;
  name?: unknown;
  description?: unknown;
  amount?: unknown;
  comboCount?: unknown;
}

/** Khóa nhóm + thông tin hiển thị của một dòng giảm giá */
export function campaignIdentity(d: DiscountLike): { key: string; campaignId: string; name: string; code: string; type: string } {
  const campaignId = str(d.campaignId) || str(d.promoId);
  const name = str(d.campaignName) || str(d.promoName) || str(d.name) || str(d.description);
  const code = str(d.programCode) || str(d.promoCode);
  const key = campaignId ? `id:${campaignId}` : code ? `code:${code}` : name ? `name:${name}` : "unknown";
  return { key, campaignId, name: name || code || "Khuyến mãi không rõ", code, type: str(d.campaignType) };
}

function discountsOf(b: HistoryOrder): DiscountLike[] {
  const d = b.discounts as unknown;
  if (Array.isArray(d)) return d.filter((x) => x && typeof x === "object") as DiscountLike[];
  if (d && typeof d === "object") return Object.values(d as Record<string, unknown>).filter((x) => x && typeof x === "object") as DiscountLike[];
  return [];
}

/**
 * Chỉ giữ MỘT chương trình (theo key của campaignIdentity / POINTS_ROW_KEY) trên mỗi hóa đơn — để báo cáo (gồm bảng
 * theo nhân viên) tính riêng chương trình đó, vd riêng combo bánh + nước. "ALL" = giữ nguyên.
 */
export function onlyCampaign(bills: HistoryOrder[], key: string): HistoryOrder[] {
  if (!key || key === "ALL") return bills;
  const out: HistoryOrder[] = [];
  for (const b of bills) {
    if (key === POINTS_ROW_KEY) {
      if (Number(b.pointsDiscount) > 0 || Number(b.pointsUsed) > 0) out.push({ ...b, discounts: [] });
      continue;
    }
    const ds = discountsOf(b).filter((d) => campaignIdentity(d).key === key);
    if (ds.length > 0) out.push({ ...b, discounts: ds as HistoryOrder["discounts"], pointsDiscount: 0, pointsUsed: 0 });
  }
  return out;
}

/** Tổng hợp khuyến mãi theo chiến dịch cho các hóa đơn PAID */
export function calculateCampaignReport(bills: HistoryOrder[]): CampaignReport {
  const map = new Map<string, CampaignSummary & { _bills: Map<string, CampaignBillRow>; _counted: Set<string>; _codes: Set<string>; _staff: CampaignBillRow[] }>();
  const promoBills = new Map<string, number>();
  let vouchersUsed = 0;
  let totalDiscount = 0;
  let totalComboCount = 0;

  for (const b of deduplicateBills(bills)) {
    if (!isRevenueBill(b)) continue;
    const discounts = discountsOf(b);
    if (discounts.length === 0) continue;
    const finalAmount = Number(b.finalAmount != null ? b.finalAmount : b.totalAmount || 0) || 0;
    let billCounted = false;
    for (const d of discounts) {
      const amount = Math.max(0, Number(d.amount) || 0);
      const comboCount = discountComboCount(d as never);
      const id = campaignIdentity(d);
      let c = map.get(id.key);
      if (!c) {
        c = {
          key: id.key,
          campaignId: id.campaignId,
          name: id.name,
          code: id.code,
          type: id.type,
          typeLabel: campaignTypeLabel(id.type),
          billCount: 0,
          comboCount: 0,
          totalDiscount: 0,
          revenue: 0,
          vouchersUsed: 0,
          voucherCodes: [],
          bills: [],
          staffRows: [],
          _bills: new Map(),
          _counted: new Set(),
          _codes: new Set(),
          _staff: [],
        };
        map.set(id.key, c);
      }
      if (!c.code && id.code) c.code = id.code;
      if (!c.type && id.type) {
        c.type = id.type;
        c.typeLabel = campaignTypeLabel(id.type);
      }
      const voucher = str(d.voucherCode);
      // Theo NGƯỜI BẤM MÓN được ưu đãi (staffShares lưu lúc thanh toán; hóa đơn cũ: người bấm duy nhất / thu ngân)
      const shares = discountStaffShares(b, d as never);
      const staffNames = Array.from(new Set(shares.map((s) => s.n || s.u).filter(Boolean)));
      // Số HĐ tính cho NGƯỜI BẤM KHUYẾN MÃI (appliedBy; khuyến mãi tự áp / hóa đơn cũ → thu ngân)
      const counts = discountCountsBill(d);
      const owner = counts ? discountApplier(b, d as never) : null;
      let ownerSeen = false;
      shares.forEach((sh, i) => {
        const own = !!owner && sameStaff(sh, owner);
        if (own) ownerSeen = true;
        c!._staff.push({
          billId: b.id, billCode: b.billCode || b.orderCode || b.id, timestamp: getBillTimestamp(b), tableName: b.tableName || "",
          voucherCode: i === 0 ? voucher : "", discount: sh.amount, comboCount: sh.combo > 0 ? sh.combo : undefined, finalAmount,
          staff: sh.n || sh.u, storeCode: b.storeCode, ownsBill: own,
        });
      });
      if (owner && !ownerSeen) {
        // Người bấm khuyến mãi không bấm món nào được giảm → vẫn có dòng (0đ) để tính Số HĐ
        c._staff.push({
          billId: b.id, billCode: b.billCode || b.orderCode || b.id, timestamp: getBillTimestamp(b), tableName: b.tableName || "",
          voucherCode: "", discount: 0, finalAmount, staff: owner.n || owner.u, storeCode: b.storeCode, ownsBill: true,
        });
      }
      c.totalDiscount += amount;
      totalDiscount += amount;
      if (comboCount > 0) {
        c.comboCount += comboCount;
        totalComboCount += comboCount;
      }
      if (counts && !c._counted.has(b.id)) {
        c._counted.add(b.id);
        c.billCount += 1;
        c.revenue += finalAmount;
      }
      if (counts) billCounted = true;
      if (voucher) {
        c.vouchersUsed += 1;
        vouchersUsed += 1;
        c._codes.add(voucher);
      }
      const row = c._bills.get(b.id);
      if (row) {
        row.discount += amount;
        if (comboCount > 0) row.comboCount = (row.comboCount || 0) + comboCount;
        if (voucher && !row.voucherCode.split(", ").includes(voucher)) {
          row.voucherCode = row.voucherCode ? `${row.voucherCode}, ${voucher}` : voucher;
        }
      } else {
        c._bills.set(b.id, {
          billId: b.id,
          billCode: b.billCode || b.orderCode || b.id,
          timestamp: getBillTimestamp(b),
          tableName: b.tableName || "",
          voucherCode: voucher,
          discount: amount,
          comboCount: comboCount > 0 ? comboCount : undefined,
          finalAmount,
          staff: staffNames.join(", ") || b.cashierName || b.staffFullName || b.staffUsername || "",
          storeCode: b.storeCode,
        });
      }
    }
    if (billCounted) promoBills.set(b.id, finalAmount);
  }

  // Đổi điểm tích lũy: coi là một "chương trình" riêng trong báo cáo khuyến mãi (từ bill.pointsDiscount / pointsUsed)
  let pointsUsedTotal = 0;
  for (const b of deduplicateBills(bills)) {
    if (!isRevenueBill(b)) continue;
    const pDisc = Math.max(0, Number(b.pointsDiscount) || 0);
    const pUsed = Math.max(0, Math.trunc(Number(b.pointsUsed) || 0));
    if (pDisc <= 0 && pUsed <= 0) continue;
    const finalAmount = Number(b.finalAmount != null ? b.finalAmount : b.totalAmount || 0) || 0;
    let c = map.get(POINTS_ROW_KEY);
    if (!c) {
      c = {
        key: POINTS_ROW_KEY, campaignId: "", name: "Đổi điểm tích lũy", code: "DOI_DIEM", type: "POINTS", typeLabel: campaignTypeLabel("POINTS"),
        billCount: 0, comboCount: 0, totalDiscount: 0, revenue: 0, vouchersUsed: 0, voucherCodes: [], bills: [], staffRows: [], pointsUsed: 0, _bills: new Map(), _counted: new Set(), _codes: new Set(), _staff: [],
      };
      map.set(POINTS_ROW_KEY, c);
    }
    c.totalDiscount += pDisc;
    c.pointsUsed = (c.pointsUsed ?? 0) + pUsed;
    c.billCount += 1;
    c.revenue += finalAmount;
    pointsUsedTotal += pUsed;
    totalDiscount += pDisc;
    const pointsRow: CampaignBillRow = {
      billId: b.id, billCode: b.billCode || b.orderCode || b.id, timestamp: getBillTimestamp(b), tableName: b.tableName || "",
      voucherCode: "", discount: pDisc, finalAmount, staff: b.cashierName || b.staffFullName || b.staffUsername || "", storeCode: b.storeCode, pointsUsed: pUsed,
    };
    c._bills.set(b.id, pointsRow);
    c._staff.push(pointsRow); // đổi điểm áp cho cả hóa đơn → tính cho thu ngân
    promoBills.set(b.id, finalAmount);
  }

  const campaigns: (CampaignSummary & { _staff: CampaignBillRow[] })[] = Array.from(map.values())
    .map((c) => {
      const { _bills, _counted, _codes, _staff, ...rest } = c;
      void _counted;
      const billRows = Array.from(_bills.values()).sort((a, b) => b.timestamp - a.timestamp);
      return {
        ...rest,
        voucherCodes: Array.from(_codes).sort(),
        bills: billRows,
        staffRows: staffBreakdown(_staff),
        _staff,
      };
    })
    .sort((a, b) => b.totalDiscount - a.totalDiscount || a.name.localeCompare(b.name, "vi"));

  const staffTotals = staffBreakdown(campaigns.flatMap((c) => c._staff));
  return {
    campaigns: campaigns.map(({ _staff, ...rest }) => {
      void _staff;
      return rest;
    }),
    staffTotals,
    totalDiscount,
    billCount: promoBills.size,
    comboCount: totalComboCount,
    revenue: Array.from(promoBills.values()).reduce((s, v) => s + v, 0),
    vouchersUsed,
    pointsUsed: pointsUsedTotal,
  };
}
