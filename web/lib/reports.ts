import { buildToppingLookup, splitBillLines, productMergeKey } from "./topping-split";
import { resolveProductCode } from "./product-code";
import { businessDateOf, businessDayStartFor } from "./business-day";
/**
 * POS Trạm - Core Financial & Analytical Reports Engine
 * Tuân thủ chuẩn DOCS-REPORT-SPEC-2026-01 (REPORT SPEC v2.0.0)
 * Pure TypeScript functions, độc lập hoàn toàn với React, có thể kiểm thử 100%.
 */
import { lineGross as rawLineGross, type RawOrderLine } from "./order-math";
import { billDeletedItems, deletionReportFromBills, isUnpaidCancelledBill } from "./item-deletion";

export interface OrderItem {
  id?: number | string;
  productId?: number | string;
  productCode?: string;
  code?: string;
  name: string;
  price: number;
  quantity?: number;
  count?: number;
  unit?: string;
  category?: string;
  selectedSize?: string;
  selectedSugar?: string;
  selectedIce?: string;
  selectedToppings?: unknown[];
  toppingPrice?: number;
  sizeExtraPrice?: number;
  unitPrice?: number;
  /** Tổng giảm CẢ DÒNG (dữ liệu cũ: luôn là giảm cả dòng, không nhân quantity) */
  discountAmount?: number;
  /** Tổng giảm của dòng lưu tường minh (dữ liệu mới) — ưu tiên hơn discountAmount */
  lineDiscountTotal?: number;
  /** Số phần trong dòng được giảm (0..quantity); thiếu = dữ liệu cũ, coi như tất cả */
  discountedQuantity?: number;
  discountPercent?: number;
  discountUnitAmount?: number;
  lineGrossAmount?: number;
  lineTotal?: number;
  costPrice?: number;
  unitCost?: number;
  lineCostPrice?: number;
  orderedBy?: string;
  orderedByName?: string;
  orderedAt?: number | string;
  optionsSummary?: string;
  note?: string;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any -- payload RTDB mở (Flutter/Web cũ thêm trường tự do)
  [key: string]: any;
}

export interface HistoryOrder {
  id: string;
  storeCode?: string;
  storeName?: string;
  billCode?: string;
  orderCode?: string;
  tableName?: string;
  zone?: string;
  guestCount?: number;
  paymentMethod?: string;
  status?: string; // 'PAID' | 'CANCELLED' | 'REFUNDED' | 'OPEN'
  totalAmount?: number;
  finalAmount?: number;
  subTotal?: number;
  discountAmount?: number;
  totalDiscount?: number;
  itemDiscounts?: number;
  billDiscounts?: number;
  pointsDiscount?: number;
  pointsUsed?: number;
  customerId?: string;
  customerName?: string;
  customerPhone?: string;
  vatRate?: number;
  vatAmount?: number;
  refundAmount?: number;
  cogs?: number;
  timestamp?: number | string;
  createdAt?: number | string;
  closedAt?: number | string;
  username?: string;
  createdBy?: string;
  creatorName?: string;
  staffFullName?: string;
  staffUsername?: string;
  cashierName?: string;
  orderStaff?: string;
  shiftId?: string;
  parentBillId?: string | null;
  mergedTableNames?: string[] | null;
  notes?: string;
  cancelReason?: string;
  cancellationReason?: string;
  cancelledAt?: number;
  cancelledBy?: string;
  discounts?: Array<{
    promoId?: string;
    promoCode?: string;
    description?: string;
    promoName?: string;
    amount?: number;
    [key: string]: unknown;
  }>;
  items?: OrderItem[];
  itemsJson?: string;
  paymentSplits?: Array<{ method: string; amount: number; reference?: string }>;
  actionLogs?: Array<{ timestamp: number | string; staffUsername?: string; staffFullName?: string; action: string; details: string }>;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any -- payload RTDB mở (Flutter/Web cũ thêm trường tự do)
  [key: string]: any;
}

export interface TableItem {
  id: string;
  name: string;
  zone: string;
  inUse?: boolean;
  guestCount?: number;
  storeCode?: string;
  storeName?: string;
  [key: string]: unknown;
}

export interface CashShiftItem {
  id?: string;
  shiftId?: string;
  shiftCode: string;
  shiftName?: string;
  storeCode?: string;
  staffUid?: string;
  staffUsername: string;
  staffFullName: string;
  openedAt: number;
  closedAt?: number | null;
  initialCash: number;
  totalCashSales?: number;
  totalQrSales?: number;
  totalCardSales?: number;
  cashIn: number;
  cashOut: number;
  cashSales?: number;
  qrSales?: number;
  cardSales?: number;
  totalSales?: number;
  refundCash?: number;
  expectedCash?: number;
  actualCash?: number | null;
  difference?: number;
  status: "OPEN" | "CLOSED" | string;
  notes?: string;
  [key: string]: unknown;
}

export interface ProductItem {
  id: string | number;
  productId?: number | string;
  code?: string;
  productCode?: string;
  name: string;
  price: number;
  costPrice?: number;
  unit: string;
  category: string;
  storeCode?: string;
  storeName?: string;
  imageUrl?: string;
  imageBase64?: string;
  [key: string]: unknown;
}

/** Thông tin tối thiểu của món dùng để tra cứu khi bill thiếu danh mục/đơn vị/giá */
export interface ProductLookup {
  code?: string;
  productCode?: string;
  name?: string;
  price?: number;
  unit?: string;
  category?: string;
  costPrice?: number;
}

/**
 * Món trong thực đơn của một dòng hóa đơn: id → mã món → tên (không phân biệt hoa thường / khoảng trắng thừa).
 * Món bấm trên app lưu id SỐ còn web nạp thực đơn theo khóa RTDB, nên tra id thường trượt → phải tra tiếp mã / tên,
 * nếu không nhóm hàng rơi về "Khác".
 */
export function findProductForLine(
  it: { productId?: unknown; name?: unknown; code?: unknown; productCode?: unknown },
  productsMap?: Record<string | number, ProductLookup>
): ProductLookup | undefined {
  if (!productsMap) return undefined;
  const pid = it.productId;
  if (pid != null && pid !== "" && productsMap[pid as string]) return productsMap[pid as string];
  const norm = (v: unknown) => String(v ?? "").trim().toLowerCase().replace(/\s+/g, " ");
  const code = norm(it.productCode ?? it.code);
  const name = norm(it.name);
  const all = Object.values(productsMap);
  // Thực đơn có bản trùng: ưu tiên bản có nhóm hàng thật (khác "Khác")
  const best = (list: ProductLookup[]) => list.find((p) => p.category && norm(p.category) !== "khác") ?? list[0];
  if (code) {
    const byCode = best(all.filter((p) => norm(p.code ?? p.productCode) === code));
    if (byCode) return byCode;
  }
  if (!name) return undefined;
  return best(all.filter((p) => norm(p.name) === name));
}

export type PeriodType = "DAY" | "WEEK" | "MONTH" | "YEAR";

// ==================== BÁO CÁO 1: EXECUTIVE OVERVIEW ====================
export interface OverviewReportResult {
  totalBillsCount: number;
  paidBillsCount: number;
  cancelledBillsCount: number;
  refundedBillsCount: number;
  totalGuests: number;
  grossRevenue: number;
  itemDiscounts: number;
  billDiscounts: number;
  pointsDiscounts: number;
  totalDiscount: number;
  afterDiscount: number;
  vatTotal: number;
  netRevenue: number;
  refundAmount: number;
  netRevenueWithoutRefund: number;
  avgRevenuePerPaidBill: number;
  cancelledTotalValue: number;
  totalCostPrice: number;
  grossProfit: number;
  grossProfitMarginPercent: number;
}

// ==================== BÁO CÁO 2: REVENUE BY PERIOD ====================
export interface PeriodRevenueItem {
  periodKey: string;
  periodLabel: string;
  billCount: number;
  grossRevenue: number;
  discountAmount: number;
  vatAmount: number;
  netRevenue: number;
  cashRevenue: number;
  qrRevenue: number;
  cardRevenue: number;
  proportion: number;
}

// ==================== BÁO CÁO 3: CATEGORY SALES ====================
export interface CategoryReportItem {
  category: string;
  quantity: number;
  /** Tổng doanh thu (Gross sale) — tiền hàng theo giá bán, trước mọi giảm giá */
  grossRevenue: number;
  /** Giảm giá trên món (giảm tay trên dòng món) */
  itemDiscount: number;
  /** Giảm giá đơn chia về món (giảm % / tiền cả hóa đơn, voucher, đổi điểm, khuyến mãi theo đơn) */
  orderDiscount: number;
  /** Tổng giảm giá = giảm giá món + giảm giá đơn */
  totalDiscount: number;
  /** Doanh thu thuần (Net sale) = Tổng doanh thu − Tổng giảm giá */
  netRevenue: number;
  costPrice: number;
  grossProfit: number;
  grossProfitMarginPercent: number;
  proportion?: number;
}

