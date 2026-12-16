import { resolveProductCode, type CodeLine, type ProductCodeMap } from "./product-code";
import * as XLSX from "xlsx";
import { guardExport } from "./export-guard";
import { format } from "date-fns";
import { vi } from "date-fns/locale";
import { escapeHtml } from "./html";
import {
  OverviewReportResult,
  PeriodRevenueItem,
  CategoryReportItem,
  ProductReportItem,
  StaffPerformanceResult,
  HourlyReportItem,
  PaymentMethodSummary,
  PromotionsReportResult,
  CancellationReportResult,
  CashShiftAuditItem,
  GrossProfitReportResult,
  EndOfDayReportData,
  HistoryOrder,
  OrderItem,
  formatVND,
  formatNumber,
  getBillTimestamp,
  billStatusLabel,
  billStatusOf,
  billSubTotal,
  isRevenueBill,
  billItemDiscount,
  billLevelDiscount,
  billPaymentPortions,
  isMixedPayment,
  isQrManuallyConfirmed,
  billOtherOrderDiscount,
  billFinalAmount,
  billNetSale,
  billTotalDiscount,
  billPointsDiscount,
  billPointsUsed,
  calculateOverviewReport,
  calculateRevenueByPeriod,
  calculatePaymentMethodsReport,
  calculateProductReport,
  calculateCategoryReport,
  calculateStaffPerformance,
  calculateHourlyReport,
  calculateCancellationReport,
  calculateGrossProfitReport,
  deduplicateBills,
  type ProductLookup, findProductForLine } from "./reports";
import { soldItemRows, staffItemSummary } from "./staff-sales-report";
import { splitBillLines, type ToppingLookup } from "./topping-split";
import { billRemovedItems, type DeletionReport } from "./item-deletion";
import type { CampaignReport } from "./promotion-report";

export interface ReportStoreInfo {
  storeName?: string;
  address?: string;
  phone?: string;
  storeCode?: string;
  [key: string]: unknown;
}

function downloadWorkbook(wb: XLSX.WorkBook, filename: string) {
  XLSX.writeFile(wb, filename);
}

/**
 * Định dạng tên file theo chuẩn DOCS-REPORT-SPEC-2026-01:
 * [MaLoaiBaoCao]_[StoreCode]_[TuNgay]_[DenNgay]_[Timestamp].xlsx
 */
export function formatReportFileName(
  reportCode: string,
  storeCode = "TRAM01",
  startDate?: Date | string | null,
  endDate?: Date | string | null,
  ext: "xlsx" | "pdf" = "xlsx"
): string {
  const now = new Date();
  const timeStr = format(now, "HHmmss");
  const sStr = startDate ? format(new Date(startDate), "yyyyMMdd") : format(now, "yyyyMMdd");
  const eStr = endDate ? format(new Date(endDate), "yyyyMMdd") : sStr;
  const cleanStore = (storeCode || "TRAM01").toUpperCase().replace(/[^A-Z0-9]/g, "");

  return `${reportCode}_${cleanStore}_${sStr}_${eStr}_${timeStr}.${ext}`;
}

export interface ExportReportOptions {
  reportCode: string;
  reportTitle: string;
  storeName?: string;
  storeAddress?: string;
  storePhone?: string;
  storeCode?: string;
  dateRangeText?: string;
  startDate?: Date | string | null;
  endDate?: Date | string | null;
  headers: string[];
  rows: (string | number)[][];
  totalRow?: (string | number)[];
  notes?: string;
}

/**
 * Xuất dữ liệu báo cáo dạng Excel chuyên nghiệp chuẩn dàn trang (Mục 7.2)
 */
const PLACEHOLDER = /^\s*[-—–]?\s*$/;

/**
 * Excel phải hiểu cột tiền / số lượng là SỐ: ở cột số (có ít nhất 1 ô là số), ô trống / gạch ("-", "—") của dòng dữ liệu
 * ghi là 0; ở dòng TỔNG ghi ô trống (không phải số liệu cộng được, vd đơn giá) thay cho dấu gạch.
 */
export function numericSafeRows(
  width: number,
  rows: (string | number)[][],
  totalRow?: (string | number)[]
): { rows: (string | number)[][]; totalRow?: (string | number)[] } {
  const numericCol = Array.from({ length: width }, (_, i) => rows.some((r) => typeof r[i] === "number"));
  const fixCell = (v: string | number | undefined, i: number, zero: string | number) =>
    numericCol[i] && (v == null || (typeof v === "string" && PLACEHOLDER.test(v))) ? zero : v ?? "";
  return {
    rows: rows.map((r) => r.map((v, i) => fixCell(v, i, 0))),
    totalRow: totalRow?.map((v, i) => (i === 0 ? v : fixCell(v, i, ""))),
  };
}

export function exportStandardReportExcel(opts: ExportReportOptions) {
  if (!guardExport("EXPORT_REPORTS")) return;
  const wb = XLSX.utils.book_new();

  const storeTitle = (opts.storeName || "POS TRẠM").toUpperCase();
  const address = opts.storeAddress || "Đà Lạt, Lâm Đồng";
  const phone = opts.storePhone || "0987.654.321";
  const rangeText = opts.dateRangeText || `Kỳ báo cáo: ${format(new Date(), "dd/MM/yyyy")}`;
  const exportTimeText = `Ngày giờ xuất: ${format(new Date(), "dd/MM/yyyy HH:mm:ss", { locale: vi })} (UTC+7)`;

  // Xây dựng ma trận dòng:
  // Dòng 1-3: Header cửa hàng
  // Dòng 4: trống
  // Dòng 5-7: Tiêu đề báo cáo
  // Dòng 8: trống
  // Dòng 9: Header cột
  // Dòng 10+: Dữ liệu
  // Dòng cuối: Tổng cộng
  // Cách 2 dòng: Chữ ký xác nhận
  const { rows: cleanRows, totalRow: cleanTotal } = numericSafeRows(opts.headers.length, opts.rows, opts.totalRow);
  const sheetAoa: (string | number)[][] = [
    [storeTitle],
    [`Địa chỉ: ${address}`],
    [`Điện thoại: ${phone}`],
    [],
    [opts.reportTitle.toUpperCase()],
    [rangeText],
    [exportTimeText],
    [],
    opts.headers,
    ...cleanRows,
  ];

  if (cleanTotal) {
    sheetAoa.push(cleanTotal);
  }

  // Chữ ký xác nhận
  sheetAoa.push([]);
  sheetAoa.push([]);
  const sigRow1: string[] = ["Người lập biểu", "", "Thu ngân trưởng / Quản lý", "", "Chủ cửa hàng / Giám đốc"];
  const sigRow2: string[] = ["(Ký, ghi rõ họ tên)", "", "(Ký, ghi rõ họ tên)", "", "(Ký, duyệt)"];
  sheetAoa.push(sigRow1);
  sheetAoa.push(sigRow2);

  const ws = XLSX.utils.aoa_to_sheet(sheetAoa);

  // Set độ rộng cột tự động
  const colWidths = opts.headers.map((h, i) => {
    let maxLen = h.length;
    opts.rows.forEach((r) => {
      const valStr = String(r[i] ?? "");
      if (valStr.length > maxLen) maxLen = valStr.length;
    });
    return { wch: Math.max(maxLen + 4, 14) };
  });
  ws["!cols"] = colWidths;

  const fileName = formatReportFileName(opts.reportCode, opts.storeCode, opts.startDate, opts.endDate, "xlsx");
  XLSX.utils.book_append_sheet(wb, ws, "Báo cáo");
  downloadWorkbook(wb, fileName);
}

/**
 * Dựng HTML báo cáo chuẩn (thuần, không đụng window). Mọi giá trị nội suy đều được escape.
 */
