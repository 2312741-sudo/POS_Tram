/**
 * Trung tâm báo cáo (web) — dựng bảng cho từng loại báo cáo, cùng danh sách, cột và cách tính với app
 * (app_flutter/lib/features/reports/reports_hub_screen.dart). Logic thuần, test ở test/reports-hub.test.ts.
 */
import { resolveProductCode, type CodeLine, type ProductCodeMap } from "./product-code";
import { splitBillLines, type ToppingLookup } from "./topping-split";
import { billRemovedItems } from "./item-deletion";
import { calculateCampaignReport } from "./promotion-report";
import { attributeBillsToStaff, staffMatcher, goodsBillsForStaff } from "./promo-attribution";
import { soldItemRows, staffItemSummary } from "./staff-sales-report";
import {
  billFinalAmount,
  billItemDiscount,
  billNetSale,
  isRevenueBill,
  billLevelDiscount,
  billStatusLabel,
  billStatusOf,
  billSubTotal,
  calculateCancellationReport,
  calculateCashShiftReport,
  calculateCategoryReport,
  calculateGrossProfitReport,
  calculateHourlyReport,
  calculateOverviewReport,
  calculatePaymentMethodsReport,
  calculateProductReport,
  calculatePromotionsReport,
  calculateRevenueByPeriod,
  calculateStaffPerformance,
  deduplicateBills,
  extractBillItems,
  generateEndOfDayZReport,
  getBillTimestamp,
  type CashShiftItem,
  type HistoryOrder,
  type ProductLookup,
  type TableItem, findProductForLine } from "./reports";

export type ReportKind =
  | "overview" | "periodRevenue" | "category" | "product" | "staff" | "staffItems" | "hourly" | "paymentMethods"
  | "promotions" | "campaigns" | "bills" | "billItems" | "deletedItems" | "cancellations" | "cashShifts"
  | "grossProfit" | "endOfDay";

export const REPORT_KINDS: { kind: ReportKind; code: string; title: string }[] = [
  { kind: "overview", code: "BC_TONGHOP", title: "Tổng quan Quản trị" },
  { kind: "periodRevenue", code: "BC_DOANHTHU_KY", title: "Doanh thu theo kỳ" },
  { kind: "category", code: "BC_NHOMHANG", title: "Nhóm hàng / Danh mục" },
  { kind: "product", code: "BC_HANGHOA", title: "Hiệu suất Món ăn" },
  { kind: "staff", code: "BC_NHANVIEN", title: "Năng suất Nhân viên" },
  { kind: "staffItems", code: "BC_NV_MON", title: "Nhân viên × Món" },
  { kind: "hourly", code: "BC_KHUNGGIO", title: "Khung giờ bán hàng" },
  { kind: "paymentMethods", code: "BC_PTTT", title: "Hình thức thanh toán" },
  { kind: "promotions", code: "BC_KHUYENMAI", title: "Khuyến mãi & Voucher" },
  { kind: "campaigns", code: "BC_CTKM", title: "Theo chương trình KM" },
  { kind: "bills", code: "BC_HOADON", title: "Danh sách hóa đơn" },
  { kind: "billItems", code: "BC_CHITIET_MON", title: "Chi tiết món theo HĐ" },
  { kind: "deletedItems", code: "BC_XOAMON", title: "Món bị xóa" },
  { kind: "cancellations", code: "BC_HUYMON", title: "Hủy món & Hủy đơn" },
  { kind: "cashShifts", code: "BC_CAKET", title: "Ca két & Chênh lệch" },
  { kind: "grossProfit", code: "BC_LOINHUAN", title: "Lợi nhuận gộp & COGS" },
  { kind: "endOfDay", code: "BC_CUOINGAY_Z", title: "Cuối ngày (Z-Report)" },
];

/** Kiểu cột: quyết định căn lề + định dạng khi hiển thị (giá trị trong rows luôn là số thô để xuất Excel) */
export type ColType = "text" | "money" | "int" | "pct";
export interface HubColumn { label: string; type: ColType }
export type Cell = string | number;
export interface HubTable {
  columns: HubColumn[];
  rows: Cell[][];
  total?: Cell[];
}

export type BillStatusFilter = "ALL" | "PAID" | "CANCELLED";
export type ProductSort = "REV_DESC" | "QTY_DESC" | "NAME_ASC";

export interface HubContext {
  bills: HistoryOrder[];
  shifts?: CashShiftItem[];
  tables?: TableItem[];
  productsMap?: Record<string | number, ProductLookup>;
  codeMap?: ProductCodeMap;
  lookupTopping?: (name: string) => ToppingLookup | undefined;
  storeCode?: string;
  storeName?: string;
  date?: string;
  billStatus?: BillStatusFilter;
  productSearch?: string;
  productSort?: ProductSort;
}