// ==================== BÁO CÁO 4: PRODUCT SALES PERFORMANCE ====================
export interface ProductReportItem {
  productId: number | string;
  productCode: string;
  productName: string;
  category: string;
  unit: string;
  basePrice: number;
  quantity: number;
  /** Tổng doanh thu (Gross sale) — tiền hàng theo giá bán, trước mọi giảm giá */
  grossRevenue: number;
  /** Giảm giá trên món (giảm tay trên dòng món) */
  itemDiscount: number;
  /** Giảm giá đơn chia về món (giảm % / tiền cả hóa đơn, voucher, đổi điểm, khuyến mãi theo đơn) */
  orderDiscount: number;
  /** Tổng giảm giá = giảm giá món + giảm giá đơn */
  totalDiscount: number;
  /** Doanh thu thuần (Net sale) = Tổng doanh thu − Tổng giảm giá */
  netRevenue: number;
  costPrice: number;
  grossProfit: number;
  grossProfitMarginPercent: number;
}

// ==================== BÁO CÁO 5: STAFF SALES PERFORMANCE ====================
export interface StaffOrderPerformanceItem {
  staffUsername: string;
  staffFullName: string;
  itemsCount: number;
  grossRevenue: number;
  netRevenue: number;
}

export interface StaffCashierPerformanceItem {
  staffUsername: string;
  staffFullName: string;
  billCount: number;
  netRevenue: number;
}

export interface StaffPerformanceResult {
  orderStaff: StaffOrderPerformanceItem[];
  cashierStaff: StaffCashierPerformanceItem[];
}

// ==================== BÁO CÁO 6: HOURLY HEATMAP ====================
export interface HourlyReportItem {
  hour: number;
  hourLabel: string;
  billCount: number;
  grossRevenue: number;
  totalDiscount: number;
  vatAmount: number;
  netRevenue: number;
  proportion?: number;
}

// ==================== BÁO CÁO 7: PAYMENT METHODS ====================
export interface PaymentMethodSummary {
  billCount: number;
  grossRevenue: number;
  totalDiscount: number;
  vatAmount: number;
  finalAmount: number;
  proportion?: number;
}

// ==================== BÁO CÁO 8: PROMOTIONS & DISCOUNTS ====================
export interface CampaignReportItem {
  promoId: string;
  promoCode: string;
  name: string;
  usedCount: number;
  discountAmount: number;
}

export interface PointsRedemptionSummary {
  usedCount: number;
  totalPointsUsed: number;
  discountAmount: number;
}

export interface ItemDiscountDetail {
  productId?: number | string;
  productName: string;
  discountAmount: number;
  quantity: number;
}

export interface ItemDiscountsSummary {
  appliedCount: number;
  discountAmount: number;
  details: ItemDiscountDetail[];
}

export interface PromotionsReportResult {
  totalDiscountAmount: number;
  campaigns: CampaignReportItem[];
  pointsRedemption: PointsRedemptionSummary;
  itemDiscounts: ItemDiscountsSummary;
}

// ==================== BÁO CÁO 9: CANCELLATIONS & AUDIT ====================
export interface CancelledBillItem {
  billId: string;
  billCode: string;
  tableName: string;
  staffFullName: string;
  cancelledAt: number;
  reason: string;
  items: string[];
  subTotal: number;
}

export interface CancellationReportResult {
  cancelledBillsCount: number;
  totalLossValue: number;
  bills: CancelledBillItem[];
}

// ==================== BÁO CÁO 10: CASH SHIFT VARIANCE ====================
export interface CashShiftAuditItem {
  shiftId: string;
  shiftCode: string;
  shiftName?: string;
  storeCode?: string;
  staffUsername: string;
  staffFullName: string;
  openedAt: number;
  closedAt?: number | null;
  initialCash: number;
  cashIn: number;
  cashOut: number;
  cashSales: number;
  qrSales: number;
  cardSales: number;
  totalSales: number;
  refundCash: number;
  expectedCash: number;
  actualCash: number;
  difference: number;
  status: string;
  notes?: string;
}

// ==================== BÁO CÁO 11: GROSS PROFIT & COGS ====================
export interface GrossProfitItem {
  productId?: number | string;
  productCode?: string;
  productName: string;
  category?: string;
  quantity: number;
  avgSellingPrice: number;
  avgCostPrice: number;
  netRevenue: number;
  cogs: number;
  grossProfit: number;
  grossProfitMarginPercent: number;
}

export interface GrossProfitReportResult {
  items: GrossProfitItem[];
  summary: {
    totalQuantity: number;
    netRevenue: number;
    totalCOGS: number;
    grossProfit: number;
    grossProfitMarginPercent: number;
  };
}

// ==================== BÁO CÁO 12: END-OF-DAY Z-REPORT ====================
export interface EndOfDayReportData {
  date: string;
  storeCode: string;
  storeName: string;
  tab1_tongHop: {
    grossRevenue: number;
    itemDiscounts: number;
    billDiscounts: number;
    totalDiscount: number;
    afterDiscount: number;
    vatTotal: number;
    netRevenue: number;
    refundAmount: number;
    netRevenueWithoutRefund: number;
    paidBillsCount: number;
    avgRevenuePerBill: number;
    totalGuests: number;
    /** Số hóa đơn đã hủy (không tính doanh thu) */
    cancelledBillsCount: number;
    /** Giá trị hóa đơn đã hủy (theo subTotal — §2.7) */
    cancelledBillsAmount: number;
    /** Tổng số PHẦN món bị xóa khỏi đơn (deletedItems của hóa đơn PAID + CANCELLED) */
    deletedItemsCount: number;
    /** Tổng tiền món bị xóa (amount đã trừ phần giảm giá dòng) */
    deletedItemsAmount: number;
  };
  tab2_thuChi: {
    cashSales: number;
    transferSales: number;
    cardSales: number;
    totalRevenue: number;
    cashInTotal: number;
    cashOutTotal: number;
    refundTotal: number;
  };
  tab3_hangHoa: {
    totalItemsSold: number;
    products: ProductReportItem[];
  };
  tab4_phongBan: {
    zones: {
      zone: string;
      billCount: number;
      netRevenue: number;
    }[];
  };
}

// ==================== THUẬT TOÁN & HELPER ====================

/**
 * Khử trùng lặp ID hóa đơn (Deduplication Algorithm - Đặc tả mục 4.2)
 */
export function deduplicateBills(rawList: HistoryOrder[]): HistoryOrder[] {
  const map = new Map<string, HistoryOrder>();
  for (const bill of rawList) {
    if (!bill || !bill.id) continue;
    if (!map.has(bill.id)) {
      map.set(bill.id, bill);
    } else {
      const existing = map.get(bill.id)!;
      const existingTime = Math.max(Number(existing.cancelledAt || 0), Number(existing.closedAt || existing.createdAt || existing.timestamp || 0));
      const newTime = Math.max(Number(bill.cancelledAt || 0), Number(bill.closedAt || bill.createdAt || bill.timestamp || 0));
      if (newTime >= existingTime) {
        map.set(bill.id, bill);
      }
    }
  }
  return Array.from(map.values());
}

/** Trạng thái hóa đơn còn đang mở — chưa phải chứng từ đã chốt */
const OPEN_BILL_STATUSES = new Set(["OPEN", "ACTIVE", "PENDING", "PRE_PRINT"]);

function isLegacySplitBillRecord(rec: Record<string, unknown>): boolean {
  const tableName = String(rec.tableName || "");
  const parentBillId = String(rec.parentBillId || "").trim();
  return tableName.includes("(Tách)") || parentBillId.length > 0;
}

function hasItems(rec: Record<string, unknown>): boolean {
  if (Array.isArray(rec.items) && rec.items.length > 0) return true;
  return typeof rec.itemsJson === "string" && rec.itemsJson.length > 2;
}

/**
 * Gộp hai nguồn hóa đơn của một chi nhánh:
 *  - history/{id}: bản ghi đã chốt (có thể chỉ là bản tóm tắt, không có items)
 *  - bills/{id}: bản đầy đủ BillModel.toMap() (Flutter) — có items, discounts, paymentSplits...
 * Quy tắc: lấy bills làm nền, history ghi đè (trạng thái hủy/hoàn tiền mới nhất nằm ở history),
 * nhưng nếu history thiếu items thì giữ items/itemsJson của bills. Hóa đơn chỉ có ở bills
 * mà còn đang mở (OPEN/PENDING...) thì bỏ qua để không lẫn vào báo cáo (trừ hóa đơn tách cũ bị lưu OPEN).
 */