export function buildStandardReportHtml(opts: ExportReportOptions): string {
  const e = escapeHtml;

  const storeTitle = (opts.storeName || "POS TRẠM").toUpperCase();
  const address = opts.storeAddress || "Đà Lạt, Lâm Đồng";
  const phone = opts.storePhone || "0987.654.321";
  const rangeText = opts.dateRangeText || `Kỳ báo cáo: ${format(new Date(), "dd/MM/yyyy")}`;
  const exportTimeText = `Ngày giờ xuất: ${format(new Date(), "dd/MM/yyyy HH:mm:ss", { locale: vi })} (UTC+7)`;

  const tableHeaderHtml = opts.headers
    .map((h) => `<th style="padding: 10px 12px; border: 1px solid #D8CFBD; background: #FAF7F2; color: #1C1A2D; font-weight: 700; text-align: center; font-size: 13px;">${e(h)}</th>`)
    .join("");

  const tableRowsHtml = opts.rows
    .map((row, idx) => {
      const bg = idx % 2 === 0 ? "#FFFFFF" : "#FDFBF7";
      const cells = row
        .map((cell, cIdx) => {
          const isNum = typeof cell === "number" || (!isNaN(Number(cell)) && String(cell).trim() !== "" && cIdx > 1);
          const align = cIdx === 0 ? "center" : (isNum ? "right" : "left");
          const valDisplay = typeof cell === "number" ? formatNumber(cell) : String(cell);
          return `<td style="padding: 8px 12px; border: 1px solid #E6DEC8; text-align: ${align}; font-size: 13px; color: #1C1A2D;">${e(valDisplay)}</td>`;
        })
        .join("");
      return `<tr style="background: ${bg};">${cells}</tr>`;
    })
    .join("");

  const totalRowHtml = opts.totalRow
    ? `<tr style="background: #F8F4EE; font-weight: 800; border-top: 2px solid #7E2930; border-bottom: 2px solid #7E2930;">
        ${opts.totalRow
          .map((cell, cIdx) => {
            const align = cIdx === 0 ? "center" : (typeof cell === "number" ? "right" : "left");
            const valDisplay = typeof cell === "number" ? formatNumber(cell) : String(cell);
            return `<td style="padding: 10px 12px; border: 1px solid #D8CFBD; text-align: ${align}; font-size: 13px; color: #7E2930;">${e(valDisplay)}</td>`;
          })
          .join("")}
      </tr>`
    : "";

  return `
<!DOCTYPE html>
<html lang="vi">
<head>
  <meta charset="UTF-8">
  <title>${e(opts.reportTitle)}</title>
  <style>
    @import url('https://fonts.googleapis.com/css2?family=Be+Vietnam+Pro:wght@400;500;600;700;800&display=swap');
    @page { size: A4 portrait; margin: 12mm; }
    body {
      font-family: 'Be Vietnam Pro', -apple-system, BlinkMacSystemFont, sans-serif;
      margin: 0;
      padding: 16px;
      color: #1C1A2D;
      background: #FFFFFF;
      -webkit-print-color-adjust: exact;
      print-color-adjust: exact;
    }
    .header-table { width: 100%; border-collapse: collapse; margin-bottom: 20px; }
    .store-name { font-size: 15px; font-weight: 800; color: #1C1A2D; letter-spacing: 0.02em; }
    .store-sub { font-size: 12px; color: #5D5B63; margin-top: 2px; }
    .report-title {
      text-align: center;
      font-size: 20px;
      font-weight: 800;
      color: #7E2930;
      text-transform: uppercase;
      margin: 12px 0 4px;
      letter-spacing: 0.04em;
    }
    .report-meta {
      text-align: center;
      font-size: 12px;
      color: #5D5B63;
      margin-bottom: 18px;
    }
    .data-table {
      width: 100%;
      border-collapse: collapse;
      margin-bottom: 30px;
    }
    .sig-table {
      width: 100%;
      border-collapse: collapse;
      margin-top: 24px;
      page-break-inside: avoid;
    }
    .sig-title { font-size: 13px; font-weight: 700; color: #1C1A2D; text-align: center; }
    .sig-sub { font-size: 11px; font-style: italic; color: #8B8FA8; text-align: center; margin-top: 4px; }
    .sig-space { height: 70px; }
    @media print {
      body { padding: 0; }
      .no-print { display: none !important; }
    }
  </style>
</head>
<body>
  <table class="header-table">
    <tr>
      <td style="vertical-align: top;">
        <div class="store-name">${e(storeTitle)}</div>
        <div class="store-sub">Địa chỉ: ${e(address)}</div>
        <div class="store-sub">Hotline: ${e(phone)}</div>
      </td>
      <td style="text-align: right; vertical-align: top;">
        <div style="font-size: 11px; color: #8B8FA8; font-weight: 600;">HỆ THỐNG POS TRẠM F&B</div>
        <div style="font-size: 11px; color: #8B8FA8;">Mã BC: <strong>${e(opts.reportCode)}</strong></div>
      </td>
    </tr>
  </table>

  <div class="report-title">${e(opts.reportTitle)}</div>
  <div class="report-meta">
    <div>${e(rangeText)}</div>
    <div style="margin-top: 2px;">${e(exportTimeText)}</div>
  </div>

  <table class="data-table">
    <thead>
      <tr>${tableHeaderHtml}</tr>
    </thead>
    <tbody>
      ${tableRowsHtml}
      ${totalRowHtml}
    </tbody>
  </table>

  <table class="sig-table">
    <tr>
      <td style="width: 33%;">
        <div class="sig-title">Người lập biểu</div>
        <div class="sig-sub">(Ký, ghi rõ họ tên)</div>
        <div class="sig-space"></div>
      </td>
      <td style="width: 33%;">
        <div class="sig-title">Thu ngân trưởng / Quản lý</div>
        <div class="sig-sub">(Ký, ghi rõ họ tên)</div>
        <div class="sig-space"></div>
      </td>
      <td style="width: 34%;">
        <div class="sig-title">Chủ cửa hàng / Giám đốc</div>
        <div class="sig-sub">(Ký, duyệt)</div>
        <div class="sig-space"></div>
      </td>
    </tr>
  </table>

  <div class="no-print" style="text-align: center; margin-top: 30px;">
    <button onclick="window.print()" style="padding: 10px 24px; font-size: 14px; font-weight: 700; background: #7E2930; color: white; border: none; border-radius: 8px; cursor: pointer;">
      In / Lưu PDF ngay
    </button>
  </div>

  <script>
    window.onload = function() {
      setTimeout(function() {
        window.print();
      }, 400);
    };
  </script>
</body>
</html>
  `;
}

/**
 * In / Xuất PDF từ trình duyệt với bố cục chuẩn, font Be Vietnam Pro, màu Trạm #7E2930
 */
export function printStandardReportPDF(opts: ExportReportOptions) {
  if (!guardExport("EXPORT_REPORTS")) return;
  if (typeof window === "undefined") return;

  const printWindow = window.open("", "_blank");
  if (!printWindow) {
    alert("Vui lòng cho phép mở popup để in / xuất PDF!");
    return;
  }

  const html = buildStandardReportHtml(opts);
  printWindow.document.open();
  printWindow.document.write(html);
  printWindow.document.close();
}

// ==================== CÁC HÀM XUẤT 12 BÁO CÁO ====================