const PAY_LABELS: Record<string, string> = {
  CASH: "Tiền mặt", TRANSFER_QR: "Chuyển khoản QR", TRANSFER: "Chuyển khoản", QR: "Chuyển khoản QR", CARD: "Thẻ / Khác",
};
export const paymentLabel = (m?: string) => PAY_LABELS[String(m || "").toUpperCase()] || m || "";

const pad = (n: number) => String(n).padStart(2, "0");
/** dd/MM/yyyy HH:mm theo giờ Việt Nam */
export function vnDateTime(ms: number): string {
  if (!ms) return "";
  const d = new Date(ms + 7 * 3600_000);
  return `${pad(d.getUTCDate())}/${pad(d.getUTCMonth() + 1)}/${d.getUTCFullYear()} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}`;
}

const T = (label: string): HubColumn => ({ label, type: "text" });
const M = (label: string): HubColumn => ({ label, type: "money" });
const I = (label: string): HubColumn => ({ label, type: "int" });
const P = (label: string): HubColumn => ({ label, type: "pct" });

/** Lọc theo trạng thái như app: ALL = Hoàn thành + Đã hủy + Hoàn tiền (bỏ đơn đang mở) */
export function filterBillsByStatus(bills: HistoryOrder[], status: BillStatusFilter = "ALL"): HistoryOrder[] {
  const list = deduplicateBills(bills);
  if (status === "ALL") return list.filter((b) => !["OPEN", "PRE_PRINT", "PENDING", "ACTIVE"].includes(billStatusOf(b)));
  return list.filter((b) => billStatusOf(b) === status);
}

function voucherCodes(b: HistoryOrder): string {
  return (b.discounts || []).map((d) => String((d as { voucherCode?: unknown }).voucherCode ?? "").trim()).filter(Boolean).join(", ");
}

/** Tỷ suất lợi nhuận gộp của dòng TỔNG = tổng lợi nhuận / tổng doanh thu thuần */
function marginOf(list: { netRevenue: number; grossProfit: number }[]): number {
  const net = list.reduce((s, x) => s + x.netRevenue, 0);
  const gp = list.reduce((s, x) => s + x.grossProfit, 0);
  return net > 0 ? Number(((gp / net) * 100).toFixed(2)) : 0;
}