export function mergeHistoryAndBills(
  history?: Record<string, unknown> | null,
  bills?: Record<string, unknown> | null
): Array<[string, Record<string, unknown>]> {
  const asRecord = (v: unknown): Record<string, unknown> | null =>
    v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  const h = asRecord(history) || {};
  const b = asRecord(bills) || {};
  const result: Array<[string, Record<string, unknown>]> = [];
  const ids = new Set<string>([...Object.keys(h), ...Object.keys(b)]);
  for (const id of ids) {
    const hRec = asRecord(h[id]);
    const bRec = asRecord(b[id]);
    if (hRec && bRec) {
      const merged: Record<string, unknown> = { ...bRec, ...hRec };
      if (!hasItems(hRec) && hasItems(bRec)) {
        merged.items = bRec.items;
        merged.itemsJson = bRec.itemsJson;
      }
      result.push([id, merged]);
    } else if (hRec) {
      result.push([id, hRec]);
    } else if (bRec) {
      const status = String(bRec.status || "").toUpperCase();
      if (OPEN_BILL_STATUSES.has(status)) {
        if (isLegacySplitBillRecord(bRec)) {
          result.push([
            id,
            {
              ...bRec,
              status: "PAID",
              closedAt: bRec.closedAt ?? bRec.createdAt,
            },
          ]);
        }
        continue;
      }
      result.push([id, bRec]);
    }
  }
  return result;
}

/**
 * Quy tắc lựa chọn trường thời gian xếp ngày (Đặc tả mục 3.4)
 * - PAID / REFUNDED: closedAt → createdAt → timestamp
 * - CANCELLED: cancelledAt → closedAt → timestamp → createdAt (đơn hủy thuộc NGÀY HỦY,
 *   vì đơn có thể mở từ nhiều ngày trước rồi mới bị hủy)
 * - OPEN / khác: createdAt → closedAt → timestamp
 */
export function getBillTimestamp(bill: HistoryOrder): number {
  const ts = (v: unknown): number => {
    if (v == null || v === "") return 0;
    const n = typeof v === "number" ? v : Number(v);
    if (Number.isFinite(n) && n > 0) return n;
    if (typeof v === "string") {
      const d = new Date(v).getTime();
      return Number.isFinite(d) && d > 0 ? d : 0;
    }
    return 0;
  };
  const status = String(bill.status || "").toUpperCase();
  if (status === "CANCELLED") {
    return ts(bill.cancelledAt) || ts(bill.closedAt) || ts(bill.timestamp) || ts(bill.createdAt);
  }
  if (status === "PAID" || status === "REFUNDED") {
    const c = ts(bill.closedAt);
    if (c) return c;
  }
  return ts(bill.createdAt) || ts(bill.closedAt) || ts(bill.timestamp);
}

/**
 * Mốc thời gian để XẾP NGÀY KINH DOANH: [getBillTimestamp] lùi đi "giờ bắt đầu ngày" của cửa hàng
 * (Cài đặt cửa hàng → Ngày kinh doanh). Chỉ dùng để chia ngày/tháng; biểu đồ theo giờ vẫn dùng giờ thực.
 */
export function getBusinessBillTimestamp(bill: HistoryOrder): number {
  return getBillTimestamp(bill) - businessDayStartFor(bill.storeCode) * 60_000;
}

/**
 * Giá trị đơn hủy: max(tạm tính/tổng tiền, tổng tiền món đã xóa).
 * Đơn hủy bằng "Xóa hết món" có subTotal = 0 vì mọi món đã bị xóa trước khi hủy.
 * LƯU Ý: đây là dòng kiểm toán riêng, KHÔNG cộng chung với "Tổng tiền xóa món".
 */
export function cancelledBillValue(b: HistoryOrder): number {
  const base = Number(b.subTotal != null ? b.subTotal : (b.totalAmount || 0)) || 0;
  const fromEntries = billDeletedItems(b as never).reduce((s, e) => s + (Number(e.amount) || 0), 0);
  const deleted = fromEntries > 0 ? fromEntries : Number((b as { deletedItemsAmount?: unknown }).deletedItemsAmount || 0) || 0;
  return Math.max(base, deleted);
}

/**
 * Chuyển timestamp UTC sang đối tượng Date hỗ trợ trích xuất theo múi giờ UTC+7
 */
export function getUTC7Date(timestamp: number): Date {
  return new Date(timestamp + 7 * 60 * 60 * 1000);
}

/**
 * Định dạng tiền VND chuẩn có dấu chấm phân cách hàng nghìn
 */
export function formatVND(amount: number): string {
  const safe = isNaN(amount) ? 0 : Math.round(amount);
  return new Intl.NumberFormat("vi-VN").format(safe) + " đ";
}

export function formatNumber(amount: number): string {
  const safe = isNaN(amount) ? 0 : Math.round(amount);
  return new Intl.NumberFormat("vi-VN").format(safe);
}

/**
 * Tổng giảm giá của MỘT dòng món dùng cho báo cáo (REPORT_SPEC §2.2):
 * ưu tiên `lineDiscountTotal` đã lưu; dữ liệu cũ: `discountAmount` là giảm CẢ DÒNG
 * (KHÔNG nhân quantity). Luôn chặn trong [0, tiền gốc dòng].
 */
export function itemLineDiscount(it: OrderItem): number {
  const stored = Number(it.lineDiscountTotal != null ? it.lineDiscountTotal : (it.discountAmount || 0));
  if (!Number.isFinite(stored) || stored <= 0) return 0;
  const gross = it.lineGrossAmount != null ? Number(it.lineGrossAmount) : rawLineGross(it as unknown as RawOrderLine);
  return Math.min(stored, Math.max(0, gross));
}

/** Số phần được giảm của dòng (dữ liệu cũ có giảm → tất cả các phần) */
export function itemDiscountedQuantity(it: OrderItem): number {
  const qty = Number(it.quantity || 1);
  if (it.discountedQuantity != null) return Math.min(Math.max(0, Number(it.discountedQuantity) || 0), qty);
  return itemLineDiscount(it) > 0 ? qty : 0;
}

/**
 * Trích xuất danh sách OrderItem từ HistoryOrder an toàn
 */
export function extractBillItems(bill: HistoryOrder): OrderItem[] {
  if (Array.isArray(bill.items) && bill.items.length > 0) {
    return bill.items;
  }
  if (bill.itemsJson) {
    try {
      const parsed = typeof bill.itemsJson === "string" ? JSON.parse(bill.itemsJson) : bill.itemsJson;
      if (Array.isArray(parsed)) return parsed;
    } catch {}
  }
  return [];
}

/** Trạng thái chuẩn hóa của hóa đơn (thiếu = PAID; hóa đơn tách cũ bị lưu OPEN = PAID) */
export function billStatusOf(bill: HistoryOrder): string {
  const s = String(bill.status || "PAID").toUpperCase();
  if (s === "OPEN" && isLegacySplitBillRecord(bill as unknown as Record<string, unknown>)) {
    return "PAID";
  }
  return s;
}

/** Nhãn trạng thái hiển thị / xuất Excel: PAID → "Hoàn thành", CANCELLED → "Đã hủy" */
export function billStatusLabel(status?: string | null): string {
  const s = String(status || "PAID").toUpperCase();
  if (s === "PAID" || s === "ĐÃ THANH TOÁN") return "Hoàn thành";
  if (s === "CANCELLED" || s === "CANCELED") return "Đã hủy";
  if (s === "REFUNDED") return "Đã hoàn tiền";
  if (s === "OPEN" || s === "PENDING" || s === "ACTIVE") return "Đang mở";
  return String(status);
}

/** Hóa đơn có được tính doanh thu không (chỉ PAID — đơn hủy vẫn hiển thị nhưng không cộng tiền) */
export function isRevenueBill(bill: HistoryOrder): boolean {
  return billStatusOf(bill) === "PAID";
}

/** Tạm tính (tổng doanh thu) của hóa đơn */
export function billSubTotal(bill: HistoryOrder): number {
  if (bill.subTotal != null) return Number(bill.subTotal) || 0;
  const items = extractBillItems(bill);
  if (items.length > 0) return items.reduce((s, it) => s + rawLineGross(it as unknown as RawOrderLine), 0);
  return Number(bill.totalAmount || 0);
}