// 1. BÁO CÁO TỔNG QUAN QUẢN TRỊ
export function exportOverviewReport(data: OverviewReportResult, storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = ["Chỉ số tài chính / Vận hành", "Giá trị ghi nhận (VNĐ / Số lượng)"];
  const rows: (string | number)[][] = [
    ["Tổng số hóa đơn phát sinh trong kỳ", data.totalBillsCount],
    ["Số hóa đơn hoàn tất thanh toán (PAID)", data.paidBillsCount],
    ["Số hóa đơn bị hủy (CANCELLED)", data.cancelledBillsCount],
    ["Số hóa đơn hoàn tiền (REFUNDED)", data.refundedBillsCount],
    ["Tổng số lượt khách phục vụ", data.totalGuests],
    ["Tổng doanh thu (Gross sale)", data.grossRevenue],
    ["Giảm giá theo món (Item Discount)", data.itemDiscounts],
    ["Giảm giá hóa đơn (Bill Discount / Voucher)", data.billDiscounts],
    ["Giảm giá đổi điểm (Points Discount)", data.pointsDiscounts],
    ["Tổng giá trị giảm giá (Total Discount)", data.totalDiscount],
    ["Doanh thu thuần (Net sale) = Tổng doanh thu − Tổng giảm giá", data.afterDiscount],
    ["Tổng tiền thuế GTGT (VAT)", data.vatTotal],
    ["Thực thu (Doanh thu thuần + VAT)", data.netRevenue],
    ["Tiền hoàn trả khách (Refund)", data.refundAmount],
    ["Thực thu sau hoàn trả", data.netRevenueWithoutRefund],
    ["Thực thu trung bình / đơn hoàn tất", data.avgRevenuePerPaidBill],
    ["Tổng giá trị thất thoát đơn hủy", data.cancelledTotalValue],
    ["Tổng giá vốn hàng bán (COGS)", data.totalCostPrice],
    ["Lợi nhuận gộp (Gross Profit)", data.grossProfit],
    ["Tỷ suất lợi nhuận gộp (%)", Number(data.grossProfitMarginPercent)],
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_TONGHOP",
    reportTitle: "Báo cáo Tổng quan Quản trị",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 2. BÁO CÁO DOANH THU THEO KỲ
export function exportRevenueByPeriodReport(items: PeriodRevenueItem[], storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Thời gian",
    "Số đơn",
    "Tổng doanh thu",
    "Tổng giảm giá",
    "Doanh thu thuần",
    "Tiền thuế VAT",
    "Thực thu",
    "Tiền mặt",
    "Chuyển khoản QR",
    "Thẻ / Ví",
    "Tỷ trọng (%)",
  ];

  const rows = items.map((it) => [
    it.periodLabel,
    it.billCount,
    it.grossRevenue,
    it.discountAmount,
    it.grossRevenue - it.discountAmount,
    it.vatAmount,
    it.netRevenue,
    it.cashRevenue,
    it.qrRevenue,
    it.cardRevenue,
    Number(it.proportion),
  ]);

  const totalBills = items.reduce((s, i) => s + i.billCount, 0);
  const totalGross = items.reduce((s, i) => s + i.grossRevenue, 0);
  const totalDisc = items.reduce((s, i) => s + i.discountAmount, 0);
  const totalVat = items.reduce((s, i) => s + i.vatAmount, 0);
  const totalNet = items.reduce((s, i) => s + i.netRevenue, 0);
  const totalCash = items.reduce((s, i) => s + i.cashRevenue, 0);
  const totalQr = items.reduce((s, i) => s + i.qrRevenue, 0);
  const totalCard = items.reduce((s, i) => s + i.cardRevenue, 0);

  const totalRow = [
    "TỔNG CỘNG",
    totalBills,
    totalGross,
    totalDisc,
    totalGross - totalDisc,
    totalVat,
    totalNet,
    totalCash,
    totalQr,
    totalCard,
    "100%",
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_DOANHTHU_KY",
    reportTitle: "Báo cáo Doanh thu theo Kỳ",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 3. BÁO CÁO THEO NHÓM HÀNG / DANH MỤC
export function exportCategorySalesReport(items: CategoryReportItem[], storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "STT",
    "Nhóm hàng / Danh mục",
    "Số lượng bán",
    "Tổng doanh thu",
    "Giảm giá (món + đơn)",
    "Doanh thu thuần",
    "Giá vốn (COGS)",
    "Lợi nhuận gộp",
    "Tỷ suất LN (%)",
    "Tỷ trọng (%)",
  ];

  const rows = items.map((it, idx) => [
    idx + 1,
    it.category,
    it.quantity,
    it.grossRevenue,
    it.totalDiscount,
    it.netRevenue,
    it.costPrice,
    it.grossProfit,
    Number(it.grossProfitMarginPercent),
    Number(it.proportion || 0),
  ]);

  const totalQty = items.reduce((s, i) => s + i.quantity, 0);
  const totalGross = items.reduce((s, i) => s + i.grossRevenue, 0);
  const totalDisc = items.reduce((s, i) => s + i.totalDiscount, 0);
  const totalNet = items.reduce((s, i) => s + i.netRevenue, 0);
  const totalCogs = items.reduce((s, i) => s + i.costPrice, 0);
  const totalProfit = items.reduce((s, i) => s + i.grossProfit, 0);
  const avgMargin = totalNet > 0 ? Number(((totalProfit / totalNet) * 100).toFixed(2)) : 0;

  const totalRow = [
    "TỔNG CỘNG",
    "—",
    totalQty,
    totalGross,
    totalDisc,
    totalNet,
    totalCogs,
    totalProfit,
    Number(avgMargin),
    "100%",
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_NHOMHANG",
    reportTitle: "Báo cáo Doanh thu theo Nhóm hàng",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 4. BÁO CÁO HIỆU SUẤT MÓN ĂN / HÀNG HÓA
export function exportProductSalesReport(items: ProductReportItem[], storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Mã món",
    "Tên món ăn / Đồ uống",
    "Nhóm hàng",
    "ĐVT",
    "Đơn giá niêm yết",
    "Số lượng bán",
    "Tổng doanh thu",
    "Giảm giá (món + đơn)",
    "Doanh thu thuần",
    "Giá vốn đơn vị",
    "Lợi nhuận gộp",
    "Tỷ suất LN (%)",
  ];

  const rows = items.map((it) => [
    it.productCode || String(it.productId),
    it.productName,
    it.category,
    it.unit,
    it.basePrice,
    it.quantity,
    it.grossRevenue,
    it.totalDiscount,
    it.netRevenue,
    it.quantity > 0 ? Math.round(it.costPrice / it.quantity) : 0,
    it.grossProfit,
    Number(it.grossProfitMarginPercent),
  ]);

  const totalQty = items.reduce((s, i) => s + i.quantity, 0);
  const totalGross = items.reduce((s, i) => s + i.grossRevenue, 0);
  const totalDisc = items.reduce((s, i) => s + i.totalDiscount, 0);
  const totalNet = items.reduce((s, i) => s + i.netRevenue, 0);
  const totalProfit = items.reduce((s, i) => s + i.grossProfit, 0);
  const avgMargin = totalNet > 0 ? Number(((totalProfit / totalNet) * 100).toFixed(2)) : 0;

  const totalRow = [
    "TỔNG CỘNG",
    "—",
    "—",
    "—",
    "—",
    totalQty,
    totalGross,
    totalDisc,
    totalNet,
    "—",
    totalProfit,
    Number(avgMargin),
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_HANGHOA",
    reportTitle: "Báo cáo Hiệu suất Món ăn / Hàng hóa",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 5. BÁO CÁO NĂNG SUẤT NHÂN VIÊN
export function exportStaffPerformanceReport(data: StaffPerformanceResult, storeInfo?: ReportStoreInfo, dateText?: string) {
  // Order staff rows
  const orderRows = data.orderStaff.map((it) => [
    it.staffFullName,
    `@${it.staffUsername}`,
    it.itemsCount,
    it.grossRevenue,
    it.netRevenue,
  ]);

  const cashierRows = data.cashierStaff.map((it) => [
    it.staffFullName,
    `@${it.staffUsername}`,
    it.billCount,
    it.netRevenue,
  ]);

  // Combined matrix
  const combinedHeaders = [
    "Phân vai",
    "Nhân viên",
    "Tài khoản",
    "Số món / Số đơn",
    "Order: doanh thu thuần các món / Thu ngân: thực thu (VNĐ)",
  ];
  const combinedRows: (string | number)[][] = [
    ...orderRows.map((r) => ["Nhân viên Order", r[0], r[1], r[2], r[4]]),
    ...cashierRows.map((r) => ["Thu ngân chốt bill", r[0], r[1], r[2], r[3]]),
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_NHANVIEN",
    reportTitle: "Báo cáo Năng suất Bán hàng Nhân viên",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers: combinedHeaders,
    rows: combinedRows,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 6. BÁO CÁO THEO KHUNG GIỜ
export function exportHourlyReport(items: HourlyReportItem[], storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Khung giờ",
    "Số lượng hóa đơn",
    "Tổng doanh thu",
    "Tổng giảm giá",
    "Doanh thu thuần",
    "Tiền thuế VAT",
    "Thực thu",
    "Tỷ lệ đóng góp ngày (%)",
  ];

  const rows = items.map((it) => [
    it.hourLabel,
    it.billCount,
    it.grossRevenue,
    it.totalDiscount,
    it.grossRevenue - it.totalDiscount,
    it.vatAmount,
    it.netRevenue,
    Number(it.proportion || 0),
  ]);

  const totalBills = items.reduce((s, i) => s + i.billCount, 0);
  const totalGross = items.reduce((s, i) => s + i.grossRevenue, 0);
  const totalDisc = items.reduce((s, i) => s + i.totalDiscount, 0);
  const totalVat = items.reduce((s, i) => s + i.vatAmount, 0);
  const totalNet = items.reduce((s, i) => s + i.netRevenue, 0);

  const totalRow = ["TỔNG CỘNG", totalBills, totalGross, totalDisc, totalGross - totalDisc, totalVat, totalNet, "100%"];

  const opts: ExportReportOptions = {
    reportCode: "BC_KHUNGGIO",
    reportTitle: "Báo cáo Phân bổ theo Khung giờ",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 7. BÁO CÁO HÌNH THỨC THANH TOÁN
export function exportPaymentMethodsReport(data: Record<string, PaymentMethodSummary>, storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Hình thức thanh toán",
    "Số lượng giao dịch",
    "Tổng doanh thu",
    "Tổng giảm giá",
    "Doanh thu thuần",
    "Tiền thuế VAT",
    "Số tiền thực thu",
    "Tỷ trọng (%)",
  ];

  const labelMap: Record<string, string> = {
    CASH: "Tiền mặt (CASH)",
    TRANSFER_QR: "Chuyển khoản VietQR (TRANSFER_QR)",
    CARD: "Thẻ ngân hàng / Ví điện tử (CARD)",
  };

  const rows = Object.entries(data).map(([k, it]) => [
    labelMap[k] || k,
    it.billCount,
    it.grossRevenue,
    it.totalDiscount,
    it.grossRevenue - it.totalDiscount,
    it.vatAmount,
    it.finalAmount,
    Number(it.proportion || 0),
  ]);

  const totalBills = Object.values(data).reduce((s, i) => s + i.billCount, 0);
  const totalGross = Object.values(data).reduce((s, i) => s + i.grossRevenue, 0);
  const totalDisc = Object.values(data).reduce((s, i) => s + i.totalDiscount, 0);
  const totalVat = Object.values(data).reduce((s, i) => s + i.vatAmount, 0);
  const totalNet = Object.values(data).reduce((s, i) => s + i.finalAmount, 0);

  const totalRow = ["TỔNG CỘNG", totalBills, totalGross, totalDisc, totalGross - totalDisc, totalVat, totalNet, "100%"];

  const opts: ExportReportOptions = {
    reportCode: "BC_PTTT",
    reportTitle: "Báo cáo Hình thức Thanh toán",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 8. BÁO CÁO KHUYẾN MÃI & VOUCHER
export function exportPromotionsReport(data: PromotionsReportResult, storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Mã chương trình / Voucher",
    "Tên chương trình",
    "Loại hình áp dụng",
    "Số lượt áp dụng",
    "Tổng chi phí giảm giá (VNĐ)",
  ];

  const rows: (string | number)[][] = [];

  data.campaigns.forEach((c) => {
    rows.push([c.promoCode, c.name, "Voucher / Giảm giá đơn", c.usedCount, c.discountAmount]);
  });

  if (data.pointsRedemption.usedCount > 0) {
    rows.push([
      "DIEM_THUONG",
      `Đổi ${data.pointsRedemption.totalPointsUsed} điểm thưởng`,
      "Tích điểm thành viên",
      data.pointsRedemption.usedCount,
      data.pointsRedemption.discountAmount,
    ]);
  }

  data.itemDiscounts.details.forEach((d) => {
    rows.push([
      `MON_${d.productId || ""}`,
      `Giảm giá: ${d.productName}`,
      "Chiết khấu món",
      d.quantity,
      d.discountAmount,
    ]);
  });

  const totalRow = [
    "TỔNG CỘNG",
    "—",
    "—",
    data.campaigns.reduce((s, c) => s + c.usedCount, 0) + data.pointsRedemption.usedCount + data.itemDiscounts.appliedCount,
    data.totalDiscountAmount,
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_KHUYENMAI",
    reportTitle: "Báo cáo Khuyến mãi & Voucher",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 9. BÁO CÁO HỦY MÓN & HỦY ĐƠN HÀNG
export function exportCancellationReport(data: CancellationReportResult, storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Thời điểm hủy",
    "Mã hóa đơn",
    "Bàn / Khu vực",
    "Chi tiết món hủy",
    "Giá trị thất thoát (VNĐ)",
    "Nhân viên thực hiện",
    "Lý do hủy đơn",
  ];

  const rows = data.bills.map((b) => [
    format(new Date(b.cancelledAt), "dd/MM/yyyy HH:mm"),
    b.billCode,
    b.tableName,
    b.items.join(", "),
    b.subTotal,
    b.staffFullName,
    b.reason,
  ]);

  const totalRow = ["TỔNG THẤT THOÁT", "—", "—", `${data.cancelledBillsCount} đơn hủy`, data.totalLossValue, "—", "—"];

  const opts: ExportReportOptions = {
    reportCode: "BC_HUYMON",
    reportTitle: "Báo cáo Hủy món & Hủy đơn hàng (Kiểm toán Thất thoát)",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 9b. BÁO CÁO XÓA MÓN (lý do bắt buộc)
export function exportDeletionReport(data: DeletionReport, storeInfo?: ReportStoreInfo, dateText?: string, productsMap?: ProductCodeMap) {
  const headers = ["Thời gian", "Bàn", "Mã đơn", "Mã món", "Tên món", "Số lượng", "Giá trị xóa (VNĐ)", "Lý do", "Đã gửi bếp", "Nhân viên"];
  const rows: (string | number)[][] = data.rows.map((r) => [
    r.timestamp ? format(new Date(r.timestamp), "dd/MM/yyyy HH:mm") : "—",
    r.tableName || "—",
    r.billCode || "—",
    resolveProductCode({ productId: r.productId, name: r.name }, productsMap) || "—",
    r.name,
    r.quantity,
    r.amount,
    r.reason || "—",
    r.sentToKitchen ? "Có" : "Không",
    r.staffFullName || r.staffUsername || "—",
  ]);
  rows.push(["TỔNG CỘNG", "—", "—", "—", `${data.entries} lần xóa`, data.quantity, data.amount, "—", "—", "—"]);
  rows.push([]);
  rows.push(["TỔNG HỢP THEO LÝ DO", "", "", "", "Lý do", "Số lượng", "Giá trị (VNĐ)", "Số lần", "", ""]);
  data.byReason.forEach((g) => rows.push(["", "", "", "", g.label, g.quantity, g.amount, g.count, "", ""]));
  rows.push([]);
  rows.push(["TỔNG HỢP THEO NHÂN VIÊN", "", "", "", "Nhân viên", "Số lượng", "Giá trị (VNĐ)", "Số lần", "", ""]);
  data.byStaff.forEach((g) => rows.push(["", "", "", "", g.label, g.quantity, g.amount, g.count, "", ""]));

  const opts: ExportReportOptions = {
    reportCode: "BC_XOAMON",
    reportTitle: "Báo cáo Xóa món",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
  };
  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 8b. BÁO CÁO KHUYẾN MÃI THEO CHIẾN DỊCH (2 sheet: tổng hợp + chi tiết hóa đơn)
export function exportCampaignReportExcel(data: CampaignReport, storeInfo?: ReportStoreInfo, dateText?: string, range?: { start?: Date | string | null; end?: Date | string | null }) {
  if (!guardExport("EXPORT_REPORTS")) return;
  downloadWorkbook(buildCampaignReportWorkbook(data, storeInfo, dateText), formatReportFileName("BC_KHUYENMAI_CT", storeInfo?.storeCode, range?.start, range?.end, "xlsx"));
}

/** Workbook báo cáo khuyến mãi theo chương trình (thuần, để test). Cột số luôn là SỐ (0 thay cho gạch) để Excel cộng được. */
export function buildCampaignReportWorkbook(data: CampaignReport, storeInfo?: ReportStoreInfo, dateText?: string): XLSX.WorkBook {
  const wb = XLSX.utils.book_new();
  const head = (title: string): (string | number)[][] => [
    [(storeInfo?.storeName || "POS TRẠM").toUpperCase()],
    [title.toUpperCase()],
    [dateText || `Kỳ báo cáo: ${format(new Date(), "dd/MM/yyyy")}`],
    [`Ngày giờ xuất: ${format(new Date(), "dd/MM/yyyy HH:mm:ss", { locale: vi })} (UTC+7)`],
    [],
  ];

  const summaryHeaders = ["Chương trình", "Mã chương trình", "Loại", "Số hóa đơn", "Số lượng combo", "Tổng giảm giá (VNĐ)", "Doanh thu các HĐ (VNĐ)", "Lượt dùng voucher", "Mã voucher đã dùng", "Điểm đã đổi"];
  const summaryAoa = [
    ...head("Báo cáo khuyến mãi theo chương trình"),
    summaryHeaders,
    ...data.campaigns.map((c) => [c.name, c.code || "—", c.typeLabel, c.billCount, c.comboCount || 0, c.totalDiscount, c.revenue, c.vouchersUsed, c.voucherCodes.join(", "), c.pointsUsed ?? 0]),
    ["TỔNG CỘNG", "", "", data.billCount, data.comboCount || 0, data.totalDiscount, data.revenue, data.vouchersUsed, "", data.pointsUsed || 0],
  ];
  const ws1 = XLSX.utils.aoa_to_sheet(summaryAoa);
  ws1["!cols"] = [{ wch: 32 }, { wch: 18 }, { wch: 28 }, { wch: 12 }, { wch: 14 }, { wch: 20 }, { wch: 22 }, { wch: 16 }, { wch: 40 }, { wch: 14 }];
  XLSX.utils.book_append_sheet(wb, ws1, "Tổng hợp chương trình");

  const detailHeaders = ["Chương trình", "Mã chương trình", "Mã hóa đơn", "Thời gian", "Bàn", "Số combo", "Mã voucher", "Giảm giá (VNĐ)", "Tổng tiền HĐ (VNĐ)", "Nhân viên", "Điểm đã đổi"];
  const detailRows: (string | number)[][] = [];
  data.campaigns.forEach((c) =>
    c.bills.forEach((b) =>
      detailRows.push([
        c.name,
        c.code || "—",
        b.billCode,
        b.timestamp ? format(new Date(b.timestamp), "dd/MM/yyyy HH:mm") : "—",
        b.tableName || "—",
        b.comboCount || 0,
        b.voucherCode || "—",
        b.discount || 0,
        b.finalAmount || 0,
        b.staff || "—",
        b.pointsUsed ?? 0,
      ])
    )
  );
  const ws2 = XLSX.utils.aoa_to_sheet([...head("Chi tiết hóa đơn áp dụng khuyến mãi"), detailHeaders, ...detailRows]);
  ws2["!cols"] = [{ wch: 32 }, { wch: 18 }, { wch: 18 }, { wch: 18 }, { wch: 12 }, { wch: 18 }, { wch: 16 }, { wch: 18 }, { wch: 22 }, { wch: 14 }];
  XLSX.utils.book_append_sheet(wb, ws2, "Chi tiết hóa đơn");

  // Sheet theo nhân viên: tổng toàn báo cáo, rồi từng chương trình × nhân viên
  const staffHeaders = ["Nhân viên", "Số hóa đơn có KM", "Số lượng combo", "Tổng giảm giá (VNĐ)", "Doanh thu các HĐ (VNĐ)", "Lượt dùng voucher", "Điểm đã đổi"];
  const staffAoa: (string | number)[][] = [
    ...head("Khuyến mãi theo nhân viên"),
    staffHeaders,
    ...data.staffTotals.map((r) => [r.staff, r.billCount, r.comboCount || 0, r.totalDiscount, r.revenue, r.vouchersUsed, r.pointsUsed || 0]),
    [],
    ["CHI TIẾT THEO TỪNG CHƯƠNG TRÌNH"],
    ["Chương trình", "Nhân viên", "Số hóa đơn", "Số lượng combo", "Tổng giảm giá (VNĐ)", "Doanh thu các HĐ (VNĐ)"],
    ...data.campaigns.flatMap((c) => c.staffRows.map((r) => [c.name, r.staff, r.billCount, r.comboCount || 0, r.totalDiscount, r.revenue])),
  ];
  const ws3 = XLSX.utils.aoa_to_sheet(staffAoa);
  ws3["!cols"] = [{ wch: 32 }, { wch: 24 }, { wch: 14 }, { wch: 16 }, { wch: 20 }, { wch: 22 }, { wch: 14 }];
  XLSX.utils.book_append_sheet(wb, ws3, "Theo nhân viên");
  return wb;
}

// 10. BÁO CÁO BÀN GIAO CA & CHÊNH LỆCH KÉT
export function exportCashShiftReport(items: CashShiftAuditItem[], storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Mã ca",
    "Nhân viên",
    "Thời gian mở/đóng",
    "Tiền đầu ca",
    "Doanh số tiền mặt",
    "Thu nộp thêm",
    "Chi vặt",
    "Hoàn tiền mặt",
    "Tiền lý thuyết kỳ vọng",
    "Tiền thực đếm",
    "Chênh lệch két",
  ];

  const rows = items.map((s) => {
    const openTime = format(new Date(s.openedAt), "dd/MM HH:mm");
    const closeTime = s.closedAt ? format(new Date(s.closedAt), "dd/MM HH:mm") : "Chưa đóng";
    return [
      s.shiftCode,
      s.staffFullName,
      `${openTime} - ${closeTime}`,
      s.initialCash,
      s.cashSales,
      s.cashIn,
      s.cashOut,
      s.refundCash,
      s.expectedCash,
      s.actualCash != null ? s.actualCash : s.expectedCash,
      s.difference,
    ];
  });

  const opts: ExportReportOptions = {
    reportCode: "BC_CAKET",
    reportTitle: "Báo cáo Bàn giao Ca & Chênh lệch Két",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// BÁO CÁO KHUYẾN MÃI & GIẢM GIÁ TRONG CA (MODULE 4)
export function exportShiftPromotionsExcel(
  shift: CashShiftAuditItem,
  shiftBills: HistoryOrder[],
  storeInfo?: ReportStoreInfo
) {
  const headers = [
    "STT",
    "Mã hóa đơn",
    "Bàn / Phòng",
    "Thời gian",
    "Thu ngân",
    "Tổng doanh thu",
    "Giảm giá món",
    "Giảm giá đơn / voucher",
    "Điểm dùng",
    "Giảm giá đổi điểm",
    "Tổng giảm giá",
    "Doanh thu thuần",
    "VAT",
    "Thực thu",
    "Phương thức",
  ];

  // Cùng công thức với Báo cáo tổng quan: giảm món + giảm đơn + đổi điểm = tổng giảm giá
  const paidBills = deduplicateBills(shiftBills).filter((b) => isRevenueBill(b));
  const cols = { gross: 5, item: 6, order: 7, pUsed: 8, pDisc: 9, tot: 10, net: 11, vat: 12, final: 13 };

  const rows: (string | number)[][] = paidBills.map((b, idx) => {
    const bTime = getBillTimestamp(b) || Date.now();
    const timeStr = format(new Date(bTime), "dd/MM/yyyy HH:mm");
    return [
      idx + 1,
      b.billCode || b.orderCode || b.id || "",
      b.tableName || "Mang về",
      timeStr,
      b.staffFullName || shift.staffFullName || "Thu ngân",
      billSubTotal(b),
      billItemDiscount(b),
      billOtherOrderDiscount(b),
      billPointsUsed(b),
      billPointsDiscount(b),
      billTotalDiscount(b),
      billNetSale(b),
      Number(b.vatAmount || 0),
      billFinalAmount(b),
      b.paymentMethod || "CASH",
    ];
  });

  const totalRow: (string | number)[] = ["TỔNG CỘNG", "—", "—", "—", "—"];
  for (const c of Object.values(cols)) totalRow[c] = rows.reduce((s, r) => s + (Number(r[c]) || 0), 0);
  totalRow.push("—");

  const opts: ExportReportOptions = {
    reportCode: `KM_CA_${shift.shiftCode}`,
    reportTitle: `Báo cáo Khuyến Mãi & Giảm Giá Ca ${shift.shiftCode}`,
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode || shift.storeCode,
    dateRangeText: `Mã ca: ${shift.shiftCode} - Thu ngân: ${shift.staffFullName}`,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 11. BÁO CÁO LỢI NHUẬN GỘP & GIÁ VỐN
export function exportGrossProfitReport(data: GrossProfitReportResult, storeInfo?: ReportStoreInfo, dateText?: string) {
  const headers = [
    "Mã món",
    "Tên món ăn / Đồ uống",
    "Nhóm hàng",
    "Số lượng bán",
    "Giá bán bình quân",
    "Giá vốn bình quân",
    "Doanh thu thuần",
    "Tổng giá vốn (COGS)",
    "Lợi nhuận gộp",
    "Tỷ suất LN gộp (%)",
  ];

  const rows = data.items.map((it) => [
    it.productCode || "—",
    it.productName,
    it.category || "—",
    it.quantity,
    it.avgSellingPrice,
    it.avgCostPrice,
    it.netRevenue,
    it.cogs,
    it.grossProfit,
    Number(it.grossProfitMarginPercent),
  ]);

  const totalRow = [
    "TỔNG CỘNG",
    "—",
    "—",
    data.summary.totalQuantity,
    "—",
    "—",
    data.summary.netRevenue,
    data.summary.totalCOGS,
    data.summary.grossProfit,
    Number(data.summary.grossProfitMarginPercent),
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_LOINHUAN",
    reportTitle: "Báo cáo Lợi nhuận gộp & Giá vốn (Gross Profit & COGS)",
    storeName: storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: storeInfo?.storeCode,
    dateRangeText: dateText,
    headers,
    rows,
    totalRow,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// 12. BÁO CÁO CUỐI NGÀY Z-REPORT
export function exportEndOfDayZReport(data: EndOfDayReportData, storeInfo?: ReportStoreInfo) {
  const headers = ["Chỉ số", "Phân hệ / Diễn giải", "Giá trị ghi nhận (VNĐ / Đơn vị)"];
  const rows: (string | number)[][] = [
    ["1. TỔNG HỢP", "Tổng doanh thu", data.tab1_tongHop.grossRevenue],
    ["1. TỔNG HỢP", "Giảm giá món", data.tab1_tongHop.itemDiscounts],
    ["1. TỔNG HỢP", "Giảm giá đơn / Voucher / Đổi điểm", data.tab1_tongHop.billDiscounts],
    ["1. TỔNG HỢP", "Tổng giảm giá", data.tab1_tongHop.totalDiscount],
    ["1. TỔNG HỢP", "Doanh thu thuần (Tổng doanh thu − Tổng giảm giá)", data.tab1_tongHop.afterDiscount],
    ["1. TỔNG HỢP", "Tiền thuế GTGT (VAT)", data.tab1_tongHop.vatTotal],
    ["1. TỔNG HỢP", "Thực thu (Doanh thu thuần + VAT)", data.tab1_tongHop.netRevenue],
    ["1. TỔNG HỢP", "Tiền hoàn trả khách", data.tab1_tongHop.refundAmount],
    ["1. TỔNG HỢP", "Thực thu sau hoàn trả", data.tab1_tongHop.netRevenueWithoutRefund],
    ["1. TỔNG HỢP", "Số hóa đơn hoàn tất", data.tab1_tongHop.paidBillsCount],
    ["1. TỔNG HỢP", "Tổng số lượt khách", data.tab1_tongHop.totalGuests],
    ["1. TỔNG HỢP", "Thực thu trung bình / đơn", data.tab1_tongHop.avgRevenuePerBill],
    ["1. TỔNG HỢP", "Số hóa đơn đã hủy (không tính doanh thu)", data.tab1_tongHop.cancelledBillsCount],
    ["1. TỔNG HỢP", "Giá trị hóa đơn đã hủy", data.tab1_tongHop.cancelledBillsAmount],
    ["1. TỔNG HỢP", "Số món xóa / hủy", data.tab1_tongHop.deletedItemsCount],
    ["1. TỔNG HỢP", "Tổng tiền xóa / hủy món", data.tab1_tongHop.deletedItemsAmount],

    ["2. THU CHI", "Doanh số Tiền mặt", data.tab2_thuChi.cashSales],
    ["2. THU CHI", "Doanh số Chuyển khoản QR", data.tab2_thuChi.transferSales],
    ["2. THU CHI", "Doanh số Thẻ POS", data.tab2_thuChi.cardSales],
    ["2. THU CHI", "Tổng thực thu (TM + CK + Thẻ)", data.tab2_thuChi.totalRevenue],
    ["2. THU CHI", "Tổng tiền nộp thêm vào két (Cash In)", data.tab2_thuChi.cashInTotal],
    ["2. THU CHI", "Tổng chi tiền mặt trong ngày (Cash Out)", data.tab2_thuChi.cashOutTotal],
    ["2. THU CHI", "Tổng hoàn tiền khách (Refund)", data.tab2_thuChi.refundTotal],

    ["3. HÀNG HÓA", "Tổng số sản phẩm bán ra", `${data.tab3_hangHoa.totalItemsSold} ly/món`],
    ...data.tab3_hangHoa.products.map((p) => [
      "3. HÀNG HÓA",
      `${p.productName} (${p.category})`,
      `${p.quantity} ${p.unit} - Doanh thu thuần ${formatVND(p.netRevenue)}`,
    ]),
    ["3. HÀNG HÓA", "Tổng doanh thu thuần các món", data.tab3_hangHoa.products.reduce((s, p) => s + p.netRevenue, 0)],

    ...data.tab4_phongBan.zones.map((z) => [
      "4. PHÒNG BÀN",
      `Khu vực: ${z.zone}`,
      `${z.billCount} hóa đơn - Thực thu ${formatVND(z.netRevenue)}`,
    ]),
  ];

  const opts: ExportReportOptions = {
    reportCode: "BC_CUOINGAY_Z",
    reportTitle: "Báo cáo Cuối ngày (End-of-Day Z-Report)",
    storeName: data.storeName || storeInfo?.storeName,
    storeAddress: storeInfo?.address,
    storePhone: storeInfo?.phone,
    storeCode: data.storeCode || storeInfo?.storeCode,
    dateRangeText: `Ngày kinh doanh: ${data.date}`,
    headers,
    rows,
  };

  return {
    opts,
    toExcel: () => exportStandardReportExcel(opts),
    toPDF: () => printStandardReportPDF(opts),
  };
}

// ==================== LEGACY EXPORT FUNCTIONS (BẢO TOÀN TƯƠNG THÍCH) ====================

export function exportRevenue(
  data: Array<{
    date?: string;
    totalOrders?: number;
    totalRevenue?: number;
    cashRevenue?: number;
    transferRevenue?: number;
    avgPerOrder?: number;
    [key: string]: unknown;
  }>,
  title = "Doanh thu"
) {
  if (!guardExport("EXPORT_REPORTS")) return;
  const rows = data.map((item) => ({
    "Ngày": item.date || "",
    "Số hóa đơn": item.totalOrders || 0,
    "Doanh thu (VNĐ)": item.totalRevenue || 0,
    "Tiền mặt (VNĐ)": item.cashRevenue || 0,
    "Chuyển khoản (VNĐ)": item.transferRevenue || 0,
    "TB/Đơn (VNĐ)": item.avgPerOrder || 0,
  }));
  const wb = XLSX.utils.book_new();
  const ws = XLSX.utils.json_to_sheet(rows);
  ws["!cols"] = [{ wch: 16 }, { wch: 14 }, { wch: 18 }, { wch: 18 }, { wch: 20 }, { wch: 16 }];
  XLSX.utils.book_append_sheet(wb, ws, title);
  downloadWorkbook(wb, `${title}_${format(new Date(), "yyyy-MM-dd")}.xlsx`);
}

export function exportHistory(data: HistoryOrder[], productsMap?: ProductCodeMap, lookupTopping?: (name: string) => ToppingLookup | undefined) {
  if (!guardExport("EXPORT_REPORTS")) return;
  const wb = XLSX.utils.book_new();

  // 1. Sheet Tổng hợp Hóa đơn
  const summaryRows = data.map((item) => {
    const ts = typeof item.timestamp === "number" ? item.timestamp : new Date(item.timestamp || 0).getTime();
    const createdTs = typeof item.createdAt === "number" ? item.createdAt : new Date(item.createdAt || ts).getTime();
    const closedTs = String(item.status || "").toUpperCase() === "CANCELLED" && Number(item.cancelledAt) > 0
      ? Number(item.cancelledAt)
      : typeof item.closedAt === "number" ? item.closedAt : new Date(item.closedAt || ts).getTime();
    const itemCount = Array.isArray(item.items) ? item.items.reduce((s: number, i: OrderItem) => s + (i.quantity || 1), 0) : 0;

    return {
      "Mã HĐ": item.billCode || item.orderCode || item.id?.slice(0, 8) || "",
      "Mã đặt món": item.orderCode || item.billCode || "",
      "Bàn": item.tableName || "",
      "Khu vực": item.zone || "",
      "Tổng doanh thu (VNĐ)": billSubTotal(item),
      "Giảm giá món (VNĐ)": billItemDiscount(item),
      "Giảm giá đơn / voucher (VNĐ)": billOtherOrderDiscount(item),
      "Điểm đã đổi": billPointsUsed(item),
      "Giảm giá đổi điểm (VNĐ)": billPointsDiscount(item),
      "Tổng giảm giá (VNĐ)": billItemDiscount(item) + billLevelDiscount(item),
      "Doanh thu thuần (VNĐ)": billSubTotal(item) - billItemDiscount(item) - billLevelDiscount(item),
      "VAT (VNĐ)": Number(item.vatAmount || 0),
      "Thực thu (VNĐ)": Number(item.finalAmount ?? item.totalAmount ?? 0) || 0,
      "Khách hàng": item.customerName || item.customerPhone || "",
      "Phương thức TT": isMixedPayment(item) ? "Hỗn hợp" : item.paymentMethod || "",
      "Thu tiền mặt (VNĐ)": billPaymentPortions(item).CASH,
      "Thu chuyển khoản (VNĐ)": billPaymentPortions(item).TRANSFER_QR,
      "Xác nhận CK": isQrManuallyConfirmed(item) ? "Nhân viên tự xác nhận" : String((item as { qrConfirmedBy?: unknown }).qrConfirmedBy ?? "").toUpperCase() === "BANK" ? "Ngân hàng" : "",
      "Trạng thái": billStatusLabel(item.status),
      "Người nhận order": item.orderStaff || item.staffFullName || "—",
      "Người thanh toán": item.cashierName || item.staffFullName || "—",
      "Thời gian tạo": item.createdAt ? format(new Date(createdTs), "dd/MM/yyyy HH:mm", { locale: vi }) : "—",
      "Thời gian thanh toán": item.timestamp ? format(new Date(closedTs), "dd/MM/yyyy HH:mm", { locale: vi }) : "—",
      "Số lượng món": itemCount,
    };
  });
  const wsSummary = XLSX.utils.json_to_sheet(summaryRows);
  wsSummary["!cols"] = [
    { wch: 18 }, { wch: 12 }, { wch: 14 }, { wch: 18 }, { wch: 16 }, { wch: 18 }, { wch: 18 }, { wch: 16 },
    { wch: 16 }, { wch: 14 }, { wch: 20 }, { wch: 20 }, { wch: 20 }, { wch: 20 }, { wch: 14 }, { wch: 22 }, { wch: 12 }, { wch: 22 }, { wch: 22 }
  ];
  XLSX.utils.book_append_sheet(wb, wsSummary, "Tổng hợp Hóa đơn");

  // 2. Sheet Chi tiết Món trong Đơn (Item Breakdown)
  const itemRows: Array<Record<string, unknown>> = [];
  data.forEach((item) => {
    const billCode = item.billCode || item.orderCode || item.id?.slice(0, 8) || "";
    const orderCode = item.orderCode || billCode;
    const tableName = item.tableName || "";
    const cashier = item.cashierName || item.staffFullName || "—";
    const ts = typeof item.timestamp === "number" ? item.timestamp : new Date(item.timestamp || 0).getTime();
    const billClosedTime = item.timestamp ? format(new Date(ts), "dd/MM/yyyy HH:mm", { locale: vi }) : "—";
    const statusText = billStatusLabel(item.status);

    if (Array.isArray(item.items) && item.items.length > 0) {
      // Giảm giá đơn (voucher, giảm % hóa đơn, đổi điểm…) chia về từng món
      splitBillLines(item, lookupTopping).forEach(({ item: it, parts }) => {
        const orderTime = it.orderedAt
          ? format(new Date(typeof it.orderedAt === "number" ? it.orderedAt : new Date(it.orderedAt).getTime()), "dd/MM/yyyy HH:mm", { locale: vi })
          : billClosedTime;
        // Topping tách thành dòng riêng (số lượng + tiền riêng, không gộp vào món gốc)
        for (const part of parts) {
          itemRows.push({
            "Mã HĐ": billCode,
            "Mã đặt món": orderCode,
            "Bàn": tableName,
            "Trạng thái": statusText,
            "Mã món": part.isTopping ? part.code : resolveProductCode(it as unknown as CodeLine, productsMap),
            "Tên món": part.name,
            "Loại": part.isTopping ? `Topping (kèm ${part.parentName})` : "Món",
            "Tùy chọn (Size/Đường/Đá)": part.isTopping ? "" : (it.optionsSummary || (it.selectedSize ? `Size ${it.selectedSize}` : "Chuẩn")),
            "Ghi chú": part.isTopping ? "" : it.note || "",
            "Số lượng": part.quantity,
            "Đơn giá (VNĐ)": part.quantity > 0 ? Math.round(part.grossRevenue / part.quantity) : 0,
            "Thành tiền trước giảm (VNĐ)": part.grossRevenue,
            "Giảm giá (món + đơn) (VNĐ)": part.discount,
            "Thành tiền (VNĐ)": part.netRevenue,
            "Người nhận order món": it.orderedByName || item.orderStaff || "—",
            "Thời gian gọi món": orderTime,
            "Người thanh toán HĐ": cashier,
            "Thời gian thanh toán": billClosedTime,
          });
        }
      });
    }
  });
  if (itemRows.length > 0) {
    const wsItems = XLSX.utils.json_to_sheet(itemRows);
    wsItems["!cols"] = [
      { wch: 18 }, { wch: 18 }, { wch: 12 }, { wch: 12 }, { wch: 14 }, { wch: 26 }, { wch: 24 }, { wch: 25 }, { wch: 20 },
      { wch: 10 }, { wch: 16 }, { wch: 18 }, { wch: 16 }, { wch: 22 }, { wch: 20 }, { wch: 20 }, { wch: 20 }
    ];
    XLSX.utils.book_append_sheet(wb, wsItems, "Chi tiết Món & Người nhận");
  }

  // 2b. Sheet Món đã xóa khỏi đơn (lý do bắt buộc — hợp đồng chung với Flutter)
  const deletedRows: Array<Record<string, unknown>> = [];
  data.forEach((item) => {
    const billCode = item.billCode || item.orderCode || item.id?.slice(0, 8) || "";
    billRemovedItems(item).forEach((d) => {
      deletedRows.push({
        "Mã HĐ": billCode,
        "Bàn": item.tableName || "",
        "Trạng thái HĐ": billStatusLabel(item.status),
        "Thời gian xóa": d.timestamp ? format(new Date(d.timestamp), "dd/MM/yyyy HH:mm", { locale: vi }) : "—",
        "Mã món": resolveProductCode({ productId: d.productId, name: d.name }, productsMap),
        "Tên món": d.name,
        "Số lượng": d.quantity,
        "Đơn giá (VNĐ)": d.unitPrice,
        "Giá trị xóa (VNĐ)": d.amount,
        "Lý do": d.reason,
        "Đã gửi bếp": d.sentToKitchen ? "Có" : "Không",
        "Nhân viên": d.staffFullName || d.staffUsername || "—",
      });
    });
  });
  if (deletedRows.length > 0) {
    const wsDeleted = XLSX.utils.json_to_sheet(deletedRows);
    wsDeleted["!cols"] = [
      { wch: 18 }, { wch: 12 }, { wch: 14 }, { wch: 18 }, { wch: 14 }, { wch: 26 }, { wch: 10 }, { wch: 14 }, { wch: 16 }, { wch: 30 }, { wch: 12 }, { wch: 22 }
    ];
    XLSX.utils.book_append_sheet(wb, wsDeleted, "Món đã xóa");
  }

  // 3. Sheet Lịch sử Thao tác (Action Logs / Timeline)
  const logRows: Array<Record<string, unknown>> = [];
  data.forEach((item) => {
    const billCode = item.billCode || item.orderCode || item.id?.slice(0, 8) || "";
    const orderCode = item.orderCode || billCode;
    const tableName = item.tableName || "";

    if (Array.isArray(item.actionLogs) && item.actionLogs.length > 0) {
      item.actionLogs.forEach((log: Record<string, unknown>) => {
        const logTime = log.timestamp
          ? format(new Date(typeof log.timestamp === "number" ? log.timestamp : new Date(log.timestamp as string).getTime()), "dd/MM/yyyy HH:mm:ss", { locale: vi })
          : "—";
        logRows.push({
          "Mã HĐ": billCode,
          "Mã đặt món": orderCode,
          "Bàn": tableName,
          "Thời gian": logTime,
          "Nhân viên thực hiện": log.staffFullName || log.staffUsername || "—",
          "Hành động": log.action || "",
          "Chi tiết thao tác": log.details || "",
        });
      });
    }
  });
  if (logRows.length > 0) {
    const wsLogs = XLSX.utils.json_to_sheet(logRows);
    wsLogs["!cols"] = [
      { wch: 18 }, { wch: 18 }, { wch: 12 }, { wch: 22 }, { wch: 22 }, { wch: 18 }, { wch: 45 }
    ];
    XLSX.utils.book_append_sheet(wb, wsLogs, "Lịch sử Thao tác");
  }

  downloadWorkbook(wb, `LichSu_HoaDon_${format(new Date(), "yyyy-MM-dd")}.xlsx`);
}

export function exportSingleBillExcel(order: HistoryOrder, productsMap?: ProductCodeMap, lookupTopping?: (name: string) => ToppingLookup | undefined) {
  if (!guardExport("EXPORT_REPORTS")) return;
  const wb = XLSX.utils.book_new();
  const billCode = order.billCode || order.orderCode || order.id?.slice(0, 8) || "HD";
  const orderCode = order.orderCode || billCode;
  const ts = typeof order.timestamp === "number" ? order.timestamp : new Date(order.timestamp || 0).getTime();
  const billTime = order.timestamp ? format(new Date(ts), "dd/MM/yyyy HH:mm", { locale: vi }) : "—";

  const vnd = (v: number) => new Intl.NumberFormat("vi-VN", { style: "currency", currency: "VND" }).format(v);
  // 1. Info Sheet
  const infoRows = [
    { "Thuộc tính": "Mã hóa đơn", "Giá trị": billCode },
    { "Thuộc tính": "Mã đặt món", "Giá trị": orderCode },
    { "Thuộc tính": "Tên bàn", "Giá trị": order.tableName || "—" },
    { "Thuộc tính": "Khu vực", "Giá trị": order.zone || "—" },
    { "Thuộc tính": "Khách hàng", "Giá trị": order.customerName || order.customerPhone || "—" },
    { "Thuộc tính": "Tổng doanh thu (trước giảm)", "Giá trị": vnd(billSubTotal(order)) },
    { "Thuộc tính": "Giảm giá món", "Giá trị": vnd(billItemDiscount(order)) },
    { "Thuộc tính": "Giảm giá đơn / voucher", "Giá trị": vnd(billOtherOrderDiscount(order)) },
    { "Thuộc tính": "Điểm đã đổi", "Giá trị": billPointsUsed(order) },
    { "Thuộc tính": "Giảm giá đổi điểm", "Giá trị": vnd(billPointsDiscount(order)) },
    { "Thuộc tính": "Tổng giảm giá", "Giá trị": vnd(billTotalDiscount(order)) },
    { "Thuộc tính": "Doanh thu thuần", "Giá trị": vnd(billNetSale(order)) },
    { "Thuộc tính": "VAT", "Giá trị": vnd(Number(order.vatAmount || 0)) },
    { "Thuộc tính": "Thực thu (khách trả)", "Giá trị": vnd(billFinalAmount(order)) },
    { "Thuộc tính": "Phương thức thanh toán", "Giá trị": order.paymentMethod || "Tiền mặt" },
    { "Thuộc tính": "Trạng thái", "Giá trị": billStatusLabel(billStatusOf(order)) },
    { "Thuộc tính": "Người nhận order", "Giá trị": order.orderStaff || "—" },
    { "Thuộc tính": "Người thanh toán (Thu ngân)", "Giá trị": order.cashierName || "—" },
    { "Thuộc tính": "Thời gian thanh toán", "Giá trị": billTime },
  ];
  const wsInfo = XLSX.utils.json_to_sheet(infoRows);
  wsInfo["!cols"] = [{ wch: 25 }, { wch: 35 }];
  XLSX.utils.book_append_sheet(wb, wsInfo, "Thông tin HĐ");

  // 2. Items Sheet — topping tách dòng riêng; giảm giá đơn (voucher, %, đổi điểm) chia về từng món
  const lines = splitBillLines(order, lookupTopping);
  if (lines.length > 0) {
    const itemRows: Array<Record<string, unknown>> = [];
    for (const { item: it, parts } of lines) {
      for (const part of parts) {
        itemRows.push({
          "STT": itemRows.length + 1,
          "Mã món": part.isTopping ? part.code : resolveProductCode(it as unknown as CodeLine, productsMap),
          "Tên món": part.isTopping ? `   + ${part.name}` : part.name,
          "Tùy chọn": part.isTopping ? `Topping (kèm ${part.parentName})` : (it.optionsSummary || (it.selectedSize ? `Size ${it.selectedSize}` : "Chuẩn")),
          "Ghi chú": part.isTopping ? "" : it.note || "",
          "Số lượng": part.quantity,
          "Đơn giá (VNĐ)": part.quantity > 0 ? Math.round(part.grossRevenue / part.quantity) : 0,
          "Thành tiền trước giảm (VNĐ)": part.grossRevenue,
          "Giảm giá món (VNĐ)": part.itemDiscount,
          "Giảm giá đơn chia về món (VNĐ)": part.orderDiscount,
          "Thành tiền (VNĐ)": part.netRevenue,
          "Người nhận order món": it.orderedByName || order.orderStaff || "—",
        });
      }
    }
    const sumOf = (k: string) => itemRows.reduce((s, r) => s + (Number(r[k]) || 0), 0);
    itemRows.push({
      "STT": "TỔNG CỘNG", "Số lượng": sumOf("Số lượng"),
      "Thành tiền trước giảm (VNĐ)": sumOf("Thành tiền trước giảm (VNĐ)"), "Giảm giá món (VNĐ)": sumOf("Giảm giá món (VNĐ)"),
      "Giảm giá đơn chia về món (VNĐ)": sumOf("Giảm giá đơn chia về món (VNĐ)"), "Thành tiền (VNĐ)": sumOf("Thành tiền (VNĐ)"),
    });
    const wsItems = XLSX.utils.json_to_sheet(itemRows);
    wsItems["!cols"] = [{ wch: 10 }, { wch: 14 }, { wch: 28 }, { wch: 26 }, { wch: 18 }, { wch: 10 }, { wch: 16 }, { wch: 20 }, { wch: 16 }, { wch: 20 }, { wch: 18 }, { wch: 22 }];
    XLSX.utils.book_append_sheet(wb, wsItems, "Chi tiết Món");
  }

  // 3. Action Logs Sheet
  if (Array.isArray(order.actionLogs) && order.actionLogs.length > 0) {
    const logRows = order.actionLogs.map((l: Record<string, unknown>) => ({
      "Thời gian": l.timestamp ? format(new Date(typeof l.timestamp === "number" ? l.timestamp : new Date(l.timestamp as string).getTime()), "dd/MM/yyyy HH:mm:ss", { locale: vi }) : "—",
      "Nhân viên": l.staffFullName || l.staffUsername || "—",
      "Hành động": l.action || "",
      "Chi tiết": l.details || "",
    }));
    const wsLogs = XLSX.utils.json_to_sheet(logRows);
    wsLogs["!cols"] = [{ wch: 22 }, { wch: 22 }, { wch: 18 }, { wch: 45 }];
    XLSX.utils.book_append_sheet(wb, wsLogs, "Lịch sử Thao tác");
  }

  downloadWorkbook(wb, `HoaDon_${billCode}_${format(new Date(), "yyyyMMdd_HHmm")}.xlsx`);
}

export function exportUsers(data: Array<Record<string, unknown>>) {
  if (!guardExport("EXPORT_DATA")) return;
  const rows = data.map((item) => ({
    "Họ tên": item.fullName || "",
    "Tài khoản": item.username || "",
    "Số điện thoại": item.phone || "",
    "Chi nhánh": item.storeName || item.storeCode || "Tất cả",
    "Vai trò": item.role || item.roleId || "",
    "Trạng thái": item.isActive !== false ? "Đang hoạt động" : "Đã khóa",
    "Doanh số (VNĐ)": item.totalSales || 0,
    "Số đơn": item.totalOrders || 0,
  }));
  const wb = XLSX.utils.book_new();
  const ws = XLSX.utils.json_to_sheet(rows);
  ws["!cols"] = [{ wch: 24 }, { wch: 16 }, { wch: 16 }, { wch: 20 }, { wch: 16 }, { wch: 16 }, { wch: 18 }, { wch: 12 }];
  XLSX.utils.book_append_sheet(wb, ws, "Nhân viên");
  downloadWorkbook(wb, `NhanVien_${format(new Date(), "yyyy-MM-dd")}.xlsx`);
}

export function exportProducts(
  data: Array<{ name?: string; category?: string; price?: number; costPrice?: number; unit?: string }>
) {
  if (!guardExport("EXPORT_DATA")) return;
  const rows = data.map((item) => ({
    "Tên sản phẩm": item.name || "",
    "Danh mục": item.category || "",
    "Giá bán (VNĐ)": item.price || 0,
    "Giá vốn (VNĐ)": item.costPrice || 0,
    "Đơn vị": item.unit || "",
  }));
  const wb = XLSX.utils.book_new();
  const ws = XLSX.utils.json_to_sheet(rows);
  ws["!cols"] = [{ wch: 28 }, { wch: 16 }, { wch: 14 }, { wch: 14 }, { wch: 12 }];
  XLSX.utils.book_append_sheet(wb, ws, "Sản phẩm");
  downloadWorkbook(wb, `SanPham_${format(new Date(), "yyyy-MM-dd")}.xlsx`);
}

export function exportAuditLogs(data: Array<Record<string, unknown>>) {
  if (!guardExport("EXPORT_AUDIT_LOGS")) return;
  const rows = data.map((item) => ({
    "Hành động": item.actionDisplay || item.action || "",
    "Mã hành động": item.action || "",
    "Bàn / Đối tượng": item.targetId || item.target || "—",
    "Loại đối tượng": item.targetType || "—",
    "Người thực hiện": item.userFullName ? `${item.userFullName} (${item.username})` : (item.username || "—"),
    "Vai trò": item.userRole || "",
    "Thời gian": item.timestamp ? format(new Date(typeof item.timestamp === "number" ? item.timestamp : new Date(item.timestamp as string).getTime()), "dd/MM/yyyy HH:mm:ss", { locale: vi }) : "",
    "Chi tiết thao tác": item.details || "",
    "Cảnh báo": item.isSuspicious ? "Đáng ngờ" : "Bình thường",
  }));
  const wb = XLSX.utils.book_new();
  const ws = XLSX.utils.json_to_sheet(rows);
  ws["!cols"] = [
    { wch: 22 },
    { wch: 18 },
    { wch: 24 },
    { wch: 16 },
    { wch: 24 },
    { wch: 14 },
    { wch: 22 },
    { wch: 55 },
    { wch: 14 },
  ];
  XLSX.utils.book_append_sheet(wb, ws, "Nhật ký Hệ thống");
  downloadWorkbook(wb, `NhatKyHeThong_${format(new Date(), "yyyy-MM-dd_HHmm")}.xlsx`);
}

export interface CustomerExportItem {
  maKhachHang: string;
  hoTen: string;
  soDienThoai: string;
  diemHienTai: number;
  giaTriQuyDoi: number;
  hangThanhVien: string;
  ngayTao?: string;
  tongChiTieu?: number;
  soDonDaMua?: number;
}

export function exportCustomersList(data: CustomerExportItem[], storeInfo?: ReportStoreInfo) {
  if (!guardExport("EXPORT_DATA")) return;
  const rows = data.map((item, idx) => ({
    "STT": idx + 1,
    "Mã khách hàng": item.maKhachHang || "",
    "Họ và tên": item.hoTen || "Khách lẻ",
    "Số điện thoại": item.soDienThoai || "",
    "Điểm tích lũy (KMT)": item.diemHienTai || 0,
    "Giá trị quy đổi (VNĐ)": item.giaTriQuyDoi || 0,
    "Hạng thành viên": item.hangThanhVien || "Thành viên",
    "Ngày tham gia": item.ngayTao || "—",
    "Tổng chi tiêu (VNĐ)": item.tongChiTieu || 0,
    "Số lượt mua": item.soDonDaMua || 0,
  }));

  const wb = XLSX.utils.book_new();
  const ws = XLSX.utils.json_to_sheet(rows);
  ws["!cols"] = [
    { wch: 6 },
    { wch: 18 },
    { wch: 25 },
    { wch: 16 },
    { wch: 18 },
    { wch: 20 },
    { wch: 18 },
    { wch: 18 },
    { wch: 20 },
    { wch: 14 },
  ];
  XLSX.utils.book_append_sheet(wb, ws, "Khách hàng CRM");
  downloadWorkbook(wb, `DS_KhachHang_CRM_${format(new Date(), "yyyyMMdd_HHmm")}.xlsx`);
}

// ==================== TRUNG TÂM BÁO CÁO: FILE EXCEL TỔNG HỢP ====================

type SheetRow = (string | number | null | undefined)[];
/**
 * Thêm dòng "TỔNG CỘNG" cộng các cột [sumCols]; cột tỷ suất (nếu có) = tổng lợi nhuận / tổng doanh thu thuần.
 * Không có dòng nào thì không thêm.
 */
function withTotal(rows: SheetRow[], sumCols: number[], margin?: { marginCol: number; netCol: number; profitCol: number }): SheetRow[] {
  if (rows.length === 0) return rows;
  const width = Math.max(...rows.map((r) => r.length));
  const total: SheetRow = Array.from({ length: width }, (_, i) => (i === 0 ? "TỔNG CỘNG" : ""));
  for (const c of sumCols) total[c] = rows.reduce((s, r) => s + (Number(r[c]) || 0), 0);
  if (margin) {
    const net = Number(total[margin.netCol]) || 0;
    total[margin.marginCol] = net > 0 ? Number((((Number(total[margin.profitCol]) || 0) / net) * 100).toFixed(2)) : 0;
  }
  return [...rows, total];
}

export interface ReportsWorkbookInput {
  bills: HistoryOrder[];
  productsMap?: Record<string | number, ProductLookup>;
  codeMap?: ProductCodeMap;
  lookupTopping?: (name: string) => ToppingLookup | undefined;
  storeInfo?: ReportStoreInfo;
  rangeLabel: string;
  range: { from: string; to: string };
}

const fmtTime = (ms: number) => (ms ? format(new Date(ms), "dd/MM/yyyy HH:mm", { locale: vi }) : "");
const PAY_LABELS: Record<string, string> = { CASH: "Tiền mặt", TRANSFER: "Chuyển khoản", TRANSFER_QR: "Chuyển khoản (QR)", QR: "Chuyển khoản (QR)", CARD: "Thẻ" };
const payLabel = (m?: string) => PAY_LABELS[String(m || "").toUpperCase()] || m || "";

function reportSheet(title: string, info: string, headers: string[], rows: (string | number | null | undefined)[][], widths: number[]): XLSX.WorkSheet {
  const clean = rows.map((r) => r.map((v) => (v == null ? "" : v)));
  const ws = XLSX.utils.aoa_to_sheet([[title], [info], [], headers, ...clean]);
  ws["!cols"] = widths.map((wch) => ({ wch }));
  return ws;
}

/** Một file Excel gồm toàn bộ báo cáo tài chính & vận hành của khoảng ngày đang chọn */
export function exportReportsWorkbook(input: ReportsWorkbookInput) {
  if (!guardExport("EXPORT_REPORTS")) return;
  downloadWorkbook(buildReportsWorkbook(input), formatReportFileName("BC_TONGHOP", input.storeInfo?.storeCode || "TRAM01", input.range.from, input.range.to));
}

/** Dựng workbook (thuần, để test) */
export function buildReportsWorkbook(input: ReportsWorkbookInput): XLSX.WorkBook {
  const { bills, productsMap, codeMap, lookupTopping, storeInfo, rangeLabel } = input;
  const info = `${storeInfo?.storeName || storeInfo?.storeCode || ""} • ${rangeLabel}`;
  const wb = XLSX.utils.book_new();
  const add = (name: string, ws: XLSX.WorkSheet) => XLSX.utils.book_append_sheet(wb, ws, name);

  // 1. Tổng quan
  const o = calculateOverviewReport(bills);
  add("Tổng quan", reportSheet("TỔNG QUAN TÀI CHÍNH", info, ["Chỉ tiêu", "Giá trị"], [
    ["Số hóa đơn hoàn thành", o.paidBillsCount],
    ["Số hóa đơn hủy", o.cancelledBillsCount],
    ["Số khách", o.totalGuests],
    ["Tổng doanh thu (VNĐ)", o.grossRevenue],
    ["Giảm giá món (VNĐ)", o.itemDiscounts],
    ["Giảm giá đơn / voucher (VNĐ)", o.billDiscounts],
    ["Giảm giá đổi điểm (VNĐ)", o.pointsDiscounts],
    ["Tổng giảm giá (VNĐ)", o.totalDiscount],
    ["Doanh thu thuần = Tổng doanh thu − Tổng giảm giá (VNĐ)", o.afterDiscount],
    ["VAT (VNĐ)", o.vatTotal],
    ["Thực thu = Doanh thu thuần + VAT (VNĐ)", o.netRevenue],
    ["Thực thu trung bình / hóa đơn (VNĐ)", o.avgRevenuePerPaidBill],
    ["Giá trị đơn hủy (VNĐ)", o.cancelledTotalValue],
    ["Giá vốn (VNĐ)", o.totalCostPrice],
    ["Lợi nhuận gộp (VNĐ)", o.grossProfit],
    ["Tỷ suất lợi nhuận gộp (%)", o.grossProfitMarginPercent],
  ], [48, 20]));

  // 2. Doanh thu theo ngày
  add("Doanh thu theo ngày", reportSheet("DOANH THU THEO NGÀY", info,
    ["Ngày", "Số HĐ", "Tổng doanh thu", "Giảm giá", "Doanh thu thuần", "VAT", "Thực thu", "Tiền mặt", "Chuyển khoản", "Thẻ"],
    withTotal(calculateRevenueByPeriod(bills, "DAY").map((p) => [p.periodLabel, p.billCount, p.grossRevenue, p.discountAmount, p.grossRevenue - p.discountAmount, p.vatAmount, p.netRevenue, p.cashRevenue, p.qrRevenue, p.cardRevenue]),
      [1, 2, 3, 4, 5, 6, 7, 8, 9]),
    [14, 8, 16, 12, 16, 10, 16, 14, 14, 10]));

  // 3. Thanh toán
  add("Thanh toán", reportSheet("HÌNH THỨC THANH TOÁN", info, ["Hình thức", "Số giao dịch", "Tổng doanh thu", "Giảm giá", "Doanh thu thuần", "VAT", "Thực thu", "Tỷ trọng (%)"],
    withTotal(Object.entries(calculatePaymentMethodsReport(bills)).map(([m, s]) => [payLabel(m), s.billCount, s.grossRevenue, s.totalDiscount, s.grossRevenue - s.totalDiscount, s.vatAmount, s.finalAmount, s.proportion ?? 0]),
      [1, 2, 3, 4, 5, 6]),
    [22, 12, 16, 12, 16, 10, 16, 12]));

  // 4. Hàng hóa (topping là dòng riêng)
  add("Hàng hóa", reportSheet("HIỆU SUẤT HÀNG HÓA (topping tách dòng riêng)", info,
    ["Mã món", "Tên món", "Nhóm", "ĐVT", "Số lượng", "Tổng doanh thu", "Giảm giá (món + đơn)", "Doanh thu thuần", "Giá vốn", "Lợi nhuận gộp", "Tỷ suất (%)"],
    withTotal(calculateProductReport(bills, productsMap).map((p) => [p.productCode, p.productName, p.category, p.unit, p.quantity, p.grossRevenue, p.totalDiscount, p.netRevenue, p.costPrice, p.grossProfit, p.grossProfitMarginPercent]),
      [4, 5, 6, 7, 8, 9], { marginCol: 10, netCol: 7, profitCol: 9 }),
    [12, 30, 18, 8, 10, 16, 12, 16, 12, 14, 10]));

  // 5. Nhóm hàng
  add("Nhóm hàng", reportSheet("DOANH THU THEO NHÓM HÀNG", info,
    ["Nhóm", "Số lượng", "Tổng doanh thu", "Giảm giá (món + đơn)", "Doanh thu thuần", "Giá vốn", "Lợi nhuận gộp", "Tỷ trọng (%)"],
    withTotal(calculateCategoryReport(bills, productsMap).map((c) => [c.category, c.quantity, c.grossRevenue, c.totalDiscount, c.netRevenue, c.costPrice, c.grossProfit, c.proportion ?? 0]),
      [1, 2, 3, 4, 5, 6]),
    [22, 10, 16, 12, 16, 12, 14, 12]));

  // 6–8. Nhân viên
  const sold = soldItemRows(bills, codeMap, (it) => findProductForLine(it, productsMap)?.category || "", lookupTopping);
  const { items: staffItems, staff } = staffItemSummary(sold);
  const cashiers = calculateStaffPerformance(bills).cashierStaff;
  add("Nhân viên", reportSheet("NĂNG SUẤT NHÂN VIÊN", info,
    ["Vai trò", "Nhân viên", "Số món / số HĐ thu", "Số HĐ", "Order: doanh thu thuần các món / Thu ngân: thực thu (VNĐ)"],
    [
      ...staff.map((s) => ["Order món", s.orderStaffName, s.itemCount, s.billCount, s.netAmount] as (string | number)[]),
      ...cashiers.map((c) => ["Thu ngân", c.staffFullName, c.billCount, c.billCount, c.netRevenue] as (string | number)[]),
    ],
    [12, 26, 18, 8, 18]));
  add("NV x Món", reportSheet("NHÂN VIÊN ORDER × MÓN (ai bán món gì)", info,
    ["Nhân viên order", "Mã món", "Tên món", "Nhóm", "Số lượng", "Tổng doanh thu", "Giảm giá (món + đơn)", "Doanh thu thuần", "Số HĐ"],
    withTotal(staffItems.map((r) => [r.orderStaffName, r.productCode, r.productName, r.category, r.quantity, r.grossAmount, r.discountAmount, r.netAmount, r.billCount]),
      [4, 5, 6, 7]),
    [24, 12, 30, 18, 10, 16, 12, 16, 8]));
  add("Chi tiết món đã bán", reportSheet("CHI TIẾT TỪNG MÓN ĐÃ BÁN", info,
    ["Giờ gọi món", "Mã HĐ", "Bàn", "Mã món", "Tên món", "Tùy chọn", "Ghi chú", "Số lượng", "Đơn giá", "Thành tiền trước giảm", "Giảm giá (món + đơn)", "Thành tiền", "Người order món", "Người thu tiền", "Thanh toán", "Giờ thanh toán"],
    withTotal(sold.map((r) => [fmtTime(r.orderedAt), r.billCode, r.tableName, r.productCode, r.productName, r.options, r.note, r.quantity, r.unitPrice, r.grossAmount, r.discountAmount, r.netAmount, r.orderStaffName, r.cashierName, payLabel(r.paymentMethod), fmtTime(r.paidAt)]),
      [7, 9, 10, 11]),
    [16, 18, 12, 12, 28, 26, 20, 9, 12, 14, 12, 14, 22, 22, 16, 16]));

  // 9. Hóa đơn (gồm cả đơn hủy)
  add("Hóa đơn", reportSheet("DANH SÁCH HÓA ĐƠN", info,
    ["Mã HĐ", "Bàn", "Khu", "Giờ thanh toán", "Tổng doanh thu", "Giảm giá món", "Giảm giá đơn / voucher", "Giảm đổi điểm", "Tổng giảm giá", "Doanh thu thuần", "VAT", "Thực thu", "Thanh toán", "Trạng thái", "Người nhận order", "Người thu tiền", "Khách hàng"],
    (() => {
      const all = deduplicateBills(bills);
      const row = (b: HistoryOrder) => [
        b.billCode || b.orderCode || String(b.id || "").slice(0, 8), b.tableName || "", b.zone || "", fmtTime(getBillTimestamp(b)),
        billSubTotal(b), billItemDiscount(b), billOtherOrderDiscount(b), billPointsDiscount(b), billTotalDiscount(b), billNetSale(b),
        Number(b.vatAmount || 0), billFinalAmount(b), payLabel(b.paymentMethod), billStatusLabel(b.status),
        b.orderStaff || b.staffFullName || "", b.cashierName || b.staffFullName || "", b.customerName || b.customerPhone || "",
      ];
      // Dòng tổng chỉ cộng hóa đơn hoàn thành (đơn hủy không tính doanh thu) → khớp sheet Tổng quan
      const paid = all.filter(isRevenueBill).map(row);
      const total = withTotal(paid, [4, 5, 6, 7, 8, 9, 10, 11]).slice(-1)[0];
      if (total) total[0] = `TỔNG ${paid.length} HĐ HOÀN THÀNH`;
      return [...all.map(row), ...(paid.length ? [total] : [])];
    })(),
    [18, 12, 14, 16, 14, 12, 14, 12, 12, 14, 10, 14, 16, 12, 22, 22, 22]));

  // 10. Khung giờ
  add("Khung giờ", reportSheet("DOANH THU THEO KHUNG GIỜ", info, ["Khung giờ", "Số HĐ", "Tổng doanh thu", "Giảm giá", "Doanh thu thuần", "VAT", "Thực thu", "Tỷ trọng (%)"],
    withTotal(calculateHourlyReport(bills).filter((h) => h.billCount > 0).map((h) => [h.hourLabel, h.billCount, h.grossRevenue, h.totalDiscount, h.grossRevenue - h.totalDiscount, h.vatAmount, h.netRevenue, h.proportion ?? 0]),
      [1, 2, 3, 4, 5, 6]),
    [14, 8, 16, 12, 16, 10, 16, 12]));

  // 11. Hủy đơn
  add("Hủy đơn", reportSheet("ĐƠN HỦY", info, ["Mã HĐ", "Bàn", "Người hủy", "Giờ hủy", "Lý do", "Món", "Giá trị"],
    withTotal(calculateCancellationReport(bills).bills.map((c) => [c.billCode, c.tableName, c.staffFullName, fmtTime(c.cancelledAt), c.reason, c.items.join(", "), c.subTotal]),
      [6]),
    [18, 12, 22, 16, 26, 40, 12]));

  // 12. Lợi nhuận gộp
  const gp = calculateGrossProfitReport(bills, productsMap);
  add("Lợi nhuận gộp", reportSheet("LỢI NHUẬN GỘP & GIÁ VỐN", info,
    ["Mã món", "Tên món", "Nhóm", "Số lượng", "Giá bán TB", "Giá vốn TB", "Doanh thu thuần", "Giá vốn", "Lợi nhuận gộp", "Tỷ suất (%)"],
    withTotal(gp.items.map((g) => [g.productCode, g.productName, g.category, g.quantity, g.avgSellingPrice, g.avgCostPrice, g.netRevenue, g.cogs, g.grossProfit, g.grossProfitMarginPercent]),
      [3, 6, 7, 8], { marginCol: 9, netCol: 6, profitCol: 8 }),
    [12, 30, 18, 10, 12, 12, 16, 12, 14, 10]));

  return wb;
}