export function buildHubTable(kind: ReportKind, ctx: HubContext): HubTable {
  const { bills, productsMap } = ctx;
  const o = calculateOverviewReport(bills);
  const hasBills = deduplicateBills(bills).length > 0;

  switch (kind) {
    case "overview":
      return {
        columns: [T("Chỉ số tài chính"), T("Giá trị"), T("Đơn vị tính")],
        rows: [
          ["Tổng doanh thu (Gross sale)", o.grossRevenue, "VND"],
          ["Giảm giá món", o.itemDiscounts, "VND"],
          ["Giảm giá đơn / voucher", o.billDiscounts, "VND"],
          ["Giảm giá đổi điểm", o.pointsDiscounts, "VND"],
          ["Tổng giảm giá", o.totalDiscount, "VND"],
          ["Doanh thu thuần (Net sale) = Tổng doanh thu − Tổng giảm giá", o.afterDiscount, "VND"],
          ["Tiền thuế GTGT (VAT)", o.vatTotal, "VND"],
          ["Thực thu (Doanh thu thuần + VAT)", o.netRevenue, "VND"],
          ["Tổng giá vốn hàng bán (COGS)", o.totalCostPrice, "VND"],
          ["Lợi nhuận gộp (Gross Profit) = Doanh thu thuần − Giá vốn", o.grossProfit, "VND"],
          ["Tỷ suất lợi nhuận gộp", `${o.grossProfitMarginPercent}%`, "%"],
          ["Tổng số hóa đơn hoàn tất", o.paidBillsCount, "Đơn"],
          ["Thực thu trung bình / đơn", o.avgRevenuePerPaidBill, "VND/đơn"],
          ["Tổng số lượt khách phục vụ", o.totalGuests, "Khách"],
          ["Hóa đơn hủy & Thất thoát", `${o.cancelledBillsCount} đơn (${o.cancelledTotalValue.toLocaleString("vi-VN")} đ)`, "VND"],
        ],
      };

    case "periodRevenue": {
      const list = calculateRevenueByPeriod(bills, "DAY");
      return {
        columns: [T("Thời gian"), I("Số hóa đơn"), M("Tổng doanh thu"), M("Giảm giá"), M("Doanh thu thuần"), M("VAT"), M("Thực thu"), M("Tiền mặt"), M("Chuyển khoản"), M("Thẻ / Ví"), P("Tỷ trọng")],
        rows: list.map((p) => [p.periodLabel, p.billCount, p.grossRevenue, p.discountAmount, p.grossRevenue - p.discountAmount, p.vatAmount, p.netRevenue, p.cashRevenue, p.qrRevenue, p.cardRevenue, p.proportion]),
        total: hasBills ? ["TỔNG CỘNG", o.paidBillsCount, o.grossRevenue, o.totalDiscount, o.afterDiscount, o.vatTotal, o.netRevenue,
          list.reduce((s, p) => s + p.cashRevenue, 0), list.reduce((s, p) => s + p.qrRevenue, 0), list.reduce((s, p) => s + p.cardRevenue, 0), 100] : undefined,
      };
    }

    case "category": {
      const list = calculateCategoryReport(bills, productsMap);
      return {
        columns: [T("Nhóm hàng"), I("Số lượng bán"), M("Tổng doanh thu"), M("Giảm giá (món + đơn)"), M("Doanh thu thuần"), M("Giá vốn (COGS)"), M("Lợi nhuận gộp"), P("Tỷ suất LN")],
        rows: list.map((c) => [c.category, c.quantity, c.grossRevenue, c.totalDiscount, c.netRevenue, c.costPrice, c.grossProfit, c.grossProfitMarginPercent]),
        total: hasBills ? ["TỔNG CỘNG", list.reduce((s, c) => s + c.quantity, 0), list.reduce((s, c) => s + c.grossRevenue, 0), list.reduce((s, c) => s + c.totalDiscount, 0),
          list.reduce((s, c) => s + c.netRevenue, 0), list.reduce((s, c) => s + c.costPrice, 0), list.reduce((s, c) => s + c.grossProfit, 0), marginOf(list)] : undefined,
      };
    }

    case "product": {
      let list = calculateProductReport(bills, productsMap);
      const q = (ctx.productSearch || "").trim().toLowerCase();
      if (q) list = list.filter((p) => p.productName.toLowerCase().includes(q) || p.productCode.toLowerCase().includes(q) || p.category.toLowerCase().includes(q));
      if (ctx.productSort === "QTY_DESC") list = [...list].sort((a, b) => b.quantity - a.quantity);
      else if (ctx.productSort === "NAME_ASC") list = [...list].sort((a, b) => a.productName.localeCompare(b.productName, "vi"));
      else list = [...list].sort((a, b) => b.netRevenue - a.netRevenue);
      return {
        columns: [T("Mã món"), T("Tên món"), T("Nhóm"), T("ĐVT"), M("Đơn giá"), I("Số lượng"), M("Tổng doanh thu"), M("Giảm giá (món + đơn)"), M("Doanh thu thuần"), M("Giá vốn"), M("Lợi nhuận gộp"), P("Tỷ suất LN")],
        rows: list.map((p) => [p.productCode, p.productName, p.category, p.unit, p.basePrice, p.quantity, p.grossRevenue, p.totalDiscount, p.netRevenue, p.costPrice, p.grossProfit, p.grossProfitMarginPercent]),
        total: hasBills ? ["TỔNG CỘNG", "", "", "", "", list.reduce((s, p) => s + p.quantity, 0), list.reduce((s, p) => s + p.grossRevenue, 0), list.reduce((s, p) => s + p.totalDiscount, 0), list.reduce((s, p) => s + p.netRevenue, 0), list.reduce((s, p) => s + p.costPrice, 0), list.reduce((s, p) => s + p.grossProfit, 0), marginOf(list)] : undefined,
      };
    }

    case "staff": {
      const r = calculateStaffPerformance(bills);
      return {
        columns: [T("Nhân viên"), T("Tài khoản"), T("Vai trò"), T("Số món / Đơn"), M("Doanh thu thuần các món đã order"), M("Thực thu đã chốt (thu ngân)")],
        rows: [
          ...r.orderStaff.map((s) => [s.staffFullName, s.staffUsername, "Nhận order", `${s.itemsCount} món`, s.netRevenue, 0] as Cell[]),
          ...r.cashierStaff.map((c) => [c.staffFullName, c.staffUsername, "Thu ngân", `${c.billCount} đơn`, 0, c.netRevenue] as Cell[]),
        ],
      };
    }

    case "staffItems": {
      const { items } = staffItemSummary(soldItemRows(bills, ctx.codeMap, (it) => findProductForLine(it, productsMap)?.category || "", ctx.lookupTopping));
      return {
        columns: [T("Nhân viên order"), T("Mã món"), T("Tên món"), T("Nhóm"), I("Số lượng"), M("Tổng doanh thu"), M("Giảm giá (món + đơn)"), M("Doanh thu thuần"), I("Số HĐ")],
        rows: items.map((r) => [r.orderStaffName, r.productCode, r.productName, r.category, r.quantity, r.grossAmount, r.discountAmount, r.netAmount, r.billCount]),
        total: items.length ? ["TỔNG CỘNG", "", "", "", items.reduce((s, r) => s + r.quantity, 0), items.reduce((s, r) => s + r.grossAmount, 0), items.reduce((s, r) => s + r.discountAmount, 0), items.reduce((s, r) => s + r.netAmount, 0), ""] : undefined,
      };
    }

    case "hourly": {
      const list = calculateHourlyReport(bills).filter((h) => h.billCount > 0);
      return {
        columns: [T("Khung giờ"), I("Số đơn"), M("Tổng doanh thu"), M("Tổng giảm giá"), M("Doanh thu thuần"), M("Tiền thuế VAT"), M("Thực thu")],
        rows: list.map((h) => [h.hourLabel, h.billCount, h.grossRevenue, h.totalDiscount, h.grossRevenue - h.totalDiscount, h.vatAmount, h.netRevenue]),
        total: hasBills ? ["TỔNG CỘNG", o.paidBillsCount, o.grossRevenue, o.totalDiscount, o.afterDiscount, o.vatTotal, o.netRevenue] : undefined,
      };
    }

    case "paymentMethods": {
      const map = calculatePaymentMethodsReport(bills);
      return {
        columns: [T("Hình thức thanh toán"), I("Số giao dịch"), M("Tổng doanh thu"), M("Giảm giá"), M("Doanh thu thuần"), M("Tiền VAT"), M("Thực thu")],
        rows: Object.entries(map).map(([m, s]) => [paymentLabel(m), s.billCount, s.grossRevenue, s.totalDiscount, s.grossRevenue - s.totalDiscount, s.vatAmount, s.finalAmount]),
        // Số giao dịch: hóa đơn trả hỗn hợp tính ở mỗi phương thức → tổng giao dịch có thể lớn hơn số hóa đơn
        total: hasBills ? ["TỔNG CỘNG", Object.values(map).reduce((s, x) => s + x.billCount, 0), o.grossRevenue, o.totalDiscount, o.afterDiscount, o.vatTotal, o.netRevenue] : undefined,
      };
    }

    case "promotions": {
      const p = calculatePromotionsReport(bills);
      const rows: Cell[][] = p.campaigns.map((c) => [c.promoCode, c.name, "Voucher / CTKM", c.usedCount, c.discountAmount]);
      if (p.pointsRedemption.usedCount > 0) rows.push(["KMT_POINTS", "Đổi điểm thưởng", "Tích điểm", p.pointsRedemption.usedCount, p.pointsRedemption.discountAmount]);
      for (const it of p.itemDiscounts.details) rows.push(["ITEM_PROMO", it.productName, "Giảm theo món", it.quantity, it.discountAmount]);
      return {
        columns: [T("Mã CT / Voucher"), T("Tên chương trình"), T("Loại hình"), I("Lượt áp dụng"), M("Chi phí giảm giá")],
        rows,
        total: rows.length ? ["TỔNG CỘNG", "", "", rows.reduce((s, r) => s + (Number(r[3]) || 0), 0), p.totalDiscountAmount] : undefined,
      };
    }

    case "campaigns": {
      const r = calculateCampaignReport(bills);
      return {
        columns: [T("Tên chương trình"), T("Mã CT"), T("Loại"), I("Số hóa đơn"), I("Số combo"), M("Tổng giảm giá"), M("Doanh thu HĐ"), I("Lượt dùng voucher"), I("Điểm đã đổi")],
        rows: r.campaigns.map((c) => [c.name, c.code, c.typeLabel, c.billCount, c.comboCount, c.totalDiscount, c.revenue, c.vouchersUsed, c.pointsUsed ?? 0]),
        total: r.campaigns.length ? ["TỔNG CỘNG", "", "", r.billCount, r.comboCount, r.totalDiscount, r.revenue, r.vouchersUsed, r.pointsUsed] : undefined,
      };
    }

    case "bills": {
      const list = filterBillsByStatus(bills, ctx.billStatus);
      return {
        columns: [T("Mã HĐ"), T("Thời gian"), T("Bàn"), T("Người nhận order"), T("Thu ngân"), T("Trạng thái"), M("Tổng doanh thu"), M("Giảm giá món"), M("Giảm giá đơn / voucher / điểm"), M("Doanh thu thuần"), M("VAT"), M("Thực thu"), T("HTTT"), T("Mã voucher"), I("Số món xóa / hủy"), M("Tiền xóa / hủy món")],
        rows: list.map((b) => {
          const del = billRemovedItems(b as never);
          return [
            b.billCode || b.orderCode || String(b.id || "").slice(0, 8), vnDateTime(getBillTimestamp(b)), b.tableName || "",
            b.orderStaff || "", b.staffFullName || b.cashierName || b.staffUsername || "", billStatusLabel(billStatusOf(b)),
            billSubTotal(b), billItemDiscount(b), billLevelDiscount(b), billNetSale(b), Number(b.vatAmount || 0), billFinalAmount(b),
            paymentLabel(b.paymentMethod), voucherCodes(b), del.reduce((s, d) => s + d.quantity, 0), del.reduce((s, d) => s + d.amount, 0),
          ];
        }),
        // Tổng chỉ cộng hóa đơn hoàn thành (đơn hủy không tính doanh thu) — khớp Báo cáo tổng quan
        total: list.some(isRevenueBill) ? (() => {
          const paid = list.filter(isRevenueBill);
          const sum = (f: (b: HistoryOrder) => number) => paid.reduce((s, b) => s + f(b), 0);
          return [`TỔNG ${paid.length} HĐ HOÀN THÀNH`, "", "", "", "", "", sum(billSubTotal), sum(billItemDiscount), sum(billLevelDiscount), sum(billNetSale),
            sum((b) => Number(b.vatAmount || 0)), sum(billFinalAmount), "", "", "", ""] as Cell[];
        })() : undefined,
      };
    }

    case "billItems": {
      const rows: Cell[][] = [];
      for (const b of filterBillsByStatus(bills, ctx.billStatus)) {
        const code = b.billCode || b.orderCode || String(b.id || "").slice(0, 8);
        const cashier = b.staffFullName || b.cashierName || b.staffUsername || "";
        // Giảm giá đơn (voucher, giảm % hóa đơn, đổi điểm…) chia về từng món
        for (const { item: it, parts } of splitBillLines(b, ctx.lookupTopping)) {
          const orderer = it.orderedByName || it.orderedBy || b.orderStaff || "";
          const orderedAt = Number(it.orderedAt) || getBillTimestamp(b);
          // Topping là dòng riêng ngay dưới món gốc
          for (const part of parts) {
            rows.push([
              code, billStatusLabel(billStatusOf(b)), b.tableName || "",
              part.isTopping ? part.code : resolveProductCode(it as unknown as CodeLine, ctx.codeMap),
              part.isTopping ? `+ ${part.name}` : part.name,
              part.isTopping ? `Topping (kèm ${part.parentName})` : [it.selectedSize ? `Size ${it.selectedSize}` : "", it.selectedSugar || "", it.selectedIce || ""].filter(Boolean).join(" • "),
              part.quantity, part.quantity > 0 ? Math.round(part.grossRevenue / part.quantity) : 0,
              part.grossRevenue, part.discount, part.netRevenue,
              orderer, cashier, vnDateTime(orderedAt),
            ]);
          }
        }
      }
      return {
        columns: [T("Mã HĐ"), T("Trạng thái"), T("Bàn"), T("Mã món"), T("Tên món"), T("Tùy chọn"), I("Số lượng"), M("Đơn giá"), M("Thành tiền trước giảm"), M("Giảm giá (món + đơn)"), M("Thành tiền"), T("Người order món"), T("Thu ngân"), T("Giờ gọi món")],
        rows,
        // Thành tiền = sau mọi giảm giá (giảm giá đơn chia về từng món) → tổng khớp Doanh thu thuần của các hóa đơn
        total: rows.length ? ["TỔNG CỘNG", "", "", "", "", "", rows.reduce((s, r) => s + Number(r[6]), 0), "",
          rows.reduce((s, r) => s + Number(r[8]), 0), rows.reduce((s, r) => s + Number(r[9]), 0), rows.reduce((s, r) => s + Number(r[10]), 0), "", "", ""] : undefined,
      };
    }

    case "deletedItems": {
      const rows: Cell[][] = [];
      for (const b of filterBillsByStatus(bills, ctx.billStatus)) {
        for (const e of billRemovedItems(b as never)) {
          rows.push([
            b.billCode || b.orderCode || String(b.id || "").slice(0, 8), billStatusLabel(billStatusOf(b)), b.tableName || "", vnDateTime(e.timestamp),
            resolveProductCode({ productId: e.productId ?? undefined, name: e.name } as CodeLine, ctx.codeMap), e.name, e.quantity, e.unitPrice, e.amount,
            e.reason, e.staffFullName || e.staffUsername, e.sentToKitchen ? "Có" : "Không",
          ]);
        }
      }
      return {
        columns: [T("Mã HĐ"), T("Trạng thái"), T("Bàn"), T("Thời gian xóa"), T("Mã món"), T("Tên món"), I("Số lượng"), M("Đơn giá"), M("Giá trị xóa"), T("Lý do"), T("Nhân viên"), T("Đã gửi bếp")],
        rows,
        total: rows.length ? ["TỔNG CỘNG", "", "", "", "", "", rows.reduce((s, r) => s + Number(r[6]), 0), "", rows.reduce((s, r) => s + Number(r[8]), 0), "", "", ""] : undefined,
      };
    }

    case "cancellations": {
      const c = calculateCancellationReport(bills);
      return {
        columns: [T("Thời điểm hủy"), T("Mã hóa đơn"), T("Bàn / Khu vực"), T("Nhân viên"), T("Lý do hủy"), T("Chi tiết món"), M("Giá trị thất thoát")],
        rows: c.bills.map((b) => [vnDateTime(Number(b.cancelledAt) || 0), b.billCode || "", b.tableName || "", b.staffFullName || "", b.reason || "", (b.items || []).join(", "), Number(b.subTotal) || 0]),
        total: c.bills.length ? ["TỔNG CỘNG", `${c.cancelledBillsCount} đơn`, "", "", "", "", c.totalLossValue] : undefined,
      };
    }

    case "cashShifts": {
      const list = calculateCashShiftReport(ctx.shifts || [], bills);
      return {
        columns: [T("Mã ca"), T("Tên ca"), T("Thu ngân"), M("Đầu ca"), M("Bán tiền mặt"), M("Nộp thêm"), M("Chi vặt"), M("Két kỳ vọng"), M("Thực kiểm"), M("Chênh lệch")],
        rows: list.map((s) => [s.shiftCode, s.shiftName || "", s.staffFullName, s.initialCash, s.cashSales, s.cashIn, s.cashOut, s.expectedCash, s.actualCash, s.difference]),
      };
    }

    case "grossProfit": {
      const gp = calculateGrossProfitReport(bills, productsMap);
      return {
        columns: [T("Mã món"), T("Tên món"), I("Số lượng"), M("Đơn giá bán"), M("Đơn giá vốn"), M("Doanh thu thuần"), M("Tổng giá vốn"), M("Lợi nhuận gộp"), P("Tỷ suất LN")],
        rows: gp.items.map((g) => [g.productCode || "", g.productName || "", g.quantity, g.avgSellingPrice, g.avgCostPrice, g.netRevenue, g.cogs, g.grossProfit, g.grossProfitMarginPercent]),
        total: gp.items.length ? ["TỔNG CỘNG", "", gp.summary.totalQuantity, "", "", gp.summary.netRevenue, gp.summary.totalCOGS, gp.summary.grossProfit, gp.summary.grossProfitMarginPercent] : undefined,
      };
    }

    case "endOfDay": {
      const z = generateEndOfDayZReport(bills, ctx.shifts || [], ctx.tables || [], productsMap, { date: ctx.date, storeCode: ctx.storeCode, storeName: ctx.storeName });
      const t1 = z.tab1_tongHop;
      return {
        columns: [T("Chỉ tiêu cuối ngày"), T("Giá trị"), T("Ghi chú đối soát")],
        rows: [
          ["Tổng doanh thu (Gross sale)", t1.grossRevenue, "Giá bán trước giảm giá"],
          ["Giảm giá món", t1.itemDiscounts, "Giảm trên món + khuyến mãi theo món"],
          ["Giảm giá đơn / voucher / đổi điểm", t1.billDiscounts, "Giảm cả hóa đơn"],
          ["Tổng giảm giá", t1.totalDiscount, "Giảm món + giảm đơn"],
          ["Doanh thu thuần (Net sale)", t1.afterDiscount, "Tổng doanh thu − Tổng giảm giá"],
          ["Thuế GTGT (VAT)", t1.vatTotal, "Đã chốt trên hóa đơn"],
          ["Thực thu", t1.netRevenue, "Doanh thu thuần + VAT (khách trả)"],
          ["Hoàn trả (Refund)", t1.refundAmount, "Đơn trả lại tiền"],
          ["Thực thu sau hoàn trả", t1.netRevenueWithoutRefund, "Thực thu − Hoàn trả"],
          ["Tiền mặt thu được", z.tab2_thuChi.cashSales, "Thu ngân chốt"],
          ["Chuyển khoản QR thu được", z.tab2_thuChi.transferSales, "VietQR ngân hàng"],
          ["Thẻ / khác thu được", z.tab2_thuChi.cardSales, "TM + CK + Thẻ = Thực thu"],
          ["Tổng sản phẩm bán ra", `${z.tab3_hangHoa.totalItemsSold}`, "Gồm cả topping"],
          ["Số hóa đơn đã hủy", `${t1.cancelledBillsCount}`, `${t1.cancelledBillsAmount.toLocaleString("vi-VN")} đ`],
          ["Số món xóa / hủy", `${t1.deletedItemsCount}`, "Món đã lưu bị xóa + món của đơn hủy"],
          ["Tổng tiền xóa / hủy món", t1.deletedItemsAmount, "Không cộng chung với giá trị đơn hủy"],
        ],
      };
    }
  }
}