/** Chương trình KM tính trên TỪNG MÓN (combo / mua X tặng Y, tặng-giảm món theo giá trị đơn, đồng giá) */
const ITEM_LEVEL_CAMPAIGNS = new Set(["BUYXGETY", "ORDERVALUEITEMBENEFIT", "ITEMPRICERULE"]);

/**
 * Tiền khuyến mãi THEO MÓN trong bill.discounts (vd tặng chanh Grab, giảm 16K ly xoài, combo bánh + nước) —
 * báo cáo xếp vào "giảm giá món", không phải "giảm giá đơn". Giảm % / số tiền cả hóa đơn vẫn là giảm giá đơn.
 */
export function billPromoItemDiscount(bill: HistoryOrder): number {
  if (!Array.isArray(bill.discounts)) return 0;
  return bill.discounts.reduce((s, d) => {
    const t = String((d as { campaignType?: unknown }).campaignType ?? "").toUpperCase().replace(/_/g, "");
    return ITEM_LEVEL_CAMPAIGNS.has(t) ? s + Math.max(0, Number(d.amount || 0) || 0) : s;
  }, 0);
}

/** Giảm giá thủ công trên từng dòng món (itemDiscounts lưu trên bill, không có thì cộng từ dòng món) */
function billLineDiscount(bill: HistoryOrder): number {
  if (bill.itemDiscounts != null) return Math.max(0, Number(bill.itemDiscounts) || 0);
  return extractBillItems(bill).reduce((s, it) => s + itemLineDiscount(it), 0);
}

/** Tổng giảm giá theo MÓN = giảm tay trên dòng món + khuyến mãi theo món (không vượt tổng giảm của hóa đơn) */
export function billItemDiscount(bill: HistoryOrder): number {
  const line = billLineDiscount(bill);
  const promo = billPromoItemDiscount(bill);
  const total = billTotalDiscount(bill);
  return total > 0 ? Math.min(total, line + promo) : line + promo;
}

/** Tổng giảm giá của hóa đơn (totalDiscount → discountAmount) */
export function billTotalDiscount(bill: HistoryOrder): number {
  const v = bill.totalDiscount != null ? bill.totalDiscount : bill.discountAmount;
  return Math.max(0, Number(v || 0));
}

/**
 * Tổng giảm giá dùng cho báo cáo theo món: totalDiscount / discountAmount; hóa đơn cũ thiếu cả hai thì cộng
 * giảm trên dòng món + giảm giá đơn (billDiscounts / discounts) + đổi điểm (khớp Báo cáo tổng quan).
 */
export function billReportTotalDiscount(bill: HistoryOrder): number {
  if (bill.totalDiscount != null || bill.discountAmount != null) return billTotalDiscount(bill);
  const order = bill.billDiscounts != null
    ? Number(bill.billDiscounts) || 0
    : Array.isArray(bill.discounts) ? bill.discounts.reduce((s, d) => s + (Number(d.amount || 0) || 0), 0) : 0;
  return billLineDiscount(bill) + Math.max(0, order) + Math.max(0, Number(bill.pointsDiscount || 0) || 0);
}

/** Giảm giá cấp ĐƠN (voucher / chiến dịch / điểm / thủ công) = tổng giảm − giảm theo món, không âm */
export function billLevelDiscount(bill: HistoryOrder): number {
  return Math.max(0, billTotalDiscount(bill) - billItemDiscount(bill));
}

/** Số điểm khách đã đổi trên hóa đơn */
export function billPointsUsed(bill: HistoryOrder): number {
  return Math.max(0, Math.trunc(Number(bill.pointsUsed || 0)) || 0);
}

/** Giảm giá do ĐỔI ĐIỂM (VNĐ) trên hóa đơn, chặn không vượt giảm giá cấp đơn */
export function billPointsDiscount(bill: HistoryOrder): number {
  const v = Math.max(0, Number(bill.pointsDiscount || 0) || 0);
  return Math.min(v, billLevelDiscount(bill));
}

/** Giảm giá cấp đơn KHÔNG tính phần đổi điểm (voucher / chiến dịch / thủ công) */
export function billOtherOrderDiscount(bill: HistoryOrder): number {
  return Math.max(0, billLevelDiscount(bill) - billPointsDiscount(bill));
}

// ==================== CÁC HÀM TÍNH TOÁN BÁO CÁO THUẦN ====================

/**
 * Báo cáo 1: Tổng quan quản trị (Executive Overview)
 */
export function calculateOverviewReport(bills: HistoryOrder[], refundAmountParam?: number): OverviewReportResult {
  const deduped = deduplicateBills(bills);

  let paidBillsCount = 0;
  let cancelledBillsCount = 0;
  let refundedBillsCount = 0;
  let totalGuests = 0;
  let grossRevenue = 0;
  let itemDiscounts = 0;
  let billDiscounts = 0;
  let pointsDiscounts = 0;
  let totalDiscount = 0;
  let afterDiscount = 0;
  let vatTotal = 0;
  let netRevenue = 0;
  let refundFromBills = 0;
  let cancelledTotalValue = 0;
  let totalCostPrice = 0;

  for (const b of deduped) {
    const status = (b.status || "PAID").toUpperCase();
    if (status === "PAID") {
      paidBillsCount++;
      totalGuests += Number(b.guestCount || 0);

      const bSubTotal = Number(b.subTotal != null ? b.subTotal : (b.totalAmount || 0));
      grossRevenue += bSubTotal;

      // Giảm giá món = giảm tay trên dòng món + khuyến mãi theo món (combo, tặng / giảm món, đồng giá)
      const bPromoItem = billPromoItemDiscount(b);
      let bItemDisc = 0;
      if (b.itemDiscounts != null) {
        bItemDisc = Number(b.itemDiscounts);
      } else {
        const items = extractBillItems(b);
        bItemDisc = items.reduce((sum, it) => sum + itemLineDiscount(it), 0);
      }
      bItemDisc += bPromoItem;
      itemDiscounts += bItemDisc;

      // Giảm giá đơn / Voucher (bỏ phần khuyến mãi theo món đã xếp vào giảm giá món)
      let bBillDisc = 0;
      if (b.billDiscounts != null) {
        bBillDisc = Number(b.billDiscounts);
      } else if (Array.isArray(b.discounts)) {
        bBillDisc = b.discounts.reduce((sum, d) => sum + Number(d.amount || 0), 0);
      }
      bBillDisc = Math.max(0, bBillDisc - bPromoItem);
      billDiscounts += bBillDisc;

      // Giảm giá điểm
      const bPointsDisc = Number(b.pointsDiscount || 0);
      pointsDiscounts += bPointsDisc;

      // Tổng giảm giá
      const bTotDisc = Number(b.totalDiscount != null ? b.totalDiscount : (bItemDisc + bBillDisc + bPointsDisc));
      totalDiscount += bTotDisc;

      // Sau giảm giá
      const bAfterDisc = Number(b.afterDiscount != null ? b.afterDiscount : Math.max(0, bSubTotal - bTotDisc));
      afterDiscount += bAfterDisc;

      // VAT
      const bVat = Number(b.vatAmount || 0);
      vatTotal += bVat;

      // Doanh thu thuần
      const bFinal = Number(b.finalAmount != null ? b.finalAmount : (bAfterDisc + bVat));
      netRevenue += bFinal;

      // Giá vốn (COGS)
      let bCogs = 0;
      if (b.cogs != null) {
        bCogs = Number(b.cogs);
      } else {
        const items = extractBillItems(b);
        bCogs = items.reduce((sum, it) => {
          const qty = Number(it.quantity || 1);
          const unitC = Number(it.unitCost != null ? it.unitCost : (it.costPrice || 0));
          return sum + (it.lineCostPrice != null ? Number(it.lineCostPrice) : (unitC * qty));
        }, 0);
      }
      totalCostPrice += bCogs;
    } else if (status === "CANCELLED") {
      // Xóa / hủy đơn trên bàn khi CHƯA thanh toán: chỉ tính vào số món hủy, không phải đơn hủy
      if (isUnpaidCancelledBill(b as never)) continue;
      cancelledBillsCount++;
      cancelledTotalValue += cancelledBillValue(b);
    } else if (status === "REFUNDED") {
      refundedBillsCount++;
      const rAmt = Number(b.refundAmount != null ? b.refundAmount : (b.finalAmount || b.totalAmount || 0));
      refundFromBills += rAmt;
    }
  }

  const refundAmount = refundAmountParam != null ? refundAmountParam : refundFromBills;
  const netRevenueWithoutRefund = netRevenue - refundAmount;
  const avgRevenuePerPaidBill = paidBillsCount > 0 ? Math.round(netRevenue / paidBillsCount) : 0;
  const grossProfit = afterDiscount - totalCostPrice;
  const grossProfitMarginPercent = afterDiscount > 0 ? Number(((grossProfit / afterDiscount) * 100).toFixed(2)) : 0;

  return {
    totalBillsCount: deduped.length,
    paidBillsCount,
    cancelledBillsCount,
    refundedBillsCount,
    totalGuests,
    grossRevenue,
    itemDiscounts,
    billDiscounts,
    pointsDiscounts,
    totalDiscount,
    afterDiscount,
    vatTotal,
    netRevenue,
    refundAmount,
    netRevenueWithoutRefund,
    avgRevenuePerPaidBill,
    cancelledTotalValue,
    totalCostPrice,
    grossProfit,
    grossProfitMarginPercent,
  };
}

/**
 * Báo cáo 2: Doanh thu theo kỳ (Revenue by Period)
 */
export function calculateRevenueByPeriod(
  bills: HistoryOrder[],
  period: PeriodType = "DAY"
): PeriodRevenueItem[] {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const groups = new Map<string, {
    periodKey: string;
    periodLabel: string;
    sortKey: number;
    billCount: number;
    grossRevenue: number;
    discountAmount: number;
    vatAmount: number;
    netRevenue: number;
    cashRevenue: number;
    qrRevenue: number;
    cardRevenue: number;
  }>();

  for (const b of paidBills) {
    const ts = getBusinessBillTimestamp(b);
    const d = getUTC7Date(ts);
    const year = d.getUTCFullYear();
    const month = d.getUTCMonth() + 1;
    const day = d.getUTCDate();

    let key = "";
    let label = "";
    let sortKey = 0;

    if (period === "DAY") {
      key = `${year}-${String(month).padStart(2, "0")}-${String(day).padStart(2, "0")}`;
      label = `${String(day).padStart(2, "0")}/${String(month).padStart(2, "0")}/${year}`;
      sortKey = Date.UTC(year, month - 1, day);
    } else if (period === "WEEK") {
      // Calculate week number
      const dCopy = new Date(Date.UTC(year, month - 1, day));
      const dayNum = dCopy.getUTCDay() || 7;
      dCopy.setUTCDate(dCopy.getUTCDate() + 4 - dayNum);
      const yearStart = new Date(Date.UTC(dCopy.getUTCFullYear(), 0, 1));
      const weekNo = Math.ceil((((dCopy.getTime() - yearStart.getTime()) / 86400000) + 1) / 7);
      key = `${year}-W${String(weekNo).padStart(2, "0")}`;
      label = `Tuần ${weekNo}/${year}`;
      sortKey = Date.UTC(year, month - 1, day);
    } else if (period === "MONTH") {
      key = `${year}-${String(month).padStart(2, "0")}`;
      label = `${String(month).padStart(2, "0")}/${year}`;
      sortKey = Date.UTC(year, month - 1, 1);
    } else {
      key = `${year}`;
      label = `Năm ${year}`;
      sortKey = Date.UTC(year, 0, 1);
    }

    if (!groups.has(key)) {
      groups.set(key, {
        periodKey: key,
        periodLabel: label,
        sortKey,
        billCount: 0,
        grossRevenue: 0,
        discountAmount: 0,
        vatAmount: 0,
        netRevenue: 0,
        cashRevenue: 0,
        qrRevenue: 0,
        cardRevenue: 0,
      });
    }

    const entry = groups.get(key)!;
    entry.billCount += 1;
    entry.grossRevenue += Number(b.subTotal != null ? b.subTotal : (b.totalAmount || 0));
    entry.discountAmount += Number(b.totalDiscount != null ? b.totalDiscount : (b.discountAmount || 0));
    entry.vatAmount += Number(b.vatAmount || 0);

    const bFinal = Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));
    entry.netRevenue += bFinal;

    const portions = billPaymentPortions(b);
    entry.cashRevenue += portions.CASH;
    entry.qrRevenue += portions.TRANSFER_QR;
    entry.cardRevenue += portions.CARD;
  }

  const list = Array.from(groups.values()).sort((a, b) => a.sortKey - b.sortKey);
  const totalNet = list.reduce((sum, item) => sum + item.netRevenue, 0);

  return list.map((item) => ({
    periodKey: item.periodKey,
    periodLabel: item.periodLabel,
    billCount: item.billCount,
    grossRevenue: item.grossRevenue,
    discountAmount: item.discountAmount,
    vatAmount: item.vatAmount,
    netRevenue: item.netRevenue,
    cashRevenue: item.cashRevenue,
    qrRevenue: item.qrRevenue,
    cardRevenue: item.cardRevenue,
    proportion: totalNet > 0 ? Number(((item.netRevenue / totalNet) * 100).toFixed(1)) : 0,
  }));
}

/**
 * Báo cáo 3: Doanh thu theo Nhóm hàng / Danh mục (Category Sales)
 */
export function calculateCategoryReport(
  bills: HistoryOrder[],
  productsMap?: Record<string | number, ProductLookup>
): CategoryReportItem[] {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const catMap = new Map<string, {
    category: string;
    quantity: number;
    grossRevenue: number;
    itemDiscount: number;
    orderDiscount: number;
    costPrice: number;
  }>();

  const lookupTopping = productsMap ? buildToppingLookup(Object.values(productsMap) as (ProductLookup & { name?: string })[]) : undefined;

  for (const b of paidBills) {
    for (const { item: it, parts } of splitBillLines(b, lookupTopping)) {
      for (const part of parts) {
        let category = part.category.trim();
        if (!part.isTopping && !category && productsMap) {
          const prod = findProductForLine(it, productsMap);
          if (prod) category = (prod.category || "").trim();
        }
        if (!category) category = "Khác";

        if (!catMap.has(category)) {
          catMap.set(category, { category, quantity: 0, grossRevenue: 0, itemDiscount: 0, orderDiscount: 0, costPrice: 0 });
        }
        const entry = catMap.get(category)!;
        entry.quantity += part.quantity;
        entry.grossRevenue += part.grossRevenue;
        entry.itemDiscount += part.itemDiscount;
        entry.orderDiscount += part.orderDiscount;
        entry.costPrice += part.costPrice;
      }
    }
  }

  const list: CategoryReportItem[] = [];
  let totalNetAll = 0;

  for (const e of catMap.values()) {
    const totalDiscount = e.itemDiscount + e.orderDiscount;
    const netRevenue = e.grossRevenue - totalDiscount;
    const grossProfit = netRevenue - e.costPrice;
    const grossProfitMarginPercent = netRevenue > 0 ? Number(((grossProfit / netRevenue) * 100).toFixed(2)) : 0;
    totalNetAll += netRevenue;

    list.push({
      category: e.category,
      quantity: e.quantity,
      grossRevenue: e.grossRevenue,
      itemDiscount: e.itemDiscount,
      orderDiscount: e.orderDiscount,
      totalDiscount,
      netRevenue,
      costPrice: e.costPrice,
      grossProfit,
      grossProfitMarginPercent,
    });
  }

  list.sort((a, b) => b.grossRevenue - a.grossRevenue);

  list.forEach((item) => {
    item.proportion = totalNetAll > 0 ? Number(((item.netRevenue / totalNetAll) * 100).toFixed(1)) : 0;
  });

  return list;
}

/**
 * Báo cáo 4: Hiệu suất Món ăn / Hàng hóa (Product Sales Performance)
 */