/** Thay đổi % so với kỳ trước (null khi kỳ trước = 0) */
export function percentChange(current: number, previous: number): number | null {
  if (!previous) return null;
  return Math.round(((current - previous) / Math.abs(previous)) * 1000) / 10;
}

/** Kỳ liền trước cùng độ dài (yyyy-MM-dd) */
export function previousRange(range: { from: string; to: string }): { from: string; to: string } {
  const toMs = (s: string) => { const [y, m, d] = s.split("-").map(Number); return Date.UTC(y, m - 1, d); };
  const ymd = (ms: number) => { const d = new Date(ms); return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}`; };
  const days = Math.round((toMs(range.to) - toMs(range.from)) / 86_400_000) + 1;
  return { from: ymd(toMs(range.from) - days * 86_400_000), to: ymd(toMs(range.from) - 86_400_000) };
}

/** Lọc ca + nhân viên như app: nhân viên khớp thu ngân (username / họ tên) HOẶC người order một món trong đơn */
export function filterHubBills(
  bills: HistoryOrder[],
  shiftId = "ALL",
  staff = "ALL",
  opts: { cashierOnly?: boolean; staffAliases?: Iterable<string> } = {}
): HistoryOrder[] {
  const targets = new Set<string>();
  if (staff !== "ALL") {
    targets.add(staff);
    targets.add(staff.toLowerCase());
  }
  if (opts.staffAliases) {
    for (const a of opts.staffAliases) {
      if (a) {
        targets.add(a);
        targets.add(a.toLowerCase());
      }
    }
  }

  return bills.filter((b) => {
    if (shiftId !== "ALL" && b.shiftId !== shiftId) return false;
    if (staff !== "ALL") {
      const cashier =
        targets.has(String(b.staffUsername || "")) ||
        targets.has(String(b.staffUsername || "").toLowerCase()) ||
        targets.has(String(b.staffFullName || "")) ||
        targets.has(String(b.cashierName || ""));
      if (opts.cashierOnly) return cashier;
      if (
        !cashier &&
        !extractBillItems(b).some(
          (it) =>
            targets.has(String(it.orderedBy || "")) ||
            targets.has(String(it.orderedBy || "").toLowerCase()) ||
            targets.has(String(it.orderedByName || ""))
        )
      ) {
        return false;
      }
    }
    return true;
  });
}

/**
 * Báo cáo khuyến mãi / chương trình: lọc nhân viên tính cho NGƯỜI BẤM MÓN được ưu đãi (combo tính cho người bấm món
 * bánh / ly được giảm), không phải người thu tiền. Mỗi hóa đơn chỉ giữ phần khuyến mãi của nhân viên đó (staffShares) —
 * cộng mọi nhân viên lại đúng bằng tổng của quán, không cộng dư. Xem lib/promo-attribution.ts.
 */
export const PROMO_STAFF_KINDS: ReadonlySet<ReportKind> = new Set<ReportKind>(["promotions", "campaigns"]);

/** Hóa đơn cho báo cáo khuyến mãi: lọc ca, rồi (nếu chọn nhân viên) giữ phần khuyến mãi của người bấm món đó */
export function promoHubBills(
  bills: HistoryOrder[],
  shiftId = "ALL",
  staff = "ALL",
  opts: { staffAliases?: Iterable<string> } = {},
): HistoryOrder[] {
  const byShift = filterHubBills(bills, shiftId, "ALL");
  return staff === "ALL" ? byShift : attributeBillsToStaff(byShift, staffMatcher(staff, opts.staffAliases));
}

/** Báo cáo hàng hóa: lọc nhân viên theo NGƯỜI BẤM MÓN (chỉ món người đó bấm, tiền hóa đơn tính lại theo các món đó) */
export const GOODS_STAFF_KINDS: ReadonlySet<ReportKind> = new Set<ReportKind>(["category", "product", "staffItems"]);

export function goodsHubBills(
  bills: HistoryOrder[],
  shiftId = "ALL",
  staff = "ALL",
  opts: { staffAliases?: Iterable<string> } = {},
): HistoryOrder[] {
  const byShift = filterHubBills(bills, shiftId, "ALL");
  return staff === "ALL" ? byShift : goodsBillsForStaff(byShift, staffMatcher(staff, opts.staffAliases));
}

export interface HubStaffEntry {
  id: string; // display name / full name
  label: string; // Họ và tên
  aliases: string[]; // ["dangkhoa", "TRẦN HỮU ĐĂNG KHOA"]
}

/** Tập tên (username + họ tên, viết thường) của các tài khoản còn tồn tại. */
export function activeStaffNameSet(users: { username?: string; fullName?: string; name?: string }[]): Set<string> {
  const set = new Set<string>();
  for (const u of users) {
    const un = String(u.username || "").trim().toLowerCase();
    const fn = String(u.fullName || u.name || "").trim().toLowerCase();
    if (un) set.add(un);
    if (fn) set.add(fn);
  }
  return set;
}

/**
 * Dựng danh sách nhân viên đầy đủ và không trùng lặp cho bộ lọc:
 * Gom theo danh tính người (ưu tiên hiển thị Họ và tên thay vì username).
 * Hợp nhất từ bills, danh mục người dùng (users) và ca làm việc (shifts).
 */
export function buildHubStaffEntries(
  bills: HistoryOrder[],
  users?: { username?: string; fullName?: string; name?: string }[],
  shifts?: { staffUsername?: string; staffFullName?: string }[],
  opts?: { activeOnly?: boolean }
): HubStaffEntry[] {
  const userToFull = new Map<string, string>();
  const fullToUser = new Map<string, string>();

  // 1. Thu thập ánh xạ từ danh mục users
  if (users) {
    for (const u of users) {
      const un = String(u.username || "").trim().toLowerCase();
      const fn = String(u.fullName || u.name || "").trim();
      if (un && fn) {
        userToFull.set(un, fn);
        fullToUser.set(fn.toLowerCase(), String(u.username || "").trim());
      }
    }
  }

  // 2. Thu thập từ ca làm việc (shifts)
  if (shifts) {
    for (const s of shifts) {
      const un = String(s.staffUsername || "").trim().toLowerCase();
      const fn = String(s.staffFullName || "").trim();
      if (un && fn) {
        if (!userToFull.has(un)) userToFull.set(un, fn);
        if (!fullToUser.has(fn.toLowerCase())) fullToUser.set(fn.toLowerCase(), String(s.staffUsername || "").trim());
      }
    }
  }

  // 3. Thu thập từ hóa đơn (bills)
  for (const b of bills) {
    const un = String(b.staffUsername || "").trim().toLowerCase();
    const fn = String(b.staffFullName || b.cashierName || "").trim();
    if (un && fn) {
      if (!userToFull.has(un)) userToFull.set(un, fn);
      if (!fullToUser.has(fn.toLowerCase())) fullToUser.set(fn.toLowerCase(), String(b.staffUsername || "").trim());
    }
    for (const it of extractBillItems(b)) {
      const iun = String(it.orderedBy || "").trim().toLowerCase();
      const ifn = String(it.orderedByName || "").trim();
      if (iun && ifn) {
        if (!userToFull.has(iun)) userToFull.set(iun, ifn);
        if (!fullToUser.has(ifn.toLowerCase())) fullToUser.set(ifn.toLowerCase(), String(it.orderedBy || "").trim());
      }
    }
  }

  // 4. Gom nhóm không trùng theo Họ và tên
  const map = new Map<string, { label: string; aliases: Set<string> }>();

  function addPerson(uRaw?: string, fRaw?: string) {
    const u = String(uRaw || "").trim();
    const f = String(fRaw || "").trim();
    if (!u && !f) return;

    const resolvedFull = f || (u ? userToFull.get(u.toLowerCase()) : "") || "";
    const label = resolvedFull || u;
    const groupKey = label.toLowerCase();

    let entry = map.get(groupKey);
    if (!entry) {
      entry = { label, aliases: new Set<string>() };
      map.set(groupKey, entry);
    }
    if (u) {
      entry.aliases.add(u);
      entry.aliases.add(u.toLowerCase());
    }
    if (f) entry.aliases.add(f);
    if (resolvedFull) entry.aliases.add(resolvedFull);

    const mappedUser = fullToUser.get(label.toLowerCase());
    if (mappedUser) {
      entry.aliases.add(mappedUser);
      entry.aliases.add(mappedUser.toLowerCase());
    }
  }

  for (const b of bills) {
    addPerson(b.staffUsername, b.staffFullName || b.cashierName);
    for (const it of extractBillItems(b)) {
      addPerson(String(it.orderedBy || ""), it.orderedByName);
    }
  }
  if (shifts) {
    for (const s of shifts) {
      addPerson(s.staffUsername, s.staffFullName);
    }
  }
  if (users) {
    for (const u of users) {
      addPerson(u.username, u.fullName || u.name);
    }
  }

  let entries: HubStaffEntry[] = Array.from(map.values()).map((e) => ({
    id: e.label,
    label: e.label,
    aliases: Array.from(e.aliases),
  }));

  // Chỉ giữ người còn tài khoản (bỏ tài khoản đã xóa còn sót trong hóa đơn/ca cũ)
  if (opts?.activeOnly && users && users.length > 0) {
    const active = activeStaffNameSet(users);
    entries = entries.filter((e) => e.aliases.some((a) => active.has(a.trim().toLowerCase())));
  }

  entries.sort((a, b) => a.label.localeCompare(b.label, "vi"));
  return entries;
}

/** Danh sách tên nhân viên (Họ và tên) cho bộ lọc (thu ngân + người order món) */
export function hubStaffOptions(
  bills: HistoryOrder[],
  users?: { username?: string; fullName?: string; name?: string }[],
  shifts?: { staffUsername?: string; staffFullName?: string }[]
): string[] {
  return buildHubStaffEntries(bills, users, shifts).map((e) => e.label);
}