export function calculateProductReport(
  bills: HistoryOrder[],
  productsMap?: Record<string | number, ProductLookup>
): ProductReportItem[] {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const prodMap = new Map<string, {
    productId: number | string;
    productCode: string;
    productName: string;
    category: string;
    unit: string;
    basePrice: number;
    quantity: number;
    grossRevenue: number;
    itemDiscount: number;
    orderDiscount: number;
    costPrice: number;
  }>();

  // Topping tách thành dòng riêng (số bán + doanh thu), không cộng vào món gốc
  const lookupTopping = productsMap ? buildToppingLookup(Object.values(productsMap) as (ProductLookup & { name?: string })[]) : undefined;

  for (const b of paidBills) {
    // Giảm giá đơn (voucher, giảm % hóa đơn, đổi điểm…) chia về từng món theo tiền sau giảm món
    for (const { item: it, parts } of splitBillLines(b, lookupTopping)) {
      for (const part of parts) {
        let pId: number | string;
        let pCode: string;
        let basePrice: number;
        let unit: string;
        let category: string;
        if (part.isTopping) {
          pId = part.productId ?? 0;
          pCode = part.code;
          basePrice = part.quantity > 0 ? Math.round(part.grossRevenue / part.quantity) : 0;
          unit = part.unit;
          category = part.category;
        } else {
          pId = it.productId != null ? it.productId : (it.name || "0");
          pCode = resolveProductCode({ productId: it.productId, name: it.name, productCode: it.productCode, code: it.code }, productsMap);
          basePrice = Number(it.price || 0);
          category = it.category || "Khác";
          const pDef = findProductForLine(it, productsMap);
          // ĐVT lấy theo món trong thực đơn (bánh là "Cái", không mặc định "Ly")
          unit = it.unit || pDef?.unit || "Ly";
          if (pDef) {
            if (!basePrice) basePrice = Number(pDef.price || 0);
            if ((!category || category === "Khác") && pDef.category) category = pDef.category;
          }
        }

        // Gom theo mã món: món trùng trong thực đơn và món gọi làm topping cùng về một dòng
        const key = productMergeKey(pCode, part.name);
        if (!prodMap.has(key)) {
          prodMap.set(key, {
            productId: pId,
            productCode: pCode,
            productName: part.name,
            category,
            unit,
            basePrice,
            quantity: 0,
            grossRevenue: 0,
            itemDiscount: 0,
            orderDiscount: 0,
            costPrice: 0,
          });
        }

        const entry = prodMap.get(key)!;
        if (!entry.productCode && pCode) entry.productCode = pCode;
        if (!entry.basePrice && basePrice) entry.basePrice = basePrice;
        if ((!entry.category || entry.category === "Khác") && category) entry.category = category;

        entry.quantity += part.quantity;
        entry.grossRevenue += part.grossRevenue;
        entry.itemDiscount += part.itemDiscount;
        entry.orderDiscount += part.orderDiscount;
        entry.costPrice += part.costPrice;
      }
    }
  }

  const list: ProductReportItem[] = [];

  for (const e of prodMap.values()) {
    const totalDiscount = e.itemDiscount + e.orderDiscount;
    const netRevenue = e.grossRevenue - totalDiscount;
    const grossProfit = netRevenue - e.costPrice;
    const grossProfitMarginPercent = netRevenue > 0 ? Number(((grossProfit / netRevenue) * 100).toFixed(2)) : 0;

    list.push({
      productId: typeof e.productId === "string" && !isNaN(Number(e.productId)) ? Number(e.productId) : e.productId,
      productCode: e.productCode,
      productName: e.productName,
      category: e.category,
      unit: e.unit,
      basePrice: e.basePrice,
      quantity: e.quantity,
      grossRevenue: e.grossRevenue,
      itemDiscount: e.itemDiscount,
      orderDiscount: e.orderDiscount,
      totalDiscount,
      netRevenue,
      costPrice: e.costPrice,
      grossProfit,
      grossProfitMarginPercent,
    });
  }

  // Sắp xếp mặc định: Doanh thu thuần giảm dần (REV_DESC)
  list.sort((a, b) => b.netRevenue - a.netRevenue);
  return list;
}

/**
 * Báo cáo 5: Năng suất Nhân viên (Staff Sales Performance)
 */
export function calculateStaffPerformance(bills: HistoryOrder[]): StaffPerformanceResult {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const orderStaffMap = new Map<string, StaffOrderPerformanceItem>();
  const cashierStaffMap = new Map<string, StaffCashierPerformanceItem>();

  for (const b of paidBills) {
    // 1. Order Staff — doanh thu thuần của món đã trừ cả giảm giá đơn chia về món
    for (const { item: it, parts } of splitBillLines(b)) {
      const username = it.orderedBy || "unknown";
      const fullName = it.orderedByName || username;
      const key = username;

      if (!orderStaffMap.has(key)) {
        orderStaffMap.set(key, {
          staffUsername: username,
          staffFullName: fullName,
          itemsCount: 0,
          grossRevenue: 0,
          netRevenue: 0,
        });
      }

      const e = orderStaffMap.get(key)!;
      const qty = Number(it.quantity || 1);
      const gross = it.lineGrossAmount != null ? Number(it.lineGrossAmount) : (Number(it.price || 0) * qty);
      const net = parts.reduce((s, p) => s + p.netRevenue, 0);

      e.itemsCount += qty;
      e.grossRevenue += gross;
      e.netRevenue += net;
    }

    // 2. Cashier Staff
    const cashierUser = b.staffUsername || b.cashierName || "unknown";
    const cashierFullName = b.staffFullName || b.cashierName || cashierUser;
    const cKey = cashierUser;

    if (!cashierStaffMap.has(cKey)) {
      cashierStaffMap.set(cKey, {
        staffUsername: cashierUser,
        staffFullName: cashierFullName,
        billCount: 0,
        netRevenue: 0,
      });
    }

    const ce = cashierStaffMap.get(cKey)!;
    ce.billCount += 1;
    ce.netRevenue += Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));
  }

  const orderStaff = Array.from(orderStaffMap.values()).sort((a, b) => b.netRevenue - a.netRevenue);
  const cashierStaff = Array.from(cashierStaffMap.values()).sort((a, b) => b.netRevenue - a.netRevenue);

  return { orderStaff, cashierStaff };
}

/**
 * Báo cáo 6: Phân bổ theo Khung giờ (Hourly Heatmap)
 */
export function calculateHourlyReport(bills: HistoryOrder[]): HourlyReportItem[] {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const hours: HourlyReportItem[] = Array.from({ length: 24 }, (_, i) => ({
    hour: i,
    hourLabel: `${String(i).padStart(2, "0")}:00 - ${String(i).padStart(2, "0")}:59`,
    billCount: 0,
    grossRevenue: 0,
    totalDiscount: 0,
    vatAmount: 0,
    netRevenue: 0,
  }));

  let totalNetDay = 0;

  for (const b of paidBills) {
    const ts = getBillTimestamp(b);
    const d = getUTC7Date(ts);
    const h = d.getUTCHours();

    const gross = Number(b.subTotal != null ? b.subTotal : (b.totalAmount || 0));
    const disc = Number(b.totalDiscount != null ? b.totalDiscount : (b.discountAmount || 0));
    const vat = Number(b.vatAmount || 0);
    const net = Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));

    hours[h].billCount += 1;
    hours[h].grossRevenue += gross;
    hours[h].totalDiscount += disc;
    hours[h].vatAmount += vat;
    hours[h].netRevenue += net;
    totalNetDay += net;
  }

  hours.forEach((item) => {
    item.proportion = totalNetDay > 0 ? Number(((item.netRevenue / totalNetDay) * 100).toFixed(1)) : 0;
  });

  return hours;
}

type PayBucket = "CASH" | "TRANSFER_QR" | "CARD";

/** Quy một phương thức thanh toán về TM / QR / Thẻ */
export function paymentBucket(method: unknown): PayBucket {
  const pm = String(method || "CASH").toUpperCase();
  if (pm.includes("TRANSFER") || pm.includes("QR") || pm.includes("CHUYỂN")) return "TRANSFER_QR";
  if (pm.includes("CARD") || pm.includes("THẺ")) return "CARD";
  return "CASH";
}

/**
 * Số tiền THỰC THU của hóa đơn chia theo phương thức. Hóa đơn hỗn hợp (SPLIT: tiền mặt + QR) chia đúng theo
 * paymentSplits — trước đây cả hóa đơn bị dồn vào tiền mặt (web) / bị bỏ khỏi cả TM lẫn QR (app).
 */
export function billPaymentPortions(b: HistoryOrder): Record<PayBucket, number> {
  const out: Record<PayBucket, number> = { CASH: 0, TRANSFER_QR: 0, CARD: 0 };
  const finalA = Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0)) || 0;
  const rawSplits: unknown = b.paymentSplits;
  const list = Array.isArray(rawSplits) ? rawSplits : rawSplits && typeof rawSplits === "object" ? Object.values(rawSplits) : [];
  const splits = (list as Array<{ method: string; amount: number }>).filter((sp) => sp && Number(sp.amount) > 0);
  if (splits.length > 0) {
    for (const sp of splits) out[paymentBucket(sp.method)] += Number(sp.amount) || 0;
    // Phần chênh (làm tròn / dữ liệu cũ) dồn vào tiền mặt để tổng các phương thức = thực thu
    const diff = finalA - (out.CASH + out.TRANSFER_QR + out.CARD);
    if (diff !== 0) out.CASH = Math.max(0, out.CASH + diff);
    return out;
  }
  out[paymentBucket(b.paymentMethod)] += finalA;
  return out;
}

/** Phần chuyển khoản do nhân viên TỰ xác nhận (Trạm Bot chưa khớp giao dịch ngân hàng) → cần đối soát sao kê */
export function isQrManuallyConfirmed(b: HistoryOrder): boolean {
  return String((b as { qrConfirmedBy?: unknown }).qrConfirmedBy ?? "").toUpperCase() === "MANUAL";
}

/** Hóa đơn thanh toán HỖN HỢP (vd tiền mặt + chuyển khoản): phương thức SPLIT hoặc tiền chia cho ≥ 2 phương thức */
export function isMixedPayment(b: HistoryOrder): boolean {
  if (String(b.paymentMethod || "").toUpperCase().includes("SPLIT")) return true;
  const p = billPaymentPortions(b);
  return [p.CASH, p.TRANSFER_QR, p.CARD].filter((v) => v > 0).length >= 2;
}

/**
 * Báo cáo 7: Hình thức Thanh toán (Payment Methods)
 */
export function calculatePaymentMethodsReport(bills: HistoryOrder[]): Record<string, PaymentMethodSummary> {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const result: Record<string, PaymentMethodSummary> = {
    CASH: { billCount: 0, grossRevenue: 0, totalDiscount: 0, vatAmount: 0, finalAmount: 0 },
    TRANSFER_QR: { billCount: 0, grossRevenue: 0, totalDiscount: 0, vatAmount: 0, finalAmount: 0 },
    CARD: { billCount: 0, grossRevenue: 0, totalDiscount: 0, vatAmount: 0, finalAmount: 0 },
  };

  let totalAll = 0;

  for (const b of paidBills) {
    const gross = Number(b.subTotal != null ? b.subTotal : (b.totalAmount || 0));
    const disc = Number(b.totalDiscount != null ? b.totalDiscount : (b.discountAmount || 0));
    const vat = Number(b.vatAmount || 0);
    const finalA = Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));
    const portions = billPaymentPortions(b);
    const parts = (Object.keys(portions) as PayBucket[]).filter((k) => portions[k] > 0);
    if (parts.length === 0) parts.push(paymentBucket(b.paymentMethod));

    for (const pm of parts) {
      if (!result[pm]) {
        result[pm] = { billCount: 0, grossRevenue: 0, totalDiscount: 0, vatAmount: 0, finalAmount: 0 };
      }
      // Hóa đơn hỗn hợp: tiền hàng / giảm giá / VAT chia theo tỷ lệ tiền thu của từng phương thức
      const share = parts.length === 1 ? 1 : finalA > 0 ? portions[pm] / finalA : 0;
      result[pm].billCount += 1;
      result[pm].grossRevenue += Math.round(gross * share);
      result[pm].totalDiscount += Math.round(disc * share);
      result[pm].vatAmount += Math.round(vat * share);
      result[pm].finalAmount += parts.length === 1 ? finalA : portions[pm];
    }
    totalAll += finalA;
  }

  Object.values(result).forEach((summary) => {
    summary.proportion = totalAll > 0 ? Number(((summary.finalAmount / totalAll) * 100).toFixed(1)) : 0;
  });

  return result;
}

/**
 * Báo cáo 8: Khuyến mãi & Voucher (Promotions & Discounts)
 */
export function calculatePromotionsReport(
  bills: HistoryOrder[],
  campaignsMap?: Record<string, string>
): PromotionsReportResult {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");

  const promoMap = new Map<string, CampaignReportItem>();
  let totalDiscountAmount = 0;

  let pointsUsedCount = 0;
  let totalPointsUsed = 0;
  let pointsDiscountAmount = 0;

  let itemDiscountAppliedCount = 0;
  let itemDiscountAmount = 0;
  const itemDiscountDetails = new Map<string, ItemDiscountDetail>();

  for (const b of paidBills) {
    // 1. Bill Campaign Discounts
    if (Array.isArray(b.discounts)) {
      for (const d of b.discounts) {
        const code = d.promoCode || d.promoId || "VOUCHER";
        const id = d.promoId || code;
        const amt = Number(d.amount || 0);
        totalDiscountAmount += amt;

        if (!promoMap.has(code)) {
          let name: string = String(d.promoName || (d as { name?: string }).name || "");
          if (campaignsMap && campaignsMap[code]) {
            name = campaignsMap[code];
          } else if (!name) {
            if (code === "CHAOBAN20" || id === "PROMO_CHAOBAN") {
              name = "Chào bạn mới giảm 20k";
            } else if (code === "TRIAN10K" || id === "PROMO_TRIAN") {
              name = "Tri ân khách hàng giảm 10k";
            } else {
              name = String(d.description || code);
            }
          }

          promoMap.set(code, {
            promoId: id,
            promoCode: code,
            name,
            usedCount: 0,
            discountAmount: 0,
          });
        }

        const entry = promoMap.get(code)!;
        entry.usedCount += 1;
        entry.discountAmount += amt;
      }
    }

    // 2. Points Redemption
    const pUsed = Number(b.pointsUsed || 0);
    const pDisc = Number(b.pointsDiscount || 0);
    if (pUsed > 0 || pDisc > 0) {
      pointsUsedCount++;
      totalPointsUsed += pUsed;
      pointsDiscountAmount += pDisc;
      totalDiscountAmount += pDisc;
    }

    // 3. Item Discounts
    const items = extractBillItems(b);
    for (const it of items) {
      const totalItDisc = itemLineDiscount(it);
      if (totalItDisc > 0) {
        const qty = itemDiscountedQuantity(it);
        itemDiscountAppliedCount++;
        itemDiscountAmount += totalItDisc;
        totalDiscountAmount += totalItDisc;

        const key = String(it.productId || it.name);
        if (!itemDiscountDetails.has(key)) {
          itemDiscountDetails.set(key, {
            productId: it.productId,
            productName: it.name,
            discountAmount: 0,
            quantity: 0,
          });
        }
        const dt = itemDiscountDetails.get(key)!;
        dt.discountAmount += totalItDisc;
        dt.quantity += qty;
      }
    }
  }

  return {
    totalDiscountAmount,
    campaigns: Array.from(promoMap.values()),
    pointsRedemption: {
      usedCount: pointsUsedCount,
      totalPointsUsed,
      discountAmount: pointsDiscountAmount,
    },
    itemDiscounts: {
      appliedCount: itemDiscountAppliedCount,
      discountAmount: itemDiscountAmount,
      details: Array.from(itemDiscountDetails.values()),
    },
  };
}

/**
 * Báo cáo 9: Hủy món & Hủy đơn hàng (Cancellations & Audit)
 */
export function calculateCancellationReport(bills: HistoryOrder[]): CancellationReportResult {
  const deduped = deduplicateBills(bills);
  // Chỉ hóa đơn ĐÃ thanh toán rồi bị hủy; hủy đơn trên bàn khi chưa thanh toán tính vào số món hủy
  const cancelledBills = deduped.filter((b) => (b.status || "").toUpperCase() === "CANCELLED" && !isUnpaidCancelledBill(b as never));

  let totalLossValue = 0;
  const list: CancelledBillItem[] = [];

  for (const b of cancelledBills) {
    const val = cancelledBillValue(b);
    totalLossValue += val;

    const items = extractBillItems(b);
    const itemStrings = items.map((it) => `${it.name} x${it.quantity || 1}`);

    const reason: string = String(b.reason || b.notes || b.cancelReason || b.cancellationReason || "Khách hủy đơn");
    const staffName = b.staffFullName || b.cashierName || b.username || "Nhân viên";
    const cancelledAt = getBillTimestamp(b) || Date.now();

    list.push({
      billId: b.id,
      billCode: b.billCode || b.orderCode || b.id,
      tableName: b.tableName || "Mang về",
      staffFullName: staffName,
      cancelledAt,
      reason,
      items: itemStrings,
      subTotal: val,
    });
  }

  list.sort((a, b) => a.cancelledAt - b.cancelledAt);

  return {
    cancelledBillsCount: list.length,
    totalLossValue,
    bills: list,
  };
}

/**
 * Báo cáo 10: Bàn giao Ca & Chênh lệch Két (Cash Shift Variance)
 */
export function calculateCashShiftReport(
  shifts: CashShiftItem[],
  bills: HistoryOrder[]
): CashShiftAuditItem[] {
  const dedupedBills = deduplicateBills(bills);

  return shifts.map((shift) => {
    const sId = shift.shiftId || shift.id || "";
    // Filter bills for this shift
    const shiftBills = dedupedBills.filter((b) => {
      if (b.shiftId && sId) {
        return b.shiftId === sId;
      }
      const bTime = getBillTimestamp(b);
      const closeT = shift.closedAt ? Number(shift.closedAt) : Infinity;
      return shift.openedAt <= bTime && bTime <= closeT;
    });

    const paidBills = shiftBills.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");
    const refundedBills = shiftBills.filter((b) => (b.status || "").toUpperCase() === "REFUNDED");

    let cashSales = 0;
    let qrSales = 0;
    let cardSales = 0;

    for (const b of paidBills) {
      if (Array.isArray(b.paymentSplits) && b.paymentSplits.length > 0) {
        for (const sp of b.paymentSplits) {
          const spMethod = (sp.method || "CASH").toUpperCase();
          const spAmt = Number(sp.amount || 0);
          if (spMethod === "CASH" || spMethod.includes("TIỀN MẶT")) {
            cashSales += spAmt;
          } else if (spMethod === "TRANSFER_QR" || spMethod === "TRANSFER" || spMethod.includes("CHUYỂN") || spMethod.includes("QR")) {
            qrSales += spAmt;
          } else if (spMethod === "CARD" || spMethod.includes("THẺ")) {
            cardSales += spAmt;
          } else {
            cashSales += spAmt;
          }
        }
      } else {
        const pm = (b.paymentMethod || "CASH").toUpperCase();
        const amt = Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));
        if (pm === "CASH" || pm.includes("TIỀN MẶT")) {
          cashSales += amt;
        } else if (pm === "TRANSFER_QR" || pm === "TRANSFER" || pm.includes("CHUYỂN")) {
          qrSales += amt;
        } else if (pm === "CARD" || pm.includes("THẺ")) {
          cardSales += amt;
        } else {
          cashSales += amt;
        }
      }
    }

    const totalSales = cashSales + qrSales + cardSales;

    let refundCash = 0;
    for (const b of refundedBills) {
      const rAmt = Number(b.refundAmount != null ? b.refundAmount : (b.finalAmount || b.totalAmount || 0));
      refundCash += rAmt;
    }

    const initialCash = Number(shift.initialCash || 0);
    const cashIn = Number(shift.cashIn || 0);
    const cashOut = Number(shift.cashOut || 0);

    const expectedCash = initialCash + cashSales - refundCash + cashIn - cashOut;
    const actualCash = shift.actualCash != null ? Number(shift.actualCash) : expectedCash;
    const difference = actualCash - expectedCash;

    return {
      shiftId: sId,
      shiftCode: shift.shiftCode || sId,
      shiftName: shift.shiftName,
      storeCode: shift.storeCode,
      staffUsername: shift.staffUsername,
      staffFullName: shift.staffFullName,
      openedAt: Number(shift.openedAt),
      closedAt: shift.closedAt != null ? Number(shift.closedAt) : null,
      initialCash,
      cashIn,
      cashOut,
      cashSales,
      qrSales,
      cardSales,
      totalSales,
      refundCash,
      expectedCash,
      actualCash,
      difference,
      status: shift.status || "CLOSED",
      notes: shift.notes || "",
    };
  });
}

/**
 * Báo cáo 11: Lợi nhuận gộp & Giá vốn (Gross Profit & COGS)
 */
export function calculateGrossProfitReport(
  bills: HistoryOrder[],
  productsMap?: Record<string | number, ProductLookup>
): GrossProfitReportResult {
  const prodItems = calculateProductReport(bills, productsMap);

  let totalQuantity = 0;
  let totalNet = 0;
  let totalCOGS = 0;

  const items: GrossProfitItem[] = prodItems.map((p) => {
    totalQuantity += p.quantity;
    totalNet += p.netRevenue;
    totalCOGS += p.costPrice;

    const avgSelling = p.quantity > 0 ? Math.round(p.grossRevenue / p.quantity) : p.basePrice;
    const avgCost = p.quantity > 0 ? Math.round(p.costPrice / p.quantity) : 0;

    return {
      productId: p.productId,
      productCode: p.productCode,
      productName: p.productName,
      category: p.category,
      quantity: p.quantity,
      avgSellingPrice: avgSelling,
      avgCostPrice: avgCost,
      netRevenue: p.netRevenue,
      cogs: p.costPrice,
      grossProfit: p.grossProfit,
      grossProfitMarginPercent: p.grossProfitMarginPercent,
    };
  });

  const grossProfit = totalNet - totalCOGS;
  const grossProfitMarginPercent = totalNet > 0 ? Number(((grossProfit / totalNet) * 100).toFixed(2)) : 0;

  return {
    items,
    summary: {
      totalQuantity,
      netRevenue: totalNet,
      totalCOGS,
      grossProfit,
      grossProfitMarginPercent,
    },
  };
}

/**
 * Báo cáo 12: Báo cáo Cuối ngày Z-Report (End-Of-Day Z-Report)
 */
export function generateEndOfDayZReport(
  bills: HistoryOrder[],
  shifts: CashShiftItem[],
  tables: TableItem[],
  productsMap?: Record<string | number, ProductLookup>,
  options?: { date?: string; storeCode?: string; storeName?: string }
): EndOfDayReportData {
  const deduped = deduplicateBills(bills);
  const paidBills = deduped.filter((b) => (b.status || "PAID").toUpperCase() === "PAID");
  const refundedBills = deduped.filter((b) => (b.status || "").toUpperCase() === "REFUNDED");

  // Tab 1: Tổng hợp
  const overview = calculateOverviewReport(bills);

  // Món bị xóa khỏi đơn (PAID + CANCELLED)
  const deletions = deletionReportFromBills(deduped);

  // Tab 2: Thu chi
  const paymentMethods = calculatePaymentMethodsReport(bills);
  const cashSales = paymentMethods.CASH?.finalAmount || 0;
  const transferSales = paymentMethods.TRANSFER_QR?.finalAmount || 0;
  const cardSales = paymentMethods.CARD?.finalAmount || 0;
  const totalRevenue = cashSales + transferSales + cardSales;

  const cashInTotal = shifts.reduce((sum, s) => sum + Number(s.cashIn || 0), 0);
  const cashOutTotal = shifts.reduce((sum, s) => sum + Number(s.cashOut || 0), 0);
  const refundTotal = refundedBills.reduce((sum, b) => sum + Number(b.refundAmount != null ? b.refundAmount : (b.finalAmount || b.totalAmount || 0)), 0);

  // Tab 3: Hàng hóa
  const products = calculateProductReport(bills, productsMap);
  const totalItemsSold = products.reduce((sum, p) => sum + p.quantity, 0);

  // Tab 4: Phòng bàn
  const zoneMap = new Map<string, { zone: string; billCount: number; netRevenue: number }>();
  for (const b of paidBills) {
    const z = b.zone || "Khác";
    if (!zoneMap.has(z)) {
      zoneMap.set(z, { zone: z, billCount: 0, netRevenue: 0 });
    }
    const ze = zoneMap.get(z)!;
    ze.billCount += 1;
    ze.netRevenue += Number(b.finalAmount != null ? b.finalAmount : (b.totalAmount || 0));
  }

  // Preserve ordering or sort by netRevenue desc
  const zones = Array.from(zoneMap.values());

  const dateStr = options?.date || businessDateOf(paidBills.length > 0 ? getBillTimestamp(paidBills[0]) : Date.now(), businessDayStartFor(paidBills[0]?.storeCode));
  const storeCode = options?.storeCode || (paidBills[0]?.storeCode || "TRAM01");
  const storeName = options?.storeName || (paidBills[0]?.storeName || `POS Trạm - ${storeCode}`);

  return {
    date: dateStr,
    storeCode,
    storeName,
    tab1_tongHop: {
      grossRevenue: overview.grossRevenue,
      itemDiscounts: overview.itemDiscounts,
      billDiscounts: overview.billDiscounts + overview.pointsDiscounts, // Đặc tả Tab 1 gồm giảm giá hóa đơn & tích điểm
      totalDiscount: overview.totalDiscount,
      afterDiscount: overview.afterDiscount,
      vatTotal: overview.vatTotal,
      netRevenue: overview.netRevenue,
      refundAmount: overview.refundAmount,
      netRevenueWithoutRefund: overview.netRevenueWithoutRefund,
      paidBillsCount: overview.paidBillsCount,
      avgRevenuePerBill: overview.avgRevenuePerPaidBill,
      totalGuests: overview.totalGuests,
      cancelledBillsCount: overview.cancelledBillsCount,
      cancelledBillsAmount: overview.cancelledTotalValue,
      deletedItemsCount: deletions.quantity,
      deletedItemsAmount: deletions.amount,
    },
    tab2_thuChi: {
      cashSales,
      transferSales,
      cardSales,
      totalRevenue,
      cashInTotal,
      cashOutTotal,
      refundTotal,
    },
    tab3_hangHoa: {
      totalItemsSold,
      products,
    },
    tab4_phongBan: {
      zones,
    },
  };
}
